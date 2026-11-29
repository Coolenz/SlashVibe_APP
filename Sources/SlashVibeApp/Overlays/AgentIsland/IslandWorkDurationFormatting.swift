import Foundation

/// Compact formatting of the Working turn duration: minute precision; under one minute shows `<1m`.
enum IslandWorkDurationFormatting {
    static func string(from startedAt: Date, to now: Date) -> String {
        let seconds = max(0, now.timeIntervalSince(startedAt))
        let minutes = Int(seconds / 60)
        if minutes < 1 { return "<1m" }
        if minutes < 60 { return "\(minutes)m" }
        let hours = minutes / 60
        let rest = minutes % 60
        return rest == 0 ? "\(hours)h" : "\(hours)h\(rest)m"
    }
}
