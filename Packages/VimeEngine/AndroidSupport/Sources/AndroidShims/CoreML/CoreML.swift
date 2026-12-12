import Foundation
import VimeMLRuntime

// CoreML shim backed by VimeMLRuntime (lightweight C++17 + ARM64 NEON block-32 INT8 runtime).
// Supports the four kvbatch-v4 multi-function entry points (`prefix`, `score`, `scored`, `logits`)
// sharing a single loaded weight handle per `.mlmodelc` directory.

public struct MLModelError: Error, CustomStringConvertible {
    public let message: String
    public init(_ message: String = "Core ML operation failed") { self.message = message }
    public var description: String { message }
}

public enum MLComputeUnits: Int, Sendable { case cpuOnly, cpuAndGPU, all, cpuAndNeuralEngine }
public enum MLMultiArrayDataType: Int, Sendable { case double, float64, float32, float16, float, int32, int8 }

public struct MLOptimizationHints: Sendable {
    public enum ReshapeFrequency: Sendable { case frequent, infrequent }
    public enum SpecializationStrategy: Sendable { case `default`, fastPrediction }
    public var reshapeFrequency: ReshapeFrequency = .frequent
    public var specializationStrategy: SpecializationStrategy = .default
    public init() {}
}

public final class MLModelConfiguration: @unchecked Sendable {
    public var computeUnits: MLComputeUnits = .all
    public var optimizationHints = MLOptimizationHints()
    public var functionName: String?
    public var allowLowPrecisionAccumulationOnGPU = false
    public init() {}
}

public final class MLPredictionOptions: @unchecked Sendable {
    public var outputBackings: [String: Any] = [:]
    public init() {}
}

public protocol MLFeatureProvider {
    var featureNames: Set<String> { get }
    func featureValue(for featureName: String) -> MLFeatureValue?
}

public final class MLFeatureValue: @unchecked Sendable {
    public let multiArrayValue: MLMultiArray?
    public init(multiArray: MLMultiArray) { multiArrayValue = multiArray }
}

public final class MLDictionaryFeatureProvider: MLFeatureProvider, @unchecked Sendable {
    let values: [String: Any]
    public init(dictionary: [String: Any]) throws { values = dictionary }
    public var featureNames: Set<String> { Set(values.keys) }
    public func featureValue(for featureName: String) -> MLFeatureValue? {
        if let value = values[featureName] as? MLFeatureValue { return value }
        if let array = values[featureName] as? MLMultiArray { return MLFeatureValue(multiArray: array) }
        return nil
    }
}

/// Reference-counted wrapper around a C `VimeMLModel*` handle so all four functions
/// (`prefix`, `score`, `scored`, `logits`) loaded from the same `.mlmodelc` share one weight buffer.
private final class SharedVimeMLHandle: @unchecked Sendable {
    let path: String
    let pointer: OpaquePointer

    private static let lock = NSLock()
    private nonisolated(unsafe) static var cache: [String: WeakHandle] = [:]

    private struct WeakHandle {
        weak var value: SharedVimeMLHandle?
    }

    private init(path: String, pointer: OpaquePointer) {
        self.path = path
        self.pointer = pointer
    }

    deinit {
        Self.lock.lock()
        if let entry = Self.cache[path], entry.value == nil {
            Self.cache.removeValue(forKey: path)
        }
        Self.lock.unlock()
        vimeml_free(pointer)
    }

    static func load(from url: URL) throws -> SharedVimeMLHandle {
        let weightURL: URL
        var isDir: ObjCBool = false
        if FileManager.default.fileExists(atPath: url.path, isDirectory: &isDir), isDir.boolValue {
            weightURL = url.appendingPathComponent("model.vimeml")
        } else {
            weightURL = url
        }
        let resolvedPath = weightURL.standardizedFileURL.path

        lock.lock()
        if let existing = cache[resolvedPath]?.value {
            lock.unlock()
            return existing
        }
        lock.unlock()

        guard FileManager.default.fileExists(atPath: resolvedPath) else {
            throw MLModelError("VimeML weight file not found: \(resolvedPath)")
        }
        guard let ptr = resolvedPath.withCString({ vimeml_load($0) }) else {
            throw MLModelError("Failed to load VimeML weight file: \(resolvedPath)")
        }

        lock.lock()
        defer { lock.unlock() }
        if let existing = cache[resolvedPath]?.value {
            vimeml_free(ptr)
            return existing
        }
        let handle = SharedVimeMLHandle(path: resolvedPath, pointer: ptr)
        cache[resolvedPath] = WeakHandle(value: handle)
        return handle
    }
}

