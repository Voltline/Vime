import CoreText
import XCTest
import UIKit

@MainActor
final class KeyboardCustomFontTests: XCTestCase {
    private var directory: URL!
    private var defaults: UserDefaults!
    private var suite = ""

    override func setUp() {
        directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        suite = "vime.fonts.tests." + UUID().uuidString
        defaults = UserDefaults(suiteName: suite)
    }

    override func tearDown() {
        // Drop any registration this test made from the shared registry.
        KeyboardCustomFonts.shared.sync(library: KeyboardFontLibrary(directory: directory, defaults: UserDefaults(suiteName: suite + ".empty")!))
        try? FileManager.default.removeItem(at: directory)
        defaults.removePersistentDomain(forName: suite)
    }

    /// A Latin-only font from the OS, copied as if the user picked it in Files.
    private func sampleFontFile() throws -> URL {
        let font = CTFontCreateWithName("Courier" as CFString, 12, nil)
        let source = try XCTUnwrap(CTFontCopyAttribute(font, kCTFontURLAttribute) as? URL)
        let copy = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + "." + source.pathExtension)
        try FileManager.default.copyItem(at: source, to: copy)
        addTeardownBlock { try? FileManager.default.removeItem(at: copy) }
        return copy
    }

    func testImportSelectAndRemove() throws {
        let library = KeyboardFontLibrary(directory: directory, defaults: defaults)
        let entry = try library.importFont(from: sampleFontFile())
        XCTAssertFalse(entry.postScriptName.isEmpty)
        XCTAssertEqual(library.entries(), [entry])
        let file = try XCTUnwrap(library.fileURL(entry))
        XCTAssertTrue(FileManager.default.fileExists(atPath: file.path))

        let revision = defaults.integer(forKey: "vime.skinRevision")
        library.select(entry.id, for: .candidates)
        XCTAssertEqual(library.selection(for: .candidates), entry.id)
        XCTAssertNil(library.selection(for: .keys))
        XCTAssertEqual(defaults.integer(forKey: "vime.skinRevision"), revision + 1, "An open keyboard re-applies its appearance")

        try library.remove(entry.id)
        XCTAssertTrue(library.entries().isEmpty)
        XCTAssertNil(library.selection(for: .candidates), "Deleting a font clears the places that used it")
        XCTAssertFalse(FileManager.default.fileExists(atPath: file.path))
    }

    func testRejectsFilesThatAreNotFonts() throws {
        let library = KeyboardFontLibrary(directory: directory, defaults: defaults)
        let bogus = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".ttf")
        try Data("not a font".utf8).write(to: bogus)
        defer { try? FileManager.default.removeItem(at: bogus) }
        XCTAssertThrowsError(try library.importFont(from: bogus))
        XCTAssertTrue(library.entries().isEmpty)
    }

    func testRegistrationFollowsSelectionAndFallsBackToSystem() throws {
        let library = KeyboardFontLibrary(directory: directory, defaults: defaults)
        let entry = try library.importFont(from: sampleFontFile())
        let fonts = KeyboardCustomFonts.shared
        fonts.sync(library: library)
        XCTAssertNil(fonts.face(for: .keys))
        XCTAssertEqual(fonts.font(.keys, size: 18), .systemFont(ofSize: 18))

        library.select(entry.id, for: .keys)
        XCTAssertTrue(fonts.sync(library: library))
        let font = fonts.font(.keys, size: 18)
        XCTAssertEqual(font.fontName, entry.postScriptName)
        XCTAssertNotNil(font.fontDescriptor.fontAttributes[.cascadeList], "Missing glyphs fall back to the system font")
        XCTAssertNil(fonts.face(for: .candidates), "Each place has its own selection")
        // Layout keeps the system line height; the system font itself never moves.
        XCTAssertEqual(fonts.layoutLineHeight(of: font), fonts.systemCounterpart(of: font)!.lineHeight, accuracy: 0.01)
        XCTAssertEqual(fonts.baselineShift(of: .systemFont(ofSize: 18)), 0)

        // A Latin-only font still draws Chinese with real glyphs, not .notdef.
        let line = CTLineCreateWithAttributedString(NSAttributedString(string: "汉字", attributes: [.font: font]))
        let run = try XCTUnwrap((CTLineGetGlyphRuns(line) as? [CTRun])?.first)
        let runFont = (CTRunGetAttributes(run) as NSDictionary)[kCTFontAttributeName] as! CTFont
        XCTAssertNotEqual(CTFontCopyPostScriptName(runFont) as String, entry.postScriptName)
        var glyph = CGGlyph(); CTRunGetGlyphs(run, CFRange(location: 0, length: 1), &glyph)
        XCTAssertNotEqual(glyph, 0)

        library.select(nil, for: .keys)
        XCTAssertTrue(fonts.sync(library: library))
        XCTAssertEqual(fonts.font(.keys, size: 18), .systemFont(ofSize: 18))
    }

    func testPreinstalledFontsNeedNoFileAndReportChineseCoverage() throws {
        let library = KeyboardFontLibrary(directory: directory, defaults: defaults)
        let options = KeyboardSystemFont.all
        XCTAssertTrue(options.contains { $0.id == "system:rounded" })
        let pingFang = try XCTUnwrap(options.first { $0.postScriptName == "PingFangSC-Regular" })
        XCTAssertEqual(pingFang.chineseCoverage, .full)
        let georgia = try XCTUnwrap(options.first { $0.postScriptName == "Georgia" })
        XCTAssertEqual(georgia.chineseCoverage, .none)

        let fonts = KeyboardCustomFonts.shared
        library.select(georgia.id, for: .candidates)
        library.select("system:rounded", for: .keys)
        fonts.sync(library: library)
        XCTAssertEqual(fonts.font(.candidates, size: 18).fontName, "Georgia")
        XCTAssertNotEqual(fonts.font(.keys, size: 18), .systemFont(ofSize: 18), "Rounded is its own design")
        XCTAssertEqual(fonts.baselineShift(of: fonts.font(.keys, size: 18)), 0)
        XCTAssertTrue(library.entries().isEmpty, "Nothing is copied for a preinstalled font")
    }
}

