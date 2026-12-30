import VimeCore
import CoreText
import Foundation
import UIKit
import UniformTypeIdentifiers

/// Where a custom font applies. Each place has its own selection.
nonisolated enum KeyboardFontRole: String, CaseIterable, Sendable {
    case keys, candidates
    var preferenceKey: String { self == .keys ? "vime.keyFontID" : "vime.candidateFontID" }
}

/// One imported font file in the App Group container. A collection (.ttc)
/// is used by its first face.
nonisolated struct KeyboardCustomFontEntry: Codable, Identifiable, Equatable, Sendable {
    let id: String
    let fileName: String
    let postScriptName: String
    let displayName: String
    let bytes: Int
}

/// Imported fonts: files, their index and which one each role uses. The app
/// writes; the keyboard only reads. Fonts never travel inside a skin.
final class KeyboardFontLibrary {
    static let maximumFonts = 10
    /// Larger files are refused. The keyboard maps a registered font rather
    /// than reading it, so this bounds disk use more than memory.
    static let maximumFileBytes = 64 * 1024 * 1024
    /// Above this the import screen says the keyboard may start more slowly.
    static let warningFileBytes = 24 * 1024 * 1024
    static let fileTypes: [UTType] = ["ttf", "otf", "ttc"].compactMap { UTType(filenameExtension: $0) }

