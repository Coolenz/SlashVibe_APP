import Foundation

/// Single source for presence-window values (design/perception.md "A2.2 End and presence contact"):
/// hold window = (tolerated absences + 1) × probe cadence — the extra beat absorbs intra-batch ordering within the same beat
/// (events of other sessions in the same batch advance the judgment clock first, while this session's refresh is still queued) and cadence jitter,
/// ensuring intermediate snapshots do not drop a live session; wrap-up pace = tolerated absences + 1 beats. The activity window and freeze limit are aligned to the discovery
/// window magnitude (`AgentMonitorConstants` is the single definition).
public struct PresenceWindowPolicy: Sendable, Equatable {
    public let probeInterval: TimeInterval
    public let activityWindow: TimeInterval
    /// How long a continuous freeze counts as the whole probe surface of the session having died, handled as absence.
    public let frozenCap: TimeInterval

    public init(
        probeInterval: TimeInterval = AgentMonitorConstants.probeInterval,
        activityWindow: TimeInterval = AgentMonitorConstants.activityWindow,
        frozenCap: TimeInterval = AgentMonitorConstants.recentSessionWindow
    ) {
        precondition(probeInterval > 0, "probe interval must be positive")
        precondition(activityWindow > 0, "activity window must be positive")
        precondition(frozenCap > 0, "frozen cap must be positive")
        self.probeInterval = probeInterval
        self.activityWindow = activityWindow
        self.frozenCap = frozenCap
    }

    public func holdWindow(for reliability: ProbeSignalReliability) -> TimeInterval {
        TimeInterval(reliability.toleratedAbsences + 1) * probeInterval
    }
}
