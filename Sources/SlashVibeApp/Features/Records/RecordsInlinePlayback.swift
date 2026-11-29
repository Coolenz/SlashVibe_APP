import SlashVibeDeviceProtocols
import SwiftUI

/// The real waveform, time, and stop control inside the card; shown immediately on expansion, with play/pause on the left.
struct RecordsInlinePlayback: View {
    @Environment(\.locale) private var interfaceLocale
    let playback: RecordPlaybackUIState
    let peaks: [Float]
    var waveformUnavailable = false
    var canStop = true
    let onSeek: @MainActor (TimeInterval) async -> Void
    let onClose: () -> Void

    @State private var scrubState = RecordsWaveformScrubState()

    var body: some View {
        let _ = interfaceLocale
        HStack(spacing: Theme.Spacing.md) {
            RecordsAudioWaveform(
                peaks: peaks,
                isUnavailable: waveformUnavailable,
                currentTime: playback.currentTime,
                duration: playback.duration,
                scrubState: $scrubState,
                onSeek: onSeek
            )
            .frame(maxWidth: .infinity)

            Text(timeLabel)
                .font(Typography.caption().monospacedDigit())
                .foregroundStyle(Theme.Colors.textMuted)
                .fixedSize()

            if canStop {
                SVIconButton(systemImage: "stop.fill", label: L10n.AppRecords.recordsPlaybackCloseAccessibility,
                    action: onClose
                )
            }
        }
    }

    private var timeLabel: String {
        RecordsDurationFormatting.rangeLabel(current: displayedTime, duration: playback.duration)
    }

    private var displayedTime: TimeInterval {
        guard let previewFraction = scrubState.previewFraction else {
            return playback.currentTime
        }
        return playback.duration * TimeInterval(previewFraction)
    }
}
