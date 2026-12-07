import Foundation
import SlashVibeDomain

/// Claude's reachability probe (design/mechanisms.md "Process probes"): the one owner of the facts of a round, and the agent's
/// channel probe for the liveness evidence.
///
/// One round runs `pgrep -x claude` once and looks the desktop app up once, and states two facts: the live `claude` processes and the
/// desktop app instance. The admission gate, the GUI discovery condition, the jump anchor resolver, the liveness evidence and the
/// token widgets read the same memo, so a manifest delivery of any size probes once.
///
/// The two list sources are read through their owners' snapshot ports when a round needs them: the registry's raw entries and the GUI
/// store entries across roots. They are not memoized, because a registry event usually means a process that has just started.
///
/// Probing is best effort: a `pgrep` that cannot run leaves the live process set empty, and the consumers read that as "no `claude`
/// process". It holds no business source of truth, does no liveness merge judgment, and does not know sessions.
public actor ClaudeReachabilityDetector: ChannelProbe {

    /// The process facts of one round. `host` is the running desktop app instance, nil when the app is closed.
    public struct Snapshot: Sendable, Equatable {
        public let livePIDs: [pid_t]
        public let host: AgentHostProcess?

        public init(livePIDs: [pid_t], host: AgentHostProcess?) {
            self.livePIDs = livePIDs
            self.host = host
        }

        /// Whether the Claude desktop app is running (the GUI-open signal).
        public var guiRunning: Bool { host != nil }

        /// Whether an agent program runs (design/agents/claude.md "Discovery"): a `claude` process or the desktop app. A GUI
        /// session's transcript has no `claude` process while it is inactive, so the desktop app alone keeps the gate open.
        public var agentProgramRunning: Bool { host != nil || !livePIDs.isEmpty }
    }

    private let processDetector: ClaudeProcessDetector
    private let appRunning: any AgentAppRunStateSource
    private let registrySnapshot: @Sendable () async -> ClaudeSessionRegistrySnapshot
    private let guiSnapshot: @Sendable () async -> ClaudeGUISessionStoreSnapshot
    private let processStartTime: @Sendable (pid_t) -> Date?
    private let clock: @Sendable () -> Date
    private var memo = ReachabilityMemo<Snapshot>()

    /// `registrySnapshot` and `guiSnapshot` default to unavailable sources: a detector built for the process facts alone, as the
    /// jump anchor tests need, reports no CLI holding and an empty GUI list.
    public init(
        processDetector: ClaudeProcessDetector = ClaudeProcessDetector(),
        appRunning: any AgentAppRunStateSource,
        registrySnapshot: @escaping @Sendable () async -> ClaudeSessionRegistrySnapshot = { .unavailable },
        guiSnapshot: @escaping @Sendable () async -> ClaudeGUISessionStoreSnapshot = {
            ClaudeGUISessionStoreSnapshot(entries: [], available: false)
        },
        processStartTime: @escaping @Sendable (pid_t) -> Date? = { ProcessStartTime.forPID($0) },
        clock: @escaping @Sendable () -> Date = { Date() }
    ) {
        self.processDetector = processDetector
        self.appRunning = appRunning
        self.registrySnapshot = registrySnapshot
        self.guiSnapshot = guiSnapshot
        self.processStartTime = processStartTime
        self.clock = clock
    }

    /// The facts of the current round. `forceRefresh` probes even when the memo is fresh: the token widgets pass it after a consent change.
    public func snapshot(forceRefresh: Bool = false) async -> Snapshot {
        let now = clock()
        if !forceRefresh, let memoized = memo.memoized(now: now) {
            return memoized
        }
        let snapshot = Snapshot(
            livePIDs: processDetector.livePIDs(),
            host: await appRunning.runningHostProcess()
        )
        memo.memoize(snapshot, now: now)
        return snapshot
    }

    /// The registry's raw entries of this moment, through the manifest source's snapshot port (the read surface of the jump anchor resolver).
    public func registry() async -> ClaudeSessionRegistrySnapshot {
        await registrySnapshot()
    }

    /// The GUI store entries of this moment across roots, through the owners' snapshot ports.
    public func guiStore() async -> ClaudeGUISessionStoreSnapshot {
        await guiSnapshot()
    }

    /// The `claude` process that holds a session this moment: the registry lists it, its pid is live and is the same process
    /// instance (`ClaudeSessionHolding`). nil when the registry is unavailable or nothing holds the session.
    public func holdingPID(for productSessionID: String) async -> pid_t? {
        let registry = await registrySnapshot()
        guard registry.available else { return nil }
        let livePIDs = await snapshot().livePIDs
        return ClaudeSessionHolding.holdingPID(
            for: productSessionID,
            entries: registry.entries,
            livePIDs: Set(livePIDs),
            processStartTime: processStartTime
        )
    }

    // MARK: - Channel probe

    /// The two channels of one round for each target (design/agents/claude.md "Perception"), registry first: on a double hit the
    /// registry holding binds the agent process executing that turn, which makes the zombie-turn check more accurate, and the GUI
    /// list comes after.
    ///
    /// Registry unavailable makes the CLI channel `silent`: sessions the GUI list holds still produce evidence, and the others merge
    /// to `frozen`, neither admitted nor evicted. A session the GUI list does not hold, or that is archived, is absent from the GUI
    /// channel while the desktop app runs.
    public func probe(_ targets: [LivenessProbeTarget]) async -> [SessionProbeResult] {
        let registry = await registrySnapshot()
        let facts = await snapshot()

        // GUI list membership: desktop app not running → the list existing still does not make sessions reachable (the GUI is not open,
        // and the user cannot work through these sessions), so take the empty set directly.
        var listMembers: Set<String> = []
        if facts.host != nil {
            let store = await guiSnapshot()
            if store.available {
                listMembers = Set(store.entries.lazy.filter { !$0.isArchived }.map(\.cliSessionID))
            }
        }

        var holdingBySession: [String: pid_t] = [:]
        if registry.available {
            let livePIDSet = Set(facts.livePIDs)
            for entry in registry.entries {
                guard let pid = ClaudeSessionHolding.holdingPID(
                    for: entry.productSessionID,
                    entries: registry.entries,
                    livePIDs: livePIDSet,
                    processStartTime: processStartTime
                ) else { continue }
                holdingBySession[entry.productSessionID] = pid
            }
        }

        return targets.map { target in
            let sessionKey = target.sessionID.productSessionID
            let cliResult: ProbeResult
            if !registry.available {
                cliResult = .silent
            } else if let pid = holdingBySession[sessionKey] {
                cliResult = .held(
                    AgentProcessIdentity(pid: pid, launchTime: processStartTime(pid), kind: .cliWindow),
                    reliability: .bestEffort)
            } else {
                cliResult = .absent(.bestEffort)
            }

            let guiResult: ProbeResult
            if let host = facts.host, listMembers.contains(sessionKey) {
                guiResult = .held(
                    AgentProcessIdentity(pid: host.pid, launchTime: host.launchTime, kind: .guiApp),
                    reliability: .authoritative)
            } else {
                guiResult = .absent(.authoritative)
            }

            return SessionProbeResult(sessionID: target.sessionID, channels: [cliResult, guiResult])
        }
    }
}
