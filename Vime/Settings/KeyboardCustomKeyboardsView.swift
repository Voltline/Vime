import VimeCore
import SwiftUI
import UniformTypeIdentifiers

extension UTType {
    static let vimeKeyboard = UTType(exportedAs: "com.voltline.vime.keyboard", conformingTo: .json)
}

/// A custom keyboard handed to the share sheet as a .vimekeyboard file.
struct KeyboardCustomKeyboardShareItem: Transferable {
    let keyboard: KeyboardCustomKeyboard

    static var directory: URL {
        FileManager.default.temporaryDirectory.appendingPathComponent("SharedKeyboards", isDirectory: true)
    }

    static var transferRepresentation: some TransferRepresentation {
        FileRepresentation(exportedContentType: .vimeKeyboard) { item in
            SentTransferredFile(try item.writeTemporaryFile())
        }
    }

    func writeTemporaryFile() throws -> URL {
        KeyboardSkinShareItem.removeStaleFiles(in: Self.directory)
        guard let data = keyboard.fileData() else { throw CocoaError(.fileWriteUnknown) }
        let folder = Self.directory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let url = folder.appendingPathComponent(KeyboardSkinShareItem.fileName(keyboard.name))
            .appendingPathExtension(KeyboardCustomKeyboard.fileExtension)
        do {
            try data.write(to: url, options: .atomic)
            return url
        } catch {
            try? FileManager.default.removeItem(at: folder)
            throw error
        }
    }
}

/// Row on the 更多自定义选项 page leading to the custom keyboards.
struct KeyboardCustomKeyboardsRow: View {
    @State private var count = 0
    var body: some View {
        NavigationLink { KeyboardCustomKeyboardsView() } label: {
            HStack(spacing: 10) {
                Image(systemName: "keyboard.badge.ellipsis").font(.body.weight(.semibold)).foregroundStyle(.teal)
                    .appListIcon(width: 20)
                Text("自定义键盘").foregroundStyle(.primary)
                Spacer(minLength: 8)
                (count == 0 ? Text("未添加") : Text("\(count) 个")).foregroundStyle(.secondary).lineLimit(1)
                Image(systemName: "chevron.right").font(.caption.weight(.semibold)).foregroundStyle(.tertiary)
                    .accessibilityHidden(true)
            }
            .padding(.horizontal, 14).frame(minHeight: 48)
            .background(Color(uiColor: .tertiarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 14))
            .contentShape(RoundedRectangle(cornerRadius: 14))
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier("vime.customKeyboards")
        .onAppear { count = KeyboardPreferences().customKeyboards.keyboards.count }
    }
}

/// The user's keyboards: make, import, order and open them.
struct KeyboardCustomKeyboardsView: View {
    private let preferences: KeyboardPreferences
    @State private var all: KeyboardCustomKeyboards
    @State private var importing = false
    @State private var message: String?
    @Environment(\.scenePhase) private var scenePhase

    init(preferences: KeyboardPreferences = KeyboardPreferences()) {
        self.preferences = preferences
        _all = State(initialValue: preferences.customKeyboards)
    }

    private var full: Bool { all.keyboards.count >= KeyboardCustomKeyboards.maximumCount }

