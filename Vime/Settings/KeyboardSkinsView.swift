import VimeCore
import SwiftUI
import PhotosUI
import UniformTypeIdentifiers
import ImageIO

extension UTType {
    static let vimeSkin = UTType(exportedAs: "com.voltline.vime.skin", conformingTo: .json)
}

struct KeyboardSkinFile: FileDocument {
    static var readableContentTypes: [UTType] { [.vimeSkin, .json] }
    var document: KeyboardSkinDocument
    init(_ document: KeyboardSkinDocument) { self.document = document }
    init(configuration: ReadConfiguration) throws {
        document = try KeyboardSkinDocument.decode(configuration.file.regularFileContents ?? Data())
    }
    func fileWrapper(configuration: WriteConfiguration) throws -> FileWrapper {
        FileWrapper(regularFileWithContents: try document.encoded())
    }
}

struct KeyboardSkinsView: View {
    @EnvironmentObject private var router: AppRouter
    @Environment(\.colorScheme) private var colorScheme
    @State private var skins: [KeyboardSkinStore.Summary] = []
    @State private var selectedID = KeyboardPreferences().customSkinID
    @State private var previewDocument: KeyboardSkinDocument?
    @State private var previewRequest = 0
    @State private var previewLoadingID: String?
    @State private var importing = false
    @State private var exporting = false
    @State private var exportFile: KeyboardSkinFile?
    @State private var error: String?
    @State private var deleting: KeyboardSkinStore.Summary?
    @AppStorage("vime.theme", store: KeyboardPreferences().store) private var theme: KeyboardTheme = .system
    @State private var heightFactor = KeyboardPreferences().heightFactor
    @State private var keyCornerRadius = KeyboardPreferences().keyCornerRadius
    @State private var palettes: [String: KeyboardSkinDocument.Palette] = [:]
    @Environment(\.dynamicTypeSize) private var typeSize
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @ScaledMetric(relativeTo: .body) private var buttonSize: CGFloat = 36
    /// The blue selection ring moves between cards instead of blinking.
    @Namespace private var selectionRing
    /// Counts skins that arrived after the page first loaded, for the landing haptic.
    @State private var arrivals = 0
    @State private var loaded = false
    private let store = KeyboardSkinStore()
    private var choose: Animation? { reduceMotion ? nil : .spring(duration: 0.42, bounce: 0.28) }

