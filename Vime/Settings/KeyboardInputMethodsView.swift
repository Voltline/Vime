import VimeCore
import SwiftUI

/// The input languages the keyboard offers and the one layout each types
/// with. Every language is listed once; one always stays on.
struct KeyboardInputMethodsView: View {
    enum Language: CaseIterable, Identifiable {
        case japanese, chinese, korean
        var id: Self { self }
        var title: LocalizedStringResource {
            switch self { case .japanese: "日语"; case .chinese: "中文"; case .korean: "韩语" }
        }
        /// The layouts it offers, for the line under its name.
        var layouts: String {
            switch self {
            case .japanese: [String(localized: "罗马字"), String(localized: "假名九宫格")].joined(separator: " · ")
            case .chinese: ChineseKeyboardLayout.available.map(\.title).joined(separator: " · ")
            case .korean: [String(localized: "两套式"), String(localized: "天地人")].joined(separator: " · ")
            }
        }
        var glyph: String {
            switch self { case .japanese: "あ"; case .chinese: "中"; case .korean: "한" }
        }
        var identifier: String { "vime.settings.inputMethod.\(self)" }
    }

    @AppStorage private var japanese: Bool
    @AppStorage private var chinese: Bool
    @AppStorage private var korean: Bool
    @AppStorage private var kanaLayout: Bool
    @AppStorage private var koreanTenKey: Bool
    @AppStorage private var chineseLayout: String
    @AppStorage private var shuangpinScheme: String
    @AppStorage private var taiwanTraditional: Bool
    @AppStorage private var inputLanguage: KeyboardInputLanguage
    private let chineseAvailable: Bool

    init(chineseAvailable: Bool = RimeEngine.bundledData != nil) {
        let prefs = KeyboardPreferences(), store = prefs.store
        _japanese = AppStorage(wrappedValue: true, "vime.japaneseInputEnabled", store: store)
        _chinese = AppStorage(wrappedValue: prefs.chineseInputEnabled, "vime.chineseInputEnabled", store: store)
        _korean = AppStorage(wrappedValue: prefs.koreanInputEnabled, "vime.koreanInputEnabled", store: store)
        _kanaLayout = AppStorage(wrappedValue: prefs.kanaLayout, "vime.kanaLayout", store: store)
        _koreanTenKey = AppStorage(wrappedValue: prefs.koreanTenKey, "vime.koreanTenKey", store: store)
        _chineseLayout = AppStorage(wrappedValue: prefs.chineseLayout.rawValue, "vime.chineseLayout", store: store)
        _shuangpinScheme = AppStorage(wrappedValue: prefs.shuangpinScheme.rawValue, "vime.shuangpinScheme", store: store)
        _taiwanTraditional = AppStorage(wrappedValue: prefs.taiwanTraditional, "vime.taiwanTraditional", store: store)
        _inputLanguage = AppStorage(wrappedValue: prefs.inputLanguage, "vime.inputLanguage", store: store)
        self.chineseAvailable = chineseAvailable
    }

    private var languages: [Language] { chineseAvailable ? Language.allCases : [.japanese, .korean] }
    /// As KeyboardPreferences reads them: Japanese is on whenever no other language is on.
    private var japaneseOn: Bool { japanese || (!chineseOn && !korean) }
    private var chineseOn: Bool { chinese && chineseAvailable }
    private var enabledCount: Int { languages.filter(isOn).count }

    private func isOn(_ language: Language) -> Bool {
        switch language {
        case .japanese: japaneseOn
        case .chinese: chineseOn
        case .korean: korean
        }
    }

