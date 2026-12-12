#if os(Android)
import Foundation

// Foundation APIs Vime's shared code uses that swift-corelibs-foundation lacks
// on Android.

/// Where the shared code keeps its files. On iOS that is the App Group
/// container; on Android, a folder in the app's files directory, set by the
/// engine before any session starts.
public enum VimePlatform {
    nonisolated(unsafe) public static var containerURL: URL?
    /// The unpacked resources (RimeData.bundle, the azooKey dictionary bundle,
    /// lexicons), read through Bundle.keyboardResources.
    nonisolated(unsafe) public static var resourcesURL: URL?
}

extension FileManager {
    public func containerURL(forSecurityApplicationGroupIdentifier groupIdentifier: String) -> URL? {
        VimePlatform.containerURL
    }
}

extension String {
    /// The source text: the Android app localizes its own interface, and the
    /// engine's few user-visible strings (candidate notes) stay in the
    /// development language for now.
    public init(localized key: String, defaultValue: String? = nil, table: String? = nil,
                bundle: Bundle? = nil, locale: Locale = .current, comment: StaticString? = nil) {
        self = key
    }

    /// Foundation's localization key type, which Android's Foundation lacks.
    public struct LocalizationValue: ExpressibleByStringLiteral, ExpressibleByStringInterpolation {
        public let key: String
        public init(_ key: String) { self.key = key }
        public init(stringLiteral value: String) { key = value }
    }

    public init(localized value: LocalizationValue, table: String? = nil, bundle: Bundle? = nil,
                locale: Locale = .current, comment: StaticString? = nil) {
        self = value.key
    }
}

public func autoreleasepool<Result>(invoking body: () throws -> Result) rethrows -> Result {
    try body()
}

/// NSHashTable.weakObjects(), as RimeEngine uses it.
public final class NSHashTable<Object: AnyObject>: @unchecked Sendable {
    private struct Weak { weak var value: Object? }
    private var entries: [Weak] = []
    private let lock = NSLock()
    public static func weakObjects() -> NSHashTable<Object> { NSHashTable() }
    public func add(_ object: Object?) {
        guard let object else { return }
        lock.lock(); defer { lock.unlock() }
        entries.removeAll { $0.value == nil || $0.value === object }
        entries.append(Weak(value: object))
    }
    public func remove(_ object: Object?) {
        lock.lock(); defer { lock.unlock() }
        entries.removeAll { $0.value == nil || $0.value === object }
    }
    public var allObjects: [Object] {
        lock.lock(); defer { lock.unlock() }
        return entries.compactMap(\.value)
    }
}
#endif
