import UIKit

@main
final class App: UIResponder, UIApplicationDelegate {
    func application(_ application: UIApplication, configurationForConnecting session: UISceneSession,
                     options: UIScene.ConnectionOptions) -> UISceneConfiguration {
        let config = UISceneConfiguration(name: nil, sessionRole: session.role)
        config.delegateClass = Probe.self
        return config
    }
}

@MainActor
final class Probe: UIResponder, UIWindowSceneDelegate {
    var window: UIWindow?
    private let view = UITextView()
    private lazy var host = KeyboardHostConnection(
        setMarkedText: { [unowned self] in view.setMarkedText($0, selectedRange: $1) },
        unmarkText: { [unowned self] in view.unmarkText() },
        insertText: { [unowned self] in view.insertText($0) },
        deleteBackward: { [unowned self] in view.deleteBackward() }
    )

    struct Failure: Error { let reason: String }

    func scene(_ scene: UIScene, willConnectTo session: UISceneSession,
               options connectionOptions: UIScene.ConnectionOptions) {
        guard let scene = scene as? UIWindowScene else { return }
        let controller = UIViewController()
        controller.view = view
        view.autocorrectionType = .no
        view.spellCheckingType = .no
        view.inputView = UIView()
        let window = UIWindow(windowScene: scene)
        self.window = window
        window.rootViewController = controller
        window.makeKeyAndVisible()
        DispatchQueue.main.async {
            do {
                guard self.view.becomeFirstResponder() else { throw Failure(reason: "No text focus") }
                try self.run()
                print("NATIVE UIKIT PASSED")
                fflush(stdout)
                exit(0)
            } catch {
                print("NATIVE UIKIT FAILED \(error)")
                fflush(stdout)
                exit(1)
            }
        }
    }

    @discardableResult
    private func apply(_ frame: NativeFrame) throws -> NativeFrame {
        var edits = [KeyboardEdit]()
        for item in frame.edits {
            if let text = item.insert { edits.append(.insert(text)) }
            else if let n = item.delete { edits += Array(repeating: .deleteBackward, count: n) }
            else if item.return == true { edits.append(.returnKey) }
            else { throw Failure(reason: "Unexpected host edit") }
        }
        let preedit = KeyboardPreedit(text: frame.preedit, selectedRange: frame.selectedRange)
        guard let preedit else { throw Failure(reason: "Invalid UTF-16 selection") }
        host.apply(edits, preedit: frame.composing ? preedit : nil)
        guard frame.composing == (view.markedTextRange != nil) else {
            throw Failure(reason: "Unexpected marked range for \(frame.preedit)")
        }
        return frame
    }

    private func expect(_ text: String, _ offset: Int? = nil, line: UInt = #line) throws {
        guard view.text == text, view.selectedRange == NSRange(location: offset ?? text.utf16.count, length: 0)
        else { throw Failure(reason: "Line \(line) expected \(text), got \(view.text ?? "") at \(view.selectedRange)") }
    }

