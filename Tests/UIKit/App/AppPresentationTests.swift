import XCTest
import Combine
import SwiftUI
@testable import Vime

@MainActor
final class AppPresentationTests: XCTestCase {
    private struct AlignmentProbe: UIViewRepresentable {
        let view: UIView
        func makeUIView(context: Context) -> UIView { view }
        func updateUIView(_ uiView: UIView, context: Context) {}
    }
    func testSettingsPageStartsAtLeadingMarginOnWideAndNarrowScreens() async {
        for width in [CGFloat(390), 1024] {
            let marker = UIView()
            let controller = UIHostingController(rootView: Vime.AppSettingsPage {
                AlignmentProbe(view: marker).frame(width: 80, height: 44)
            })
            let window = UIWindow(frame: CGRect(x: 0, y: 0, width: width, height: 768))
            window.rootViewController = controller; window.isHidden = false
            controller.view.layoutIfNeeded()
            await Task.yield()
            controller.view.layoutIfNeeded()
            let origin = marker.convert(CGPoint.zero, to: controller.view)
            // A regular-width iPad window centers the readable column instead.
            let centered = UIDevice.current.userInterfaceIdiom == .pad && controller.traitCollection.horizontalSizeClass == .regular
            XCTAssertEqual(origin.x, centered ? max(20, (width - 680) / 2) : 20, accuracy: 1)
            XCTAssertLessThan(origin.y, controller.view.safeAreaInsets.top + 24)
            window.isHidden = true
        }
    }
    static let reportedStatus = VimeCore.KeyboardExtensionStatus(lastSeen: Date(), fullAccess: true,
        modelVersion: "4.2-epoch20-step1081942-int8-b32-v1")
    static func settingsSummary(status: VimeCore.KeyboardExtensionStatus?, added: Bool = false) -> Vime.KeyboardSettingsSummary {
        Vime.KeyboardSettingsSummary(status: status, ranking: .languageModel, suggestions: true, hapticIntensity: 0.6,
            nineKeyNumbers: true, autoPairBrackets: true, symbolCount: 12, clipboard: false, appVersion: "1.0", added: added)
    }

    func testExtensionStatusRoundTripsOnlyFromTheExtensionProcess() throws {
        let suite = "vime.tests.status." + UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        XCTAssertFalse(VimeCore.KeyboardExtensionStatus.isExtensionProcess, "The test host is the app")
        VimeCore.KeyboardExtensionStatus.update(defaults: defaults) { $0.fullAccess = true }
        XCTAssertNil(VimeCore.KeyboardExtensionStatus.load(from: defaults), "The app must never report keyboard activity")
        let seen = Date(timeIntervalSince1970: 1_800_000_000)
        VimeCore.KeyboardExtensionStatus.update(defaults: defaults, requireExtension: false) {
            $0.lastSeen = seen; $0.fullAccess = true; $0.modelVersion = "4.2-epoch20-step1081942-int8-b32-v1"
        }
        VimeCore.KeyboardExtensionStatus.update(defaults: defaults, requireExtension: false) { $0.modelPaused = true }
        let status = try XCTUnwrap(VimeCore.KeyboardExtensionStatus.load(from: defaults))
        XCTAssertEqual(status.lastSeen, seen)
        XCTAssertTrue(status.fullAccess)
        XCTAssertTrue(status.modelPaused, "Later reports keep earlier fields")
        XCTAssertEqual(status.modelShortVersion, "4.2")
    }

    func testWordLibraryShowsLanguagesInUseOrHoldingWords() throws {
        typealias View = Vime.KeyboardWordLibraryView
        func pages(_ japanese: Bool, _ japaneseWords: Bool, _ chinese: Bool, _ chineseWords: Bool,
                   _ korean: Bool, _ koreanWords: Bool) -> [View.Language] {
            View.pages(japanese: japanese, japaneseWords: japaneseWords, chinese: chinese, chineseWords: chineseWords,
                       korean: korean, koreanWords: koreanWords)
        }
        XCTAssertEqual(pages(false, false, true, false, false, false), [.chinese])
        XCTAssertEqual(pages(true, false, false, true, false, true), [.japanese, .chinese, .korean],
                       "Words stay reachable after their language is turned off")
        XCTAssertEqual(pages(false, false, false, false, false, false), [.japanese])
        XCTAssertEqual(View.start([.japanese, .chinese], holding: [.japanese: false, .chinese: true]), .chinese)
        XCTAssertEqual(View.start([.japanese, .chinese], holding: [:]), .japanese)
        XCTAssertTrue(Vime.ChineseWordLibraryPage.isVimeDictionary(Data([0xEF, 0xBB, 0xBF] + Array("\n {".utf8))))
        XCTAssertFalse(Vime.ChineseWordLibraryPage.isVimeDictionary(Data("你好\tni hao\n".utf8)))
        XCTAssertFalse(Vime.ChineseWordLibraryPage.isVimeDictionary(Data([0x40, 0x15, 0, 0])))
        // The Chinese check looks for the database or waiting changes, without reading them.
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let pending = root.appendingPathComponent("pending")
        let learned = ChineseLearnedWords(userDirectory: root.appendingPathComponent("user"), pendingDirectory: pending,
                                          defaults: UserDefaults(suiteName: "vime.test.learned.\(UUID().uuidString)")!)
        XCTAssertFalse(learned.hasStoredRecords)
        _ = try learned.importFile(Data("你好\tni hao\t3\n".utf8))
        XCTAssertTrue(learned.hasStoredRecords)
    }

