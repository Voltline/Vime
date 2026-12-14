import CoreGraphics
import Foundation

/// Per-key independent anisotropic 2D Gaussian touch-target calibration,
/// bucketed by explicit UI layout.
///
/// Design constraints:
/// - Visual keycaps never move; only the invisible hit-resolution distribution adapts.
/// - No hand-posture inference and no hierarchical multi-level backoff: each
///   `(layoutBucket, letter)` adapts strictly from its own observations, with smooth
///   single-key shrinkage toward the painted center `(0, 0)` when samples are few.
/// - The romaji layout's prolonged-sound key (ー) shifts the middle row by half a
///   key, so a bucket's statistics are kept apart for rows with and without it.
/// - Only per-key statistics are stored (`Calibration/state.json` in the App
///   Group container), never typed text or individual taps.
public nonisolated final class KeyHitCalibration: @unchecked Sendable {
    public enum LayoutBucket: String, Codable, CaseIterable, Sendable {
        case portrait
        case oneHandedLeft
        case oneHandedRight
        case landscape
        /// The standard iPad rows. Taps learned on the old stretched iPad
        /// keys ("pad") do not carry over to its square keys.
        case pad = "pad2"
        /// The full-size 13" iPad rows.
        case padLarge

        /// Key into `Snapshot.buckets`. Layouts whose middle row carries the
        /// prolonged-sound key (ー) sit half a key away from the plain
        /// QWERTY row, and Korean 2-beolsik has its own jamo layout, so each
        /// learns in its own isolated bucket.
        func storageKey(prolongedRow: Bool, korean: Bool = false) -> String {
            if korean { return rawValue + Self.koreanSuffix }
            return prolongedRow ? rawValue + Self.prolongedSuffix : rawValue
        }

        static let prolongedSuffix = "+prolonged"
        static let koreanSuffix = "+korean"
    }

    struct KeyStats: Codable, Equatable, Sendable {
        /// Normalized EMA mean offset relative to the key's painted body center.
        var dx: Double = 0
        var dy: Double = 0
        /// Normalized EMA variance along x and y (anisotropic Gaussian spread).
        var varX: Double = KeyHitCalibration.defaultVarX
        var varY: Double = KeyHitCalibration.defaultVarY
        /// Number of accepted training samples for this key in this bucket.
        var count: Int = 0

        enum CodingKeys: String, CodingKey { case dx, dy, varX, varY, count }

        init(dx: Double = 0, dy: Double = 0, varX: Double = KeyHitCalibration.defaultVarX,
             varY: Double = KeyHitCalibration.defaultVarY, count: Int = 0) {
            self.dx = dx
            self.dy = dy
            self.varX = varX
            self.varY = varY
            self.count = count
        }

        init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            dx = try c.decodeIfPresent(Double.self, forKey: .dx) ?? 0
            dy = try c.decodeIfPresent(Double.self, forKey: .dy) ?? 0
            varX = try c.decodeIfPresent(Double.self, forKey: .varX) ?? KeyHitCalibration.defaultVarX
            varY = try c.decodeIfPresent(Double.self, forKey: .varY) ?? KeyHitCalibration.defaultVarY
            count = try c.decodeIfPresent(Int.self, forKey: .count) ?? 0
        }
    }

    public struct EffectiveModel: Equatable, Sendable {

        public init(dx: Double, dy: Double, varX: Double, varY: Double, weight: Double, count: Int) {
            self.dx = dx
            self.dy = dy
            self.varX = varX
            self.varY = varY
            self.weight = weight
            self.count = count
        }

        public let dx: Double
        public let dy: Double
        public let varX: Double
        public let varY: Double
        public let weight: Double
        public let count: Int
    }

    struct Summary: Codable, Equatable, Sendable {
        var totalTaps: Int = 0
        var committedSamples: Int = 0
        var neighborFixSamples: Int = 0
        var rejectedOutliers: Int = 0
        var calibrationSwitches: Int = 0
        var jointBayesianSwitches: Int = 0
        var languageCorrections: Int = 0

        enum CodingKeys: String, CodingKey {
            case totalTaps, committedSamples, neighborFixSamples, rejectedOutliers,
                 calibrationSwitches, jointBayesianSwitches, languageCorrections
        }

        init() {}

        init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            totalTaps = try c.decodeIfPresent(Int.self, forKey: .totalTaps) ?? 0
            committedSamples = try c.decodeIfPresent(Int.self, forKey: .committedSamples) ?? 0
            neighborFixSamples = try c.decodeIfPresent(Int.self, forKey: .neighborFixSamples) ?? 0
            rejectedOutliers = try c.decodeIfPresent(Int.self, forKey: .rejectedOutliers) ?? 0
            calibrationSwitches = try c.decodeIfPresent(Int.self, forKey: .calibrationSwitches) ?? 0
            jointBayesianSwitches = try c.decodeIfPresent(Int.self, forKey: .jointBayesianSwitches) ?? 0
            languageCorrections = try c.decodeIfPresent(Int.self, forKey: .languageCorrections) ?? 0
        }
    }

    struct Snapshot: Codable, Equatable, Sendable {
        static let currentVersion = 3

        var version: Int = Snapshot.currentVersion
        var updatedAt: Date = Date()
        var buckets: [String: [String: KeyStats]] = [:]
        var summary: Summary = Summary()

        /// Version 2 kept one set of statistics per bucket for every
        /// language. Seed the prolonged-key layouts from it so neither side
        /// loses what was learned before the split.
        mutating func migrate() -> Bool {
            guard version < Self.currentVersion else { return false }
            for (key, stats) in buckets where !key.hasSuffix(LayoutBucket.prolongedSuffix) {
                let split = key + LayoutBucket.prolongedSuffix
                if buckets[split] == nil { buckets[split] = stats }
            }
            version = Self.currentVersion
            return true
        }
    }

    // MARK: - Tuning & Safety Guards

    /// Single-key shrinkage prior strength (`weight = count / (count + shrinkageKappa)`).
    /// Replaces hard 15-tap cutoff with smooth ramp: 50% at 8 taps, 75% at 24 taps.
    static let shrinkageKappa = 8.0
    /// Minimum samples before a key contributes any nonzero offset (prevents 1–2 tap noise).
    static let minSamples = 3
    /// The pads (nine-key, kana, 천지인) have large keys and learn slowly:
    /// more taps before any offset, a third of the weight for the same taps,
    /// and half the largest offset.
    static let padShrinkageKappa = 24.0
    static let padMinSamples = 10
    static let padOffsetScale = 0.5
    /// Steady-state EMA learning rate for normal committed taps.
    static let commitAlpha = 0.05
    /// Stronger EMA learning rate for explicit neighbor-backspace self-corrections.
    static let neighborFixAlpha = 0.14
    /// Default normalized variances (sdX ≈ 0.21, sdY ≈ 0.18, empirically matching thumb typing).
    public static let defaultVarX = 0.044
    public static let defaultVarY = 0.032
    /// Keep per-key variance within a tight band so a very consistent key never loses territory to a noisier neighbor.
    static let minVarianceX = 0.034
    static let maxVarianceX = 0.060
    static let minVarianceY = 0.024
    static let maxVarianceY = 0.046
    /// Outlier rejection bounds (normalized to key width / height).
    static let maxAcceptedDx = 1.10
    static let maxAcceptedDy = 1.00
    /// Hard clamp on stored per-key offset (normalized to key width / height).
    static let maxOffsetDx = 0.28
    static let maxOffsetDy = 0.22
    /// Inner anchor zone of the raw painted keycap: taps within ±0.35 of the raw body center stay anchored.
    static let rawKeyAnchorDx = 0.35
    static let rawKeyAnchorDy = 0.35
    /// Log-likelihood lead (about 2.7×) a neighbour needs to take a tap that
    /// landed on the touched key's painted body. With the stored statistics
    /// of a real keyboard this puts the i/o boundary back near the keycap edge.
    public static let bodySwitchMargin = 1.0

    /// The keyboard's stored calibration. The unit tests swap in an in-memory
    /// one before any keyboard is built, so taps learned in one run never
    /// shift the keys of the next.
    public nonisolated(unsafe) static var shared = KeyHitCalibration(directory: KeyHitCalibration.defaultDirectory())

    private let lock = NSLock()
    private let ioQueue = DispatchQueue(label: "com.Voltline.Vime.KeyHitCalibration.io", qos: .utility)
    private let directory: URL?
    private var snapshot: Snapshot
    private var updatesSinceFlush = 0
    private var dirty = false

    static func defaultDirectory() -> URL? {
        FileManager.default
            .containerURL(forSecurityApplicationGroupIdentifier: KeyboardPreferences.appGroup)?
            .appendingPathComponent("Calibration", isDirectory: true)
    }

    init(directory: URL?) {
        self.directory = directory
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        if let url = directory?.appendingPathComponent("state.json"),
           let data = try? Data(contentsOf: url),
           var decoded = try? decoder.decode(Snapshot.self, from: data) {
            let migrated = decoded.migrate()
            self.snapshot = decoded
            self.dirty = migrated
        } else {
            self.snapshot = Snapshot()
        }
    }

    // MARK: - Query

    /// Effective per-key anisotropic 2D Gaussian parameters after single-key shrinkage toward `(0, 0)`.
    public func effectiveModel(for letter: Character, in bucket: LayoutBucket, prolongedRow: Bool = false, korean: Bool = false,
                        pad: Bool = false) -> EffectiveModel {
        let key = String(letter).lowercased()
        lock.lock()
        let stats = snapshot.buckets[bucket.storageKey(prolongedRow: prolongedRow, korean: korean)]?[key]
        lock.unlock()
        guard let stats else {
            return EffectiveModel(dx: 0, dy: 0, varX: Self.defaultVarX, varY: Self.defaultVarY, weight: 0, count: 0)
        }
        return Self.effectiveModel(from: stats, pad: pad)
    }

    /// Effective normalized `(dx, dy)` offset for `letter` in `bucket`.
    func effectiveNormalizedOffset(for letter: Character, in bucket: LayoutBucket,
                                   prolongedRow: Bool = false, korean: Bool = false) -> (dx: Double, dy: Double) {
        let model = effectiveModel(for: letter, in: bucket, prolongedRow: prolongedRow, korean: korean)
        return (model.dx, model.dy)
    }

    /// Joint anisotropic 2D Gaussian spatial log-likelihood + optional language prior score.
    public static func spatialLogLikelihood(point: CGPoint, body: CGRect, model: EffectiveModel) -> Double {
        guard body.width > 0, body.height > 0 else { return -.infinity }
        let cx = body.midX + CGFloat(model.dx) * body.width
        let cy = body.midY + CGFloat(model.dy) * body.height
        let nx = Double((point.x - cx) / body.width)
        let ny = Double((point.y - cy) / body.height)
        return -0.5 * ((nx * nx) / model.varX + (ny * ny) / model.varY + log(model.varX * model.varY))
    }

    /// Whether `point` lies inside the inner anchor zone of the raw painted keycap.
    public static func isInRawKeyAnchorZone(point: CGPoint, body: CGRect) -> Bool {
        guard body.width > 0, body.height > 0 else { return false }
        let nx = abs(Double((point.x - body.midX) / body.width))
        let ny = abs(Double((point.y - body.midY) / body.height))
        return nx <= rawKeyAnchorDx && ny <= rawKeyAnchorDy
    }

    func currentSnapshot() -> Snapshot {
        lock.lock()
        defer { lock.unlock() }
        return snapshot
    }

    // MARK: - Recording & Learning

    /// Counts how often calibration or the language prior changed a tap's key.
    public func recordTapOutcome(calibrationSwitched: Bool, languageCorrected: Bool) {
        lock.lock()
        snapshot.summary.totalTaps += 1
        if calibrationSwitched { snapshot.summary.calibrationSwitches += 1 }
        if languageCorrected { snapshot.summary.languageCorrections += 1 }
        dirty = true
        updatesSinceFlush += 1
        let shouldFlush = updatesSinceFlush >= 25
        lock.unlock()
        if shouldFlush { flushAsync() }
    }

    @discardableResult
    public func learnCommittedTap(
        letter: Character,
        point: CGPoint,
        body: CGRect,
        bucket: LayoutBucket,
        prolongedRow: Bool = false,
        korean: Bool = false,
        timestamp: TimeInterval = Date().timeIntervalSince1970
    ) -> Bool {
        learn(letter: letter, point: point, body: body, storageKey: bucket.storageKey(prolongedRow: prolongedRow, korean: korean),
              isNeighborFix: false, timestamp: timestamp)
    }

    @discardableResult
    public func learnNeighborCorrection(
        intendedLetter: Character,
        mistypedLetter: Character,
        mistypedPoint: CGPoint,
        intendedBody: CGRect,
        bucket: LayoutBucket,
        prolongedRow: Bool = false,
        korean: Bool = false,
        timestamp: TimeInterval = Date().timeIntervalSince1970
    ) -> Bool {
        learn(letter: intendedLetter, point: mistypedPoint, body: intendedBody,
              storageKey: bucket.storageKey(prolongedRow: prolongedRow, korean: korean), isNeighborFix: true, timestamp: timestamp)
    }

    private func learn(
        letter: Character,
        point: CGPoint,
        body: CGRect,
        storageKey: String,
        isNeighborFix: Bool,
        timestamp: TimeInterval
    ) -> Bool {
        guard body.width > 0, body.height > 0 else { return false }
        let dx = Double((point.x - body.midX) / body.width)
        let dy = Double((point.y - body.midY) / body.height)
        guard abs(dx) <= Self.maxAcceptedDx, abs(dy) <= Self.maxAcceptedDy else {
            lock.lock()
            snapshot.summary.rejectedOutliers += 1
            dirty = true
            lock.unlock()
            return false
        }

        let key = String(letter).lowercased()

        lock.lock()
        var bucketMap = snapshot.buckets[storageKey] ?? [:]
        var stats = bucketMap[key] ?? KeyStats()
        let alpha: Double
        if isNeighborFix {
            alpha = Self.neighborFixAlpha
            snapshot.summary.neighborFixSamples += 1
        } else {
            // Bounded early step size prevents 1–2 edge taps from slamming the clamp.
            alpha = min(0.18, max(Self.commitAlpha, 1.0 / Double(stats.count + 4)))
            snapshot.summary.committedSamples += 1
        }
        let residualX = dx - stats.dx
        let residualY = dy - stats.dy
        stats.dx = Self.clamp(stats.dx + alpha * residualX, limit: Self.maxOffsetDx)
        stats.dy = Self.clamp(stats.dy + alpha * residualY, limit: Self.maxOffsetDy)
        // Only update variance from normal committed taps so neighbor fixes don't inflate variance excessively.
        if !isNeighborFix {
            let varAlpha = min(0.08, alpha)
            stats.varX = Self.clampRange(stats.varX + varAlpha * (residualX * residualX - stats.varX),
                                         min: Self.minVarianceX, max: Self.maxVarianceX)
            stats.varY = Self.clampRange(stats.varY + varAlpha * (residualY * residualY - stats.varY),
                                         min: Self.minVarianceY, max: Self.maxVarianceY)
        }
        stats.count += 1
        bucketMap[key] = stats
        snapshot.buckets[storageKey] = bucketMap
        snapshot.updatedAt = Date(timeIntervalSince1970: timestamp)

        dirty = true
        updatesSinceFlush += 1
        let shouldFlush = updatesSinceFlush >= 20
        lock.unlock()

        if shouldFlush { flushAsync() }
        return true
    }

    func reset() {
        lock.lock()
        snapshot = Snapshot()
        dirty = true
        updatesSinceFlush = 0
        lock.unlock()
        guard let directory else { return }
        ioQueue.async {
            try? FileManager.default.removeItem(at: directory.appendingPathComponent("state.json"))
            // Test builds kept a tap log here; clear it too.
            try? FileManager.default.removeItem(at: directory.appendingPathComponent("observations.jsonl"))
        }
    }

    // MARK: - Persistence

    public func flushAsync() {
        guard let directory else { return }
        lock.lock()
        guard dirty else { lock.unlock(); return }
        let stateCopy = snapshot
        dirty = false
        updatesSinceFlush = 0
        lock.unlock()

        ioQueue.async {
            Self.writeToDisk(directory: directory, state: stateCopy)
        }
    }

    /// Synchronous flush for deterministic unit tests.
    func flushSync() {
        guard let directory else { return }
        lock.lock()
        let stateCopy = snapshot
        dirty = false
        updatesSinceFlush = 0
        lock.unlock()
        ioQueue.sync {
            Self.writeToDisk(directory: directory, state: stateCopy)
        }
    }

    private static func writeToDisk(directory: URL, state: Snapshot) {
        let fm = FileManager.default
        try? fm.createDirectory(at: directory, withIntermediateDirectories: true)

        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        encoder.dateEncodingStrategy = .iso8601
        if let data = try? encoder.encode(state) {
            try? data.write(to: directory.appendingPathComponent("state.json"), options: .atomic)
        }
    }

    // MARK: - Helpers

    private static func effectiveModel(from stats: KeyStats, pad: Bool = false) -> EffectiveModel {
        guard stats.count >= (pad ? padMinSamples : minSamples) else {
            return EffectiveModel(dx: 0, dy: 0, varX: defaultVarX, varY: defaultVarY, weight: 0, count: stats.count)
        }
        let weight = Double(stats.count) / (Double(stats.count) + (pad ? padShrinkageKappa : shrinkageKappa))
        let scale = pad ? padOffsetScale : 1
        let effVarX = defaultVarX + weight * (stats.varX - defaultVarX)
        let effVarY = defaultVarY + weight * (stats.varY - defaultVarY)
        return EffectiveModel(
            dx: stats.dx * weight * scale,
            dy: stats.dy * weight * scale,
            varX: effVarX,
            varY: effVarY,
            weight: weight,
            count: stats.count
        )
    }

    private static func clamp(_ value: Double, limit: Double) -> Double {
        min(limit, max(-limit, value))
    }

    private static func clampRange(_ value: Double, min lo: Double, max hi: Double) -> Double {
        Swift.min(hi, Swift.max(lo, value))
    }
}
