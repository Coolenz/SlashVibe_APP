import SlashVibeDomain
import SwiftUI

enum RecordsDurationFormatting {
    static func string(from seconds: TimeInterval, minimumOneSecond: Bool = false) -> String {
        let finiteSeconds = seconds.isFinite ? seconds : 0
        let rounded = minimumOneSecond
            ? Int(max(0, finiteSeconds).rounded(.up))
            : Int(max(0, finiteSeconds).rounded(.down))
        return String(format: "%d:%02d", rounded / 60, rounded % 60)
    }

    /// "Current / total length" label (shared by the inline player, the waveform, and the unfocused anchor).
    static func rangeLabel(current: TimeInterval, duration: TimeInterval) -> String {
        "\(string(from: current)) / \(string(from: duration, minimumOneSecond: true))"
    }
}