    func testSettingsSummaryDescribesRankingFeelAndSymbols() {
        var summary = Self.settingsSummary(status: nil)
        XCTAssertEqual(summary.rankingValue, "待使用")
        summary.status = Self.reportedStatus
        XCTAssertEqual(summary.rankingValue, "已开启")
        summary.status?.modelPaused = true
        XCTAssertEqual(summary.rankingValue, "已暂停")
        summary.status?.modelPaused = false; summary.status?.modelVersion = nil
        XCTAssertEqual(summary.rankingValue, "待加载")
        // The one switch turns off both.
        summary.ranking = .engine; summary.chineseModel = false
        XCTAssertEqual(summary.rankingValue, "词典排序")
        // Korean alone has no ranking model, whatever the Chinese model setting says.
        var korean = Self.settingsSummary(status: Self.reportedStatus)
        korean.japanese = false; korean.chinese = false; korean.korean = true; korean.chineseModel = true
        XCTAssertEqual(korean.rankingValue, "词典排序")
        XCTAssertEqual(korean.inputGlyph, "한")
        korean.chinese = true
        XCTAssertEqual(korean.rankingValue, "已开启")
        XCTAssertEqual(korean.inputGlyph, "中")
        korean.japanese = true
        XCTAssertEqual(korean.inputGlyph, "あ")
        XCTAssertEqual(summary.feelDetail, "振动中 · 九宫格")
        summary.hapticIntensity = 0; summary.nineKeyNumbers = false
        XCTAssertEqual(summary.feelDetail, "振动关 · 全键盘")
        summary.hapticIntensity = 0.35
        XCTAssertEqual(summary.feelDetail, "振动35% · 全键盘")
        XCTAssertEqual(summary.symbolDetail, "12 个常用 · 自动配对开")
    }