    private func run() throws {
        let engine = Bundle.main.bundleURL.appendingPathComponent("engine")
        let pack = engine.appendingPathComponent("native.vdict")
        let cache = FileManager.default.temporaryDirectory
        let store = cache.appendingPathComponent(UUID().uuidString + ".vusr")
        let s = try NativeSession(dictionary: pack, privateCache: cache, personalStore: store)
        func field(_ language: Int32, _ layout: Int32 = 0) throws {
            view.unmarkText()
            host.abandon()
            view.text = ""
            try apply(s.startInput())
            try apply(s.send("setMode", value: language, extra: layout))
        }
        @discardableResult
        func type(_ keys: String) throws -> NativeFrame {
            for key in keys { try apply(s.send("type", text: String(key))) }
            return try s.send("state")
        }
        func choose(_ text: String, _ frame: NativeFrame) throws {
            guard let index = frame.candidates.firstIndex(where: { $0.text == text }) else {
                throw Failure(reason: "Missing \(text) in \(frame.preedit)")
            }
            try apply(s.select(index, in: frame))
        }

        try field(0)
        try apply(s.send("insertLiteral", text: "𠮷"))
        try type("nihaoshijie")
        try expect("𠮷nihaoshijie")
        try apply(s.moveCaret(toPreeditOffset: 5))
        try expect("𠮷nihaoshijie", 7)
        try apply(s.send("backspace"))
        try expect("𠮷nihashijie", 6)
        let corrected = try type("i")
        try expect("𠮷nihaishijie", 7)
        try choose("你还", corrected)
        try expect("𠮷你还shijie")
        try apply(s.moveCaret(toPreeditOffset: 0))
        try expect("𠮷你还shijie", 4)
        try choose("世界", apply(s.moveCaret(toPreeditOffset: Int.max)))
        try expect("𠮷你还世界")
        print("Chinese composition and UTF-16 caret OK")

        try field(0, 1)
        try type("64426")
        try choose("你好", apply(s.send("chooseSyllable", text: "ni")))
        try expect("你好")
        try field(0, 2)
        try choose("你好", type("nihc"))
        try expect("你好")
        for (scheme, code) in [(NativeShuangpin.mspy, "nihk"), (.pyjj, "nihd"), (.flypy, "nihc")] {
            _ = try s.setShuangpin(scheme)
            try field(0, 2)
            try choose("你好", type(code))
            try expect("你好")
        }
        try field(1)
        try type("kanahenkann")
        try choose("仮名", apply(s.send("setRange", value: 4)))
        try expect("仮名へんかん")
        try choose("変換", s.send("state"))
        try expect("仮名変換")
        print("Chinese layouts and Japanese segmented commit OK")

        let tables = try FileManager.default.contentsOfDirectory(atPath: engine.path)
        if tables.contains("vime_radical.dict.yaml") {
            try field(0)
            try choose("你", type("urener"))
            try expect("你")
            print("Chinese component lookup OK")
        }
        if tables.contains("KatakanaEnglish.tsv") {
            try field(1)
            _ = try s.configure([.katakanaEnglish])
            try choose("コンピュータ", type("computer"))
            try expect("コンピュータ")
            print("Katakana English lookup OK")
        }
        if tables.contains("PinyinFalseFriends.tsv") {
            try field(1)
            _ = try s.configure([.pinyinLookup])
            let frame = try type("shouzhi")
            guard frame.candidates.contains(where: { $0.text == "手紙" && $0.note == "信件" }) else {
                throw Failure(reason: "Missing Japanese false friend note")
            }
            try choose("手紙", frame)
            try expect("手紙")
            print("Japanese false friend note OK")
        }
        _ = try s.configure([])

        try field(2)
        try type("ㅎㅏㄴㄱㅡㄹ")
        try expect("한글")
        try apply(s.send("backspace"))
        try expect("한그")
        try apply(s.send("toggleEnglish"))
        try type("hello")
        try expect("한그hello")
        for _ in 0..<32 {
            try field(0)
            try type("nihao")
            try choose("你好", apply(s.send("handleMemoryPressure")))
            try expect("你好")
        }
        try field(0)
        try apply(s.startInput(allowLearning: true))
        let displayed = try type("nihao")
        try s.freezeRanking(displayed)
        guard let index = displayed.candidates.firstIndex(where: { $0.text == "你好" }) else {
            throw Failure(reason: "Missing learning candidate")
        }
        let selection = try s.select(index, in: displayed)
        try apply(selection)
        try expect("你好")
        guard !FileManager.default.fileExists(atPath: store.path) else {
            throw Failure(reason: "Learned before editor confirmation")
        }
        try s.didApply(selection, accepted: true, eventID: 1)
        guard FileManager.default.fileExists(atPath: store.path) else {
            throw Failure(reason: "Learning was not persisted")
        }
        do {
            try s.didApply(selection, accepted: true, eventID: 2)
            throw Failure(reason: "Duplicate confirmation accepted")
        } catch NativeSession.Failure.stale {}
        try field(0)
        try apply(s.startInput(allowLearning: true))
        try type("nihao")
        let front = try apply(s.moveCaret(toPreeditOffset: 2))
        try choose("你", front)
        try expect("你hao")
        let rest = try s.send("state")
        guard rest.learningRevision == nil,
              let last = rest.candidates.firstIndex(where: { $0.text == "好" }) else {
            throw Failure(reason: "Unexpected feedback on an uncommitted prefix")
        }
        let whole = try apply(s.select(last, in: rest))
        try expect("你好")
        guard whole.learningRevision != nil else { throw Failure(reason: "Missing full phrase receipt") }
        try s.didApply(whole, accepted: true, eventID: 3)
        print("Segmented Chinese learning OK")
        print("Editor delivery before learning OK")
        print("Korean, English and repeated fields OK")
    }
}
