import Foundation
#if canImport(Android)
import Android

@_silgen_name("__android_log_write")
private func android_log_write(_ prio: Int32, _ tag: UnsafePointer<CChar>, _ text: UnsafePointer<CChar>) -> Int32
#endif

/// os.Logger's interface routed to Android logcat on Android (stderr elsewhere).
public struct Logger: Sendable {
    let label: String
    public init(subsystem: String, category: String) { label = category }
    public func debug(_ message: OSLogMessage) {}
    public func info(_ message: OSLogMessage) { write(4, "I", message) }
    public func notice(_ message: OSLogMessage) { write(4, "N", message) }
    public func warning(_ message: OSLogMessage) { write(5, "W", message) }
    public func error(_ message: OSLogMessage) { write(6, "E", message) }
    public func fault(_ message: OSLogMessage) { write(7, "F", message) }
    public func log(_ message: OSLogMessage) { write(4, "I", message) }
    private func write(_ priority: Int32, _ level: String, _ message: OSLogMessage) {
        #if canImport(Android)
        let tag = "Vime.\(label)"
        tag.withCString { cTag in
            message.text.withCString { cMsg in
                _ = android_log_write(priority, cTag, cMsg)
            }
        }
        #else
        FileHandle.standardError.write(Data("\(level) Vime.\(label): \(message.text)\n".utf8))
        #endif
    }
}

public struct OSLogPrivacy: Sendable {
    public static let `public` = OSLogPrivacy()
    public static let `private` = OSLogPrivacy()
    public static let sensitive = OSLogPrivacy()
    public static let auto = OSLogPrivacy()
    public static func `private`(mask: OSLogPrivacy.Mask) -> OSLogPrivacy { OSLogPrivacy() }
    public enum Mask: Sendable { case hash, none }
}

public struct OSLogMessage: ExpressibleByStringInterpolation, ExpressibleByStringLiteral {
    public var text: String
    public init(stringLiteral value: String) { text = value }
    public init(stringInterpolation: Interpolation) { text = stringInterpolation.text }
    public struct Interpolation: StringInterpolationProtocol {
        var text = ""
        public init(literalCapacity: Int, interpolationCount: Int) {}
        public mutating func appendLiteral(_ literal: String) { text += literal }
        public mutating func appendInterpolation<T>(_ value: @autoclosure () -> T, privacy: OSLogPrivacy = .auto) {
            text += String(describing: value())
        }
        public mutating func appendInterpolation<T>(_ value: @autoclosure () -> T, format: Any, privacy: OSLogPrivacy = .auto) {
            text += String(describing: value())
        }
    }
}
