import SwiftUI

struct InterfaceLanguageMenu: View {

    @Environment(\.locale) private var interfaceLocale
    @AppStorage(AppLocale.preferenceKey, store: AppPreferenceStore.current) private var selection = ""
    var body: some View {
        let _ = interfaceLocale
        let current = AppLocale.resolvedIdentifier
        SVMenuButton(accessibilityLabel: CreatorCopy.language, minWidth: 140, sections: {
            [SVMenuSection(items: [
                SVMenuItem(title: "English", isSelected: current != "zh-Hans") { selection = "en" },
                SVMenuItem(title: "\u{7B80}\u{4F53}\u{4E2D}\u{6587}", isSelected: current == "zh-Hans") { selection = "zh-Hans" }, // "Simplified Chinese" in Chinese
            ])]
        }) {
            HStack(spacing: Theme.Spacing.xs) {
                Text(current == "zh-Hans" ? "\u{7B80}\u{4F53}\u{4E2D}\u{6587}" : "English") // "Simplified Chinese" in Chinese
                SVIcon(asset: "V2ChevronDown", size: nightScaled(12))
            }
            .font(Typography.control()).foregroundStyle(Theme.Colors.textMuted)
        }
        .fixedSize()
    }
}