    var body: some View {
        AppDashboardPage {
            currentSkinCard
            builtInSection
            customSkinSection
        }
        .disabled(router.importing)
        .navigationTitle("定制")
        .onAppear(perform: reload)
        .onChange(of: router.skinRevision) { reload() }
        // Only the preview follows the look; the skin list is not read again from disk
        // while the selection ring is moving.
        .onChange(of: theme) { refreshPreview() }
        .onChange(of: colorScheme) { reload() }
        .task(id: skins.map(\.id) + [String(router.skinRevision)]) { await loadPalettes() }
        .fileImporter(isPresented: $importing, allowedContentTypes: [.vimeSkin, .json], onCompletion: router.finishFilePicker)
        .fileExporter(isPresented: $exporting, document: exportFile, contentType: .vimeSkin,
                      defaultFilename: exportFile?.document.name ?? String(localized: "Vime皮肤")) { result in
            if case .failure(let failure) = result { error = failure.localizedDescription }
            router.finishExport()
        }
        .alert("皮肤操作失败", isPresented: Binding(get: { error != nil }, set: { if !$0 { error = nil } })) {
            Button("好", role: .cancel) { error = nil }
        } message: { Text(error ?? "") }
        .confirmationDialog("删除这个皮肤？", isPresented: Binding(get: { deleting != nil }, set: { if !$0 { deleting = nil } }), titleVisibility: .visible) {
            Button("删除", role: .destructive) { if let deleting { perform { try store.remove(deleting.id); reload() } }; deleting = nil }
        }
    }
    private var columns: [GridItem] {
        Array(repeating: GridItem(.flexible(), spacing: 12, alignment: .top), count: typeSize.isAccessibilitySize ? 1 : 2)
    }
    private var currentSkinCard: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 10) {
                Text(currentName).font(.title3.weight(.bold))
                    .contentTransition(.opacity)
                    .accessibilityIdentifier("vime.skin.currentName")
                Spacer()
                ShareLink(item: currentShareItem, preview: currentShareItem.preview) {
                    Image(systemName: "square.and.arrow.up").font(.body.weight(.semibold))
                        .dynamicTypeSize(...DynamicTypeSize.xxxLarge)
                        .frame(minWidth: 44, minHeight: 44)
                        .contentShape(Rectangle())
                }
                .accessibilityLabel("分享当前皮肤")
                .accessibilityIdentifier("vime.skin.shareCurrent")
                Text("使用中").font(.footnote.weight(.semibold)).foregroundStyle(Color.vimeBlue)
                    .padding(.horizontal, 10).padding(.vertical, 6)
                    .background(Color.vimeBlue.opacity(0.12), in: Capsule())
            }
            if let previewDocument {
                SkinPreview(document: previewDocument, animates: true).frame(height: 160)
                    .clipShape(RoundedRectangle(cornerRadius: 16))
                    .accessibilityLabel("当前皮肤预览")
            }
            Button { router.present(.height) } label: {
                HStack(spacing: 10) {
                    Image(systemName: "arrow.up.and.down").font(.body.weight(.semibold)).foregroundStyle(.teal)
                        .appListIcon(width: 20)
                    // The value moves under the title at accessibility sizes.
                    let text = typeSize.isAccessibilitySize
                        ? AnyLayout(VStackLayout(alignment: .leading, spacing: 2)) : AnyLayout(HStackLayout(spacing: 10))
                    text {
                        Text("键盘高度").foregroundStyle(.primary)
                        if !typeSize.isAccessibilitySize { Spacer(minLength: 8) }
                        Text(heightLabel).foregroundStyle(.secondary)
                    }
                    Spacer(minLength: 0)
                    Image(systemName: "chevron.right").font(.caption.weight(.semibold)).foregroundStyle(.tertiary)
                        .accessibilityHidden(true)
                }
                .padding(.horizontal, 14).frame(minHeight: 48)
                .background(Color(uiColor: .tertiarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 14))
                .contentShape(RoundedRectangle(cornerRadius: 14))
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier("vime.skin.height")
            KeyboardFontRow()
            KeyboardKeyLayoutRow()
            KeyboardToolbarItemsRow()
            if UIDevice.current.userInterfaceIdiom == .phone { KeyboardCustomKeyboardsRow() }
            if theme != .custom { cornerRadiusRow }
        }
        .padding(16)
        .appCard(cornerRadius: 24)
    }
    /// Custom skins carry their own key radius, edited with the skin.
    private var cornerRadiusRow: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 10) {
                Image(systemName: "square.dashed").font(.body.weight(.semibold)).foregroundStyle(.indigo)
                    .appListIcon(width: 20)
                Text("按键圆角").foregroundStyle(.primary)
                Spacer(minLength: 8)
                Text(cornerRadiusLabel).foregroundStyle(.secondary).monospacedDigit()
            }
            Slider(value: $keyCornerRadius, in: KeyboardPreferences.keyCornerRadiusRange, step: 0.5) {
                Text("按键圆角")
            }
            .accessibilityValue(cornerRadiusLabel)
            .accessibilityIdentifier("vime.skin.cornerRadius")
            // A tick when the slider passes the standard radius.
            .sensoryFeedback(.selection, trigger: keyCornerRadius < KeyboardPreferences.defaultKeyCornerRadius)
        }
        .padding(.horizontal, 14).padding(.vertical, 10)
        .background(Color(uiColor: .tertiarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 14))
        .onChange(of: keyCornerRadius) {
            KeyboardPreferences().keyCornerRadius = keyCornerRadius
            previewDocument?.style.cornerRadius = keyCornerRadius
        }
    }
    private var cornerRadiusLabel: String {
        keyCornerRadius == KeyboardPreferences.defaultKeyCornerRadius
            ? String(localized: "标准") : String(format: "%.1f", keyCornerRadius)
    }
    private var heightLabel: String {
        let percent = Int((heightFactor * 100).rounded())
        return percent == 100 ? String(localized: "标准 100%") : "\(percent)%"
    }
    private var builtInSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            AppSectionTitle("内置外观")
            LazyVGrid(columns: columns, spacing: 12) {
                ForEach(KeyboardTheme.allCases.filter { $0 != .custom }, id: \.self) { item in
                    Button {
                        withAnimation(choose) { theme = item }
                        previewDocument = builtInDocument(item)
                    } label: {
                        VStack(alignment: .leading, spacing: 10) {
                            SkinColorPreview(palette: builtInDocument(item).palette).frame(height: 64)
                            HStack {
                                Text(item.title).font(.subheadline.weight(.semibold)).foregroundStyle(.primary)
                                Spacer()
                                AppSelectionMark(selected: theme == item)
                            }
                        }
                        .padding(12)
                        .appCard()
                        .overlay { selectionRingView(theme == item) }
                        .contentShape(RoundedRectangle(cornerRadius: 20))
                    }
                    .buttonStyle(.plain)
                    .contextMenu {
                        Button("以此新建", systemImage: "plus.square.on.square") { router.present(.skin(starterDocument(item))) }
                        let share = KeyboardSkinShareItem(name: item.title, source: .document(builtInDocument(item)))
                        ShareLink(item: share, preview: share.preview) { Label("分享", systemImage: "square.and.arrow.up") }
                    }
                    .accessibilityIdentifier("vime.skin.builtin." + item.rawValue)
                    .accessibilityLabel(item.title)
                    .accessibilityValue(theme == item ? "当前使用" : "")
                }
            }
        }
    }
    private var customSkinSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            AppSectionTitle("我的皮肤")
            // Primary list actions sit above the list.
            Button { router.beginFilePicker(); importing = true } label: {
                HStack(spacing: 10) {
                    Image(systemName: "square.and.arrow.down").font(.body.weight(.semibold)).foregroundStyle(Color.vimeBlue)
                        .accessibilityHidden(true)
                    Text("导入 .vimeskin 皮肤").foregroundStyle(.primary)
                    Spacer(minLength: 8)
                    Image(systemName: "chevron.right").font(.caption.weight(.semibold)).foregroundStyle(.tertiary)
                        .accessibilityHidden(true)
                }
                .padding(.horizontal, 16).frame(minHeight: 50)
                .appCard()
                .contentShape(RoundedRectangle(cornerRadius: 20))
            }
            .buttonStyle(.plain)
            .accessibilityLabel("导入皮肤")
            if router.importing { ProgressView("正在导入").padding(.horizontal, 4) }
            LazyVGrid(columns: columns, spacing: 12) {
                ForEach(skins) { skin in
                    customSkinTile(skin)
                        // A new skin drops into its slot from below once its sheet is gone.
                        .transition(reduceMotion ? .opacity : .asymmetric(
                            insertion: .offset(y: 90).combined(with: .scale(scale: 0.6)).combined(with: .opacity),
                            removal: .scale(scale: 0.85).combined(with: .opacity)))
                }
                Button { router.present(.skin(KeyboardSkinDocument())) } label: {
                    VStack(spacing: 8) {
                        Image(systemName: "plus").font(.body.weight(.semibold)).dynamicTypeSize(...DynamicTypeSize.xxxLarge)
                            .frame(width: min(buttonSize, 56), height: min(buttonSize, 56))
                            .background(Color.vimeBlue.opacity(0.12), in: Circle())
                        Text("创建皮肤").font(.subheadline.weight(.semibold))
                    }
                    .foregroundStyle(Color.vimeBlue)
                    .frame(maxWidth: .infinity, minHeight: 118)
                    .overlay(RoundedRectangle(cornerRadius: 20)
                        .strokeBorder(Color(uiColor: .tertiaryLabel), style: StrokeStyle(lineWidth: 1.5, dash: [5, 4])))
                    .contentShape(RoundedRectangle(cornerRadius: 20))
                }
                .buttonStyle(.plain)
                .accessibilityLabel("创建皮肤")
            }
            .sensoryFeedback(.success, trigger: arrivals)
            Text(skins.isEmpty ? "创建自己的配色，也可以导入别人分享的皮肤。" : "点选即可使用，重新打开键盘后生效。")
                .font(.footnote).foregroundStyle(.secondary).padding(.horizontal, 4)
        }
    }
    private func customSkinTile(_ skin: KeyboardSkinStore.Summary) -> some View {
        let selected = selectedID == skin.id && theme == .custom
        return VStack(alignment: .leading, spacing: 10) {
            Button {
                // Choosing needs only the ID; the skin itself, which can be
                // megabytes of artwork, is read off the main thread for the preview.
                store.select(id: skin.id)
                // The preference observer may arrive on a later run loop
                // Update the visible selection in this action
                withAnimation(choose) { theme = .custom; selectedID = skin.id }
                loadPreview(skin.id)
            } label: {
                Group {
                    if let palette = palettes[skin.id] { SkinColorPreview(palette: palette) }
                    else { RoundedRectangle(cornerRadius: 10).fill(Color(uiColor: .tertiarySystemFill)) }
                }
                .frame(height: 64)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier("vime.skin.custom." + skin.id)
            .accessibilityLabel(skin.name)
            .accessibilityValue(selected ? "当前使用" : "")
            HStack(spacing: 8) {
                Text(skin.name).font(.subheadline.weight(.semibold)).foregroundStyle(.primary).lineLimit(1)
                Spacer(minLength: 4)
                if selected { AppSelectionMark(selected: true) }
                Menu {
                    Button("编辑") { perform { router.present(.skin(try store.load(skin.id))) } }
                    if let file = store.file(skin.id) {
                        let share = KeyboardSkinShareItem(name: skin.name, source: .stored(file))
                        ShareLink(item: share, preview: share.preview) { Label("分享", systemImage: "square.and.arrow.up") }
                    }
                    Button("导出") { perform {
                        exportFile = KeyboardSkinFile(try store.load(skin.id)); router.beginFilePicker(); exporting = true
                    } }
                    Button("删除", role: .destructive) { deleting = skin }
                } label: {
                    Image(systemName: "ellipsis").font(.body.weight(.semibold)).foregroundStyle(.primary)
                        .dynamicTypeSize(...DynamicTypeSize.xxxLarge)
                        .frame(width: min(buttonSize, 56) - 4, height: min(buttonSize, 56) - 4)
                        .background(Color(uiColor: .tertiarySystemFill), in: Circle())
                        .frame(minWidth: 44, minHeight: 44)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("\(skin.name)的操作")
            }
        }
        .padding(12)
        .appCard()
        .overlay { selectionRingView(selected) }
    }
    @ViewBuilder private func selectionRingView(_ selected: Bool) -> some View {
        if selected {
            RoundedRectangle(cornerRadius: 20).strokeBorder(Color.vimeBlue, lineWidth: 2)
                .matchedGeometryEffect(id: "selection", in: selectionRing)
                .allowsHitTesting(false)
        }
    }
    /// Thumbnails need only the palette; decode documents off the main thread.
    private func loadPalettes() async {
        let files = skins.compactMap { skin in store.file(skin.id).map { (skin.id, $0) } }
        let loaded = await Task.detached(priority: .userInitiated) {
            Dictionary(files.compactMap { id, url in
                (try? KeyboardSkinDocument.read(from: url)).map { (id, $0.palette) }
            }, uniquingKeysWith: { first, _ in first })
        }.value
        palettes = loaded
    }
    private var currentShareItem: KeyboardSkinShareItem {
        if theme == .custom, let file = store.file(selectedID) {
            return KeyboardSkinShareItem(name: currentName, source: .stored(file))
        }
        return KeyboardSkinShareItem(name: theme.title, source: .document(builtInDocument(theme)))
    }
    /// A built-in look copied into the editor as the start of a new skin.
    private func starterDocument(_ item: KeyboardTheme) -> KeyboardSkinDocument {
        var document = builtInDocument(item)
        document.name = String(localized: "我的\(item.title)")
        return document
    }
    private var currentName: String {
        theme == .custom ? skins.first { $0.id == selectedID }?.name ?? String(localized: "自定义") : theme.title
    }
    private func reload() {
        let next = store.summaries()
        let known = Set(skins.map(\.id))
        // Skins saved from a sheet wait for it to close, so the new card lands where it can be seen.
        if router.sheet != nil, next.contains(where: { !known.contains($0.id) }) { return }
        if loaded, next.contains(where: { !known.contains($0.id) }) {
            withAnimation(reduceMotion ? nil : .spring(duration: 0.55, bounce: 0.3)) { skins = next }
            arrivals += 1
        } else {
            let removed = loaded && !reduceMotion && next.map(\.id) != skins.map(\.id)
            withAnimation(removed ? .smooth(duration: 0.3) : nil) { skins = next }
        }
        loaded = true
        selectedID = KeyboardPreferences().customSkinID
        heightFactor = KeyboardPreferences().heightFactor
        keyCornerRadius = KeyboardPreferences().keyCornerRadius
        if theme == .custom { loadPreview(selectedID); return }
        previewDocument = builtInDocument(theme)
    }
    private func refreshPreview() {
        if theme != .custom { previewDocument = builtInDocument(theme); return }
        guard previewDocument?.id != selectedID else { return }
        loadPreview(selectedID)
    }
    /// A custom skin can be megabytes of artwork: it is read off the main
    /// thread, and the old preview stays until it arrives. A newer choice wins.
    private func loadPreview(_ id: String) {
        // A tap and the theme change it causes both ask; one read serves them.
        guard previewLoadingID != id, let file = store.file(id) else { return }
        previewRequest += 1
        previewLoadingID = id
        let request = previewRequest
        Task {
            let document = await Task.detached(priority: .userInitiated) { try? KeyboardSkinDocument.read(from: file) }.value
            guard request == previewRequest else { return }
            previewLoadingID = nil
            guard let document, theme == .custom, selectedID == id else { return }
            previewDocument = document
        }
    }
    private func builtInDocument(_ item: KeyboardTheme) -> KeyboardSkinDocument {
        var document = KeyboardSkinDocument(); document.name = item.title
        let traits = UITraitCollection(userInterfaceStyle: colorScheme == .dark ? .dark : .light)
        func hex(_ color: UIColor) -> String {
            var r: CGFloat = 0, g: CGFloat = 0, b: CGFloat = 0, a: CGFloat = 0
            color.resolvedColor(with: traits).getRed(&r, green: &g, blue: &b, alpha: &a)
            return String(format: "#%02X%02X%02X", Int((r * 255).rounded()), Int((g * 255).rounded()), Int((b * 255).rounded()))
        }
        document.palette.background = hex(item == .system ? .systemGray5 : item.background)
        document.palette.key = hex(item.key); document.palette.text = hex(item.text)
        document.palette.utility = hex(item.utility); document.palette.accent = hex(item.accent)
        // Pattern and pressed colors are not shown in the card, but an exported
        // built-in look should still press like the original.
        document.palette.pattern = document.palette.background
        let pressed: UIColor = item == .midnight ? UIColor(white: 0.40, alpha: 1)
            : UIColor { $0.userInterfaceStyle == .dark ? UIColor(white: 0.40, alpha: 1) : UIColor(white: 0.85, alpha: 1) }
        document.palette.pressed = hex(pressed)
        document.style.cornerRadius = KeyboardPreferences().keyCornerRadius
        return document
    }
    private func perform(_ action: () throws -> Void) { do { try action() } catch { self.error = error.localizedDescription } }
}

/// Lightweight palette thumbnails, without decoding custom artwork for every card
private struct SkinColorPreview: View {
    let palette: KeyboardSkinDocument.Palette
    var body: some View {
        VStack(spacing: 3) {
            ForEach([10, 9, 7], id: \.self) { count in
                HStack(spacing: 3) {
                    ForEach(0..<count, id: \.self) { _ in
                        RoundedRectangle(cornerRadius: 3).fill(Color(uiColor: KeyboardSkinAppearance.color(palette.key)))
                    }
                }.padding(.horizontal, CGFloat(10 - count) * 4)
            }
        }
        .padding(7)
        .background(Color(uiColor: KeyboardSkinAppearance.color(palette.background)), in: RoundedRectangle(cornerRadius: 10))
        .accessibilityHidden(true)
    }
}

struct KeyboardSkinEditor: View {
    @Environment(\.dismiss) private var dismiss
    @State private var draft: KeyboardSkinDocument
    @State private var photo: PhotosPickerItem?
    @State private var imageTarget = "background"
    @State private var error: String?
    @State private var importingPhoto = false
    @State private var photoGeneration = 0
    @State private var advancedImages = false
    /// Swiping the sheet away is off, so 取消 is the only way out without saving.
    @State private var confirmingDiscard = false
    private let original: KeyboardSkinDocument
    private let store: KeyboardSkinStore
    init(document: KeyboardSkinDocument, store: KeyboardSkinStore) {
        _draft = State(initialValue: document); original = document; self.store = store
    }
    var body: some View {
        NavigationStack {
            Form {
                Section {
                    SkinPreview(document: draft).frame(height: 190)
                        .clipShape(RoundedRectangle(cornerRadius: 12))
                }.listRowInsets(EdgeInsets()).listRowBackground(Color.clear)
                Section("皮肤信息") {
                    TextField("名称", text: $draft.name).accessibilityIdentifier("vime.skin.name")
                    TextField("作者（可选）", text: $draft.author)
                }
                Section("配色") {
                    colorPicker("背景", \KeyboardSkinDocument.Palette.background)
                    colorPicker("菱格", \KeyboardSkinDocument.Palette.pattern)
                    colorPicker("普通按键", \KeyboardSkinDocument.Palette.key)
                    colorPicker("功能按键", \KeyboardSkinDocument.Palette.utility)
                    colorPicker("文字", \KeyboardSkinDocument.Palette.text)
                    colorPicker("强调色", \KeyboardSkinDocument.Palette.accent)
                    colorPicker("按下颜色", \KeyboardSkinDocument.Palette.pressed)
                }
                Section("样式") {
                    Picker("字体", selection: $draft.style.font) {
                        Text("系统").tag("system"); Text("圆体").tag("rounded"); Text("手写").tag("handwritten")
                    }
                    Picker("背景图案", selection: $draft.style.pattern) {
                        Text("纯色").tag("none"); Text("菱格").tag("diamonds")
                    }
                    slider("键帽不透明度", value: $draft.style.keyOpacity, range: 0...1)
                    slider("键帽圆角", value: $draft.style.cornerRadius, range: 0...24)
                    slider("阴影", value: $draft.style.shadowOpacity, range: 0...0.5)
                }
                Section {
                    VStack(alignment: .leading) {
                        Text("字母位置")
                        Picker("字母位置", selection: $draft.style.captionPosition) {
                            Text("下方").tag("below"); Text("右下角").tag("corner"); Text("不显示").tag("hidden")
                        }
                        .pickerStyle(.segmented).labelsHidden()
                        .accessibilityIdentifier("vime.skin.captionPosition")
                    }
                    Toggle("空格显示文字", isOn: $draft.style.spaceCaption)
                    Toggle("回车显示为图标", isOn: $draft.style.returnIcon)
                } header: { Text("按键文字") } footer: {
                    Text("只影响贴了图片的按键。语言切换键贴图后仍会显示地球标记。")
                }
                Section {
                    Toggle("逐字母图片", isOn: $advancedImages)
                        .onChange(of: advancedImages) { if !advancedImages && imageTarget.hasPrefix("letter.") { imageTarget = "letter" } }
                    Picker("图片位置", selection: $imageTarget) {
                        Text("背景").tag("background"); Text("所有字母").tag("letter")
                        Text("左上角设置").tag("brand")
                        Text("空格").tag("space"); Text("退格").tag("backspace")
                        Text("回车").tag("return"); Text("Shift").tag("shift")
                        Text("表情").tag("emoji"); Text("数字切换").tag("numbers")
                        Text("语言切换").tag("language")
                        if advancedImages { ForEach(Array("abcdefghijklmnopqrstuvwxyz").map(String.init), id: \.self) { Text("字母 \($0.uppercased())").tag("letter." + $0) } }
                    }
                    PhotosPicker("从照片选择图片", selection: $photo, matching: .images)
                        .disabled(importingPhoto)
                    Button("移除当前位置图片", role: .destructive) {
                        if imageTarget == "background" { draft.backgroundImage = nil }
                        else { draft.keyImages.removeValue(forKey: imageTarget) }
                        pruneImages()
                    }
                } header: { Text("背景和按键图片") } footer: {
                    Text("单独字母图片优先于所有字母\n背景会裁切填满键盘，透明 PNG 适合按键贴图\n保存后在定制页选中皮肤即可使用")
                }
            }
            .navigationTitle("编辑皮肤").navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消") { if draft == original { dismiss() } else { confirmingDiscard = true } }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("保存") { do { try store.save(draft); dismiss() } catch { self.error = error.localizedDescription } }
                        .disabled(importingPhoto)
                }
            }
            .task(id: photo) { await loadPhoto() }
            .interactiveDismissDisabled()
            .confirmationDialog("放弃对这个皮肤的更改？", isPresented: $confirmingDiscard, titleVisibility: .visible) {
                Button("放弃更改", role: .destructive) { dismiss() }
            }
            .alert("无法保存", isPresented: Binding(get: { error != nil }, set: { if !$0 { error = nil } })) {
                Button("好", role: .cancel) { error = nil }
            } message: { Text(error ?? "") }
        }
    }
    private func colorPicker(_ title: LocalizedStringResource, _ path: WritableKeyPath<KeyboardSkinDocument.Palette, String>) -> some View {
        ColorPicker(String(localized: title), selection: Binding(get: { Color(uiColor: KeyboardSkinAppearance.color(draft.palette[keyPath: path])) }, set: { color in
            var r: CGFloat = 0, g: CGFloat = 0, b: CGFloat = 0, a: CGFloat = 0
            UIColor(color).getRed(&r, green: &g, blue: &b, alpha: &a)
            draft.palette[keyPath: path] = String(format: "#%02X%02X%02X", Int((min(1, max(0, r)) * 255).rounded()), Int((min(1, max(0, g)) * 255).rounded()), Int((min(1, max(0, b)) * 255).rounded()))
        }), supportsOpacity: false)
    }
    private func slider(_ title: LocalizedStringResource, value: Binding<Double>, range: ClosedRange<Double>) -> some View {
        VStack(alignment: .leading) { Text(title); Slider(value: value, in: range) }
    }
    private func pruneImages() {
        let used = Set(draft.keyImages.values).union([draft.backgroundImage].compactMap { $0 })
        draft.images = draft.images.filter { used.contains($0.key) }
    }
    private func loadPhoto() async {
        guard let photo else { return }
        let target = imageTarget
        photoGeneration += 1
        let generation = photoGeneration
        importingPhoto = true
        // Clearing the pick lets the same photo be chosen again for another place.
        defer { if generation == photoGeneration { importingPhoto = false; self.photo = nil } }
        do {
            guard let data = try await photo.loadTransferable(type: Data.self) else { throw KeyboardSkinDocument.SkinError.image }
            let resized = try await Task.detached(priority: .userInitiated) {
                guard let source = CGImageSourceCreateWithData(data as CFData, nil),
                      let image = CGImageSourceCreateThumbnailAtIndex(source, 0, [
                        kCGImageSourceCreateThumbnailFromImageAlways: true,
                        kCGImageSourceCreateThumbnailWithTransform: true,
                        // Key art is drawn at most 512 px wide; larger copies only bloat shared files.
                        kCGImageSourceThumbnailMaxPixelSize: target == "background" ? 1024 : 512
                      ] as CFDictionary) else { throw KeyboardSkinDocument.SkinError.image }
                let bytes = NSMutableData()
                let opaque = [CGImageAlphaInfo.none, .noneSkipFirst, .noneSkipLast].contains(image.alphaInfo)
                let type = opaque ? UTType.jpeg : UTType.png
                guard let output = CGImageDestinationCreateWithData(bytes, type.identifier as CFString, 1, nil) else { throw KeyboardSkinDocument.SkinError.image }
                CGImageDestinationAddImage(output, image, [kCGImageDestinationLossyCompressionQuality: 0.85] as CFDictionary)
                guard CGImageDestinationFinalize(output) else { throw KeyboardSkinDocument.SkinError.image }
                return bytes as Data
            }.value
            guard !Task.isCancelled, generation == photoGeneration else { return }
            let id = "photo-" + UUID().uuidString
            var updated = draft
            updated.images[id] = resized
            if target == "background" { updated.backgroundImage = id } else { updated.keyImages[target] = id }
            let used = Set(updated.keyImages.values).union([updated.backgroundImage].compactMap { $0 })
            updated.images = updated.images.filter { used.contains($0.key) }
            try updated.validate(); draft = updated
        } catch { if !Task.isCancelled, generation == photoGeneration { self.error = error.localizedDescription } }
    }
}