    func testLearnedConversionCountIsDistinctReadingAndSurface() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let memory = VimeCore.CandidatePreferenceMemory(directory: directory)
        let now = Date()
        memory.record(reading: "ハシ", surface: "橋", scope: "conversion", now: now)
        memory.record(reading: "ハシ", surface: "橋", context: "川を", scope: "conversion", now: now)
        memory.record(reading: "ハシ", surface: "箸", scope: "conversion", now: now)
        memory.record(reading: "ハシ", surface: "端", context: "", scope: "choice", now: now)
        memory.flush()
        XCTAssertEqual(VimeCore.CandidatePreferenceMemory(directory: directory).learnedConversionCount, 2)
    }

    func testLearnedConversionsListOnceEachAndForgetRemovesEveryScope() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let memory = VimeCore.CandidatePreferenceMemory(directory: directory)
        let now = Date()
        for _ in 0..<3 { memory.record(reading: "ハシ", surface: "橋", scope: "conversion", now: now) }
        memory.record(reading: "ハシ", surface: "橋", context: "川を", scope: "conversion", now: now)
        memory.record(reading: "ハシ", surface: "箸", scope: "conversion", now: now)
        memory.record(reading: "ハシ", surface: "箸", context: "", scope: "wordChoice", now: now)
        memory.flush()
        let listed = VimeCore.CandidatePreferenceMemory(directory: directory).learnedConversions
        XCTAssertEqual(listed.map(\.surface), ["橋", "箸"])
        // Every record also counts toward the context-free entry, so 4 is the total;
        // adding the context entry on top would double count it as 5.
        XCTAssertEqual(listed.map(\.count), [4, 1], "Contexts of one word are not added up")
        // The app forgets through its own instance; the shared file changes at once.
        VimeCore.CandidatePreferenceMemory(directory: directory).forget([("ハシ", "箸")])
        let reloaded = VimeCore.CandidatePreferenceMemory(directory: directory)
        XCTAssertEqual(reloaded.learnedConversions.map(\.surface), ["橋"])
        let data = try Data(contentsOf: directory.appendingPathComponent("VimeSelectionFrequency.json"))
        XCTAssertFalse(String(decoding: data, as: UTF8.self).contains("箸"))
    }

    func testJapaneseForgetQueueKeepsWordsQueuedMeanwhile() throws {
        let defaults = try XCTUnwrap(UserDefaults(suiteName: "AppPresentationTests-\(UUID().uuidString)"))
        let requests = VimeCore.KeyboardLearningResetRequests(defaults: defaults)
        requests.queueJapaneseForgets([("ハシ", "橋"), ("ハシ", "橋")])
        let applied = requests.japaneseForgets
        XCTAssertEqual(applied, [["ハシ", "橋"]])
        requests.queueJapaneseForgets([("ネコ", "猫")])
        requests.removeJapaneseForgets(applied)
        XCTAssertEqual(requests.japaneseForgets, [["ネコ", "猫"]])
    }

    func testOnlyKeyboardExtensionEmbedsLargeEngineResources() {
        let resources = Bundle.keyboardResources
        XCTAssertEqual(resources.bundleURL.lastPathComponent, "VimeKeyboard.appex")
        for (name, ext) in [(AzooKeyResources.bundleName, "bundle"), ("RimeData", "bundle"),
                            ("KoreanLexicon", "bin"), ("EnglishGlideLexicon", "txt"), ("PinyinGlideLexicon", "txt")] {
            XCTAssertNotNil(resources.url(forResource: name, withExtension: ext), name)
            XCTAssertNil(Bundle.main.url(forResource: name, withExtension: ext), name)
        }
    }

    func testEveryLanguageBundleResolvesAppAndKeyboardStrings() throws {
        let expected: [String: [String: String]] = [
            "zh-Hant": ["设置": "設定", "剪贴板": "剪貼簿", "符号与括号": "符號與括號"],
            "ja": ["设置": "設定", "剪贴板": "クリップボード", "符号与括号": "記号と括弧"],
            "en": ["设置": "Settings", "剪贴板": "Clipboard", "符号与括号": "Symbols & Brackets"],
            "ko": ["设置": "설정", "剪贴板": "클립보드", "符号与括号": "기호 및 괄호"],
        ]
        // Counts resolve plural forms, so check the formatted text for one and two.
        let counts: [String: [String: [String]]] = [
            "zh-Hant": ["%lld 条": ["1 條", "2 條"], "%lld 个": ["1 個", "2 個"]],
            "ja": ["%lld 条": ["1 件", "2 件"], "%lld 个": ["1 語", "2 語"]],
            "en": ["%lld 条": ["1 entry", "2 entries"], "%lld 个": ["1 word", "2 words"]],
            "ko": ["%lld 条": ["1개 항목", "2개 항목"], "%lld 个": ["1개", "2개"]],
        ]
        for (language, values) in expected {
            let path = try XCTUnwrap(Bundle.main.path(forResource: language, ofType: "lproj"), language)
            let bundle = try XCTUnwrap(Bundle(path: path))
            for (key, value) in values {
                XCTAssertEqual(bundle.localizedString(forKey: key, value: nil, table: nil), value, "\(language): \(key)")
            }
            for (key, forms) in counts[language] ?? [:] {
                let format = bundle.localizedString(forKey: key, value: nil, table: nil)
                XCTAssertEqual([1, 2].map { String(format: format, locale: Locale(identifier: language), Int64($0)) }, forms, "\(language): \(key)")
            }
            // Runtime keys (symbol categories, license fields) are catalog entries too.
            XCTAssertNotEqual(bundle.localizedString(forKey: "箭头", value: nil, table: nil), "箭头", language)
            XCTAssertNotEqual(bundle.localizedString(forKey: "假名汉字转换与预测", value: nil, table: nil), "假名汉字转换与预测", language)
        }
    }

    func testWhatsNewShowsOnceAfterAnUpdateAndNeverToNewUsers() throws {
        let suite = "vime.tests.whatsNew." + UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let notes = Vime.WhatsNew(version: "1.7", items: [])
        XCTAssertFalse(notes.shouldShow(appVersion: "1.8", isNewUser: false, defaults: defaults), "1.8 has no notes yet")
        XCTAssertFalse(notes.shouldShow(appVersion: "1.70", isNewUser: false, defaults: defaults))
        XCTAssertTrue(notes.shouldShow(appVersion: "1.7", isNewUser: false, defaults: defaults))
        XCTAssertTrue(notes.shouldShow(appVersion: "1.7.1", isNewUser: false, defaults: defaults), "Updating past 1.7 still shows its notes")
        notes.markSeen(defaults: defaults)
        XCTAssertFalse(notes.shouldShow(appVersion: "1.7", isNewUser: false, defaults: defaults))
        XCTAssertFalse(notes.shouldShow(appVersion: "1.7.1", isNewUser: false, defaults: defaults))
        XCTAssertTrue(Vime.WhatsNew(version: "1.8", items: []).shouldShow(appVersion: "1.8", isNewUser: false, defaults: defaults))
        defaults.removeObject(forKey: Vime.WhatsNew.seenKey)
        XCTAssertFalse(notes.shouldShow(appVersion: "1.7", isNewUser: true, defaults: defaults))
        XCTAssertFalse(notes.shouldShow(appVersion: "1.7", isNewUser: false, defaults: defaults), "Not on a new user's second launch either")
    }

    func testEveryPrivacyPolicyTranslationLoadsWithTheSourceStructure() throws {
        let source = try Vime.PrivacyPolicy.load(language: "zh-Hans")
        for language in Vime.PrivacyPolicy.translations {
            let policy = try Vime.PrivacyPolicy.load(language: language)
            XCTAssertEqual(policy.updated, source.updated, language)
            XCTAssertEqual(policy.highlights.count, source.highlights.count, language)
            XCTAssertEqual(policy.sections.map(\.paragraphs.count), source.sections.map(\.paragraphs.count), language)
            XCTAssertNotEqual(policy.introduction, source.introduction, "\(language) must not fall back to the source text")
        }
    }

    func testNumberSymbolLinkRoutesDirectlyToAppEditorAndRejectsOtherURLs() throws {
        let router = Vime.AppRouter()
        router.openURL(VimeCore.KeyboardNumberSymbols.settingsURL)
        XCTAssertEqual(router.tab, .settings)
        XCTAssertEqual(router.settingsPath, [.numberSymbols])
        router.tab = .customize
        router.openURL(VimeCore.KeyboardAppLinks.settings)
        XCTAssertEqual(router.tab, .settings)
        XCTAssertTrue(router.settingsPath.isEmpty)
        router.openURL(try XCTUnwrap(URL(string: "vime://settings/unknown")))
        XCTAssertTrue(router.settingsPath.isEmpty)
        XCTAssertNil(router.sheet)
        XCTAssertFalse(router.importing)
    }
    func testExternalSkinWaitsForDraftAndImportsWithoutOverwritingIt() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = Vime.KeyboardSkinStore(directory: directory.appendingPathComponent("skins"))
        let router = Vime.AppRouter(store: store)
        var draft = Vime.KeyboardSkinDocument(); draft.name = "未保存草稿"
        var imported = Vime.KeyboardSkinDocument(); imported.name = "外部皮肤"
        imported.images["badge"] = try XCTUnwrap(UIGraphicsImageRenderer(size: CGSize(width: 20, height: 20)).image {
            UIColor.systemBlue.setFill(); $0.fill(CGRect(x: 0, y: 0, width: 20, height: 20))
        }.pngData())
        imported.keyImages["letter.a"] = "badge"
        let file = directory.appendingPathComponent("external.vimeskin")
        try imported.encoded().write(to: file)
        router.present(.skin(draft)); router.openSkin(file)
        // The share sheet deletes its temporary file soon after opening Vime; the queue holds a copy.
        try FileManager.default.removeItem(at: file)
        XCTAssertFalse(router.importing)
        XCTAssertTrue(store.summaries().isEmpty)
        guard case .skin(let current) = router.sheet else { return XCTFail("Draft was dismissed") }
        XCTAssertEqual(current, draft)
        let ready = expectation(description: "Queued file opens after draft dismissal")
        var previewed: Vime.KeyboardSkinDocument?
        let subscription = router.$sheet.compactMap { $0 }.sink {
            if case .importSkin(let document, let size) = $0, document.name == "外部皮肤" {
                previewed = document; XCTAssertNotNil(size); ready.fulfill()
            }
        }
        router.sheet = nil; router.sheetDismissed()
        await fulfillment(of: [ready], timeout: 5)
        withExtendedLifetime(subscription) {}
        let staged = try? FileManager.default.contentsOfDirectory(at: Vime.AppRouter.stagingDirectory, includingPropertiesForKeys: nil)
        XCTAssertFalse(staged?.contains { (try? FileManager.default.contentsOfDirectory(atPath: $0.path))?.contains("external.vimeskin") == true } ?? false,
                       "Staged copy is removed after reading")
        // The preview saves nothing until the user adds the skin.
        XCTAssertTrue(store.summaries().isEmpty)
        XCTAssertFalse(router.importing)
        let document = try XCTUnwrap(previewed)
        XCTAssertFalse(router.hasSkin(document.id))
        try router.addImported(document, keepingBoth: false, select: false)
        let saved = try XCTUnwrap(store.summaries().first)
        XCTAssertEqual(saved.name, "外部皮肤")
        XCTAssertEqual(saved.id, imported.id)
        XCTAssertEqual(try store.load(saved.id).palette, imported.palette)
        XCTAssertEqual(try store.load(saved.id).images, imported.images)
        // Opening the same file again offers to replace it or keep both.
        XCTAssertTrue(router.hasSkin(document.id))
        var edited = document; edited.palette.key = "#123456"
        try router.addImported(edited, keepingBoth: false, select: false)
        XCTAssertEqual(store.summaries().map(\.id), [imported.id])
        XCTAssertEqual(try store.load(imported.id).palette.key, "#123456")
        try router.addImported(document, keepingBoth: true, select: false)
        XCTAssertEqual(store.summaries().count, 2)
        XCTAssertEqual(try store.load(imported.id).palette.key, "#123456")
        // The kept copy gets a numbered name so the two can be told apart.
        XCTAssertEqual(store.summaries().map(\.name), ["外部皮肤", "外部皮肤 2"])
        try router.addImported(document, keepingBoth: true, select: false)
        XCTAssertEqual(store.summaries().map(\.name), ["外部皮肤", "外部皮肤 2", "外部皮肤 3"])
        // A different skin with a name already in use (e.g. a shared built-in look) is numbered too;
        // replacing a skin keeps its own name.
        var other = document; other.id = UUID().uuidString
        try router.addImported(other, keepingBoth: false, select: false)
        XCTAssertEqual(try store.load(other.id).name, "外部皮肤 4")
        try router.addImported(edited, keepingBoth: false, select: false)
        XCTAssertEqual(try store.load(imported.id).name, "外部皮肤")
    }
    func testSkinWithSameLookIsReportedAsAlreadyImported() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = Vime.KeyboardSkinStore(directory: directory.appendingPathComponent("skins"))
        let router = Vime.AppRouter(store: store)
        var saved = Vime.KeyboardSkinDocument(); saved.name = "已有皮肤"; saved.palette.key = "#224466"
        try store.save(saved)
        // The same look under another ID and name (a built-in shared again) is not imported twice.
        var again = saved; again.id = UUID().uuidString; again.name = "已有皮肤 2"
        XCTAssertEqual(again.contentHash, saved.contentHash)
        let same = directory.appendingPathComponent("same.vimeskin")
        try again.encoded().write(to: same)
        let reported = expectation(description: "Duplicate look is reported")
        let duplicate = router.$alreadyImported.compactMap { $0 }.first().sink {
            XCTAssertEqual($0, "已有皮肤"); reported.fulfill()
        }
        router.openSkin(same)
        await fulfillment(of: [reported], timeout: 5)
        XCTAssertNil(router.sheet)
        XCTAssertEqual(store.summaries().count, 1)
        // A changed look, queued meanwhile, opens the import preview once acknowledged.
        var changed = again; changed.palette.key = "#AA3300"
        let other = directory.appendingPathComponent("changed.vimeskin")
        try changed.encoded().write(to: other)
        router.openSkin(other)
        let previewed = expectation(description: "Changed look is previewed")
        let sheet = router.$sheet.compactMap { $0 }.sink {
            if case .importSkin(let document, _) = $0, document.palette.key == "#AA3300" { previewed.fulfill() }
        }
        router.acknowledgeAlreadyImported()
        await fulfillment(of: [previewed], timeout: 5)
        XCTAssertNil(router.alreadyImported)
        // Index entries written before hashes were stored are hashed from their files.
        let indexURL = directory.appendingPathComponent("skins/index.json")
        let legacy = try JSONSerialization.jsonObject(with: Data(contentsOf: indexURL)) as! [[String: Any]]
        try JSONSerialization.data(withJSONObject: legacy.map { $0.filter { $0.key != "hash" } }).write(to: indexURL)
        XCTAssertEqual(Vime.KeyboardSkinStore.skin(matching: try XCTUnwrap(again.contentHash),
                                                   in: directory.appendingPathComponent("skins"))?.id, saved.id)
        XCTAssertNil(Vime.KeyboardSkinStore.skin(matching: try XCTUnwrap(changed.contentHash),
                                                 in: directory.appendingPathComponent("skins")))
        withExtendedLifetime((duplicate, sheet)) {}
    }
    func testKeptSkinCopyNameIsNumberedAndFitsLimit() {
        XCTAssertEqual(Vime.AppRouter.copyName("系统", taken: []), "系统")
        XCTAssertEqual(Vime.AppRouter.copyName("系统", taken: ["系统"]), "系统 2")
        XCTAssertEqual(Vime.AppRouter.copyName("系统", taken: ["系统", "系统 2"]), "系统 3")
        XCTAssertEqual(Vime.AppRouter.copyName("系统 2", taken: ["系统", "系统 2"]), "系统 3")
        let long = String(repeating: "长", count: 60)
        let copy = Vime.AppRouter.copyName(long, taken: [long])
        XCTAssertEqual(copy.count, 60)
        XCTAssertTrue(copy.hasSuffix(" 2"))
        // An imported name ending in Int.max must not overflow when numbered.
        let huge = "皮肤 \(Int.max)"
        XCTAssertEqual(Vime.AppRouter.copyName(huge, taken: [huge]), huge + " 2")
    }
    func testSharedSkinFileCarriesNameAndExtension() throws {
        var document = Vime.KeyboardSkinDocument(); document.name = "春/夏: 皮肤"
        let item = Vime.KeyboardSkinShareItem(name: document.name, source: .document(document))
        let url = try item.writeTemporaryFile()
        defer { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }
        XCTAssertEqual(url.lastPathComponent, "春-夏- 皮肤.vimeskin")
        XCTAssertEqual(try Vime.KeyboardSkinDocument.read(from: url), document)
        XCTAssertEqual(Vime.KeyboardSkinShareItem.fileName(" .. "), "Vime Skin")
        let image = Vime.KeyboardSkinSnapshot.image(document)
        XCTAssertEqual(image.size, CGSize(width: 360, height: 200))
    }
    func testSharingASkinRemovesEarlierSharesFiles() throws {
        let document = Vime.KeyboardSkinDocument()
        let item = Vime.KeyboardSkinShareItem(name: "旧", source: .document(document))
        let old = try item.writeTemporaryFile().deletingLastPathComponent()
        try FileManager.default.setAttributes([.modificationDate: Date(timeIntervalSinceNow: -3600)], ofItemAtPath: old.path)
        let recent = try item.writeTemporaryFile().deletingLastPathComponent()
        let latest = try item.writeTemporaryFile().deletingLastPathComponent()
        defer { [recent, latest].forEach { try? FileManager.default.removeItem(at: $0) } }
        XCTAssertFalse(FileManager.default.fileExists(atPath: old.path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: recent.path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: latest.path))
    }
    func testSkinSharedToVimeItselfImportsAfterShareSheetDeletesItsCopy() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let router = Vime.AppRouter(store: Vime.KeyboardSkinStore(directory: directory.appendingPathComponent("skins")))
        var document = Vime.KeyboardSkinDocument(); document.name = "自分享 \(UUID().uuidString.prefix(8))"
        let shared = try Vime.KeyboardSkinShareItem(name: document.name, source: .document(document)).writeTemporaryFile()
        defer { try? FileManager.default.removeItem(at: shared.deletingLastPathComponent()) }
        // The share sheet's own copy under tmp is already gone when the URL arrives.
        let vanished = directory.appendingPathComponent(".com.apple.ShareSheet.Activity.X")
            .appendingPathComponent(shared.lastPathComponent)
        let ready = expectation(description: "Self-shared skin is previewed")
        let subscription = router.$sheet.compactMap { $0 }.sink {
            if case .importSkin(let previewed, _) = $0, previewed.name == document.name { ready.fulfill() }
        }
        router.openSkin(vanished)
        await fulfillment(of: [ready], timeout: 5)
        XCTAssertNil(router.error)
        XCTAssertTrue(FileManager.default.fileExists(atPath: shared.path), "The share item's file is left for the share sheet")
        withExtendedLifetime(subscription) {}
    }
    func testFailedImportDoesNotChangeSelectionAndQueuedFileWaitsForAcknowledgement() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = Vime.KeyboardSkinStore(directory: directory.appendingPathComponent("skins"))
        let router = Vime.AppRouter(store: store)
        let preferences = VimeCore.KeyboardPreferences(), previous = preferences.snapshot
        let bad = directory.appendingPathComponent("bad.vimeskin"), good = directory.appendingPathComponent("good.vimeskin")
        try Data("invalid skin".utf8).write(to: bad)
        var document = Vime.KeyboardSkinDocument(); document.name = "排队导入"
        try document.encoded().write(to: good)
        let failed = expectation(description: "Malformed external file fails")
        let errorSubscription = router.$error.compactMap { $0 }.first().sink { _ in failed.fulfill() }
        router.beginFilePicker(); router.openSkin(good)
        XCTAssertFalse(router.importing)
        // Finish the picker with a bad file first; its own selected file is appended
        // after the external file, so acknowledge any errors before proceeding.
        router.finishFilePicker(.failure(NSError(domain: NSCocoaErrorDomain, code: NSFileReadCorruptFileError)))
        XCTAssertNotNil(router.error)
        XCTAssertTrue(store.summaries().isEmpty)
        // Use a second router to test failure from actual file decoding.
        let decoderRouter = Vime.AppRouter(store: store)
        let decodeFailed = expectation(description: "Invalid data reaches decoder error")
        let decoderSubscription = decoderRouter.$error.compactMap { $0 }.first().sink { _ in decodeFailed.fulfill() }
        decoderRouter.openSkin(bad); decoderRouter.openSkin(good)
        await fulfillment(of: [failed, decodeFailed], timeout: 5)
        XCTAssertTrue(store.summaries().isEmpty)
        XCTAssertEqual(preferences.snapshot, previous)
        let ready = expectation(description: "Valid file opens after acknowledging error")
        let sheetSubscription = decoderRouter.$sheet.compactMap { $0 }.first().sink { _ in ready.fulfill() }
        decoderRouter.acknowledgeError()
        await fulfillment(of: [ready], timeout: 5)
        guard case .importSkin(let queued, _) = decoderRouter.sheet else { return XCTFail("Queued file was not previewed") }
        XCTAssertEqual(queued.name, "排队导入")
        XCTAssertTrue(store.summaries().isEmpty)
        XCTAssertEqual(preferences.snapshot, previous)
        withExtendedLifetime((errorSubscription, decoderSubscription, sheetSubscription)) {}
    }
    func testFullNoticesSplitIntoSectionsThatGiveTheTextBack() throws {
        let url = try XCTUnwrap(Bundle.main.url(forResource: "ThirdPartyNotices", withExtension: "txt"))
        let text = try String(contentsOf: url, encoding: .utf8)
        let sections = Vime.FullLicenseNoticesView.sections(of: text)
        XCTAssertEqual(sections.joined(separator: "\n\n"), text)
        XCTAssertGreaterThan(sections.count, 50)
        XCTAssertEqual(Vime.FullLicenseNoticesView.sections(of: "a\n\n\n\nb", size: 1).joined(separator: "\n\n"), "a\n\n\n\nb")
        XCTAssertEqual(Vime.FullLicenseNoticesView.sections(of: "a\n\nb\nc", size: 10), ["a\n\nb\nc"])
    }
    func testEveryLicenseComponentIsLocalized() throws {
        // The manifest's Chinese text is looked up at run time, so a new
        // component without catalog entries shows Chinese in every language.
        let catalog = try Vime.LicenseCatalog()
        for language in ["en", "ja", "ko", "zh-Hant"] {
            let path = try XCTUnwrap(Bundle.main.path(forResource: language, ofType: "lproj"))
            let bundle = try XCTUnwrap(Bundle(path: path))
            for component in catalog.components {
                for text in [component.use, component.modified, component.category] where !text.isEmpty {
                    let localized = bundle.localizedString(forKey: text, value: "\u{1}", table: nil)
                    XCTAssertNotEqual(localized, "\u{1}", "\(component.id) lacks \(language): \(text)")
                }
            }
        }
    }
    func testBundledComponentNoticesCoverOriginalBytesAndPolicyLoadsOffline() async throws {
        try skipSlowTestUnlessFullRun()
        let catalog = try Vime.LicenseCatalog()
        XCTAssertEqual(catalog.components.count, 46)
        let url = try XCTUnwrap(Bundle.main.url(forResource: "ThirdPartyNotices", withExtension: "txt"))
        let original = try String(contentsOf: url, encoding: .utf8)
        var sections: [(String.Index, String)] = []
        for component in catalog.components where component.id != "vime" {
            let notice = try catalog.notice(for: component)
            let range = try XCTUnwrap(original.range(of: notice), "Missing original notice for \(component.name)")
            sections.append((range.lowerBound, notice))
        }
        XCTAssertEqual(sections.sorted { $0.0 < $1.0 }.map(\.1).joined(), original)
        let own = try XCTUnwrap(catalog.components.first { $0.id == "vime" })
        let ownNotice = try catalog.notice(for: own)
        XCTAssertTrue(ownNotice.contains("GNU GENERAL PUBLIC LICENSE") && ownNotice.contains("Version 3, 29 June 2007"))
        XCTAssertTrue(ownNotice.contains("Additional permission under GNU GPL version 3 section 7"))
        let policy = try Vime.PrivacyPolicy.load()
        XCTAssertFalse(policy.introduction.isEmpty)
        XCTAssertEqual(policy.effective, policy.updated)
        XCTAssertTrue(policy.sections.contains { $0.title.contains("系统权限") })
        let paragraphs = policy.sections.flatMap(\.paragraphs).map(\.text)
        XCTAssertTrue(policy.highlights.contains { $0.contains("不包含任何联网代码") })
        let clipboardPolicy = try XCTUnwrap(paragraphs.first { $0.contains("剪贴板（默认关闭）") })
        XCTAssertTrue(clipboardPolicy.contains("不纳入系统备份"))
        XCTAssertTrue(clipboardPolicy.contains("最近 24 小时"))
        XCTAssertTrue(clipboardPolicy.contains("固定的条目最多 50 条"), "Pinned entries outlive the 24 hours and are disclosed")
        XCTAssertTrue(paragraphs.contains { $0.contains("删除词典条目也不会同时删除已有学习记录") })
        XCTAssertTrue(paragraphs.contains { $0.contains("键盘状态") }, "The status record shown in Settings is disclosed")
        XCTAssertTrue(paragraphs.contains { $0.contains("清空全部学习记录") }, "The in-app learning reset is the documented deletion path")
        let licenseComponent = try XCTUnwrap(catalog.components.first { $0.id == "azookey" })
        for (name, page) in [("试打-未检测", AnyView(Vime.KeyboardHomeView(keyboardReady: false))),
                             ("试打", AnyView(Vime.KeyboardHomeView(keyboardReady: true))),
                             ("试打-大字", AnyView(Vime.KeyboardHomeView(keyboardReady: false).environment(\.dynamicTypeSize, .accessibility1))),
                             ("试打-深色", AnyView(Vime.KeyboardHomeView(keyboardReady: true).environment(\.colorScheme, .dark))),
                             ("试打-等待完全访问", AnyView(Vime.KeyboardHomeView(progress: .init(added: true, fullAccess: false)))),
                             ("设置-未检测", AnyView(Vime.KeyboardSettingsView(summary: Self.settingsSummary(status: nil)))),
                             ("设置-等待完全访问", AnyView(Vime.KeyboardSettingsView(summary: Self.settingsSummary(status: nil, added: true)))),
                             ("设置-运行正常", AnyView(Vime.KeyboardSettingsView(summary: Self.settingsSummary(status: Self.reportedStatus),
                                 counts: .init(dictionary: 34_512, learned: 312)))),
                             ("设置-运行正常-深色", AnyView(Vime.KeyboardSettingsView(summary: Self.settingsSummary(status: Self.reportedStatus),
                                 counts: .init(dictionary: 34_512, learned: 312)).environment(\.colorScheme, .dark))),
                             ("设置-运行正常-大字", AnyView(Vime.KeyboardSettingsView(summary: Self.settingsSummary(status: Self.reportedStatus),
                                 counts: .init(dictionary: 34_512, learned: 312)).environment(\.dynamicTypeSize, .accessibility1))),
                             ("定制", AnyView(Vime.KeyboardSkinsView().environmentObject(Vime.AppRouter()))),
                             ("定制-大字", AnyView(Vime.KeyboardSkinsView().environmentObject(Vime.AppRouter()).environment(\.dynamicTypeSize, .accessibility1))),
                             ("定制-深色", AnyView(Vime.KeyboardSkinsView().environmentObject(Vime.AppRouter()).environment(\.colorScheme, .dark))),
                             ("更多自定义选项", AnyView(Vime.KeyboardMoreOptionsView())),
                             ("转换与联想", AnyView(Vime.KeyboardInputSettingsView())),
                             ("个性化统计", AnyView(Vime.PersonalizationStatsView())),
                             ("学习与隐私", AnyView(Vime.KeyboardDataPrivacyView())),
                             ("学习与隐私-大字", AnyView(Vime.KeyboardDataPrivacyView().environment(\.dynamicTypeSize, .accessibility1))),
                             ("剪贴板设置", AnyView(Vime.KeyboardClipboardSettingsView())),
                             ("剪贴板设置-大字", AnyView(Vime.KeyboardClipboardSettingsView().environment(\.dynamicTypeSize, .accessibility1))),
                             ("剪贴板设置-深色", AnyView(Vime.KeyboardClipboardSettingsView().environment(\.colorScheme, .dark))),
                             ("剪贴板固定条目", AnyView(Vime.KeyboardClipboardPinsView())),
                             ("启用键盘", AnyView(Vime.KeyboardSetupGuide())),
                             ("关于", AnyView(Vime.AboutVimeView())),
                             ("关于-大字", AnyView(Vime.AboutVimeView().environment(\.dynamicTypeSize, .accessibility1))),
                             ("许可详情", AnyView(Vime.LicenseDetailView(component: licenseComponent))),
                             ("词库-日语", AnyView(Vime.JapaneseWordLibraryPage().navigationTitle("词库"))),
                             ("词库-中文", AnyView(Vime.ChineseWordLibraryPage().navigationTitle("词库"))),
                             ("词库-中文-大字", AnyView(Vime.ChineseWordLibraryPage().environment(\.dynamicTypeSize, .accessibility1))),
                             ("词库-韩语", AnyView(Vime.KoreanWordLibraryPage().navigationTitle("词库"))),
                             ("输入法", AnyView(Vime.KeyboardInputMethodsView())),
                             ("手感与布局", AnyView(Vime.KeyboardFeedbackSettingsView().environmentObject(Vime.AppRouter()))),
                             ("手感与布局-大字", AnyView(Vime.KeyboardFeedbackSettingsView().environmentObject(Vime.AppRouter()).environment(\.dynamicTypeSize, .accessibility1))),
                             ("符号与括号", AnyView(Vime.KeyboardNumberSymbolsView())),
                             ("符号与括号-大字", AnyView(Vime.KeyboardNumberSymbolsView().environment(\.dynamicTypeSize, .accessibility1))),
                             ("隐私政策", AnyView(Vime.PrivacyPolicyView()))] {
            let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 390, height: 844))
            let controller = UIHostingController(rootView: NavigationStack { page })
            window.rootViewController = controller; window.isHidden = false
            defer { window.isHidden = true }
            controller.view.frame = window.bounds
            controller.view.setNeedsLayout(); controller.view.layoutIfNeeded()
            try await Task.sleep(for: .milliseconds(200))
            let image = UIGraphicsImageRenderer(bounds: window.bounds).image { window.layer.render(in: $0.cgContext) }
            let attachment = XCTAttachment(image: image)
            attachment.name = name; attachment.lifetime = .keepAlways; add(attachment)
        }
    }
}

