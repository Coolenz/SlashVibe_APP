import Darwin
import Foundation
import SlashVibeDomain

/// Process start time (macOS OS adapter).
///
/// Process start-time query (macOS OS adapter).
///
/// The zombie-turn death judgment (design/perception.md "A2.4 Zombie-turn check") consumes the three-valued form
/// `query(_:)`: whether the agent process recorded on the turn is still alive. The GUI host identity and the liveness evidence
/// sources (CLI window /
/// registry-held processes) share the `forPID` implementation, avoiding proc_pidinfo logic scattered in two places.
public enum ProcessStartTime {

    /// Process start time; on failure (process already exited, etc.) returns nil (identity incomplete, the judge conservatively skips).
    public static func forPID(_ pid: Int32) -> Date? {
        guard case .alive(let launchTime) = query(pid) else { return nil }
        return launchTime
    }

    /// Three-valued query (`proc_pidinfo(PROC_PIDTBSDINFO)`, one syscall; criteria in
    /// design/perception.md "A2.4 Zombie-turn check"): complete struct = alive; on failure
    /// errno==ESRCH = gone (no such process, which can support a death judgment); other failures = unknown (indistinguishable from
    /// nonexistent, the judge conservatively skips).
    public static func query(_ pid: Int32) -> ProcessLaunchTimeQuery {
        var info = proc_bsdinfo()
        let size = MemoryLayout<proc_bsdinfo>.size
        let result = proc_pidinfo(pid, PROC_PIDTBSDINFO, 0, &info, Int32(size))
        if result == Int32(size) {
            return .alive(Date(
                timeIntervalSince1970: Double(info.pbi_start_tvsec)
                    + Double(info.pbi_start_tvusec) / 1_000_000
            ))
        }
        return errno == ESRCH ? .gone : .unknown
    }
}
