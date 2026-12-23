import SwiftUI

/// Row on the 定制 page leading to the options few people change.
struct KeyboardMoreOptionsRow: View {
    var body: some View {
        NavigationLink { KeyboardMoreOptionsView() } label: {
            HStack(spacing: 10) {
                Image(systemName: "ellipsis.circle").font(.body.weight(.semibold)).foregroundStyle(.gray)
                    .appListIcon(width: 20)
                Text("更多自定义选项").foregroundStyle(.primary)
                Spacer(minLength: 8)
                Image(systemName: "chevron.right").font(.caption.weight(.semibold)).foregroundStyle(.tertiary)
                    .accessibilityHidden(true)
            }
            .padding(.horizontal, 14).frame(minHeight: 48)
            .background(Color(uiColor: .tertiarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 14))
            .contentShape(RoundedRectangle(cornerRadius: 14))
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier("vime.skin.moreOptions")
    }
}

/// Fonts, key layout and custom keyboards, one level below 定制.
struct KeyboardMoreOptionsView: View {
    var body: some View {
        AppDashboardPage {
            VStack(spacing: 14) {
                KeyboardFontRow()
                KeyboardKeyLayoutRow()
                if UIDevice.current.userInterfaceIdiom == .phone { KeyboardCustomKeyboardsRow() }
            }
            .padding(16)
            .appCard(cornerRadius: 24)
        }
        .navigationTitle("更多自定义选项").navigationBarTitleDisplayMode(.inline)
    }
}