extension AppPresentationTests {
    func testLongSkinNamesSurviveReopeningAndDuplicateLookup() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = Vime.KeyboardSkinStore(directory: directory)
        var last = Vime.KeyboardSkinDocument()
        for i in 1...30 {
            var skin = Vime.KeyboardSkinDocument()
            skin.name = String(repeating: "👨‍👩‍👧‍👦", count: 58) + String(i)
            skin.palette.key = String(format: "#%06x", i)
            try store.save(skin)
            last = skin
        }
        let reopened = Vime.KeyboardSkinStore(directory: directory)
        XCTAssertEqual(reopened.summaries().count, 30)
        let hash = try XCTUnwrap(last.contentHash)
        XCTAssertEqual(Vime.KeyboardSkinStore.skin(matching: hash, in: directory)?.id, last.id)
        XCTAssertThrowsError(try reopened.save(Vime.KeyboardSkinDocument()))
    }

    func testUnreadableSkinIndexIsNeverReplacedWithAnEmptyList() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = Vime.KeyboardSkinStore(directory: directory)
        let saved = Vime.KeyboardSkinDocument()
        try store.save(saved)
        let index = directory.appendingPathComponent("index.json")
        let broken = Data("incomplete".utf8)
        try broken.write(to: index)
        XCTAssertThrowsError(try store.save(Vime.KeyboardSkinDocument()))
        XCTAssertThrowsError(try store.remove(saved.id))
        XCTAssertEqual(try Data(contentsOf: index), broken)
        XCTAssertEqual(try store.load(saved.id).id, saved.id)
    }
}