extension KeyboardCustomFontTests {
    func testDamagedIndexPreservesFilesAndSelection() throws {
        let library = KeyboardFontLibrary(directory: directory, defaults: defaults)
        let source = try sampleFontFile()
        let entry = try library.importFont(from: source)
        library.select(entry.id, for: .keys)
        let index = directory.appendingPathComponent("index.json")
        let files = try FileManager.default.contentsOfDirectory(atPath: directory.path).sorted()
        let duplicate = try JSONEncoder().encode([entry, entry])
        for data in [Data("broken".utf8), duplicate, Data("[]".utf8) + Data(repeating: 32, count: 65536)] {
            try data.write(to: index)
            XCTAssertThrowsError(try library.remove(entry.id))
            XCTAssertThrowsError(try library.importFont(from: source))
            XCTAssertEqual(try Data(contentsOf: index), data)
            XCTAssertEqual(library.selection(for: .keys), entry.id)
            XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: directory.path).sorted(), files)
        }
    }

    func testImportCannotMakeIndexUnreadable() throws {
        let library = KeyboardFontLibrary(directory: directory, defaults: defaults)
        let source = try sampleFontFile()
        let entry = try library.importFont(from: source)
        let large = KeyboardCustomFontEntry(id: entry.id, fileName: entry.fileName,
            postScriptName: String(repeating: "x", count: 65260), displayName: "Tea", bytes: entry.bytes)
        let index = directory.appendingPathComponent("index.json")
        try JSONEncoder().encode([large]).write(to: index)
        XCTAssertEqual(library.entries(), [large])
        XCTAssertThrowsError(try library.importFont(from: source))
        XCTAssertEqual(library.entries(), [large])
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: directory.path).count, 2)
    }
}

extension KeyboardCustomFontTests {
    func testConcurrentImportsRespectCapacityAndLeaveNoOrphans() throws {
        let source = try sampleFontFile()
        let folder = try XCTUnwrap(directory)
        let suiteName = suite
        DispatchQueue.concurrentPerform(iterations: KeyboardFontLibrary.maximumFonts + 2) { _ in
            let library = KeyboardFontLibrary(directory: folder, defaults: UserDefaults(suiteName: suiteName))
            _ = try? library.importFont(from: source)
        }
        let library = KeyboardFontLibrary(directory: folder, defaults: defaults)
        let entries = library.entries()
        XCTAssertEqual(entries.count, KeyboardFontLibrary.maximumFonts)
        XCTAssertEqual(Set(try FileManager.default.contentsOfDirectory(atPath: folder.path)),
                       Set(entries.map(\.fileName) + ["index.json"]))
    }
}
