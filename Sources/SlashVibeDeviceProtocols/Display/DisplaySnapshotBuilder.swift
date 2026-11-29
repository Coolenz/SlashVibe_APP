import Foundation

public protocol DisplaySnapshotBuilder: Sendable {
    func makeSnapshot(
        sequence: UInt64,
        mode: DisplayMode,
        waveform: AudioWaveformSnapshot?,
        generatedAt: Date
    ) -> DisplaySnapshot
}