    let directory: URL
    private let defaults: UserDefaults
    init(directory: URL? = nil, defaults: UserDefaults? = nil) {
        let root = FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: KeyboardPreferences.appGroup)
            ?? FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        self.directory = directory ?? root.appendingPathComponent("Vime/Fonts", isDirectory: true)
        self.defaults = defaults ?? KeyboardPreferences().store
    }
    private var indexURL: URL { directory.appendingPathComponent("index.json") }

    private static let indexLimit = 64 * 1024
    // The app imports on a worker and removes on the main thread. Serialize
    // only index transactions across its library instances, not font parsing.
    private static let mutationLock = NSLock()

    private func readIndex() throws -> [KeyboardCustomFontEntry] {
        let handle: FileHandle
        do { handle = try FileHandle(forReadingFrom: indexURL) }
        catch CocoaError.fileNoSuchFile, CocoaError.fileReadNoSuchFile { return [] }
        defer { try? handle.close() }
        let data = try handle.read(upToCount: Self.indexLimit) ?? Data()
        guard data.count < Self.indexLimit else { throw CocoaError(.fileReadTooLarge) }
        let values = try JSONDecoder().decode([KeyboardCustomFontEntry].self, from: data)
        guard values.count <= Self.maximumFonts, Set(values.compactMap { UUID(uuidString: $0.id) }).count == values.count,
              values.allSatisfy({ fileURL($0) != nil }) else { throw CocoaError(.fileReadCorruptFile) }
        return values
    }

    private func writeIndex(_ values: [KeyboardCustomFontEntry]) throws {
        let data = try JSONEncoder().encode(values)
        guard data.count < Self.indexLimit else { throw CocoaError(.fileReadTooLarge) }
        try data.write(to: indexURL, options: .atomic)
    }

    func entries() -> [KeyboardCustomFontEntry] { (try? readIndex()) ?? [] }
    func entry(_ id: String) -> KeyboardCustomFontEntry? { entries().first { $0.id == id } }
    func fileURL(_ entry: KeyboardCustomFontEntry) -> URL? {
        let ext = (entry.fileName as NSString).pathExtension.lowercased()
        guard let uuid = UUID(uuidString: entry.id), entry.fileName == uuid.uuidString + "." + ext,
              ["ttf", "otf", "ttc"].contains(ext) else { return nil }
        return directory.appendingPathComponent(entry.fileName)
    }

    func selection(for role: KeyboardFontRole) -> String? {
        let value = defaults.string(forKey: role.preferenceKey) ?? ""
        return value.isEmpty ? nil : value
    }
    /// Bumps the skin revision so an open keyboard re-applies its appearance.
    func select(_ id: String?, for role: KeyboardFontRole) {
        defaults.set(id ?? "", forKey: role.preferenceKey)
        defaults.set(defaults.integer(forKey: "vime.skinRevision") + 1, forKey: "vime.skinRevision")
    }

    /// Publish the copied font only after Core Text has read its face names.
    func importFont(from url: URL) throws -> KeyboardCustomFontEntry {
        let access = url.startAccessingSecurityScopedResource()
        defer { if access { url.stopAccessingSecurityScopedResource() } }
        let ext = url.pathExtension.lowercased()
        guard ["ttf", "otf", "ttc"].contains(ext) else { throw FontError.unsupported }
        let info = try url.resourceValues(forKeys: [.fileSizeKey, .isRegularFileKey])
        guard info.isRegularFile == true, let size = info.fileSize, size > 0 else { throw FontError.unsupported }
        guard size <= Self.maximumFileBytes else { throw FontError.tooLarge }
        guard try Self.mutationLock.withLock({ try readIndex().count }) < Self.maximumFonts else { throw FontError.full }
        let id = UUID().uuidString
        let name = id + "." + ext
        let destination = directory.appendingPathComponent(name)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try FileManager.default.copyItem(at: url, to: destination)
        do {
            // Inspect the actual local copy, even when a file provider changed
            // the original while it was being downloaded.
            let copy = try destination.resourceValues(forKeys: [.fileSizeKey, .isRegularFileKey])
            guard copy.isRegularFile == true, let bytes = copy.fileSize, bytes > 0 else { throw FontError.unsupported }
            guard bytes <= Self.maximumFileBytes else { throw FontError.tooLarge }
            guard let face = Self.firstFace(at: destination) else { throw FontError.unsupported }
            let entry = KeyboardCustomFontEntry(id: id, fileName: name, postScriptName: face.postScriptName,
                                                displayName: face.displayName, bytes: bytes)
            try Self.mutationLock.withLock {
                var index = try readIndex()
                guard index.count < Self.maximumFonts else { throw FontError.full }
                index.append(entry)
                try writeIndex(index)
            }
            return entry
        } catch {
            try? FileManager.default.removeItem(at: destination)
            throw error
        }
    }

    func remove(_ id: String) throws {
        let removed: URL? = try Self.mutationLock.withLock {
            let all = try readIndex()
            guard let entry = all.first(where: { $0.id == id }), let file = fileURL(entry) else { return nil }
            try writeIndex(all.filter { $0.id != id })
            return file
        }
        guard let removed else { return }
        for role in KeyboardFontRole.allCases where selection(for: role) == id { select(nil, for: role) }
        try? FileManager.default.removeItem(at: removed)
    }

    static func firstFace(at url: URL) -> (postScriptName: String, displayName: String)? {
        guard let descriptors = CTFontManagerCreateFontDescriptorsFromURL(url as CFURL) as? [CTFontDescriptor],
              let first = descriptors.first,
              let name = CTFontDescriptorCopyAttribute(first, kCTFontNameAttribute) as? String, !name.isEmpty else { return nil }
        // The localized family and style read best (思源黑体 Regular, not SourceHanSansSC-Regular).
        let font = CTFontCreateWithFontDescriptor(first, 12, nil)
        let display = (CTFontCopyLocalizedName(font, kCTFontFullNameKey, nil) as String?)
            ?? (CTFontCopyDisplayName(font) as String)
        return (name, display.isEmpty ? name : String(display.prefix(80)))
    }

    enum FontError: LocalizedError {
        case unsupported, tooLarge, full
        var errorDescription: String? {
            switch self {
            case .unsupported: String(localized: "无法读取这个字体文件，请选择 TTF、OTF 或 TTC 字体")
            case .tooLarge: String(localized: "字体文件不能超过 64 MB")
            case .full: String(localized: "最多保留 10 个字体，请先删除不需要的字体")
            }
        }
    }
}

