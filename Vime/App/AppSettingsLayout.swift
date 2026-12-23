import SwiftUI

/// Reading content lives on the page; only controls and destinations use cards.
struct AppSettingsPage<Content: View>: View {
    @Environment(\.horizontalSizeClass) private var sizeClass
    private let content: Content
    init(@ViewBuilder content: () -> Content) { self.content = content() }
    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 24) { content }
                .frame(maxWidth: AppReadableColumn.width, alignment: .leading)
                .padding(20).frame(maxWidth: .infinity, alignment: AppReadableColumn.centers(sizeClass) ? .top : .topLeading)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .multilineTextAlignment(.leading)
        .background(Color(uiColor: .systemGroupedBackground))
    }
}

/// On a full-width iPad page, reading pages and lists sit in a centered column
/// as wide as the dashboards. iPhone pages keep the leading margin, even in
/// landscape.
enum AppReadableColumn {
    static let width: CGFloat = 680
    static func centers(_ sizeClass: UserInterfaceSizeClass?) -> Bool {
        UIDevice.current.userInterfaceIdiom == .pad && sizeClass == .regular
    }
}

extension EnvironmentValues {
    /// Set on lists that are pages of a VimePager.
    @Entry var pagedList = false
}

private struct AppReadableListMargins: ViewModifier {
    @Environment(\.horizontalSizeClass) private var sizeClass
    @Environment(\.pagedList) private var paged
    @State private var width: CGFloat = 0
    func body(content: Content) -> some View {
        content
            .contentMargins(.horizontal, margin, for: .scrollContent)
            .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { width = $0 }
    }

    private var margin: CGFloat? {
        if AppReadableColumn.centers(sizeClass) { return max(20, (width - AppReadableColumn.width) / 2) }
        // The system's own list margins: 16 points, 20 on wider phones.
        return paged && width > 0 ? (width < 414 ? 16 : 20) : nil
    }
}

extension View {
    /// Keeps List and Form rows in the readable column on iPad.
    func appReadableList() -> some View { modifier(AppReadableListMargins()) }
}

struct AppSettingsActionGroup<Content: View>: View {
    private let content: Content
    init(@ViewBuilder content: () -> Content) { self.content = content() }
    var body: some View {
        VStack(alignment: .leading, spacing: 0) { content }
            .buttonStyle(.plain)
            .background(Color(uiColor: .secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 20))
    }
}

struct AppSettingsActionRow: View {
    let title: LocalizedStringResource
    var subtitle: LocalizedStringResource? = nil
    let symbol: String
    var accessory = "chevron.right"
    var body: some View {
        HStack(spacing: 12) {
            AppSettingsLabel(title: title, subtitle: subtitle, symbol: symbol)
            Spacer(minLength: 8)
            if !accessory.isEmpty {
                Image(systemName: accessory).font(.caption.weight(.semibold)).foregroundStyle(.tertiary)
                    .accessibilityHidden(true)
            }
        }
        .padding(14)
        .frame(maxWidth: .infinity, minHeight: 60, alignment: .leading)
        .contentShape(Rectangle())
    }
}

/// The same label fits native list rows and the action groups on reading pages.
struct AppSettingsLabel: View {
    let title: LocalizedStringResource
    var subtitle: LocalizedStringResource? = nil
    let symbol: String
    var body: some View {
        Label {
            VStack(alignment: .leading, spacing: 4) {
                Text(title).font(.body).foregroundStyle(.primary)
                if let subtitle { Text(subtitle).font(.caption).foregroundStyle(.secondary) }
            }.padding(.vertical, subtitle == nil ? 2 : 4)
        } icon: {
            Image(systemName: symbol).font(.body).foregroundStyle(.tint).appListIcon(width: 24)
        }
    }
}

extension View {
    /// Decorative leading icon: grows with text up to xxxLarge and then stops,
    /// so accessibility sizes give the width to the label instead.
    func appListIcon(width: CGFloat) -> some View { modifier(AppListIcon(width: width)) }
}

private struct AppListIcon: ViewModifier {
    let width: CGFloat
    @ScaledMetric(relativeTo: .body) private var scale: CGFloat = 1
    func body(content: Content) -> some View {
        content.dynamicTypeSize(...DynamicTypeSize.xxxLarge)
            .frame(width: width * min(scale, 1.4)).accessibilityHidden(true)
    }
}

struct AppInformationSection<Content: View>: View {
    let title: LocalizedStringResource
    private let content: Content
    init(_ title: LocalizedStringResource, @ViewBuilder content: () -> Content) {
        self.title = title; self.content = content()
    }
    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(title).font(.headline).foregroundStyle(.primary).accessibilityAddTraits(.isHeader)
            content.font(.subheadline).foregroundStyle(.secondary).lineSpacing(4)
                .fixedSize(horizontal: false, vertical: true)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

extension Color {
    static let vimeBlue = Color(uiColor: UIColor(cgColor: VimeLogo.blue))
}

/// Tab root used by 试打, 定制 and 设置: cards on the grouped background.
struct AppDashboardPage<Content: View>: View {
    private let content: Content
    private let sky: Bool
    /// `sky`: the v2 sky behind the large title, scrolling away with the page.
    init(sky: Bool = false, @ViewBuilder content: () -> Content) {
        self.sky = sky
        self.content = content()
    }
    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 20) { content }
                .frame(maxWidth: 680, alignment: .leading)
                .padding(.horizontal, 16).padding(.bottom, 24)
                .frame(maxWidth: .infinity)
                .background(alignment: .top) {
                    // Reaches up under the transparent large-title bar.
                    if sky { VimeSky(fadeStart: 0.4).frame(height: Self.skyHeight).offset(y: -Self.skyRise) }
                }
        }
        .background(Color(uiColor: .systemGroupedBackground))
    }
    private static var skyHeight: CGFloat { 380 }
    private static var skyRise: CGFloat { 180 }
}