public final class MLModel: @unchecked Sendable {
    private let handle: SharedVimeMLHandle
    private let functionName: String

    public init(contentsOf url: URL, configuration: MLModelConfiguration = MLModelConfiguration()) throws {
        self.handle = try SharedVimeMLHandle.load(from: url)
        self.functionName = configuration.functionName ?? "logits"
    }

    public func prediction(from input: MLFeatureProvider) throws -> MLFeatureProvider {
        try prediction(from: input, options: MLPredictionOptions())
    }

    public func prediction(from input: MLFeatureProvider, options: MLPredictionOptions) throws -> MLFeatureProvider {
        switch functionName {
        case "prefix":
            return try runPrefix(input: input, options: options)
        case "score":
            return try runScore(input: input, options: options)
        case "scored":
            return try runScored(input: input, options: options)
        case "logits":
            return try runLogits(input: input, options: options)
        default:
            throw MLModelError("Unsupported VimeML function: \(functionName)")
        }
    }

    // MARK: - Helpers

    private func requireArray(_ input: MLFeatureProvider, _ name: String) throws -> MLMultiArray {
        guard let arr = input.featureValue(for: name)?.multiArrayValue else {
            throw MLModelError("Missing MLMultiArray input '\(name)' for function '\(functionName)'")
        }
        return arr
    }

    private func outputArray(
        named name: String,
        shape: [Int],
        dataType: MLMultiArrayDataType,
        options: MLPredictionOptions
    ) throws -> MLMultiArray {
        let nsShape = shape.map { NSNumber(value: $0) }
        if let backing = options.outputBackings[name] as? MLMultiArray,
           backing.dataType == dataType,
           backing.shape.map(\.intValue) == shape,
           backing.isContiguous {
            return backing
        }
        return try MLMultiArray(shape: nsShape, dataType: dataType)
    }

    private func int32Strides(_ arr: MLMultiArray) -> [Int32] {
        arr.strides.map { Int32($0.intValue) }
    }

    // MARK: - Functions

    private func runPrefix(input: MLFeatureProvider, options: MLPredictionOptions) throws -> MLFeatureProvider {
        let inputIDs = try requireArray(input, "input_ids")
        let prefixLengthArr = try requireArray(input, "prefix_length")
        let prefixKey = try requireArray(input, "prefix_key")
        let prefixValue = try requireArray(input, "prefix_value")

        guard inputIDs.shape.count == 2, prefixKey.shape.count == 5, prefixValue.shape.count == 5 else {
            throw MLModelError("Invalid tensor rank for 'prefix'")
        }
        let T = Int32(inputIDs.shape[1].intValue)
        let P = Int32(prefixKey.shape[3].intValue)
        let prefixLength = prefixLengthArr.dataPointer.assumingMemoryBound(to: Int32.self)[0]

        let L = Int(vimeml_num_layers(handle.pointer))
        let H = Int(vimeml_num_heads(handle.pointer))
        let HD = Int(vimeml_head_dim(handle.pointer))
        let outShape = [L, 1, H, Int(T), HD]
        let newKey = try outputArray(named: "new_key", shape: outShape, dataType: .float32, options: options)
        let newValue = try outputArray(named: "new_value", shape: outShape, dataType: .float32, options: options)

        let pkStrides = int32Strides(prefixKey)
        let pvStrides = int32Strides(prefixValue)
        let rc = pkStrides.withUnsafeBufferPointer { pkS in
            pvStrides.withUnsafeBufferPointer { pvS in
                vimeml_prefix(
                    handle.pointer,
                    T,
                    inputIDs.dataPointer.assumingMemoryBound(to: Int32.self),
                    prefixLength,
                    P,
                    prefixKey.dataPointer.assumingMemoryBound(to: Float.self),
                    pkS.baseAddress,
                    prefixValue.dataPointer.assumingMemoryBound(to: Float.self),
                    pvS.baseAddress,
                    newKey.dataPointer.assumingMemoryBound(to: Float.self),
                    newValue.dataPointer.assumingMemoryBound(to: Float.self)
                )
            }
        }
        guard rc == 0 else {
            throw MLModelError("vimeml_prefix failed with code \(rc)")
        }
        return try MLDictionaryFeatureProvider(dictionary: [
            "new_key": newKey,
            "new_value": newValue,
        ])
    }

