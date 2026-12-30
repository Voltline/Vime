import VimeCore
import Foundation
import UIKit
import ImageIO
import UniformTypeIdentifiers
import CryptoKit

nonisolated struct KeyboardSkinDocument: Codable, Identifiable, Equatable, Sendable {
    var format = "vime.skin.v1"
    var id = UUID().uuidString
    var name = String(localized: "我的皮肤")
    var author = ""
    var palette = Palette()
    var style = Style()
    var backgroundImage: String?
    var keyImages: [String: String] = [:]
    // Codable embeds Data as base64: a single portable file, no paths or remote URLs.
    var images: [String: Data] = [:]
    struct Palette: Codable, Equatable, Sendable {
        var background = "#EEE5DB"
        var pattern = "#E3D6C8"
        var key = "#FFFAF5"
        var utility = "#E5D8CA"
        var text = "#513B25"
        var accent = "#2474F5"
        var pressed = "#DCCABA"
    }
    struct Style: Codable, Equatable, Sendable {
        var font = "system" // system / rounded / handwritten
        var pattern = "none" // none / diamonds
        var keyOpacity = 1.0
        var cornerRadius = 7.0
        var shadowOpacity = 0.18
        /// Where a key's label sits beside its artwork: below / corner / hidden.
        var captionPosition = "below"
        /// The space key's label ("空格", "确认"…) over artwork.
        var spaceCaption = true
        /// The return key shows a ↵ symbol instead of its label over artwork.
        var returnIcon = false
        static let captionPositions = ["below", "corner", "hidden"]

        init() {}
        // Options added after v1 shipped decode with their defaults, so older files still open.
        init(from decoder: Decoder) throws {
            let values = try decoder.container(keyedBy: CodingKeys.self)
            let defaults = Style()
            font = try values.decodeIfPresent(String.self, forKey: .font) ?? defaults.font
            pattern = try values.decodeIfPresent(String.self, forKey: .pattern) ?? defaults.pattern
            keyOpacity = try values.decodeIfPresent(Double.self, forKey: .keyOpacity) ?? defaults.keyOpacity
            cornerRadius = try values.decodeIfPresent(Double.self, forKey: .cornerRadius) ?? defaults.cornerRadius
            shadowOpacity = try values.decodeIfPresent(Double.self, forKey: .shadowOpacity) ?? defaults.shadowOpacity
            captionPosition = try values.decodeIfPresent(String.self, forKey: .captionPosition) ?? defaults.captionPosition
            spaceCaption = try values.decodeIfPresent(Bool.self, forKey: .spaceCaption) ?? defaults.spaceCaption
            returnIcon = try values.decodeIfPresent(Bool.self, forKey: .returnIcon) ?? defaults.returnIcon
        }
    }
    static let maximumFileBytes = 8 * 1024 * 1024
    static let maximumImagePixels = 5_000_000

    func validate() throws {
        guard format == "vime.skin.v1", UUID(uuidString: id) != nil,
              !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              name.count <= 60, author.count <= 100,
              ["system", "rounded", "handwritten"].contains(style.font),
              ["none", "diamonds"].contains(style.pattern),
              style.keyOpacity.isFinite, (0...1).contains(style.keyOpacity),
              style.cornerRadius.isFinite, (0...24).contains(style.cornerRadius),
              style.shadowOpacity.isFinite, (0...0.5).contains(style.shadowOpacity),
              Style.captionPositions.contains(style.captionPosition),
              images.count <= 40, keyImages.count <= 64 else { throw SkinError.invalid }
        for value in [palette.background, palette.pattern, palette.key, palette.utility,
                      palette.text, palette.accent, palette.pressed] {
            guard Self.isColor(value) else { throw SkinError.invalid }
        }
        var pixels = 0
        for (name, data) in images {
            guard !name.isEmpty, name.count <= 64, !data.isEmpty,
                  data.count <= 2 * 1024 * 1024,
                  let source = CGImageSourceCreateWithData(data as CFData, nil),
                  let type = CGImageSourceGetType(source) as String?,
                  [UTType.png.identifier, UTType.jpeg.identifier].contains(type),
                  CGImageSourceGetCount(source) == 1,
                  let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
                  let width = properties[kCGImagePropertyPixelWidth] as? Int,
                  let height = properties[kCGImagePropertyPixelHeight] as? Int,
                  width > 0, height > 0, width <= 2048, height <= 2048 else { throw SkinError.image }
            pixels += width * height
            guard pixels <= Self.maximumImagePixels else { throw SkinError.image }
        }
        for value in Array(keyImages.values) + [backgroundImage].compactMap({ $0 }) {
            guard images[value] != nil else { throw SkinError.image }
        }
    }
    static func isColor(_ text: String) -> Bool {
        text.count == 7 && text.first == "#" && text.dropFirst().allSatisfy { "0123456789ABCDEFabcdef".contains($0) }
    }
    static func decode(_ data: Data) throws -> Self {
        guard data.count <= maximumFileBytes else { throw SkinError.tooLarge }
        let value = try JSONDecoder().decode(Self.self, from: data)
        try value.validate()
        return value
    }
    static func read(from url: URL) throws -> Self {
        let access = url.startAccessingSecurityScopedResource()
        defer { if access { url.stopAccessingSecurityScopedResource() } }
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        let data = try handle.read(upToCount: maximumFileBytes + 1) ?? Data()
        return try decode(data)
    }
    /// Identifies the look itself, ignoring ID and name, so a skin shared or exported
    /// again (which may carry a fresh ID or a numbered name) is recognised.
    var contentHash: String? {
        var look = self; look.id = ""; look.name = ""
        let encoder = JSONEncoder(); encoder.outputFormatting = [.sortedKeys]
        guard let data = try? encoder.encode(look) else { return nil }
        return SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }
    func encoded() throws -> Data {
        try validate()
        let encoder = JSONEncoder(); encoder.outputFormatting = [.sortedKeys]
        let data = try encoder.encode(self)
        guard data.count <= Self.maximumFileBytes else { throw SkinError.tooLarge }
        return data
    }
    enum SkinError: LocalizedError {
        case invalid, image, tooLarge, full
        var errorDescription: String? {
            switch self {
            case .invalid: String(localized: "皮肤格式或颜色无效，请使用 Vime 导出的皮肤文件")
            case .image: String(localized: "图片无效或过大，仅支持 PNG/JPEG，总像素不超过 500 万")
            case .tooLarge: String(localized: "皮肤文件不能超过 8 MB")
            case .full: String(localized: "最多保留 30 个自定义皮肤，请先删除不需要的皮肤")
            }
        }
    }
}