    var body: some View {
        List {
            Section {
                Menu {
                    Button("字母键盘副本", systemImage: "keyboard") { add(.qwerty()) }
                    Button("常用标点", systemImage: "textformat") { add(.blank()) }
                } label: {
                    Label("新建键盘", systemImage: "plus")
                }
                .disabled(full)
                .accessibilityIdentifier("vime.customKeyboards.new")
                Button("导入 .vimekeyboard 文件", systemImage: "square.and.arrow.down") { importing = true }
                    .disabled(full)
                    .accessibilityIdentifier("vime.customKeyboards.import")
            } footer: {
                Text("最多 \(KeyboardCustomKeyboards.maximumCount) 个。")
            }
            if !all.keyboards.isEmpty {
                Section {
                    ForEach(all.keyboards) { keyboard in
                        NavigationLink {
                            KeyboardCustomKeyboardEditor(keyboard: keyboard, enabled: all.enabled.contains(keyboard.id),
                                save: save, delete: delete)
                        } label: {
                            HStack(spacing: 12) {
                                Text(keyboard.languageGlyph).font(.headline).frame(width: 32, height: 32)
                                    .background(Color(uiColor: .tertiarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 8))
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(keyboard.name).foregroundStyle(.primary)
                                    Text(all.enabled.contains(keyboard.id) ? keyboard.engine.title : String(localized: "未加入语言切换"))
                                        .font(.footnote).foregroundStyle(.secondary)
                                }
                            }
                        }
                        .accessibilityIdentifier("vime.customKeyboards.item")
                    }
                    .onMove { all.keyboards.move(fromOffsets: $0, toOffset: $1) }
                    .onDelete { offsets in all.keyboards.remove(atOffsets: offsets) }
                } header: { Text("我的键盘") } footer: {
                    Text("加入语言切换的键盘排在日、中、韩之后：上滑语言键切到相邻的一个，长按语言键可从列表中选择。只在 iPhone 上显示。")
                }
            }
        }
        .navigationTitle("自定义键盘").navigationBarTitleDisplayMode(.inline)
        .listStyle(.insetGrouped)
        .appReadableList()
        .toolbar { if all.keyboards.count > 1 { EditButton() } }
        .fileImporter(isPresented: $importing, allowedContentTypes: [.vimeKeyboard, .json]) { result in
            guard case .success(let url) = result else { return }
            importFile(url)
        }
        .alert(message ?? "", isPresented: Binding(get: { message != nil }, set: { if !$0 { message = nil } })) {
            Button("好", role: .cancel) { }
        }
        .onChange(of: all) { _, value in
            preferences.customKeyboards = value
            let stored = preferences.customKeyboards
            if stored != value { all = stored }
        }
        .onChange(of: scenePhase) { _, phase in
            if phase == .active { all = preferences.customKeyboards }
        }
    }

    @discardableResult
    private func add(_ keyboard: KeyboardCustomKeyboard) -> String? {
        guard !full else { return nil }
        var keyboard = keyboard
        keyboard.name = Self.uniqueName(keyboard.name, among: all.keyboards)
        all.keyboards.append(keyboard)
        all.enabled.insert(keyboard.id)
        return keyboard.name
    }

    private func importFile(_ url: URL) {
        guard let keyboard = try? KeyboardCustomKeyboard.readImportFile(url) else {
            message = String(localized: "无法读取这个键盘文件。")
            return
        }
        guard let importedName = add(keyboard) else {
            message = String(localized: "自定义键盘已满 \(KeyboardCustomKeyboards.maximumCount) 个，删除一个后再导入。")
            return
        }
        message = String(localized: "已导入「\(importedName)」并加入语言切换。")
    }

    private func save(_ keyboard: KeyboardCustomKeyboard, enabled: Bool) {
        guard let index = all.keyboards.firstIndex(where: { $0.id == keyboard.id }),
              let keyboard = keyboard.normalized else { return }
        all.keyboards[index] = keyboard
        if enabled { all.enabled.insert(keyboard.id) } else { all.enabled.remove(keyboard.id) }
    }

    private func delete(_ id: UUID) {
        all.keyboards.removeAll { $0.id == id }
    }

    static func uniqueName(_ name: String, among keyboards: [KeyboardCustomKeyboard]) -> String {
        let names = Set(keyboards.map(\.name))
        guard names.contains(name) else { return name }
        var number = 2
        while true {
            let suffix = " \(number)"
            let candidate = String(name.prefix(KeyboardCustomKeyboard.maximumNameLength - suffix.count)) + suffix
            if !names.contains(candidate) { return candidate }
            number += 1
        }
    }
}

extension KeyboardCustomKeyboard {
    static let importByteLimit = 999_999

    static func readImportFile(_ url: URL) throws -> KeyboardCustomKeyboard {
        let data = try readImport(.success(url), limit: importByteLimit)
        guard data.count <= importByteLimit, let keyboard = importing(data) else {
            throw CocoaError(.fileReadCorruptFile)
        }
        return keyboard
    }
}