/// Process-scoped registration and the fonts built from it. Only the fonts
/// the current selections use stay registered; switching unregisters the rest.
/// Reads are lock-protected so candidate measurement can run off the main thread.
nonisolated final class KeyboardCustomFonts: @unchecked Sendable {
    static let shared = KeyboardCustomFonts()

    /// A registered face and how it is sized and placed against the system font.
    struct Face: Equatable {
        /// Empty for a system design such as rounded.
        let postScriptName: String
        /// Matches the system font's cap height, so a size means the same in either.
        let scale: CGFloat
        var design: UIFontDescriptor.SystemDesign?
    }
    private let lock = NSLock()
    private var registered: [URL: String] = [:]
    private var faces: [KeyboardFontRole: Face] = [:]
    /// Custom font name → its scale, to find the system font it stands in for.
    private var scales: [String: CGFloat] = [:]

    func face(for role: KeyboardFontRole) -> Face? {
        lock.lock(); defer { lock.unlock() }
        return faces[role]
    }

    /// Registers the selected files that are not registered yet and drops the
    /// others. Without full access the shared container cannot be read; the
    /// registration then fails and the system font stays.
    @discardableResult
    func sync(library: KeyboardFontLibrary = KeyboardFontLibrary()) -> Bool {
        var wanted: [KeyboardFontRole: (URL, KeyboardCustomFontEntry)] = [:]
        var nextFaces: [KeyboardFontRole: Face] = [:]
        for role in KeyboardFontRole.allCases {
            // Preinstalled fonts need no file and no registration.
            if let id = library.selection(for: role), let system = KeyboardSystemFont.option(id) {
                if let design = system.design {
                    nextFaces[role] = Face(postScriptName: "", scale: 1, design: design)
                } else if let name = system.postScriptName, let scale = Self.capScale(postScriptName: name) {
                    nextFaces[role] = Face(postScriptName: name, scale: scale)
                }
            } else if let id = library.selection(for: role), let entry = library.entry(id), let url = library.fileURL(entry),
               FileManager.default.isReadableFile(atPath: url.path) {
                wanted[role] = (url, entry)
            }
        }
        lock.lock()
        let current = registered
        lock.unlock()
        let needed = Set(wanted.values.map(\.0))
        for (url, _) in current where !needed.contains(url) {
            CTFontManagerUnregisterFontsForURL(url as CFURL, .process, nil)
        }
        var next: [URL: String] = current.filter { needed.contains($0.key) }
        for (role, (url, entry)) in wanted {
            if next[url] == nil {
                var error: Unmanaged<CFError>?
                let ok = CTFontManagerRegisterFontsForURL(url as CFURL, .process, &error)
                // Already registered (by an earlier run of this process) counts as success.
                let code = error.map { CFErrorGetCode($0.takeRetainedValue()) }
                if ok || code == CTFontManagerError.alreadyRegistered.rawValue {
                    next[url] = entry.postScriptName
                }
                // Otherwise the file may duplicate a face the system already
                // has; that face is used when its name resolves (capScale).
            }
            guard let scale = Self.capScale(postScriptName: entry.postScriptName) else { continue }
            nextFaces[role] = Face(postScriptName: entry.postScriptName, scale: scale)
        }
        lock.lock(); defer { lock.unlock() }
        let changed = nextFaces != faces
        registered = next
        faces = nextFaces
        scales = Dictionary(nextFaces.values.filter { $0.design == nil }.map { ($0.postScriptName, $0.scale) },
                            uniquingKeysWith: { a, _ in a })
        return changed
    }

    /// nil when the name does not resolve to that face (Core Text would
    /// otherwise substitute a default font).
    static func capScale(postScriptName: String) -> CGFloat? {
        let font = CTFontCreateWithName(postScriptName as CFString, 100, nil)
        guard (CTFontCopyPostScriptName(font) as String) == postScriptName else { return nil }
        let system = UIFont.systemFont(ofSize: 100).capHeight
        let own = CTFontGetCapHeight(font) > 1 ? CTFontGetCapHeight(font) : CTFontGetXHeight(font) * 1.4
        guard own > 1 else { return 1 }
        return min(1.2, max(0.85, system / own))
    }

    /// The system font when no custom font is in use for the role. Characters
    /// the custom font lacks fall back to the system font of the same weight.
    func font(_ role: KeyboardFontRole, size: CGFloat, weight: UIFont.Weight = .regular) -> UIFont {
        let system = UIFont.systemFont(ofSize: size, weight: weight)
        guard let face = face(for: role) else { return system }
        if let design = face.design {
            // Same metrics as the system font; CJK falls back to PingFang as usual.
            return UIFont(descriptor: system.fontDescriptor.withDesign(design) ?? system.fontDescriptor, size: size)
        }
        let descriptor = UIFontDescriptor(fontAttributes: [
            .name: face.postScriptName,
            .cascadeList: [system.fontDescriptor]
        ])
        return UIFont(descriptor: descriptor, size: (size * face.scale * 2).rounded() / 2)
    }

    /// The system font a custom one stands in for, or nil for a system font.
    func systemCounterpart(of font: UIFont) -> UIFont? {
        lock.lock(); let scale = scales[font.fontName]; lock.unlock()
        guard let scale else { return nil }
        return .systemFont(ofSize: font.pointSize / scale)
    }

    /// Line height for layout: the system font's, so the candidate bar keeps its height.
    func layoutLineHeight(of font: UIFont) -> CGFloat {
        (systemCounterpart(of: font) ?? font).lineHeight
    }

    /// Vertical move that puts a label's baseline where the system font would
    /// put it when the label is centred on the same point. Fallback glyphs then
    /// sit exactly where they did before, and ascender/descender differences
    /// no longer push the text off centre.
    func baselineShift(of font: UIFont) -> CGFloat {
        guard let system = systemCounterpart(of: font) else { return 0 }
        return ((font.lineHeight - system.lineHeight) / 2 + system.ascender - font.ascender).rounded()
    }

    /// Applies `baselineShift` to a single-line label already centred by its owner.
    /// The label also grows to the custom font's own line height around the
    /// same centre, so tall glyphs are not clipped by a system-sized frame.
    @MainActor func alignBaseline(_ label: UILabel) {
        guard let font = label.font, label.numberOfLines == 1, systemCounterpart(of: font) != nil else { return }
        let center = label.center.y + baselineShift(of: font)
        label.bounds.size.height = max(label.bounds.height, ceil(font.lineHeight))
        label.center.y = center
    }
}

