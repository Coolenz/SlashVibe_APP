import Foundation
import SlashVibeDomain
import SlashVibeDeviceProtocols

public struct DefaultDisplaySnapshotBuilder: DisplaySnapshotBuilder {
    public init() {}

    public func makeSnapshot(
        sequence: UInt64,
        mode: DisplayMode,
        waveform: AudioWaveformSnapshot?,
        generatedAt: Date
    ) -> DisplaySnapshot {
        DisplaySnapshot(
            sequence: sequence,
            mode: mode,
            waveform: waveform,
            generatedAt: generatedAt
        )
    }
}
