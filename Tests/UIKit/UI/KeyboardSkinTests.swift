import XCTest
import UIKit

@MainActor
final class KeyboardSkinTests: XCTestCase {
    func testRunStartsWithoutASkinPickedOnTheSimulator() {
        // VimeTestEnvironment empties the App Group settings for the run.
        XCTAssertEqual(KeyboardPreferences().customSkinID, "")
    }
    func testPaletteEditsReuseArtworkWhileImageAndRoleChangesRefreshIt() throws {
        let format = UIGraphicsImageRendererFormat(); format.scale = 1
        func artwork(_ color: UIColor) throws -> Data {
            let image = UIGraphicsImageRenderer(size: CGSize(width: 700, height: 300), format: format).image { context in
                color.setFill(); context.fill(CGRect(x: 0, y: 0, width: 700, height: 300))
            }
            return try XCTUnwrap(image.pngData())
        }
        var document = KeyboardSkinDocument()
        document.images["art"] = try artwork(.blue)
        document.keyImages["letter"] = "art"
        let initial = KeyboardSkinAppearance(document)
        let keyImage = try XCTUnwrap(initial.image(for: "letter"))
        XCTAssertEqual(keyImage.cgImage?.width, 256)

        document.palette.key = "#123456"; document.style.cornerRadius = 12
        let styled = KeyboardSkinAppearance(document, reusing: initial)
        XCTAssertTrue(styled.image(for: "letter") === keyImage, "Style changes must reuse decoded pixels")
        XCTAssertEqual(styled.document, document)

        document.images["art"] = try artwork(.red)
        let replaced = KeyboardSkinAppearance(document, reusing: styled)
        XCTAssertFalse(replaced.image(for: "letter") === keyImage, "Replacing bytes under the same image ID must refresh")

        document.backgroundImage = "art"
        let background = KeyboardSkinAppearance(document, reusing: replaced)
        XCTAssertEqual(background.backgroundImage?.cgImage?.width, 700, "A background needs a larger decode than a key")
        document.keyImages = [:]; document.backgroundImage = nil
        let removed = KeyboardSkinAppearance(document, reusing: background)
        XCTAssertNil(removed.image(for: "letter")); XCTAssertNil(removed.backgroundImage)
    }

