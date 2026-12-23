import VimeCore
import SwiftUI

/// Row on the 更多自定义选项 page leading to the key layout editor.
struct KeyboardKeyLayoutRow: View {
    @State private var customized = false
    var body: some View {
        NavigationLink { KeyboardKeyLayoutView() } label: {
            HStack(spacing: 10) {
                Image(systemName: "keyboard").font(.body.weight(.semibold)).foregroundStyle(.blue)
                    .appListIcon(width: 20)
                Text("键位").foregroundStyle(.primary)
                Spacer(minLength: 8)
                (customized ? Text("已自定义") : Text("标准")).foregroundStyle(.secondary).lineLimit(1)
                Image(systemName: "chevron.right").font(.caption.weight(.semibold)).foregroundStyle(.tertiary)
                    .accessibilityHidden(true)
            }
            .padding(.horizontal, 14).frame(minHeight: 48)
            .background(Color(uiColor: .tertiarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 14))
            .contentShape(RoundedRectangle(cornerRadius: 14))
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier("vime.skin.keys")
        .onAppear { customized = !KeyboardPreferences().keyLayout.isDefault }
    }
}

/// Swipe-up symbols of the letter keys and the bottom row of the phone's full keyboard.
struct KeyboardKeyLayoutView: View {
    private let preferences: KeyboardPreferences
    @State private var layout: KeyboardKeyLayout
    @State private var editingLetter: String?
    @State private var draft = ""
    @State private var addingSymbolKey = false
    @State private var confirmingReset = false
    @Environment(\.scenePhase) private var scenePhase

    init(preferences: KeyboardPreferences = KeyboardPreferences()) {
        self.preferences = preferences
        _layout = State(initialValue: preferences.keyLayout)
    }

    private static let rows = ["qwertyuiop", "asdfghjkl", "zxcvbnm"].map { Array($0).map(String.init) }

    var body: some View {
        List {
            Section {
                VStack(spacing: 8) {
                    ForEach(Self.rows, id: \.self) { row in
                        HStack(spacing: 5) {
                            ForEach(row, id: \.self) { letter in letterButton(letter) }
                        }
                    }
                }
                .padding(.vertical, 6)
                .listRowInsets(EdgeInsets(top: 8, leading: 8, bottom: 8, trailing: 8))
            } header: { Text("上滑符号") } footer: {
                Text("点按字母修改上滑输入的符号，留空则不上滑。中文和日文会按标点设置换成全角。")
            }
            Section {
                Button("添加符号键", systemImage: "plus") { draft = ""; addingSymbolKey = true }
                    .disabled(symbolKeyCount >= KeyboardKeyLayout.maximumSymbolKeys)
                    .accessibilityIdentifier("vime.keys.addSymbol")
                ForEach(KeyboardKeyLayout.BottomKey.optionalStandard, id: \.self) { key in
                    Toggle(key.title, isOn: binding(for: key))
                        .accessibilityIdentifier("vime.keys.toggle." + key.identifier)
                }
            }
            Section {
                ForEach(layout.bottomRow, id: \.self) { key in
                    Label(key.title, systemImage: key.systemImage)
                        .accessibilityIdentifier("vime.keys.bottom." + key.identifier)
                        .deleteDisabled(key.isRequired)
                }
                .onMove { layout.bottomRow.move(fromOffsets: $0, toOffset: $1) }
                .onDelete { offsets in
                    layout.bottomRow = layout.bottomRow.enumerated()
                        .filter { !offsets.contains($0.offset) || $0.element.isRequired }.map(\.element)
                }
            } header: { Text("底行") } footer: {
                Text("拖动调整顺序。123 总在最左，换行总在最右；空格和语言切换键不能移除，最多添加 2 个符号键。")
            }
            Section {
                Button("恢复默认", role: .destructive) { confirmingReset = true }
                    .disabled(layout.isDefault)
                    .accessibilityIdentifier("vime.keys.reset")
            } footer: {
                Text("只影响 iPhone 的全键盘，修改后重新打开键盘即可生效。")
            }
        }
        .environment(\.editMode, .constant(.active))
        .navigationTitle("键位").navigationBarTitleDisplayMode(.inline)
        .listStyle(.insetGrouped)
        .appReadableList()
        .onChange(of: layout) { _, value in
            let normalized = value.normalized
            preferences.keyLayout = normalized
            if normalized != value { layout = normalized }
        }
        .onChange(of: scenePhase) { _, phase in
            if phase == .active { layout = preferences.keyLayout }
        }
        .alert("上滑符号", isPresented: editingBinding) {
            TextField("留空则不上滑", text: $draft).textInputAutocapitalization(.never).autocorrectionDisabled()
                .accessibilityIdentifier("vime.keys.symbolText")
            Button("取消", role: .cancel) { }
            if let letter = editingLetter, KeyboardKeyLayout.defaultSwipeSymbols[letter] != layout.swipeSymbol(for: letter) {
                Button("恢复默认") { layout.swipeSymbols[letter] = nil }
            }
            Button("完成") { saveSwipeSymbol() }.disabled(!draftIsValid)
        } message: {
            Text("字母 \(editingLetter?.uppercased() ?? "")：最多 4 个字符。")
        }
        .alert("添加符号键", isPresented: $addingSymbolKey) {
            TextField("例如：。、@、.com", text: $draft).textInputAutocapitalization(.never).autocorrectionDisabled()
                .accessibilityIdentifier("vime.keys.symbolKeyText")
            Button("取消", role: .cancel) { }
            Button("添加") { addSymbolKey() }.disabled(newSymbolKey == nil)
        } message: { Text("输入 1–4 个字符，加在空格左边。") }
        .confirmationDialog("恢复默认的上滑符号和底行？", isPresented: $confirmingReset, titleVisibility: .visible) {
            Button("恢复默认", role: .destructive) { layout = KeyboardKeyLayout() }
        }
    }

