import Foundation
import SlashVibeDeviceProtocols

/// Card header row text for the account subscription quota: window remaining percentage + primary window reset countdown (minute precision,
/// same style as `IslandWorkDurationFormatting`: `5H 70% · 7D 45% · 1h23m`).
/// Window labels are generated from the source `windowMinutes` (300→5H, 10080→7D, 43200→30D).
enum IslandAccountQuotaFormatting {

    static func label(for quota: IslandAccountQuota, now: Date) -> String {
        var parts = [
            "\(Self.windowTag(quota.primaryWindowMinutes, fallback: "5H"))"
                + " \(Self.percent(quota.primaryRemainingPercent))%"
        ]
        if let secondary = quota.secondaryRemainingPercent {
            parts.append(
                "\(Self.windowTag(quota.secondaryWindowMinutes, fallback: "7D"))"
                    + " \(Self.percent(secondary))%"
            )
        }
        if let resetsAt = quota.primaryResetsAt {
            let remaining = resetsAt.timeIntervalSince(now)
            if remaining > 0 {
                parts.append(Self.remaining(remaining))
            }
        }
        return parts.joined(separator: " · ")
    }

    /// Window duration → compact label: whole days use days (7D/30D), whole hours use hours (5H/12H), otherwise
    /// plain minutes. When the duration is missing, fall back to the fallback (5H/7D: the Claude statusLine contract fixes dual windows,
    /// and the known semantics when the old Codex app-server lacks the window field).
    private static func windowTag(_ minutes: Int?, fallback: String) -> String {
        guard let minutes, minutes > 0 else { return fallback }
        if minutes >= 1_440, minutes % 1_440 == 0 { return "\(minutes / 1_440)D" }
        if minutes % 60 == 0 { return "\(minutes / 60)H" }
        return "\(minutes)M"
    }

    private static func percent(_ value: Double) -> Int {
        Int(value.rounded())
    }

    /// The countdown is at minute precision; under one minute shows `<1m` (consistent with the work duration format).
    private static func remaining(_ interval: TimeInterval) -> String {
        let minutes = Int(interval / 60)
        if minutes < 1 { return "<1m" }
        if minutes < 60 { return "\(minutes)m" }
        let hours = minutes / 60
        let rest = minutes % 60
        return rest == 0 ? "\(hours)h" : "\(hours)h\(rest)m"
    }
}
