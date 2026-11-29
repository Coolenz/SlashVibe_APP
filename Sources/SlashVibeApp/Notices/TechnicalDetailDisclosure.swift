import AppKit
import SwiftUI

/// "Technical details": raw errors, exit codes and protocol codes are collapsed by default and copyable; the main copy is always plain language.
/// Shared by the error floating window and the failure area of each dialog.
struct TechnicalDetailDisclosure: View {
    let detail: String
    var initiallyExpanded = false
    @State private var expanded: Bool?
    @State private var copied = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let isExpanded = expanded ?? initiallyExpanded
        VStack(alignment: .leading, spacing: Theme.Spacing.xs) {
            HStack(spacing: Theme.Spacing.sm) {
                Button {
                    toggle(isExpanded)
                } label: {
                    HStack(spacing: Theme.Spacing.xs) {
                        // The same arrow rotates, no icon swap: rotation and detail expansion happen in one animation.
                        Image(systemName: "chevron.right")
                            .font(Typography.symbol(.caption, .medium))
                            .rotationEffect(.degrees(isExpanded ? 90 : 0))
                        Text(L10n.Notices.technicalDetails)
                    }
                }
                .buttonStyle(.plain).focusable(false)
                if isExpanded {
                    Button(copied ? L10n.Notices.copied : L10n.Notices.copy) {
                        NSPasteboard.general.clearContents()
                        NSPasteboard.general.setString(detail, forType: .string)
                        copied = true
                        Task { @MainActor in
                            try? await Task.sleep(for: .milliseconds(1500))
                            copied = false
                        }
                    }
                    .buttonStyle(.plain).focusable(false)
                    .underline()
                }
            }
            .font(Typography.caption())
            .foregroundStyle(Theme.Colors.textMuted)
            // The whole row (including blank space to the right of the title) opens / collapses; the "Copy" button's own click takes priority.
            .disclosureTriggerArea { toggle(isExpanded) }
            if isExpanded {
                Text(detail)
                    .font(Typography.mono())
                    .foregroundStyle(Theme.Colors.inkSecondaryStrong)
                    .textSelection(.enabled)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.horizontal, Theme.Spacing.sm)
                    .padding(.vertical, Theme.Spacing.xs + 2)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(Theme.Colors.nightControl,
                                in: RoundedRectangle(cornerRadius: Theme.Radius.small, style: .continuous))
                    .transition(OverlayMotion.disclosureReveal(reduceMotion: reduceMotion))
            }
        }
    }

    private func toggle(_ isExpanded: Bool) {
        withAnimation(OverlayMotion.disclosure(expanding: !isExpanded, reduceMotion: reduceMotion)) {
            expanded = !isExpanded
        }
    }
}