extension View {
    /// The white (dark: elevated gray) surface shared by dashboard tiles.
    func appCard(cornerRadius: CGFloat = 20) -> some View {
        background(Color(uiColor: .secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: cornerRadius))
    }
}

/// Small section caption above a group of dashboard cards.
struct AppSectionTitle: View {
    let text: LocalizedStringResource
    init(_ text: LocalizedStringResource) { self.text = text }
    var body: some View {
        Text(text).font(.footnote).foregroundStyle(.secondary).padding(.leading, 4)
            .accessibilityAddTraits(.isHeader)
    }
}

/// Tinted rounded square holding a glyph or SF Symbol.
struct AppIconChip: View {
    enum Icon { case glyph(String), symbol(String) }
    let icon: Icon
    let tint: Color
    @ScaledMetric(relativeTo: .body) private var size: CGFloat = 34
    var body: some View {
        Group {
            switch icon {
            case .glyph(let text): Text(text).font(.headline)
            case .symbol(let name): Image(systemName: name).font(.body.weight(.semibold))
            }
        }
        .foregroundStyle(tint)
        // Decorative, so the glyph stops growing with the tile's cap.
        .dynamicTypeSize(...DynamicTypeSize.xxxLarge)
        .frame(width: min(size, 52), height: min(size, 52))
        .background(tint.opacity(0.15), in: RoundedRectangle(cornerRadius: 10))
        .accessibilityHidden(true)
    }
}

/// Radio-style mark for option cards: filled ring when selected.
struct AppSelectionMark: View {
    let selected: Bool
    var body: some View {
        Circle()
            .strokeBorder(selected ? Color.vimeBlue : Color(uiColor: .tertiaryLabel), lineWidth: selected ? 6 : 1.5)
            .background(Circle().fill(selected ? Color.white : .clear).padding(5))
            .frame(width: 20, height: 20)
            .accessibilityHidden(true)
    }
}

/// Option card border: blue when selected, otherwise invisible.
extension View {
    func appOptionBorder(_ selected: Bool, cornerRadius: CGFloat = 20) -> some View {
        overlay(RoundedRectangle(cornerRadius: cornerRadius).strokeBorder(selected ? Color.vimeBlue : .clear, lineWidth: 2))
    }
}

/// The top of a settings page: its icon, name and what the page is for,
/// so the rows below need only short subtitles. The pages one level under
/// 设置 have one, with their tile's icon and color.
struct AppPageHeader: View {
    let icon: AppIconChip.Icon
    let tint: Color
    let title: LocalizedStringResource
    let detail: LocalizedStringResource
    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            AppIconChip(icon: icon, tint: tint)
            Text(title).font(.title3.weight(.bold)).foregroundStyle(.primary)
                .accessibilityAddTraits(.isHeader)
            Text(detail).font(.subheadline).foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.vertical, 6)
        .accessibilityElement(children: .combine)
    }
}

/// A titled card on a reading page: a caption above, rows inside, an optional note below.
struct AppCardSection<Content: View>: View {
    let title: LocalizedStringResource
    var footer: LocalizedStringResource? = nil
    private let content: Content
    init(_ title: LocalizedStringResource, footer: LocalizedStringResource? = nil, @ViewBuilder content: () -> Content) {
        self.title = title; self.footer = footer; self.content = content()
    }
    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(title).font(.footnote).foregroundStyle(.secondary).padding(.horizontal, 16)
                .accessibilityAddTraits(.isHeader)
            AppSettingsActionGroup { content }
            if let footer {
                Text(footer).font(.footnote).foregroundStyle(.secondary).padding(.horizontal, 16)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

/// A label and its value on one line inside an `AppCardSection`.
struct AppCardRow<Value: View>: View {
    let title: LocalizedStringResource
    private let value: Value
    init(_ title: LocalizedStringResource, @ViewBuilder value: () -> Value) {
        self.title = title; self.value = value()
    }
    var body: some View {
        HStack(spacing: 12) {
            Text(title)
            Spacer(minLength: 8)
            value.foregroundStyle(.secondary)
        }
        .padding(.horizontal, 16).padding(.vertical, 12)
        .frame(maxWidth: .infinity, minHeight: 48, alignment: .leading)
        .accessibilityElement(children: .combine)
    }
}

/// Divider between rows of an `AppCardSection`; `inset` clears a leading icon.
struct AppCardDivider: View {
    var inset: CGFloat = 16
    var body: some View { Divider().padding(.leading, inset) }
}

/// The centered logo, name and tagline at the top of an About page.
struct AppHeaderCard<Logo: View>: View {
    let title: String
    let subtitle: LocalizedStringResource
    private let logo: Logo
    init(title: String, subtitle: LocalizedStringResource, @ViewBuilder logo: () -> Logo) {
        self.title = title; self.subtitle = subtitle; self.logo = logo()
    }
    var body: some View {
        VStack(spacing: 6) {
            logo.padding(.bottom, 4)
            Text(verbatim: title).font(.title3.weight(.semibold))
            Text(subtitle).font(.subheadline).foregroundStyle(.secondary)
        }
        .multilineTextAlignment(.center)
        .padding(.vertical, 22).padding(.horizontal, 16)
        .frame(maxWidth: .infinity)
        .background(Color(uiColor: .secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 20))
    }
}