@MainActor
final class KeyboardSkinStore {
    nonisolated struct Summary: Codable, Identifiable, Sendable {
        let id: String; let name: String
        /// `contentHash` of the saved skin; missing in indexes written before 1.4.
        var hash: String? = nil
    }
    let directory: URL
    init(directory: URL? = nil) {
        let root = FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: KeyboardPreferences.appGroup)
            ?? FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        self.directory = directory ?? root.appendingPathComponent("Vime/Skins", isDirectory: true)
    }
    private var indexURL: URL { directory.appendingPathComponent("index.json") }
    // A 60-character name can contain hundreds of UTF-8 bytes. Use the
    // same encoded budget for every reader and validate before saving a skin.
    private nonisolated static let indexLimit = 256 * 1024

    private nonisolated static func readIndex(_ url: URL) throws -> [Summary] {
        let handle: FileHandle
        do { handle = try FileHandle(forReadingFrom: url) }
        catch CocoaError.fileNoSuchFile, CocoaError.fileReadNoSuchFile { return [] }
        defer { try? handle.close() }
        let data = try handle.read(upToCount: indexLimit + 1) ?? Data()
        guard data.count <= indexLimit else { throw KeyboardSkinDocument.SkinError.tooLarge }
        let values = try JSONDecoder().decode([Summary].self, from: data)
        guard values.count <= 30, values.allSatisfy({ UUID(uuidString: $0.id) != nil && $0.name.count <= 60 })
        else { throw KeyboardSkinDocument.SkinError.invalid }
        // Older imports could append two spellings of the same UUID.
        // The most recent save owns the one shared file.
        var seen = Set<UUID>()
        return values.reversed().filter { entry in
            guard let key = UUID(uuidString: entry.id) else { return false }
            return seen.insert(key).inserted
        }.reversed()
    }

    func summaries() -> [Summary] {
        (try? Self.readIndex(indexURL)) ?? []
    }
    func storedID(_ id: String) -> String? {
        guard let key = UUID(uuidString: id) else { return nil }
        return summaries().first { UUID(uuidString: $0.id) == key }?.id
    }

    /// Verify a possible match against the file before dismissing an import.
    /// A stale index alone cannot restore a missing or damaged skin.
    nonisolated static func skin(matching hash: String, in directory: URL) -> Summary? {
        let indexURL = directory.appendingPathComponent("index.json")
        guard let index = try? readIndex(indexURL) else { return nil }
        return index.first { entry in
            if let stored = entry.hash, stored != hash { return false }
            guard let uuid = UUID(uuidString: entry.id) else { return false }
            let file = directory.appendingPathComponent(uuid.uuidString + ".vimeskin")
            return (try? KeyboardSkinDocument.read(from: file))?.contentHash == hash
        }
    }
    func file(_ id: String) -> URL? {
        guard let uuid = UUID(uuidString: id) else { return nil }
        return directory.appendingPathComponent(uuid.uuidString + ".vimeskin")
    }
    func load(_ id: String) throws -> KeyboardSkinDocument {
        guard let file = file(id) else { throw KeyboardSkinDocument.SkinError.invalid }
        let document = try KeyboardSkinDocument.read(from: file)
        guard UUID(uuidString: document.id) == UUID(uuidString: id) else { throw KeyboardSkinDocument.SkinError.invalid }
        return document
    }
    func save(_ document: KeyboardSkinDocument) throws {
        let data = try document.encoded()
        guard let file = file(document.id) else { throw KeyboardSkinDocument.SkinError.invalid }
        var index = try Self.readIndex(indexURL)
        guard !index.contains(where: { $0.id != document.id && UUID(uuidString: $0.id) == UUID(uuidString: document.id) })
        else { throw KeyboardSkinDocument.SkinError.invalid }
        guard index.count < 30 || index.contains(where: { $0.id == document.id }) else {
            throw KeyboardSkinDocument.SkinError.full
        }
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        index.removeAll { $0.id == document.id }
        index.append(Summary(id: document.id, name: document.name, hash: document.contentHash))
        let encoded = try JSONEncoder().encode(index)
        guard encoded.count <= Self.indexLimit else { throw KeyboardSkinDocument.SkinError.tooLarge }
        // Keep the old inode until the index also commits. Atomic writes
        // replace the path, so a hard link costs no second copy of the artwork.
        // Where links are refused, a copy (a clone on APFS) does the same.
        let manager = FileManager.default
        let backup = directory.appendingPathComponent("." + UUID().uuidString + ".previous")
        let replacing = manager.fileExists(atPath: file.path)
        if replacing {
            do { try manager.linkItem(at: file, to: backup) } catch { try manager.copyItem(at: file, to: backup) }
        }
        do { try data.write(to: file, options: .atomic) }
        catch {
            if replacing { try? manager.removeItem(at: backup) }
            throw error
        }
        do { try encoded.write(to: indexURL, options: .atomic) }
        catch {
            if replacing {
                // Keep the backup on disk if the filesystem also refuses rollback.
                if rename(backup.path, file.path) != 0 { throw POSIXError(.init(rawValue: errno) ?? .EIO) }
            } else {
                try manager.removeItem(at: file)
            }
            throw error
        }
        if replacing { try? manager.removeItem(at: backup) }
        let preferences = KeyboardPreferences()
        if preferences.customSkinID == document.id { preferences.skinRevision += 1 }
    }
    func select(_ document: KeyboardSkinDocument) { select(id: document.id) }
    func select(id: String) {
        let preferences = KeyboardPreferences()
        preferences.customSkinID = id
        preferences.skinRevision += 1
        preferences.theme = .custom
    }
    func remove(_ id: String) throws {
        guard let file = file(id) else { throw KeyboardSkinDocument.SkinError.invalid }
        // The list first: a skin whose file is already gone can still be removed.
        let index = try Self.readIndex(indexURL)
        guard let entry = index.first(where: { UUID(uuidString: $0.id) == UUID(uuidString: id) }) else { return }
        try JSONEncoder().encode(index.filter { $0.id != entry.id }).write(to: indexURL, options: .atomic)
        try? FileManager.default.removeItem(at: file)
        let preferences = KeyboardPreferences()
        if UUID(uuidString: preferences.customSkinID) == UUID(uuidString: entry.id) {
            preferences.customSkinID = ""; preferences.theme = .system; preferences.skinRevision += 1
        }
    }
}