    private func runScore(input: MLFeatureProvider, options: MLPredictionOptions) throws -> MLFeatureProvider {
        let inputIDs = try requireArray(input, "input_ids")
        let targets = try requireArray(input, "targets")
        let prefixLengthArr = try requireArray(input, "prefix_length")
        let prefixKey = try requireArray(input, "prefix_key")
        let prefixValue = try requireArray(input, "prefix_value")

        guard inputIDs.shape.count == 2, targets.shape.count == 2,
              prefixKey.shape.count == 5, prefixValue.shape.count == 5 else {
            throw MLModelError("Invalid tensor rank for 'score'")
        }
        let B = Int32(inputIDs.shape[0].intValue)
        let T = Int32(inputIDs.shape[1].intValue)
        let P = Int32(prefixKey.shape[3].intValue)
        let prefixLength = prefixLengthArr.dataPointer.assumingMemoryBound(to: Int32.self)[0]

        let targetLogprobs = try outputArray(
            named: "target_logprobs",
            shape: [Int(B), Int(T)],
            dataType: .float32,
            options: options
        )

        let idStrides = int32Strides(inputIDs)
        let tgtStrides = int32Strides(targets)
        let pkStrides = int32Strides(prefixKey)
        let pvStrides = int32Strides(prefixValue)
        let rc = idStrides.withUnsafeBufferPointer { idS in
            tgtStrides.withUnsafeBufferPointer { tgtS in
                pkStrides.withUnsafeBufferPointer { pkS in
                    pvStrides.withUnsafeBufferPointer { pvS in
                        vimeml_score(
                            handle.pointer,
                            B, T,
                            inputIDs.dataPointer.assumingMemoryBound(to: Int32.self),
                            idS.baseAddress,
                            targets.dataPointer.assumingMemoryBound(to: Int32.self),
                            tgtS.baseAddress,
                            prefixLength,
                            P,
                            prefixKey.dataPointer.assumingMemoryBound(to: Float.self),
                            pkS.baseAddress,
                            prefixValue.dataPointer.assumingMemoryBound(to: Float.self),
                            pvS.baseAddress,
                            targetLogprobs.dataPointer.assumingMemoryBound(to: Float.self)
                        )
                    }
                }
            }
        }
        guard rc == 0 else {
            throw MLModelError("vimeml_score failed with code \(rc)")
        }
        return try MLDictionaryFeatureProvider(dictionary: [
            "target_logprobs": targetLogprobs,
        ])
    }

    private func runScored(input: MLFeatureProvider, options: MLPredictionOptions) throws -> MLFeatureProvider {
        let inputIDs = try requireArray(input, "input_ids")
        let position = try requireArray(input, "position")
        let keyCache = try requireArray(input, "key_cache")
        let valueCache = try requireArray(input, "value_cache")
        let prefixLengthArr = try requireArray(input, "prefix_length")
        let prefixKey = try requireArray(input, "prefix_key")
        let prefixValue = try requireArray(input, "prefix_value")
        let allowed = try requireArray(input, "allowed")

        guard inputIDs.shape.count == 2, keyCache.shape.count == 5, valueCache.shape.count == 5,
              prefixKey.shape.count == 5, prefixValue.shape.count == 5 else {
            throw MLModelError("Invalid tensor rank for 'scored'")
        }
        let B = Int32(inputIDs.shape[0].intValue)
        let T = Int32(inputIDs.shape[1].intValue)
        let S = Int32(keyCache.shape[3].intValue)
        let P = Int32(prefixKey.shape[3].intValue)
        let K = Int32(allowed.shape[0].intValue)
        let prefixLength = prefixLengthArr.dataPointer.assumingMemoryBound(to: Int32.self)[0]
        let posStride = Int32(position.strides.first?.intValue ?? 1)

        let L = Int(vimeml_num_layers(handle.pointer))
        let H = Int(vimeml_num_heads(handle.pointer))
        let HD = Int(vimeml_head_dim(handle.pointer))

        let logsumexp = try outputArray(named: "logsumexp", shape: [Int(B)], dataType: .float32, options: options)
        let allowedLogits = try outputArray(named: "allowed_logits", shape: [Int(B), Int(K)], dataType: .float32, options: options)
        let newKey = try outputArray(named: "new_key", shape: [L, Int(B), H, Int(T), HD], dataType: .float32, options: options)
        let newValue = try outputArray(named: "new_value", shape: [L, Int(B), H, Int(T), HD], dataType: .float32, options: options)

        let idStrides = int32Strides(inputIDs)
        let kcStrides = int32Strides(keyCache)
        let vcStrides = int32Strides(valueCache)
        let pkStrides = int32Strides(prefixKey)
        let pvStrides = int32Strides(prefixValue)

        let rc = idStrides.withUnsafeBufferPointer { idS in
            kcStrides.withUnsafeBufferPointer { kcS in
                vcStrides.withUnsafeBufferPointer { vcS in
                    pkStrides.withUnsafeBufferPointer { pkS in
                        pvStrides.withUnsafeBufferPointer { pvS in
                            vimeml_scored(
                                handle.pointer,
                                B, T,
                                inputIDs.dataPointer.assumingMemoryBound(to: Int32.self),
                                idS.baseAddress,
                                position.dataPointer.assumingMemoryBound(to: Int32.self),
                                posStride,
                                S,
                                keyCache.dataPointer.assumingMemoryBound(to: Float.self),
                                kcS.baseAddress,
                                valueCache.dataPointer.assumingMemoryBound(to: Float.self),
                                vcS.baseAddress,
                                prefixLength,
                                P,
                                prefixKey.dataPointer.assumingMemoryBound(to: Float.self),
                                pkS.baseAddress,
                                prefixValue.dataPointer.assumingMemoryBound(to: Float.self),
                                pvS.baseAddress,
                                K,
                                allowed.dataPointer.assumingMemoryBound(to: Int32.self),
                                logsumexp.dataPointer.assumingMemoryBound(to: Float.self),
                                allowedLogits.dataPointer.assumingMemoryBound(to: Float.self),
                                newKey.dataPointer.assumingMemoryBound(to: Float.self),
                                newValue.dataPointer.assumingMemoryBound(to: Float.self)
                            )
                        }
                    }
                }
            }
        }
        guard rc == 0 else {
            throw MLModelError("vimeml_scored failed with code \(rc)")
        }
        return try MLDictionaryFeatureProvider(dictionary: [
            "logsumexp": logsumexp,
            "allowed_logits": allowedLogits,
            "new_key": newKey,
            "new_value": newValue,
        ])
    }

