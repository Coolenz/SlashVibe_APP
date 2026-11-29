import Foundation

enum VoiceUsageDurationFormatter {
    static func formatMonthlyUsage(duration: TimeInterval) -> String {
        guard duration > 0 else {
            return L10n.AppVoice.voiceUsageZero
        }

        let totalMinutes = max(1, Int((duration / 60).rounded(.up)))
        if totalMinutes < 60 {
            return L10n.AppVoice.voiceUsageMinutesFormat(totalMinutes)
        }

        let hours = totalMinutes / 60
        let minutes = totalMinutes % 60
        if minutes == 0 {
            return L10n.AppVoice.voiceUsageHoursFormat(hours)
        }

        return L10n.AppVoice.voiceUsageHoursMinutesFormat(hours, minutes)
    }
}