extension AppPresentationTests {
    func testCustomKeyboardDuplicateSuffixSurvivesNormalization() throws {
        let long = String(repeating: "春", count: VimeCore.KeyboardCustomKeyboard.maximumNameLength)
        var keyboards = [VimeCore.KeyboardCustomKeyboard.blank(name: long)]
        for number in 2...4 {
            let next = Vime.KeyboardCustomKeyboardsView.uniqueName(long, among: keyboards)
            let stored = try XCTUnwrap(VimeCore.KeyboardCustomKeyboard.blank(name: next).normalized)
            XCTAssertEqual(stored.name, next)
            XCTAssertTrue(stored.name.hasSuffix(" \(number)"))
            keyboards.append(stored)
        }
    }

    func testSharedFileNameKeepsWholeCharactersWithinByteLimit() throws {
        let cluster = "a" + String(repeating: "\u{301}", count: 10)
        let original = String(repeating: cluster, count: 60)
        let stem = Vime.KeyboardSkinShareItem.fileName(original)
        XCTAssertFalse(stem.isEmpty)
        XCTAssertTrue(original.hasPrefix(stem))
        XCTAssertLessThanOrEqual(stem.utf8.count, 240)
        let url = try Vime.KeyboardSkinShareItem(name: original, source: .document(.init())).writeTemporaryFile()
        defer { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }
        XCTAssertEqual(url.pathExtension, "vimeskin")
    }