@MainActor
final class KeyboardSkinAppearance {
    let document: KeyboardSkinDocument
    private let images: [String: UIImage]
    init(_ document: KeyboardSkinDocument, reusing previous: KeyboardSkinAppearance? = nil) {
        self.document = document
        // Palette/style edits do not change the decoded pixels or size policy.
        // Reuse only this view's previous artwork, without retaining a history.
        if let previous, previous.document.images == document.images,
           previous.document.keyImages == document.keyImages,
           previous.document.backgroundImage == document.backgroundImage {
            images = previous.images
            return
        }
        let referenced = Set(document.keyImages.values).union([document.backgroundImage].compactMap { $0 })
        let keyLimit = referenced.count > 16 ? 128 : 256
        let wideArtwork = document.keyImages["space"]
        images = Dictionary(uniqueKeysWithValues: document.images.compactMap { id, data -> (String, UIImage)? in
            guard referenced.contains(id), let source = CGImageSourceCreateWithData(data as CFData, nil),
                  let image = CGImageSourceCreateThumbnailAtIndex(source, 0, [
                    kCGImageSourceCreateThumbnailFromImageAlways: true,
                    kCGImageSourceThumbnailMaxPixelSize: id == document.backgroundImage ? 1024 : id == wideArtwork ? 512 : keyLimit,
                    kCGImageSourceShouldCacheImmediately: true
                  ] as CFDictionary) else { return nil }
            return (id, UIImage(cgImage: image))
        })
    }
    var backgroundImage: UIImage? { document.backgroundImage.flatMap { images[$0] } }
    func image(for key: String) -> UIImage? { document.keyImages[key].flatMap { images[$0] } }
    static func color(_ hex: String) -> UIColor {
        let value = UInt32(hex.dropFirst(), radix: 16) ?? 0
        return UIColor(red: CGFloat((value >> 16) & 255) / 255,
                       green: CGFloat((value >> 8) & 255) / 255,
                       blue: CGFloat(value & 255) / 255, alpha: 1)
    }
    func font(size: CGFloat) -> UIFont {
        switch document.style.font {
        case "handwritten": UIFont(name: "Noteworthy-Light", size: size) ?? .systemFont(ofSize: size)
        case "rounded": UIFont(descriptor: UIFont.systemFont(ofSize: size).fontDescriptor.withDesign(.rounded)
            ?? UIFont.systemFont(ofSize: size).fontDescriptor, size: size)
        default: .systemFont(ofSize: size)
        }
    }
}

