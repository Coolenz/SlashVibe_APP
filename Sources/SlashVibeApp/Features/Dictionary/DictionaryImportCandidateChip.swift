import SwiftUI

struct DictionaryImportCandidateChip: View {
    let word: String
    let isSelected: Bool
    var isDisabled = false
    let onToggle: () -> Void

    var body: some View {
        Button(action: onToggle) {
            HStack(spacing: Theme.Spacing.sm) {
                SVIcon(asset: isSelected ? "NightImportChecked" : "NightImportUnchecked", size: 18, template: false)
                Text(word)
                    .font(Typography.body(.medium))
                    .foregroundStyle(Theme.Colors.textPrimary)
            }
            .padding(.horizontal, Theme.Spacing.lg)
            .frame(height: Theme.Layout.night(40))
        }
        .buttonStyle(SVSelectionButtonStyle(isSelected: isSelected, outlined: true,
            selectionFill: Theme.Colors.accentSoft, unselectedOutline: Theme.Colors.logoAccent.opacity(0.3)))
        .focusable(false)
        .disabled(isDisabled)
        .accessibilityLabel(word)
        .accessibilityAddTraits(isSelected ? [.isSelected] : [])
    }
}

struct DictionaryWordFrames: PreferenceKey {
    static let defaultValue: [String: CGRect] = [:]

    static func reduce(value: inout [String: CGRect], nextValue: () -> [String: CGRect]) {
        value.merge(nextValue(), uniquingKeysWith: { _, new in new })
    }
}

enum DictionaryImportScrollPolicy {
    static func firstVisibleExistingAnchor(in frames: [String: CGRect]) -> String? {
        frames.filter { $0.key.hasPrefix("word-") && $0.value.maxY > 0 }
            .min {
                if $0.value.minY == $1.value.minY { return $0.value.minX < $1.value.minX }
                return $0.value.minY < $1.value.minY
            }?.key
    }
}