    func testSelfSharedKeyboardUsesRecentExportAndExpiresOldCopies() throws {
        let item = Vime.KeyboardCustomKeyboardShareItem(keyboard: .blank(name: UUID().uuidString.prefix(12).description))
        let file = try item.writeTemporaryFile()
        let parent = file.deletingLastPathComponent()
        defer { try? FileManager.default.removeItem(at: parent) }
        let missing = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
            .appendingPathComponent(file.lastPathComponent)
        let located = try XCTUnwrap(Vime.AppRouter.selfSharedSource(missing))
        XCTAssertEqual(located.resolvingSymlinksInPath(), file.resolvingSymlinksInPath())
        for url in [file, parent] {
            try FileManager.default.setAttributes([.modificationDate: Date(timeIntervalSinceNow: -3600)], ofItemAtPath: url.path)
        }
        XCTAssertNil(Vime.AppRouter.selfSharedSource(missing))
        let recent = try item.writeTemporaryFile()
        defer { try? FileManager.default.removeItem(at: recent.deletingLastPathComponent()) }
        XCTAssertFalse(FileManager.default.fileExists(atPath: parent.path))
        XCTAssertEqual(try VimeCore.KeyboardCustomKeyboard.readImportFile(recent).name, item.keyboard.name)
    }

    func testKeyboardImportRetainsOriginalByteBoundary() throws {
        let file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: file) }
        var data = try XCTUnwrap(VimeCore.KeyboardCustomKeyboard.blank().fileData())
        data.append(Data(repeating: 32, count: 999_999 - data.count))
        try data.write(to: file)
        XCTAssertNoThrow(try VimeCore.KeyboardCustomKeyboard.readImportFile(file))
        data.append(32)
        try data.write(to: file)
        XCTAssertThrowsError(try VimeCore.KeyboardCustomKeyboard.readImportFile(file))
    }
}