/// Places a key's artwork and its label (text or symbol), shared by the keyboard and the
/// App's skin preview so both follow the skin's caption options the same way.
enum KeyboardSkinKeyLayout {
    struct Frames: Equatable { var artwork: CGRect?; var caption: CGRect? }
    /// The label font for a key whose regular label size is `size`; corner labels are small.
    static func captionSize(_ size: CGFloat, position: String) -> CGFloat {
        position == "corner" ? max(8, (size * 0.62).rounded()) : size
    }
    /// `caption` is the ink size of the label, or nil when the key shows none.
    static func frames(content: CGRect, caption: CGSize?, position: String, letter: Bool) -> Frames {
        guard let caption, caption.width > 0, caption.height > 0, position != "hidden" else {
            return Frames(artwork: content, caption: nil)
        }
        let gap: CGFloat = 2
        let height = min(content.height, caption.height + 4)
        let width = min(content.width, caption.width + 4)
        if position == "corner" {
            // Like printed keycaps: the artwork keeps the whole key, the label sits in its corner.
            return Frames(artwork: content, caption: CGRect(x: content.maxX - width, y: content.maxY - height,
                                                            width: width, height: height))
        }
        // Wide action keys keep useful artwork beside a full-height caption.
        // Letter keys keep captions below; reserve actual glyph height and a gap.
        if !letter && content.width >= width + gap + 24 {
            let label = CGRect(x: content.maxX - width, y: content.midY - height / 2, width: width, height: height)
            var artwork = content; artwork.size.width = label.minX - gap - content.minX
            return Frames(artwork: artwork, caption: label)
        }
        let label = CGRect(x: content.minX, y: content.maxY - height, width: content.width, height: height)
        var artwork = content; artwork.size.height = max(0, label.minY - gap - content.minY)
        // At small heights, the action name takes priority over decoration.
        if artwork.height < 10 { return Frames(artwork: nil, caption: content) }
        return Frames(artwork: artwork, caption: label)
    }
    /// The small globe that keeps a decorated language key recognizable.
    static func languageBadge(in content: CGRect) -> CGRect {
        let side = max(8, min(14, content.height * 0.32, content.width * 0.4))
        return CGRect(x: content.maxX - side, y: content.minY, width: side, height: side)
    }
}

