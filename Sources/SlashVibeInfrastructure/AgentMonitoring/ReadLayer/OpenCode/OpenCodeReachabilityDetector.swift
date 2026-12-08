import Foundation
import SlashVibeDeviceProtocols
import SlashVibeDomain

/// OpenCode's reachability probe (design/mechanisms.md "Process probes"): the one owner of the process facts a round states, and the
/// agent's channel probe for the liveness evidence.
///
/// One round reads the TUI holder records once and looks the background service up once, and states both: which TUIs are live and
/// whether the service runs. Persistent discovery, the admission gate, the eviction gate and the liveness evidence read the same
/// memo. Jumping reads the viewer registry directly: it must act on the TUI of this moment.
///
/// Probing is best effort: a `pgrep` that cannot run reads as "no service", which the liveness evidence takes as every session absent.
public actor OpenCodeReachabilityDetector: ChannelProbe {

    /// The process facts of one round.
    public struct Snapshot: Sendable, Equatable {
        /// Whether the background service `opencode serve` runs.
        public let serviceRunning: Bool
        /// The TUI holder records whose process is live, not ordered, with how the read ended.
        public let viewers: AgentRead<[OpenCodeViewerRecord]>

        public init(serviceRunning: Bool, viewers: AgentRead<[OpenCodeViewerRecord]>) {
            self.serviceRunning = serviceRunning
            self.viewers = viewers
        }

        /// Whether an agent program runs (design/agents/opencode.md "Discovery"): a live TUI exists, including one parked on the
        /// home screen.
        public var agentProgramRunning: Bool { viewers.value?.isEmpty == false }
    }

    private let viewers: OpenCodeViewerRegistry
    private let serviceDetector: OpenCodeServiceDetector
    private let clock: @Sendable () -> Date
    private var memo = ReachabilityMemo<Snapshot>()

    public init(
        viewers: OpenCodeViewerRegistry,
        serviceDetector: OpenCodeServiceDetector = OpenCodeServiceDetector(),
        clock: @escaping @Sendable () -> Date = { Date() }
    ) {
        self.viewers = viewers
        self.serviceDetector = serviceDetector
        self.clock = clock
    }

    /// The facts of the current round. `forceRefresh` probes even when the memo is fresh.
    public func snapshot(forceRefresh: Bool = false) async -> Snapshot {
        let now = clock()
        if !forceRefresh, let memoized = memo.memoized(now: now) {
            return memoized
        }
        let read = await viewers.liveRecords()
        let snapshot = Snapshot(serviceRunning: serviceDetector.isRunning(), viewers: read)
        memo.memoize(snapshot, now: now)
        return snapshot
    }

    // MARK: - Channel probe

    /// The one channel of the round for each target (design/agents/opencode.md "Perception"), a composition of two criteria:
    /// - No service: `absent(authoritative)` for every session, whatever the holding records say. The service is the turn executor;
    ///   when it is killed the zombie-turn check aborts the working turns.
    /// - Service running: the TUI records are decided by the shared decision on their read (`AgentRead.channelResult`). A directory
    ///   the TUI plugin has not written holds nothing, so a session stays present only within the activity validity of live activity;
    ///   one not read yet or not readable leaves the channel `silent`. With a TUI, including one parked on the home screen, every
    ///   session is `held(bestEffort)` by the TUI showing it, else by the TUI that switched sessions most recently (the rule of jump
    ///   TUI selection). An unrecognizable terminal only withholds the anchor; the holding fact stands.
    public func probe(_ targets: [LivenessProbeTarget]) async -> [SessionProbeResult] {
        let facts = await snapshot()
        guard facts.serviceRunning else {
            return targets.map { SessionProbeResult(sessionID: $0.sessionID, channels: [.absent(.authoritative)]) }
        }

        return targets.map { target in
            let result = facts.viewers.channelResult(reliability: .bestEffort) { records in
                let holders = records.sorted { $0.updatedAt > $1.updatedAt }
                guard let holder = holders.first(where: { $0.sessionID == target.sessionID.productSessionID }) ?? holders.first else {
                    return .absent(.bestEffort)
                }
                return .held(
                    AgentProcessIdentity(
                        pid: holder.pid,
                        launchTime: Date(timeIntervalSince1970: holder.startedAt / 1_000),
                        kind: .cliWindow
                    ),
                    reliability: .bestEffort
                )
            }
            return SessionProbeResult(sessionID: target.sessionID, channels: [result])
        }
    }
}
