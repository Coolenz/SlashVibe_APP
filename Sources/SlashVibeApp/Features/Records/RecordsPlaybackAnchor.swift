import SwiftUI

/// The unfocused anchor that appears after the playing card has fully scrolled out of the feed viewport.
/// It does not repeat the waveform or text, and only offers return to the record, pause / resume, and close.
struct RecordsPlaybackAnchor: View {
    @Environment(\.locale) private var interfaceLocale
    let playback: RecordPlaybackUIState
    let placement: RecordsPlaybackAnchorVisibility.Placement
    let onTogglePlay: () -> Void
    let onClose: () -> Void
    let onReturnToRecord: () -> Void

    var body: some View {
        let _ = interfaceLocale
        HStack(spacing: Theme.Spacing.sm) {
            Button(action: onReturnToRecord) {
                HStack(spacing: Theme.Spacing.sm) {
                    Image(systemName: placement == .top ? "chevron.up" : "chevron.down")
                    Text(timeLabel).monospacedDigit()
                }
                .font(Typography.micro(.medium))
                .foregroundStyle(Theme.Colors.textSecondary)
                .padding(.horizontal, Theme.Spacing.xs)
                .frame(height: 28)
                .contentShape(Rectangle())
            }
            .buttonStyle(.svText)
            .focusable(false)
            .help(L10n.AppRecords.recordsPlaybackReturnAccessibility)
            .accessibilityLabel(L10n.AppRecords.recordsPlaybackReturnAccessibility).help(L10n.AppRecords.recordsPlaybackReturnAccessibility)

            SVIconButton(systemImage: playback.isPlaying ? "pause.fill" : "play.fill", label: playback.isPlaying
                    ? L10n.AppRecords.recordsPauseAccessibility
                    : L10n.AppRecords.recordsPlayAccessibility,
                action: onTogglePlay
            )

            SVIconButton.close(label: L10n.AppRecords.recordsPlaybackCloseAccessibility, hitSide: 32, action: onClose)
        }
        .padding(Theme.Spacing.xs)
        .floatingSurface(Capsule(style: .continuous))
    }

    private var timeLabel: String {
        RecordsDurationFormatting.rangeLabel(current: playback.currentTime, duration: playback.duration)
    }
}