    func testPortableSkinImportRoundTripAndValidation() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = KeyboardSkinStore(directory: directory)
        var document = KeyboardSkinDocument(); document.name = "菱格测试"; document.style.pattern = "diamonds"
        let image = UIGraphicsImageRenderer(size: CGSize(width: 20, height: 20)).image { ctx in
            UIColor.systemBlue.setFill(); ctx.fill(CGRect(x: 0, y: 0, width: 20, height: 20))
        }
        document.images["badge"] = try XCTUnwrap(image.pngData()); document.keyImages["letter.a"] = "badge"
        try store.save(document)
        XCTAssertEqual(try store.load(document.id), document)
        let file = directory.appendingPathComponent("external.vimeskin"); try document.encoded().write(to: file)
        XCTAssertEqual(try KeyboardSkinDocument.read(from: file), document)
        XCTAssertEqual(store.summaries().count, 1)
        var invalid = document; invalid.id = "../escape"; XCTAssertThrowsError(try store.save(invalid))
        invalid = document; invalid.keyImages["space"] = "missing"; XCTAssertThrowsError(try invalid.encoded())
        invalid = document; invalid.palette.text = "red"; XCTAssertThrowsError(try invalid.encoded())
        invalid = document; invalid.images["badge"] = Data("invalid".utf8); XCTAssertThrowsError(try invalid.encoded())
        XCTAssertThrowsError(try KeyboardSkinDocument.decode(Data(count: KeyboardSkinDocument.maximumFileBytes + 1)))
        try Data(count: KeyboardSkinDocument.maximumFileBytes + 1).write(to: file)
        XCTAssertThrowsError(try KeyboardSkinDocument.read(from: file))
    }

    func testArtworkPreservesKeyTouchOwnershipAndActions() throws {
        let key = KeyboardKey(title: "A"); key.accessibilityIdentifier = "vime.key.a"
        key.frame = CGRect(x: 0, y: 0, width: 40, height: 56)
        key.touchBounds = CGRect(x: -4, y: -5, width: 48, height: 66)
        var document = KeyboardSkinDocument()
        let image = UIGraphicsImageRenderer(size: CGSize(width: 20, height: 20)).image { ctx in
            UIColor.brown.setFill(); ctx.fill(CGRect(x: 0, y: 0, width: 20, height: 20))
        }
        document.images["art"] = try XCTUnwrap(image.pngData()); document.keyImages["letter.a"] = "art"
        key.applySkin(KeyboardSkinAppearance(document), key: "letter.a"); key.layoutIfNeeded()
        XCTAssertTrue(key.hasSkinArtwork)
        XCTAssertTrue(key.point(inside: CGPoint(x: -3, y: 20), with: nil))
        XCTAssertFalse(key.point(inside: CGPoint(x: -6, y: 20), with: nil))
        var count = 0; key.action = { count += 1 }; key.sendActions(for: .touchUpInside)
        XCTAssertEqual(count, 1)
        XCTAssertEqual(key.title(for: .normal), "A")
        key.applySkin(nil, key: "letter.a"); key.layoutIfNeeded()
        XCTAssertFalse(key.hasSkinArtwork)
    }
    func testKeysWithoutArtworkGainNoArtworkViews() throws {
        let key = KeyboardKey(title: "Q")
        let plain = key.subviews.count
        key.applySkin(nil, key: "letter.q")
        key.applySkin(KeyboardSkinAppearance(KeyboardSkinDocument()), key: "letter.q")
        XCTAssertEqual(key.subviews.count, plain, "A rebuild makes about 40 keys; a skin without pictures adds nothing to them")
        var document = KeyboardSkinDocument()
        let image = UIGraphicsImageRenderer(size: CGSize(width: 30, height: 20)).image { ctx in
            UIColor.orange.setFill(); ctx.fill(CGRect(x: 0, y: 0, width: 30, height: 20))
        }
        document.images["art"] = try XCTUnwrap(image.pngData())
        document.keyImages["letter.q"] = "art"
        key.applySkin(KeyboardSkinAppearance(document), key: "letter.q")
        XCTAssertNotNil(key.subviews.compactMap { $0 as? KeyboardSkinCaption }.first, "Artwork brings its caption")
    }

    func testArtworkCaptionsStayVisibleAtNormalAndCompactHeights() throws {
        var document = KeyboardSkinDocument(); document.style.font = "handwritten"
        let image = UIGraphicsImageRenderer(size: CGSize(width: 30, height: 20)).image { ctx in
            UIColor.orange.setFill(); ctx.fill(CGRect(x: 0, y: 0, width: 30, height: 20))
        }
        document.images["art"] = try XCTUnwrap(image.pngData())
        for id in ["return", "space", "letter.q"] { document.keyImages[id] = "art" }
        let skin = KeyboardSkinAppearance(document)
        for (id, width, titles) in [("return", 86.4, ["换行", "发送", "確定", "下一项"]),
                                    ("space", 136.5, ["変換", "次候補"]), ("letter.q", 36.8, ["Q"])] {
            for height in [46.5, 33.0, 28.05] {
                let key = KeyboardKey(); key.frame = CGRect(x: 0, y: 0, width: width, height: height)
                key.applySkin(skin, key: id)
                key.applySkinMetrics(size: id == "letter.q" ? 23 : 16.5, scale: 1)
                for title in titles {
                    key.setTitle(title, for: .normal); key.setNeedsLayout(); key.layoutIfNeeded()
                    let label = try XCTUnwrap(key.subviews.compactMap { $0 as? KeyboardSkinCaption }.first)
                    XCTAssertEqual(key.titleLabel?.alpha, 0, "UIKit title must not paint a second caption")
                    XCTAssertEqual(label.font.pointSize, id == "letter.q" ? 18 : 16.5, accuracy: 0.01)
                    let art = try XCTUnwrap(key.subviews.compactMap { $0 as? UIImageView }.first { $0 !== key.imageView && $0.image != nil })
                    XCTAssertTrue(key.bounds.contains(label.frame), title)
                    XCTAssertGreaterThanOrEqual(label.frame.height + 0.5, label.glyphSize.height, title)
                    if !art.isHidden { XCTAssertFalse(art.frame.intersects(label.frame), title) }
                    XCTAssertEqual(key.title(for: .normal), title)
                }
            }
        }
    }

    func testKeyLabelOptionsDecodeWithDefaultsAndLayOutArtworkKeys() throws {
        // Files written before these options existed keep the old look.
        var legacy = try JSONSerialization.jsonObject(with: KeyboardSkinDocument().encoded()) as! [String: Any]
        var style = legacy["style"] as! [String: Any]
        for key in ["captionPosition", "spaceCaption", "returnIcon"] { style.removeValue(forKey: key) }
        legacy["style"] = style
        let decoded = try KeyboardSkinDocument.decode(JSONSerialization.data(withJSONObject: legacy))
        XCTAssertEqual(decoded.style.captionPosition, "below")
        XCTAssertTrue(decoded.style.spaceCaption); XCTAssertFalse(decoded.style.returnIcon)
        var invalid = KeyboardSkinDocument(); invalid.style.captionPosition = "top"
        XCTAssertThrowsError(try invalid.encoded())

        var document = KeyboardSkinDocument()
        let image = UIGraphicsImageRenderer(size: CGSize(width: 30, height: 30)).image { ctx in
            UIColor.orange.setFill(); ctx.fill(CGRect(x: 0, y: 0, width: 30, height: 30))
        }
        document.images["art"] = try XCTUnwrap(image.pngData())
        for id in ["letter.q", "space", "return", "language"] { document.keyImages[id] = "art" }
        document.style.captionPosition = "corner"; document.style.spaceCaption = false; document.style.returnIcon = true
        let skin = KeyboardSkinAppearance(try KeyboardSkinDocument.decode(document.encoded()))
        func layout(_ id: String, title: String?, width: CGFloat) -> KeyboardKey {
            let key = KeyboardKey(); key.frame = CGRect(x: 0, y: 0, width: width, height: 46)
            key.setTitle(title, for: .normal); key.applySkin(skin, key: id)
            key.applySkinMetrics(size: 23, scale: 1); key.layoutIfNeeded()
            return key
        }
        func visible<T: UIView>(_ key: KeyboardKey, _ type: T.Type) -> [T] {
            key.subviews.compactMap { $0 as? T }.filter { !$0.isHidden && $0 !== key.imageView }
        }
        let letter = layout("letter.q", title: "Q", width: 36)
        let caption = try XCTUnwrap(visible(letter, KeyboardSkinCaption.self).first)
        let art = try XCTUnwrap(visible(letter, UIImageView.self).first { $0.image?.isSymbolImage != true })
        XCTAssertEqual(art.frame, letter.bounds.insetBy(dx: 2, dy: 2), "Corner labels leave the artwork the whole key")
        XCTAssertLessThan(caption.font.pointSize, 18)
        XCTAssertEqual(caption.frame.maxX, art.frame.maxX, accuracy: 0.5)
        XCTAssertEqual(caption.frame.maxY, art.frame.maxY, accuracy: 0.5)

        XCTAssertTrue(visible(layout("space", title: "确认", width: 140), KeyboardSkinCaption.self).isEmpty)
        let returnKey = layout("return", title: "换行", width: 86)
        XCTAssertTrue(visible(returnKey, KeyboardSkinCaption.self).isEmpty)
        XCTAssertEqual(visible(returnKey, UIImageView.self).filter { $0.image?.isSymbolImage == true }.count, 1)
        let language = layout("language", title: nil, width: 44)
        XCTAssertEqual(visible(language, UIImageView.self).filter { $0.image?.isSymbolImage == true }.count, 1,
                       "A decorated language key keeps its globe")
    }

    func testASkinWhoseFileIsGoneCanStillBeRemoved() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = KeyboardSkinStore(directory: directory)
        var kept = KeyboardSkinDocument(), lost = KeyboardSkinDocument()
        kept.id = UUID().uuidString; lost.id = UUID().uuidString
        try store.save(kept); try store.save(lost)
        try FileManager.default.removeItem(at: XCTUnwrap(store.file(lost.id)))
        try store.remove(lost.id)
        XCTAssertEqual(store.summaries().map(\.id), [kept.id])
        try store.remove(kept.id)
        XCTAssertTrue(store.summaries().isEmpty)
        XCTAssertFalse(FileManager.default.fileExists(atPath: try XCTUnwrap(store.file(kept.id)).path))
    }

    func testSelectedSkinReloadsAndRendersKeyboard() throws {
        var document = KeyboardSkinDocument(); document.style.pattern = "diamonds"
        // Optional local fixture for visual review; not shipped with the App.
        if let url = Bundle(for: Self.self).url(forResource: "LocalSkinPreview", withExtension: "vimeskin") {
            document = try KeyboardSkinDocument.decode(Data(contentsOf: url))
            document.id = UUID().uuidString
        }
        let preferences = KeyboardPreferences()
        let oldTheme = preferences.theme, oldID = preferences.customSkinID, oldRevision = preferences.skinRevision
        let store = KeyboardSkinStore()
        try store.save(document); store.select(document)
        let session = KeyboardSession()
        let keyboard = KeyboardView(frame: CGRect(x: 0, y: 0, width: 440, height: 350), session: session)
        let window = UIWindow(frame: UIScreen.main.bounds); window.rootViewController = UIViewController()
        window.rootViewController?.view.addSubview(keyboard); window.isHidden = false
        defer {
            window.isHidden = true; keyboard.stopInteractions()
            try? store.remove(document.id)
            preferences.theme = oldTheme; preferences.customSkinID = oldID; preferences.skinRevision = oldRevision
            keyboard.reloadPreferences()
        }
        keyboard.frame.size.height = keyboard.preferredHeight(for: 440)
        keyboard.layoutIfNeeded()
        XCTAssertEqual(KeyboardPalette.skin?.document.id, document.id)
        let image = UIGraphicsImageRenderer(bounds: keyboard.bounds).image { keyboard.layer.render(in: $0.cgContext) }
        let attachment = XCTAttachment(image: image); attachment.name = "custom-skin-keyboard"; attachment.lifetime = .keepAlways; add(attachment)
        let file = FileManager.default.temporaryDirectory.appendingPathComponent("VimeSkinPreview.png")
        try image.pngData()?.write(to: file)
        print("SKIN_PREVIEW_FILE \(file.path)")
        document.palette.text = "#123456"; try store.save(document)
        keyboard.reloadPreferences()
        XCTAssertEqual(KeyboardPalette.skin?.document.palette.text, "#123456")
        preferences.theme = .system; keyboard.reloadPreferences()
        XCTAssertNil(KeyboardPalette.skin)
    }

}