extension KeyboardCustomKeyboard.Engine {
    var title: String {
        switch self {
        case .direct: String(localized: "直接输入")
        case .japanese: String(localized: "日语转换")
        case .chinese: String(localized: "中文拼音")
        case .korean: String(localized: "韩语组字")
        }
    }
    var detail: String {
        switch self {
        case .direct: String(localized: "按键的文字直接输入。")
        case .japanese: String(localized: "罗马字和假名进入日语转换，需要开启日语输入。")
        case .chinese: String(localized: "字母按全拼进入中文输入，需要开启中文输入。")
        case .korean: String(localized: "字母（ㄱ、ㅏ 等）进入韩语组字，需要开启韩语输入。")
        }
    }
}

extension KeyboardCustomKeyboard.Action {
    var title: String {
        switch self {
        case .text: String(localized: "文字")
        case .delete: String(localized: "删除")
        case .shift: String(localized: "大小写")
        case .space: String(localized: "空格")
        case .returnKey: String(localized: "换行")
        case .cursorLeft: String(localized: "光标左移")
        case .cursorRight: String(localized: "光标右移")
        }
    }
    var systemImage: String? {
        switch self {
        case .text, .space: nil
        case .delete: "delete.left"
        case .shift: "shift"
        case .returnKey: "return"
        case .cursorLeft: "arrow.left"
        case .cursorRight: "arrow.right"
        }
    }
}

/// One keyboard: its name, engine and keys, laid out as the keyboard shows them.
struct KeyboardCustomKeyboardEditor: View {
    @State private var keyboard: KeyboardCustomKeyboard
    @State private var enabled: Bool
    @State private var editing: KeyEditTarget?
    @State private var confirmingDelete = false
    @Environment(\.dismiss) private var dismiss
    let save: (KeyboardCustomKeyboard, Bool) -> Void
    let delete: (UUID) -> Void

    init(keyboard: KeyboardCustomKeyboard, enabled: Bool, save: @escaping (KeyboardCustomKeyboard, Bool) -> Void,
         delete: @escaping (UUID) -> Void) {
        _keyboard = State(initialValue: keyboard)
        _enabled = State(initialValue: enabled)
        self.save = save
        self.delete = delete
    }

    /// A key being edited: an existing one, or a new one for the end of a row.
    struct KeyEditTarget: Identifiable {
        let row: Int
        let index: Int?
        var key: KeyboardCustomKeyboard.Key
        var id: UUID { key.id }
    }

    var body: some View {
        Form {
            Section {
                TextField("名称", text: $keyboard.name)
                    .accessibilityIdentifier("vime.customKeyboard.name")
                LabeledContent("语言键上的文字") {
                    TextField(String(keyboard.name.prefix(1)), text: $keyboard.glyph)
                        .multilineTextAlignment(.trailing)
                        .accessibilityIdentifier("vime.customKeyboard.glyph")
                }
                Toggle("加入语言切换", isOn: $enabled)
                    .accessibilityIdentifier("vime.customKeyboard.enabled")
            } footer: {
                Text("语言键上的文字最多 2 个字符，留空则用名称的第一个字。")
            }
            Section {
                Picker("按键输入到", selection: $keyboard.engine) {
                    ForEach(KeyboardCustomKeyboard.Engine.allCases, id: \.self) { Text($0.title).tag($0) }
                }
                .accessibilityIdentifier("vime.customKeyboard.engine")
            } footer: {
                Text(keyboard.engine.detail + String(localized: "自定义键盘不做点击纠错、触控校准和滑行输入。"))
            }
            Section {
                keyRows
                    .listRowInsets(EdgeInsets(top: 10, leading: 8, bottom: 10, trailing: 8))
                if keyboard.rows.count < KeyboardCustomKeyboard.maximumRows {
                    Button("添加一行", systemImage: "plus") { keyboard.rows.append([]) ; edit(row: keyboard.rows.count - 1, index: nil) }
                        .accessibilityIdentifier("vime.customKeyboard.addRow")
                }
            } header: { Text("按键") } footer: {
                Text("点按键修改，点 + 在行尾添加。底行（123、空格、语言键、换行）由键盘提供。")
            }
            Section {
                ShareLink(item: KeyboardCustomKeyboardShareItem(keyboard: keyboard),
                          preview: SharePreview(keyboard.name)) {
                    Label("分享键盘文件", systemImage: "square.and.arrow.up")
                }
                .disabled(keyboard.normalized == nil)
                Button("删除键盘", role: .destructive) { confirmingDelete = true }
                    .accessibilityIdentifier("vime.customKeyboard.delete")
            }
        }
        .navigationTitle(keyboard.name.isEmpty ? String(localized: "自定义键盘") : keyboard.name)
        .navigationBarTitleDisplayMode(.inline)
        .onChange(of: keyboard) { _, value in save(value, enabled) }
        .onChange(of: enabled) { _, value in save(keyboard, value) }
        .onChange(of: keyboard.name) { _, value in
            if value.count > KeyboardCustomKeyboard.maximumNameLength { keyboard.name = String(value.prefix(KeyboardCustomKeyboard.maximumNameLength)) }
        }
        .onChange(of: keyboard.glyph) { _, value in
            if value.count > KeyboardCustomKeyboard.maximumGlyphLength { keyboard.glyph = String(value.prefix(KeyboardCustomKeyboard.maximumGlyphLength)) }
        }
        .sheet(item: $editing, onDismiss: dropEmptyRows) { target in
            KeyboardCustomKeyEditor(target: target, rowCount: keyboard.rows[target.row].count) { result in
                apply(result, to: target)
            }
        }
        .confirmationDialog("删除「\(keyboard.name)」？", isPresented: $confirmingDelete, titleVisibility: .visible) {
            Button("删除键盘", role: .destructive) { delete(keyboard.id); dismiss() }
        }
    }