    private func runLogits(input: MLFeatureProvider, options: MLPredictionOptions) throws -> MLFeatureProvider {
        let inputIDs = try requireArray(input, "input_ids")
        let position = try requireArray(input, "position")
        let keyCache = try requireArray(input, "key_cache")
        let valueCache = try requireArray(input, "value_cache")
        let prefixLengthArr = try requireArray(input, "prefix_length")
        let prefixKey = try requireArray(input, "prefix_key")
        let prefixValue = try requireArray(input, "prefix_value")

        guard inputIDs.shape.count == 2, keyCache.shape.count == 5, valueCache.shape.count == 5,
              prefixKey.shape.count == 5, prefixValue.shape.count == 5 else {
            throw MLModelError("Invalid tensor rank for 'logits'")
        }
        let B = Int32(inputIDs.shape[0].intValue)
        let T = Int32(inputIDs.shape[1].intValue)
        let S = Int32(keyCache.shape[3].intValue)
        let P = Int32(prefixKey.shape[3].intValue)
        let prefixLength = prefixLengthArr.dataPointer.assumingMemoryBound(to: Int32.self)[0]
        let posStride = Int32(position.strides.first?.intValue ?? 1)

        let V = Int(vimeml_vocab_size(handle.pointer))
        let L = Int(vimeml_num_layers(handle.pointer))
        let H = Int(vimeml_num_heads(handle.pointer))
        let HD = Int(vimeml_head_dim(handle.pointer))

        let logits = try outputArray(named: "logits", shape: [Int(B), V], dataType: .float32, options: options)
        let newKey = try outputArray(named: "new_key", shape: [L, Int(B), H, Int(T), HD], dataType: .float32, options: options)
        let newValue = try outputArray(named: "new_value", shape: [L, Int(B), H, Int(T), HD], dataType: .float32, options: options)

        let idStrides = int32Strides(inputIDs)
        let kcStrides = int32Strides(keyCache)
        let vcStrides = int32Strides(valueCache)
        let pkStrides = int32Strides(prefixKey)
        let pvStrides = int32Strides(prefixValue)

        let rc = idStrides.withUnsafeBufferPointer { idS in
            kcStrides.withUnsafeBufferPointer { kcS in
                vcStrides.withUnsafeBufferPointer { vcS in
                    pkStrides.withUnsafeBufferPointer { pkS in
                        pvStrides.withUnsafeBufferPointer { pvS in
                            vimeml_logits(
                                handle.pointer,
                                B, T,
                                inputIDs.dataPointer.assumingMemoryBound(to: Int32.self),
                                idS.baseAddress,
                                position.dataPointer.assumingMemoryBound(to: Int32.self),
                                posStride,
                                S,
                                keyCache.dataPointer.assumingMemoryBound(to: Float.self),
                                kcS.baseAddress,
                                valueCache.dataPointer.assumingMemoryBound(to: Float.self),
                                vcS.baseAddress,
                                prefixLength,
                                P,
                                prefixKey.dataPointer.assumingMemoryBound(to: Float.self),
                                pkS.baseAddress,
                                prefixValue.dataPointer.assumingMemoryBound(to: Float.self),
                                pvS.baseAddress,
                                logits.dataPointer.assumingMemoryBound(to: Float.self),
                                newKey.dataPointer.assumingMemoryBound(to: Float.self),
                                newValue.dataPointer.assumingMemoryBound(to: Float.self)
                            )
                        }
                    }
                }
            }
        }
        guard rc == 0 else {
            throw MLModelError("vimeml_logits failed with code \(rc)")
        }
        return try MLDictionaryFeatureProvider(dictionary: [
            "logits": logits,
            "new_key": newKey,
            "new_value": newValue,
        ])
    }
}