    /// The language the keyboard opens in, as KeyboardPreferences reads it:
    /// the stored one while it is on, else the first language on. The stored
    /// value outlives turning its language off, and as a picker selection it
    /// would match no row.
    private var openingLanguage: Binding<KeyboardInputLanguage> {
        Binding(get: {
            let on: [KeyboardInputLanguage] = [japaneseOn ? .japanese : nil, chineseOn ? .chinese : nil, korean ? .korean : nil].compactMap { $0 }
            return Self.opening(inputLanguage, on: on)
        }, set: { inputLanguage = $0 })
    }
    static func opening(_ stored: KeyboardInputLanguage, on: [KeyboardInputLanguage]) -> KeyboardInputLanguage {
        on.contains(stored) ? stored : on.first ?? .japanese
    }

    /// The last language on cannot be turned off.
    private func canToggle(_ language: Language) -> Bool { !isOn(language) || enabledCount > 1 }

    private func toggle(_ language: Language) {
        guard canToggle(language) else { return }
        switch language {
        case .japanese: japanese = !japaneseOn
        case .chinese:
            if chineseOn {
                if !korean { japanese = true }
                chinese = false
            } else {
                chinese = true
            }
        case .korean:
            if korean {
                if !chineseOn { japanese = true }
                korean = false
            } else {
                korean = true
            }
        }
    }

    private func chooseChineseLayout(_ layout: ChineseKeyboardLayout) { chineseLayout = layout.rawValue }

    /// Layouts whose traditional output follows the 繁体样式 setting.
    static func hasTraditionalStyle(_ layout: ChineseKeyboardLayout) -> Bool {
        switch layout {
        case .fullPinyin, .nineKey, .shuangpin, .wubi: true
        case .bopomofo, .cangjie, .quick, .jyutping: false
        }
    }

    var body: some View {
        Form {
            Section {
                ForEach(languages) { language in
                    Button { toggle(language) } label: {
                        row(glyph: language.glyph, title: Text(language.title), detail: language.layouts, selected: isOn(language))
                    }
                    .disabled(!canToggle(language))
                    .accessibilityIdentifier(language.identifier)
                    .accessibilityAddTraits(isOn(language) ? .isSelected : [])
                }
            } header: {
                Text("语言")
            } footer: {
                Text("至少保留一种语言；切换后，下次打开键盘时生效")
            }
            if japaneseOn {
                Section {
                    layoutRow(title: String(localized: "罗马字"), detail: String(localized: "用字母拼写假名"),
                              selected: !kanaLayout, identifier: "vime.settings.japaneseLayout.romaji") { kanaLayout = false }
                    layoutRow(title: String(localized: "假名九宫格"), detail: String(localized: "点按输入あ段，上下左右滑动输入其他段"),
                              selected: kanaLayout, identifier: "vime.settings.japaneseLayout.kana") { kanaLayout = true }
                } header: { Text("日语键盘") }
            }
            if chineseOn {
                Section {
                    ForEach(ChineseKeyboardLayout.available, id: \.self) { layout in
                        layoutRow(title: layout.title, detail: layout.detail, selected: chineseLayout == layout.rawValue,
                                  identifier: "vime.settings.chineseLayout.\(layout.rawValue)") { chooseChineseLayout(layout) }
                    }
                    if chineseLayout == ChineseKeyboardLayout.shuangpin.rawValue {
                        Picker(selection: $shuangpinScheme) {
                            Text("小鹤双拼").tag(ShuangpinScheme.flypy.rawValue)
                            Text("自然码").tag(ShuangpinScheme.ziranma.rawValue)
                            Text("微软双拼").tag(ShuangpinScheme.mspy.rawValue)
                            Text("搜狗双拼").tag(ShuangpinScheme.sogou.rawValue)
                            Text("智能 ABC").tag(ShuangpinScheme.abc.rawValue)
                            Text("拼音加加").tag(ShuangpinScheme.pyjj.rawValue)
                        } label: { Text("双拼方案"); Text("键面标出各键的韵母") }
                        .accessibilityIdentifier("vime.settings.shuangpinScheme")
                    }
                    // 注音 is in Taiwan forms already; 仓颉, 速成 and 粤拼 keep their own.
                    if ChineseKeyboardLayout(rawValue: chineseLayout).map(Self.hasTraditionalStyle) ?? true {
                        Picker(selection: $taiwanTraditional) {
                            Text("标准").tag(false)
                            Text("台湾").tag(true)
                        } label: { Text("繁体样式"); Text("台湾样式连词语一起转换，如“软件”转为“軟體”") }
                        .accessibilityIdentifier("vime.settings.traditionalStyle")
                    }
                } header: { Text("中文键盘") }
            }
            if korean {
                Section {
                    layoutRow(title: String(localized: "两套式"), detail: String(localized: "辅音在左、元音在右的全键盘"),
                              selected: !koreanTenKey, identifier: "vime.settings.koreanLayout.twoSet") { koreanTenKey = false }
                    layoutRow(title: String(localized: "天地人"), detail: String(localized: "用ㅣ、ㆍ、ㅡ三笔拼出元音的十键键盘，连按辅音键切换"),
                              selected: koreanTenKey, identifier: "vime.settings.koreanLayout.tenKey") { koreanTenKey = true }
                } header: { Text("韩语键盘") }
            }
            if enabledCount >= 2 {
                Section {
                    Picker("输入语言", selection: openingLanguage) {
                        if japaneseOn { Text("日语").tag(KeyboardInputLanguage.japanese) }
                        if chineseOn { Text("中文").tag(KeyboardInputLanguage.chinese) }
                        if korean { Text("韩语").tag(KeyboardInputLanguage.korean) }
                    }.accessibilityIdentifier("vime.settings.inputLanguage")
                } footer: {
                    if enabledCount == 3 {
                        Text("打开键盘时使用的语言；在键盘上，向上斜滑语言键可在已启用的语言间切换")
                    } else {
                        Text("打开键盘时使用的语言；在键盘上，向上滑动语言键即可在已启用的语言之间切换")
                    }
                }
            }
        }
        .appReadableList()
        // A language's layout section opens and closes with it, and the 双拼 scheme row with 双拼.
        .animation(VimeDesign.Motion.settle, value: japaneseOn)
        .animation(VimeDesign.Motion.settle, value: chineseOn)
        .animation(VimeDesign.Motion.settle, value: korean)
        .animation(VimeDesign.Motion.settle, value: chineseLayout)
        .navigationTitle("输入法").navigationBarTitleDisplayMode(.inline)
    }