    private var keyRows: some View {
        VStack(spacing: 8) {
            let units = max(10, keyboard.rows.map { $0.reduce(0) { $0 + $1.width } }.max() ?? 10)
            ForEach(Array(keyboard.rows.enumerated()), id: \.offset) { rowIndex, row in
                GeometryReader { geometry in
                    let addWidth: CGFloat = 30
                    let unit = (geometry.size.width - addWidth - 5) / units
                    HStack(spacing: 0) {
                        Spacer(minLength: 0)
                        ForEach(Array(row.enumerated()), id: \.element.id) { index, key in
                            keyButton(key) { edit(row: rowIndex, index: index) }
                                .frame(width: max(18, key.width * unit - 4))
                                .padding(.horizontal, 2)
                        }
                        Spacer(minLength: 0)
                        Button { edit(row: rowIndex, index: nil) } label: {
                            Image(systemName: "plus").font(.footnote.weight(.semibold)).frame(width: addWidth, height: 40)
                        }
                        .buttonStyle(.borderless)
                        .disabled(row.count >= KeyboardCustomKeyboard.maximumKeysPerRow)
                        .accessibilityLabel(Text("在第 \(rowIndex + 1) 行添加按键"))
                        .accessibilityIdentifier("vime.customKeyboard.add.\(rowIndex)")
                    }
                }
                .frame(height: 42)
            }
        }
    }

    private func keyButton(_ key: KeyboardCustomKeyboard.Key, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            ZStack(alignment: .topTrailing) {
                Group {
                    if let image = key.action.systemImage { Image(systemName: image) }
                    else { Text(key.action == .space ? String(localized: "空格") : key.keycap).lineLimit(1).minimumScaleFactor(0.4) }
                }
                .font(.body)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                if !key.swipeUp.isEmpty {
                    Text(key.swipeUp).font(.system(size: 8)).foregroundStyle(.secondary).lineLimit(1).padding(2)
                }
            }
            .frame(height: 40)
            .background(Color(uiColor: key.action == .text ? .tertiarySystemGroupedBackground : .systemGray4),
                        in: RoundedRectangle(cornerRadius: 6))
        }
        .buttonStyle(.plain)
        .accessibilityLabel(Text(key.action == .text ? key.keycap : key.action.title))
        .accessibilityIdentifier("vime.customKeyboard.key")
    }

    private func edit(row: Int, index: Int?) {
        guard keyboard.rows.indices.contains(row) else { return }
        let key = index.map { keyboard.rows[row][$0] } ?? KeyboardCustomKeyboard.Key()
        editing = KeyEditTarget(row: row, index: index, key: key)
    }

    private func apply(_ result: KeyboardCustomKeyEditor.Result, to target: KeyEditTarget) {
        guard keyboard.rows.indices.contains(target.row) else { return }
        switch result {
        case .save(let key):
            if let index = target.index { keyboard.rows[target.row][index] = key }
            else { keyboard.rows[target.row].append(key) }
        case .delete:
            if let index = target.index { keyboard.rows[target.row].remove(at: index) }
        case .move(let key, let offset):
            guard let index = target.index else { return }
            let destination = min(max(index + offset, 0), keyboard.rows[target.row].count - 1)
            keyboard.rows[target.row][index] = key
            keyboard.rows[target.row].swapAt(index, destination)
        }
        dropEmptyRows()
    }

    /// A row left without keys disappears, but never the last one.
    private func dropEmptyRows() {
        guard editing == nil else { return }
        let kept = keyboard.rows.filter { !$0.isEmpty }
        if kept.count != keyboard.rows.count { keyboard.rows = kept.isEmpty ? [[]] : kept }
    }
}