extension AppPresentationTests {
    func testOversizedKeyboardWaitsForDraftAndUsesKeyboardNotice() throws {
        let file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
            .appendingPathExtension("vimekeyboard")
        defer { try? FileManager.default.removeItem(at: file) }
        try Data(repeating: 32, count: 1_000_000).write(to: file)
        let router = Vime.AppRouter()
        router.present(.height)
        router.openURL(file)
        router.openURL(file)
        XCTAssertNil(router.keyboardImportMessage)
        XCTAssertNil(router.error)
        router.sheet = nil
        router.sheetDismissed()
        XCTAssertNotNil(router.keyboardImportMessage)
        router.acknowledgeKeyboardImport()
        XCTAssertNotNil(router.keyboardImportMessage)
        router.acknowledgeKeyboardImport()
        XCTAssertNil(router.keyboardImportMessage)
        XCTAssertNil(router.error)
    }
}

extension AppPresentationTests {
    func testWordEditorRejectsStaleValuesButRetainsOtherChanges() throws {
        let original = VimeCore.ChineseUserPhrase(pinyin: "cha", text: "茶")
        let draft = VimeCore.ChineseUserPhrase(id: original.id, pinyin: "lv cha", text: "绿茶")
        let external = VimeCore.ChineseUserPhrase(id: original.id, pinyin: "hong cha", text: "红茶")
        let other = VimeCore.ChineseUserPhrase(pinyin: "shui", text: "水")
        XCTAssertThrowsError(try Vime.WordLibraryEdit.saving(draft, original: original, in: []))
        XCTAssertThrowsError(try Vime.WordLibraryEdit.saving(draft, original: original, in: [external]))
        XCTAssertEqual(try Vime.WordLibraryEdit.saving(draft, original: original, in: [original, other]), [draft, other])
        XCTAssertEqual(try Vime.WordLibraryEdit.saving(other, original: nil, in: [original]), [original, other])
    }