/// Fonts every iPhone already has: nothing to download, copy or register.
nonisolated struct KeyboardSystemFont: Identifiable, Sendable {
    enum ChineseCoverage: Sendable { case full, partial, none }
    let id: String
    let title: String
    let postScriptName: String?
    let design: UIFontDescriptor.SystemDesign?

    static var all: [KeyboardSystemFont] {
        func named(_ name: String, _ title: String) -> KeyboardSystemFont {
            KeyboardSystemFont(id: "system:" + name, title: title, postScriptName: name, design: nil)
        }
        return [
            named("PingFangSC-Regular", String(localized: "苹方")),
            KeyboardSystemFont(id: "system:rounded", title: String(localized: "系统圆体"), postScriptName: nil, design: .rounded),
            KeyboardSystemFont(id: "system:serif", title: "New York", postScriptName: nil, design: .serif),
            KeyboardSystemFont(id: "system:monospaced", title: String(localized: "系统等宽"), postScriptName: nil, design: .monospaced),
            named("HiraginoSans-W3", "Hiragino Sans"),
            named("HiraMinProN-W3", "Hiragino Mincho"),
            named("AppleSDGothicNeo-Regular", "Apple SD Gothic Neo"),
            named("AvenirNext-Regular", "Avenir Next"),
            named("Futura-Medium", "Futura"),
            named("GillSans", "Gill Sans"),
            named("Georgia", "Georgia"),
            named("Didot", "Didot"),
            named("Baskerville", "Baskerville"),
            named("AmericanTypewriter", "American Typewriter"),
            named("Noteworthy-Light", "Noteworthy"),
            named("ChalkboardSE-Regular", "Chalkboard SE"),
            named("MarkerFelt-Thin", "Marker Felt"),
            named("Menlo-Regular", "Menlo"),
        ].filter(\.isInstalled)
    }
    static func option(_ id: String) -> KeyboardSystemFont? {
        guard id.hasPrefix("system:") else { return nil }
        return all.first { $0.id == id }
    }

    var isInstalled: Bool {
        guard let postScriptName else { return true }
        return UIFont(name: postScriptName, size: 12)?.fontName == postScriptName
    }

    /// The font as the keyboard draws it, for previews.
    func font(size: CGFloat) -> UIFont {
        let system = UIFont.systemFont(ofSize: size)
        if let design { return UIFont(descriptor: system.fontDescriptor.withDesign(design) ?? system.fontDescriptor, size: size) }
        guard let postScriptName, let scale = KeyboardCustomFonts.capScale(postScriptName: postScriptName) else { return system }
        let descriptor = UIFontDescriptor(fontAttributes: [.name: postScriptName, .cascadeList: [system.fontDescriptor]])
        return UIFont(descriptor: descriptor, size: (size * scale * 2).rounded() / 2)
    }

    /// Measured from the font itself: whether common simplified Chinese
    /// characters have their own glyphs or fall back to PingFang.
    var chineseCoverage: ChineseCoverage {
        guard design == nil, let postScriptName else { return .none }
        return Self.chineseCoverage(of: CTFontCreateWithName(postScriptName as CFString, 12, nil))
    }
    static func chineseCoverage(of font: CTFont) -> ChineseCoverage {
        let sample = Array("的一是不了人我在有这个们中来上大为和国说时要就会对生能过发后学么还经样现与开问边书点读写们见让话东车门长")
        let units = sample.flatMap { Array(String($0).utf16) }
        var glyphs = [CGGlyph](repeating: 0, count: units.count)
        _ = CTFontGetGlyphsForCharacters(font, units, &glyphs, units.count)
        let found = glyphs.filter { $0 != 0 }.count
        return found == units.count ? .full : found * 10 < units.count ? .none : .partial
    }
}