/// One key: what it does, what it types and shows, and how wide it is.
struct KeyboardCustomKeyEditor: View {
    enum Result { case save(KeyboardCustomKeyboard.Key), delete, move(KeyboardCustomKeyboard.Key, Int) }
    @State private var key: KeyboardCustomKeyboard.Key
    private let isNew: Bool
    private let index: Int?
    private let rowCount: Int
    private let done: (Result) -> Void
    @Environment(\.dismiss) private var dismiss

    init(target: KeyboardCustomKeyboardEditor.KeyEditTarget, rowCount: Int, done: @escaping (Result) -> Void) {
        _key = State(initialValue: target.key)
        isNew = target.index == nil
        index = target.index
        self.rowCount = rowCount
        self.done = done
    }

    private var valid: Bool { key.normalized != nil }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    Picker("类型", selection: $key.action) {
                        ForEach(KeyboardCustomKeyboard.Action.allCases, id: \.self) { Text($0.title).tag($0) }
                    }
                    .accessibilityIdentifier("vime.customKey.action")
                }
                if key.action == .text {
                    Section {
                        TextField("输入的文字", text: $key.output)
                            .textInputAutocapitalization(.never).autocorrectionDisabled()
                            .accessibilityIdentifier("vime.customKey.output")
                        TextField("键帽（留空则显示输入的文字）", text: $key.label)
                            .textInputAutocapitalization(.never).autocorrectionDisabled()
                            .accessibilityIdentifier("vime.customKey.label")
                        TextField("上滑输入（可留空）", text: $key.swipeUp)
                            .textInputAutocapitalization(.never).autocorrectionDisabled()
                            .accessibilityIdentifier("vime.customKey.swipeUp")
                    } footer: {
                        Text("文字最多 \(KeyboardCustomKeyboard.maximumOutputLength) 个字符，键帽最多 \(KeyboardCustomKeyboard.maximumLabelLength) 个。")
                    }
                }
                Section {
                    Stepper(value: $key.width, in: KeyboardCustomKeyboard.widthRange, step: KeyboardCustomKeyboard.widthStep) {
                        LabeledContent("宽度", value: key.width.formatted(.number.precision(.fractionLength(0...2))))
                    }
                    .accessibilityIdentifier("vime.customKey.width")
                } footer: {
                    Text("以一个字母键为 1。")
                }
                if let index, !isNew {
                    Section {
                        HStack {
                            Button("左移", systemImage: "arrow.left") { finish(.move(key, -1)) }
                                .disabled(index == 0 || !valid)
                            Spacer()
                            Button("右移", systemImage: "arrow.right") { finish(.move(key, 1)) }
                                .disabled(index >= rowCount - 1 || !valid)
                        }
                        .buttonStyle(.borderless)
                        Button("删除按键", role: .destructive) { finish(.delete) }
                            .accessibilityIdentifier("vime.customKey.delete")
                    }
                }
            }
            .navigationTitle(isNew ? String(localized: "添加按键") : String(localized: "编辑按键"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("取消") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("完成") { if let key = key.normalized { finish(.save(key)) } }
                        .disabled(!valid)
                        .accessibilityIdentifier("vime.customKey.done")
                }
            }
        }
        .presentationDetents([.medium, .large])
    }

    private func finish(_ result: Result) {
        done(result)
        dismiss()
    }
}