    func testDeletionCannotRemoveAnEntryEditedElsewhere() throws {
        let original = VimeCore.JapaneseUserDictionaryEntry(reading: "チャ", surface: "茶")
        var updated = original
        updated.kind = .shortcut
        let other = VimeCore.JapaneseUserDictionaryEntry(reading: "ミズ", surface: "水")
        XCTAssertThrowsError(try Vime.WordLibraryEdit.removing([original], from: [updated, other]))
        XCTAssertEqual(try Vime.WordLibraryEdit.removing([original], from: [original, other]), [other])
    }
}

extension AppPresentationTests {
    func testWordCountsRetainEachAvailableLanguage() {
        XCTAssertEqual(Vime.KeyboardSettingsCounts.total(nil, 8, 2), 10)
        XCTAssertEqual(Vime.KeyboardSettingsCounts.total(nil, nil, 4), 4)
        XCTAssertEqual(Vime.KeyboardSettingsCounts.total(0, nil, nil), 0)
        XCTAssertNil(Vime.KeyboardSettingsCounts.total(nil, nil, nil))
    }

    func testResetMessagesDistinguishWhichLanguageStillHasWork() {
        typealias Privacy = Vime.KeyboardDataPrivacyView
        let messages = [
            Privacy.resetMessage(request: "", japanese: "", chinese: ""),
            Privacy.resetMessage(request: "new", japanese: "old", chinese: "old"),
            Privacy.resetMessage(request: "new", japanese: "new", chinese: "old"),
            Privacy.resetMessage(request: "new", japanese: "old", chinese: "new"),
            Privacy.resetMessage(request: "new", japanese: "new", chinese: "new")
        ]
        XCTAssertEqual(Set(messages).count, 5)
    }
}

extension AppPresentationTests {
    func testSkinImportRecognizesCaseVariantsOfTheSameFile() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = Vime.KeyboardSkinStore(directory: directory)
        let router = Vime.AppRouter(store: store)
        var skin = Vime.KeyboardSkinDocument()
        skin.id = "ABCDEF00-BBBB-CCCC-DDDD-123456789012"
        try store.save(skin)
        var incoming = skin
        incoming.id = skin.id.lowercased()
        incoming.name = "Coffee"
        incoming.style.cornerRadius = 9
        XCTAssertTrue(router.hasSkin(incoming.id))
        XCTAssertThrowsError(try store.save(incoming))
        XCTAssertEqual(try store.load(skin.id), skin)
        try router.addImported(incoming, keepingBoth: false, select: false)
        XCTAssertEqual(store.summaries().map(\.id), [skin.id])
        XCTAssertEqual(try store.load(skin.id).name, incoming.name)
        try router.addImported(incoming, keepingBoth: true, select: false)
        XCTAssertEqual(store.summaries().count, 2)
        try store.remove(incoming.id)
        XCTAssertEqual(store.summaries().count, 1)
        XCTAssertNoThrow(try store.load(XCTUnwrap(store.summaries().first).id))
    }

    func testMissingSkinCanBeImportedAgainDespiteCachedHash() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = Vime.KeyboardSkinStore(directory: directory)
        let skin = Vime.KeyboardSkinDocument()
        try store.save(skin)
        let file = try XCTUnwrap(store.file(skin.id))
        let hash = try XCTUnwrap(skin.contentHash)
        try FileManager.default.removeItem(at: file)
        XCTAssertNil(Vime.KeyboardSkinStore.skin(matching: hash, in: directory))
        try Data("incomplete".utf8).write(to: file)
        XCTAssertNil(Vime.KeyboardSkinStore.skin(matching: hash, in: directory))
    }
}