/// Preview caches decoded artwork when the draft changes, independently of the live keyboard palette.
/// It draws the whole keyboard, function keys included, so key artwork and label options show up.
struct SkinPreview: UIViewRepresentable {
    let document: KeyboardSkinDocument
    /// The customize page's preview wipes to a new look and springs to a new key radius.
    /// Editors keep instant updates, since their sliders and color pickers drive it live.
    var animates = false
    /// One preview key: fill, artwork and a label (text or symbol) laid out like the keyboard's.
    final class Key: UIView {
        let role: String
        let text: String?
        let symbol: String?
        let artwork = UIImageView()
        let caption = KeyboardSkinCaption()
        let icon = UIImageView()
        let badge = UIImageView(image: UIImage(systemName: "globe"))
        var style = KeyboardSkinDocument.Style()
        var baseSize: CGFloat = 16
        var appearance: KeyboardSkinAppearance?
        init(role: String, text: String? = nil, symbol: String? = nil) {
            self.role = role; self.text = text; self.symbol = symbol
            super.init(frame: .zero)
            clipsToBounds = true
            artwork.contentMode = .scaleAspectFit; icon.contentMode = .scaleAspectFit; badge.contentMode = .scaleAspectFit
            [artwork, caption, icon, badge].forEach(addSubview)
        }
        required init?(coder: NSCoder) { fatalError() }
        var isLetter: Bool { role.hasPrefix("letter.") }
        override func layoutSubviews() {
            super.layoutSubviews()
            guard let appearance else { return }
            let decorated = artwork.image != nil
            // Labels over artwork follow the skin's options; plain keys keep theirs centered.
            var labelText = text, labelSymbol = symbol
            // As on the keyboard, artwork replaces icon keys' symbols; the language key keeps a badge.
            if decorated { labelSymbol = nil }
            if decorated && role == "space" && !style.spaceCaption { labelText = nil }
            if decorated && role == "return" && style.returnIcon { labelText = nil; labelSymbol = "return" }
            let position = decorated ? style.captionPosition : "below"
            let size = decorated ? KeyboardSkinKeyLayout.captionSize(min(baseSize, 18), position: position) : baseSize
            caption.font = appearance.font(size: size)
            caption.text = labelText
            icon.image = labelSymbol.flatMap { UIImage(systemName: $0, withConfiguration: UIImage.SymbolConfiguration(pointSize: size)) }
            caption.isHidden = labelText == nil; icon.isHidden = labelSymbol == nil
            let label: UIView? = labelSymbol != nil ? icon : labelText != nil ? caption : nil
            let ink = labelSymbol != nil ? icon.image?.size : labelText != nil ? caption.glyphSize : nil
            let content = bounds.insetBy(dx: 2, dy: 2)
            badge.isHidden = !(decorated && role == "language")
            badge.frame = KeyboardSkinKeyLayout.languageBadge(in: content)
            guard decorated else {
                artwork.isHidden = true
                label?.frame = content
                return
            }
            let frames = KeyboardSkinKeyLayout.frames(content: content, caption: ink, position: position, letter: isLetter)
            artwork.isHidden = frames.artwork == nil
            artwork.frame = frames.artwork ?? .zero
            if let frame = frames.caption { label?.frame = frame } else { caption.isHidden = true; icon.isHidden = true }
        }
    }
    final class Preview: UIView {
        let canvas = KeyboardSkinCanvas()
        let rows: [[Key]] = [
            Array("QWERTYUIOP").map { Key(role: "letter." + $0.lowercased(), text: String($0)) },
            Array("ASDFGHJKL").map { Key(role: "letter." + $0.lowercased(), text: String($0)) },
            [Key(role: "shift", symbol: "shift")] + Array("ZXCVBNM").map { Key(role: "letter." + $0.lowercased(), text: String($0)) }
                + [Key(role: "backspace", symbol: "delete.left")],
            [Key(role: "numbers", text: "123"), Key(role: "language", symbol: "globe"),
             Key(role: "space", text: String(localized: "空格")), Key(role: "return", text: String(localized: "换行"))],
        ]
        /// A sample candidate strip, so the accent color is visible in context.
        let candidates = ["日本語", "にほんご", "二本後"].map { text in
            let label = UILabel(); label.text = text; return label
        }
        let selection = UIView()
        var document: KeyboardSkinDocument?
        var animates = false
        private var wipe: UIView?
        override init(frame: CGRect) {
            super.init(frame: frame); addSubview(canvas); clipsToBounds = true
            candidates.forEach(addSubview); addSubview(selection)
            rows.joined().forEach(addSubview)
        }
        required init?(coder: NSCoder) { fatalError() }
        func apply(_ doc: KeyboardSkinDocument) {
            guard document != doc else { return }
            let previous = document; document = doc
            var motion = Motion.none
            if animates, let previous, window != nil, !UIAccessibility.isReduceMotionEnabled {
                var same = previous; same.id = doc.id; same.name = doc.name; same.style.cornerRadius = doc.style.cornerRadius
                motion = same != doc ? .wipe : previous.style.cornerRadius != doc.style.cornerRadius ? .radius : .none
            }
            if motion == .wipe { beginWipe() }
            let appearance = KeyboardSkinAppearance(doc, reusing: canvas.appearance); canvas.appearance = appearance
            let text = KeyboardSkinAppearance.color(doc.palette.text)
            for key in rows.joined() {
                key.appearance = appearance; key.style = doc.style
                key.caption.textColor = text; key.icon.tintColor = text; key.badge.tintColor = text
                key.artwork.image = appearance.image(for: key.role) ?? (key.isLetter ? appearance.image(for: "letter") : nil)
                let fill = key.isLetter || key.role == "space" ? doc.palette.key : doc.palette.utility
                key.backgroundColor = KeyboardSkinAppearance.color(fill).withAlphaComponent(doc.style.keyOpacity)
                if motion == .radius { springRadius(of: key, to: doc.style.cornerRadius) }
                key.layer.cornerRadius = doc.style.cornerRadius
                key.setNeedsLayout()
            }
            for (index, label) in candidates.enumerated() {
                label.font = appearance.font(size: 14)
                label.textColor = KeyboardSkinAppearance.color(index == 0 ? doc.palette.accent : doc.palette.text)
            }
            selection.backgroundColor = KeyboardSkinAppearance.color(doc.palette.accent)
            setNeedsLayout()
        }
        enum Motion { case none, wipe, radius }
        /// The old look stays on top as a snapshot and is wiped away left to right with a soft edge.
        private func beginWipe() {
            wipe?.removeFromSuperview()
            guard let snapshot = snapshotView(afterScreenUpdates: false) else { return }
            snapshot.frame = bounds; addSubview(snapshot); wipe = snapshot
            let mask = CAGradientLayer()
            mask.frame = snapshot.bounds
            mask.startPoint = CGPoint(x: 0, y: 0.5); mask.endPoint = CGPoint(x: 1, y: 0.5)
            mask.colors = [UIColor.clear.cgColor, UIColor.black.cgColor]
            mask.locations = [1, 1.25]
            snapshot.layer.mask = mask
            CATransaction.begin()
            CATransaction.setCompletionBlock { [weak self, weak snapshot] in
                snapshot?.removeFromSuperview()
                if self?.wipe === snapshot { self?.wipe = nil }
            }
            let sweep = CABasicAnimation(keyPath: "locations")
            sweep.fromValue = [-0.25, 0]; sweep.toValue = [1, 1.25]
            sweep.duration = 0.45
            sweep.timingFunction = CAMediaTimingFunction(controlPoints: 0.4, 0, 0.2, 1)
            mask.add(sweep, forKey: "wipe")
            CATransaction.commit()
        }
        /// Each step of the slider restarts a light spring from where the corner is now, so it overshoots a little.
        private func springRadius(of key: Key, to radius: CGFloat) {
            let spring = CASpringAnimation(keyPath: "cornerRadius")
            spring.fromValue = key.layer.presentation()?.cornerRadius ?? key.layer.cornerRadius
            spring.toValue = radius
            spring.mass = 1; spring.stiffness = 320; spring.damping = 20
            spring.duration = spring.settlingDuration
            key.layer.add(spring, forKey: "radius")
        }
        override func layoutSubviews() {
            super.layoutSubviews(); canvas.frame = bounds
            let stripHeight = min(30, bounds.height * 0.18)
            var left: CGFloat = 12
            for label in candidates {
                let width = ceil(label.intrinsicContentSize.width)
                label.frame = CGRect(x: left, y: 0, width: width, height: stripHeight - 2)
                left += width + 18
            }
            selection.frame = CGRect(x: candidates[0].frame.minX, y: stripHeight - 3, width: candidates[0].frame.width, height: 2)
            let rowHeight = max(1, (bounds.height - stripHeight - 4) / 4)
            let unit = (bounds.width - 12) / 10
            // Slots in units of a letter key, as on the iPhone keyboard.
            let widths: [[CGFloat]] = [Array(repeating: 1, count: 10), Array(repeating: 1, count: 9),
                                       [1.4] + Array(repeating: 1, count: 7) + [1.4], [1.25, 1.25, 5, 2.5]]
            let gaps: [[CGFloat]] = [[], [], [0.1] + Array(repeating: 0, count: 6) + [0.1], []]
            for (row, keys) in rows.enumerated() {
                let total = widths[row].reduce(0, +) + gaps[row].reduce(0, +)
                var x = (bounds.width - total * unit) / 2
                for (index, key) in keys.enumerated() {
                    let width = widths[row][index] * unit
                    key.frame = CGRect(x: x + 1.5, y: stripHeight + CGFloat(row) * rowHeight,
                                       width: max(1, width - 3), height: max(1, rowHeight - 5))
                    key.baseSize = max(9, 16 * min(1, rowHeight / 52))
                    key.setNeedsLayout()
                    x += width + (index < gaps[row].count ? gaps[row][index] * unit : 0)
                }
            }
        }
    }
    func makeUIView(context: Context) -> Preview { Preview() }
    func updateUIView(_ uiView: Preview, context: Context) { uiView.animates = animates; uiView.apply(document) }
}