/// Decorative canvas only. It never participates in hit testing or key ownership.
final class KeyboardSkinCanvas: UIView {
    var appearance: KeyboardSkinAppearance? { didSet { setNeedsDisplay() } }
    override init(frame: CGRect) { super.init(frame: frame); isUserInteractionEnabled = false; isOpaque = false }
    required init?(coder: NSCoder) { fatalError() }
    override func draw(_ rect: CGRect) {
        guard let appearance, let context = UIGraphicsGetCurrentContext() else { return }
        let doc = appearance.document
        KeyboardSkinAppearance.color(doc.palette.background).setFill(); context.fill(bounds)
        if doc.style.pattern == "diamonds" {
            KeyboardSkinAppearance.color(doc.palette.pattern).setFill()
            let width: CGFloat = 58, height: CGFloat = 108
            for row in -1...Int(bounds.height / height) + 1 {
                for column in -1...Int(bounds.width / width) + 1 {
                    let x = CGFloat(column) * width, y = CGFloat(row) * height
                    let path = UIBezierPath()
                    path.move(to: CGPoint(x: x + width / 2, y: y))
                    path.addLine(to: CGPoint(x: x + width, y: y + height / 2))
                    path.addLine(to: CGPoint(x: x + width / 2, y: y + height))
                    path.addLine(to: CGPoint(x: x, y: y + height / 2)); path.close(); path.fill()
                }
            }
        }
        if let image = appearance.backgroundImage {
            let scale = max(bounds.width / image.size.width, bounds.height / image.size.height)
            let size = CGSize(width: image.size.width * scale, height: image.size.height * scale)
            image.draw(in: CGRect(x: (bounds.width - size.width) / 2, y: (bounds.height - size.height) / 2,
                                  width: size.width, height: size.height))
        }
    }
}