    private func letterButton(_ letter: String) -> some View {
        let symbol = layout.swipeSymbol(for: letter)
        let changed = layout.swipeSymbols[letter] != nil
        return Button {
            draft = symbol ?? ""
            editingLetter = letter
        } label: {
            VStack(spacing: 1) {
                Text(symbol ?? " ").font(.caption2).foregroundStyle(changed ? Color.vimeBlue : .secondary)
                    .lineLimit(1).minimumScaleFactor(0.5)
                Text(letter.uppercased()).font(.body.weight(.medium)).foregroundStyle(.primary)
            }
            // Ten to a row, about 30 points each: a letter at accessibility sizes was cut to "…".
            .dynamicTypeSize(...DynamicTypeSize.xxxLarge)
            .frame(maxWidth: .infinity, minHeight: 44)
            .background(Color(uiColor: .tertiarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 6))
            .overlay {
                if changed { RoundedRectangle(cornerRadius: 6).stroke(Color.vimeBlue.opacity(0.6), lineWidth: 1) }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(Text("字母 \(letter.uppercased())"))
        .accessibilityValue(symbol.map { Text($0) } ?? Text("不上滑"))
        .accessibilityIdentifier("vime.keys.letter." + letter)
    }

    private var editingBinding: Binding<Bool> {
        Binding(get: { editingLetter != nil }, set: { if !$0 { editingLetter = nil } })
    }

    private var draftIsValid: Bool {
        let text = draft.trimmingCharacters(in: .whitespacesAndNewlines)
        return text.isEmpty || KeyboardKeyLayout.isValidSymbol(text)
    }

    private func saveSwipeSymbol() {
        guard let letter = editingLetter else { return }
        layout.swipeSymbols[letter] = draft.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private var symbolKeyCount: Int {
        layout.bottomRow.filter { if case .symbol = $0 { true } else { false } }.count
    }

    private var newSymbolKey: KeyboardKeyLayout.BottomKey? {
        let text = draft.trimmingCharacters(in: .whitespacesAndNewlines)
        let key = KeyboardKeyLayout.BottomKey.symbol(text)
        guard KeyboardKeyLayout.isValidSymbol(text), !layout.bottomRow.contains(key),
              symbolKeyCount < KeyboardKeyLayout.maximumSymbolKeys else { return nil }
        return key
    }

    private func addSymbolKey() {
        guard let key = newSymbolKey else { return }
        let index = layout.bottomRow.firstIndex(of: .space) ?? layout.bottomRow.endIndex
        layout.bottomRow.insert(key, at: index)
    }

    /// Turning a standard key back on puts it where the default row has it.
    private func binding(for key: KeyboardKeyLayout.BottomKey) -> Binding<Bool> {
        Binding(get: { layout.bottomRow.contains(key) }, set: { on in
            if on {
                guard !layout.bottomRow.contains(key) else { return }
                let index = key == .emoji ? 0 : (layout.bottomRow.firstIndex(of: .space) ?? layout.bottomRow.endIndex)
                layout.bottomRow.insert(key, at: index)
            } else {
                layout.bottomRow.removeAll { $0 == key }
            }
        })
    }
}

private extension KeyboardKeyLayout.BottomKey {
    static let optionalStandard: [Self] = [.emoji, .punctuation]

    var title: String {
        switch self {
        case .emoji: String(localized: "表情键")
        case .punctuation: String(localized: "逗号键（上滑句号）")
        case .space: String(localized: "空格")
        case .language: String(localized: "语言切换键")
        case .symbol(let text): String(localized: "符号键「\(text)」")
        }
    }

    var systemImage: String {
        switch self {
        case .emoji: "face.smiling"
        case .punctuation: "comma"
        case .space: "space"
        case .language: "globe"
        case .symbol: "character.cursor.ibeam"
        }
    }

    var identifier: String {
        switch self {
        case .emoji: "emoji"
        case .punctuation: "punctuation"
        case .space: "space"
        case .language: "language"
        case .symbol(let text): "symbol." + text
        }
    }
}