    private func layoutRow(title: String, detail: String, selected: Bool, identifier: String,
                           action: @escaping () -> Void) -> some View {
        Button(action: action) {
            row(glyph: nil, title: Text(title), detail: detail, selected: selected)
        }
        .accessibilityIdentifier(identifier)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }

    private func row(glyph: String?, title: Text, detail: String, selected: Bool) -> some View {
        HStack(spacing: 12) {
            if let glyph {
                Text(glyph)
                    .font(.body.weight(.semibold)).foregroundStyle(.tint)
                    .appListIcon(width: 28)
            }
            VStack(alignment: .leading, spacing: 2) {
                title.foregroundStyle(Color.primary)
                Text(detail).font(.footnote).foregroundStyle(Color.secondary)
            }
            Spacer(minLength: 8)
            if selected {
                Image(systemName: "checkmark").font(.body.weight(.semibold)).foregroundStyle(.tint)
                    .accessibilityHidden(true)
            }
        }
        .contentShape(Rectangle())
        .accessibilityElement(children: .combine)
    }
}

extension KeyboardSettingsSummary {
    /// The layout of each language on, for the home page tile.
    var inputMethodsDetail: String {
        var names: [String] = []
        if japanese { names.append(kanaLayout ? String(localized: "假名九宫格") : String(localized: "罗马字")) }
        if chinese { names.append(chineseLayout.title) }
        if korean { names.append(koreanTenKey ? String(localized: "天地人") : String(localized: "两套式")) }
        return names.joined(separator: " · ")
    }
}