public final class MLMultiArray: @unchecked Sendable {
    public let dataPointer: UnsafeMutableRawPointer
    public let shape: [NSNumber]
    public let strides: [NSNumber]
    public let dataType: MLMultiArrayDataType
    public let count: Int
    private let owned: Bool
    private let deallocator: ((UnsafeMutableRawPointer) -> Void)?

    fileprivate var isContiguous: Bool {
        var expected = 1
        for i in shape.indices.reversed() {
            if strides[i].intValue != expected { return false }
            expected *= shape[i].intValue
        }
        return true
    }

    private static func size(_ type: MLMultiArrayDataType) -> Int {
        switch type {
        case .double, .float64: 8
        case .float32, .float, .int32: 4
        case .float16: 2
        case .int8: 1
        }
    }
    private static func strides(for shape: [NSNumber]) -> [NSNumber] {
        var result = [Int](repeating: 1, count: shape.count)
        var step = 1
        for i in shape.indices.reversed() { result[i] = step; step *= shape[i].intValue }
        return result.map { NSNumber(value: $0) }
    }

    public init(shape: [NSNumber], dataType: MLMultiArrayDataType) throws {
        self.shape = shape
        self.dataType = dataType
        strides = Self.strides(for: shape)
        count = shape.reduce(1) { $0 * $1.intValue }
        dataPointer = .allocate(byteCount: max(1, count * Self.size(dataType)), alignment: 16)
        dataPointer.initializeMemory(as: UInt8.self, repeating: 0, count: max(1, count * Self.size(dataType)))
        owned = true
        deallocator = nil
    }

    public init(dataPointer: UnsafeMutableRawPointer, shape: [NSNumber], dataType: MLMultiArrayDataType,
                strides: [NSNumber], deallocator: ((UnsafeMutableRawPointer) -> Void)? = nil) throws {
        self.dataPointer = dataPointer
        self.shape = shape
        self.dataType = dataType
        self.strides = strides
        count = shape.reduce(1) { $0 * $1.intValue }
        owned = false
        self.deallocator = deallocator
    }

    deinit {
        if let deallocator {
            deallocator(dataPointer)
        } else if owned {
            dataPointer.deallocate()
        }
    }

    public func withUnsafeBufferPointer<T, R>(ofType type: T.Type, _ body: (UnsafeBufferPointer<T>) throws -> R) rethrows -> R {
        try body(UnsafeBufferPointer(start: dataPointer.assumingMemoryBound(to: T.self), count: count))
    }
    public func withUnsafeMutableBufferPointer<T, R>(ofType type: T.Type,
                                                     _ body: (UnsafeMutableBufferPointer<T>, [Int]) throws -> R) rethrows -> R {
        try body(UnsafeMutableBufferPointer(start: dataPointer.assumingMemoryBound(to: T.self), count: count),
                 strides.map(\.intValue))
    }
    public func withUnsafeBytes<R>(_ body: (UnsafeRawBufferPointer) throws -> R) rethrows -> R {
        try body(UnsafeRawBufferPointer(start: dataPointer, count: count * Self.size(dataType)))
    }
    public subscript(index: Int) -> NSNumber {
        get {
            switch dataType {
            case .int32: NSNumber(value: dataPointer.assumingMemoryBound(to: Int32.self)[index])
            case .double, .float64: NSNumber(value: dataPointer.assumingMemoryBound(to: Double.self)[index])
            default: NSNumber(value: dataPointer.assumingMemoryBound(to: Float.self)[index])
            }
        }
        set {
            switch dataType {
            case .int32: dataPointer.assumingMemoryBound(to: Int32.self)[index] = newValue.int32Value
            case .double, .float64: dataPointer.assumingMemoryBound(to: Double.self)[index] = newValue.doubleValue
            default: dataPointer.assumingMemoryBound(to: Float.self)[index] = newValue.floatValue
            }
        }
    }
}
