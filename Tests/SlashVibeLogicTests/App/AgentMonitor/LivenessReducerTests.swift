import Foundation
import Testing
import SlashVibeDomain
import SlashVibeApplication

/// `LivenessReducer`: scan domain = tool-reachable domain.
///
/// Corresponds to design/perception.md "A2 Derivation rules" liveness reduction:
/// - First report creates the binding: alive refreshes the hold window (= (tolerated absences + 1) × probe tick)
/// - Afterwards: alive refreshes the hold window again; when the window expires (bestEffort 9s / authoritative 6s) → ended
///   phase (`endedAt` = expiry time computed on the spot, not persisted) + the display gate re-emits the card withdrawal
/// - identity is only used for CLI window PID matching (a window PID change does not overwrite)
@Suite struct LivenessReducerTests {

    private let sessionID = SessionID(product: .codex, productSessionID: "liveness-session")
    private let baseTime = Date(timeIntervalSince1970: 1_783_000_000)
    private var identity: AgentProcessIdentity {
        AgentProcessIdentity(pid: 42, launchTime: baseTime, kind: .cliWindow)
    }
    /// GUI host identity; launchTime is nil so zombie-turn death detection stays out.
    private var guiHost: AgentProcessIdentity {
        AgentProcessIdentity(pid: 7001, launchTime: nil, kind: .guiApp)
    }

    /// First build an active session (rolled from started observation), then feed liveness.
    private func makeRegistry() -> AgentPresenceIndex {
        let start = AgentObservation(
            sessionID: sessionID,
            occurredAt: baseTime,
            observedAt: baseTime,
            evidence: .persistedRecord,
            payload: .session(.started)
        )
        return AgentObservationReducer.reduce(start, in: AgentPresenceIndex()).registry
    }

    /// CLI window hold (external probe bestEffort).
    private func alive(at time: Date) -> SessionLivenessEvent {
        SessionLivenessEvent(
            sessionID: sessionID,
            liveness: .alive(identity, reliability: .bestEffort),
            checkedAt: time
        )
    }

    private func absent(at time: Date) -> SessionLivenessEvent {
        SessionLivenessEvent(
            sessionID: sessionID,
            liveness: .absent(.bestEffort),
            checkedAt: time
        )
    }

    private func phaseKind(_ registry: AgentPresenceIndex) -> AgentPresenceIndex.PresencePhase? {
        registry.sessions[sessionID]
    }

    // MARK: - Leaving the reachable domain (tool closed) terminates

    @Test
    func guiModeAliveBindsHostThenAuthoritativeAbsenceEndsSession() {
        // GUI mode: alive carrying the host identity creates the binding on first report (authoritative, TTL 6s); the session stays active.
        var registry = makeRegistry()
        registry = LivenessReducer.reduce(
            SessionLivenessEvent(sessionID: sessionID, liveness: .alive(guiHost, reliability: .authoritative), checkedAt: baseTime),
            in: registry).registry
        #expect(registry.presenceRecords[sessionID]?.liveness?.processIdentity == guiHost)
        #expect(registry.presenceRecords[sessionID]?.facts.holdContact?.contactAt == baseTime)
        if case .present = phaseKind(registry) {} else {
            Issue.record("expected present phase after gui alive")
        }

        // GUI closed → the authoritative signal (NSRunningApplication) has no out-of-probe tolerance; the hold window (6s)
        // expiry terminates; the scanner wraps up on its next round (~3s).
        let final = LivenessReducer.reduce(
            SessionLivenessEvent(sessionID: sessionID, liveness: .absent(.authoritative), checkedAt: baseTime.addingTimeInterval(30)),
            in: registry)
        switch phaseKind(final.registry) {
        case .ended:
            break
        default:
            Issue.record("expected ended phase after authoritative absence")
        }
    }

    // MARK: - Claude (pgrep process-existence external probe, jittery signal → TTL tolerance)

    /// Build a Claude session candidate registry (transcript persisted started —
    /// an existence declaration only opens the record and writes no presence fact; the candidate waits for contact).
    private func makeClaudeSession() -> (SessionID, AgentPresenceIndex) {
        let claudeID = SessionID(product: .claudeCode, productSessionID: "claude-liveness")
        let start = AgentObservation(
            sessionID: claudeID,
            occurredAt: baseTime,
            observedAt: baseTime,
            evidence: .persistedRecord,
            payload: .session(.started)
        )
        return (claudeID, AgentObservationReducer.reduce(start, in: AgentPresenceIndex()).registry)
    }

    @Test
    func discoveredCandidateSurvivesAbsenceThenTurnsPresentOnAlive() {
        // Core scenario of the unified invariant: the discovery source finds the session before the evidence source is ready → absence does not evict
        // → evidence source ready → alive turns present. Corresponds to the case where the transcript is discovered while the Claude desktop app is not
        // open and the desktop app starts later.
        let (claudeID, initial) = makeClaudeSession()
        // desktop app not open → absent (candidate kept)
        let registry = LivenessReducer.reduce(
            SessionLivenessEvent(sessionID: claudeID, liveness: .absent(.bestEffort), checkedAt: baseTime),
            in: initial).registry
        guard case .candidate = registry.sessions[claudeID] else {
            Issue.record("expected candidate preserved after absence")
            return
        }
        // desktop app open → alive → turns present
        let promoted = LivenessReducer.reduce(
            SessionLivenessEvent(
                sessionID: claudeID,
                liveness: .alive(
                    AgentProcessIdentity(pid: 42, launchTime: baseTime, kind: .guiApp),
                    reliability: .authoritative),
                checkedAt: baseTime.addingTimeInterval(10)),
            in: registry)
        guard case .present = promoted.registry.sessions[claudeID] else {
            Issue.record("expected present phase after alive contact")
            return
        }

        // Registry-attributed semantics (base P1: a session the user can perceive should be displayed) — `.alive` carrying
        // the holding process identity counts as contact (refreshes the hold window); transcript growth evidence is not required.
        let holding = LivenessReducer.reduce(
            SessionLivenessEvent(
                sessionID: claudeID, liveness: .alive(identity, reliability: .bestEffort),
                checkedAt: baseTime),
            in: initial)
        guard case .present = holding.registry.sessions[claudeID] else {
            Issue.record("holding alive must turn candidate present")
            return
        }
        #expect(holding.registry.presenceRecords[claudeID]?.liveness?.processIdentity == identity)
    }

    @Test
    func claudeEndedSessionRevivesOnAlive() {
        // Claude's `.alive` evidence (GUI Code list membership) is **session-granular**
        // (registry held by sessionId / GUI list member by cliSessionId), so there is no risk of "any
        // claude process starts → all ended cards in the 24h window revive collectively" — an ended session
        // takes the generic revive path via `.alive` (desktop app reopens → listed sessions restore as they were).
        // Revival on resume is separately a direct reopen via the hook SessionStart (directEvent).
        // First contact (alive, the real output of the registry-attributed scanner) and then let the contact expire,
        // yielding the derived ended.
        let (claudeID, initial) = makeClaudeSession()
        var registry = LivenessReducer.reduce(
            SessionLivenessEvent(
                sessionID: claudeID, liveness: .alive(identity, reliability: .bestEffort),
                checkedAt: baseTime),
            in: initial).registry
        registry = LivenessReducer.reduce(
            SessionLivenessEvent(sessionID: claudeID, liveness: .absent(.bestEffort), checkedAt: baseTime.addingTimeInterval(3)),
            in: registry).registry
        registry = LivenessReducer.reduce(
            SessionLivenessEvent(sessionID: claudeID, liveness: .absent(.bestEffort), checkedAt: baseTime.addingTimeInterval(9)),
            in: registry).registry
        guard case .ended = registry.sessions[claudeID] else {
            Issue.record("expected ended phase before alive revival")
            return
        }

        let revived = LivenessReducer.reduce(
            SessionLivenessEvent(sessionID: claudeID, liveness: .alive(identity, reliability: .bestEffort), checkedAt: baseTime.addingTimeInterval(30)),
            in: registry)
        guard case .present = revived.registry.sessions[claudeID] else {
            Issue.record("expected claude session to revive on session-granular alive")
            return
        }
    }

    // MARK: - Revival (tool reappears, session reachable again)

    @Test
    func endedSessionReactivatesOnLaterAlive() {
        // After the validity window ends, the GUI / CLI window reappears → .alive revives; presence is
        // restored as is (including turn), and the reconciled state is rebuilt as an empty record.
        var registry = makeRegistry()
        registry = LivenessReducer.reduce(alive(at: baseTime), in: registry).registry
        registry = LivenessReducer.reduce(absent(at: baseTime.addingTimeInterval(3)), in: registry).registry
        registry = LivenessReducer.reduce(absent(at: baseTime.addingTimeInterval(9)), in: registry).registry
        guard case .ended = phaseKind(registry) else {
            Issue.record("expected ended phase before reactivation")
            return
        }

        let reactivated = LivenessReducer.reduce(
            alive(at: baseTime.addingTimeInterval(30)), in: registry)
        guard case .present(let presence, let state) = phaseKind(reactivated.registry) else {
            Issue.record("expected present phase after later alive")
            return
        }
        #expect(reactivated.registry.presenceRecords[sessionID]?.facts.holdContact?.contactAt == baseTime.addingTimeInterval(30))
        #expect(presence.id == sessionID)
        #expect(Set(presence.turns.keys) == Set(state.turnStates.keys))
    }

    @Test
    func endedSessionIgnoresStaleAliveAndFurtherAbsence() {
        // `.alive` strictly earlier than the ended tombstone → ignored; stays ended.
        var registry = makeRegistry()
        registry = LivenessReducer.reduce(alive(at: baseTime), in: registry).registry
        registry = LivenessReducer.reduce(absent(at: baseTime.addingTimeInterval(3)), in: registry).registry
        registry = LivenessReducer.reduce(absent(at: baseTime.addingTimeInterval(9)), in: registry).registry

        let stale = LivenessReducer.reduce(
            alive(at: baseTime.addingTimeInterval(5)), in: registry)
        switch phaseKind(stale.registry) {
        case .ended:
            break
        default:
            Issue.record("expected ended phase to be preserved after stale alive")
        }

        // Receiving absence again for an already-ended session → nothing left to end; the phase is unchanged.
        let repeated = LivenessReducer.reduce(
            absent(at: baseTime.addingTimeInterval(9)), in: stale.registry)
        switch phaseKind(repeated.registry) {
        case .ended:
            break
        default:
            Issue.record("expected ended phase after further absence")
        }
    }

    @Test
    func endedSessionBeyondActivityWindowDoesNotReactivate() {
        // Revival window gate: an ended session whose last real activity (turn time) is out of the window receives `.alive` —
        // the presence axis revives (a later alive makes the end no longer hold), but the freshness axis does not let it through: not displayed. When GUI churn
        // makes a dead session re-enter the probe domain, the card does not revive.
        var registry = makeRegistryWithWorkingTurn(startedAt: baseTime)
        // A direct turn refreshed the activity window (5min window): absence wrap-up waits until the activity window is also exhausted.
        registry = LivenessReducer.reduce(
            absent(at: baseTime.addingTimeInterval(AgentMonitorConstants.activityWindow + 3)),
            in: registry).registry
        guard case .ended = phaseKind(registry) else {
            Issue.record("expected ended phase before window gate check")
            return
        }

        let beyond = LivenessReducer.reduce(
            alive(at: baseTime.addingTimeInterval(AgentMonitorConstants.recentSessionWindow + 3_600)), in: registry)
        guard case .present = phaseKind(beyond.registry) else {
            Issue.record("expected presence facts to flip the end on later alive")
            return
        }
        #expect(!beyond.registry.isShown(sessionID))
        #expect(beyond.registry.shownPresences[sessionID] == nil)

        // Contrast: activity still within the window → revives and displays (the existing experience of reopening the GUI).
        let within = LivenessReducer.reduce(
            alive(at: baseTime.addingTimeInterval(AgentMonitorConstants.activityWindow + 60)), in: registry)
        guard case .present = phaseKind(within.registry) else {
            Issue.record("expected active revival within activity window")
            return
        }
        #expect(within.registry.isShown(sessionID))
    }

    // MARK: - Ending has a single definition (phase, reopen gate, write guard share one source)

    // MARK: - Zombie-turn check (executor)

    /// executor pid (the agent process recorded on the turn); the query replays the three-valued result keyed by it, and every other pid is unknown.
    private static let executorPID: Int32 = 4242

    private func stampedExecutor(launchAt: Date) -> AncestorProcess {
        AncestorProcess(
            pid: Self.executorPID, launchTime: launchAt,
            executable: "agent", command: "agent run")
    }

    private func executorQuery(_ result: ProcessLaunchTimeQuery) -> (Int32) -> ProcessLaunchTimeQuery {
        { pid in pid == Self.executorPID ? result : .unknown }
    }

    /// Build an active session with a working main turn (startedAt and the agent process start time can
    /// be specified separately; executorLaunch nil = no record — disk replay or ancestry unavailable).
    private func makeRegistryWithWorkingTurn(
        startedAt: Date,
        executorLaunch: Date? = nil
    ) -> AgentPresenceIndex {
        let start = AgentObservation(
            sessionID: sessionID,
            occurredAt: startedAt,
            observedAt: startedAt,
            evidence: .directEvent,
            payload: .turn(
                turnKey: "gen-turn",
                parentTurnKey: nil,
                observation: .started(TurnStartObservation(taskPrompt: "run"))
            ),
            executor: executorLaunch.map { stampedExecutor(launchAt: $0) }
        )
        var registry = AgentObservationReducer.reduce(start, in: AgentPresenceIndex()).registry
        // direct turn records a presence fact, i.e. present; GUI alive binds identity (the query defaults to unknown,
        // and the bookkeeping stage conservatively does not declare death).
        registry = LivenessReducer.reduce(
            guiAlive(
                pid: 8001,
                launchTime: startedAt.addingTimeInterval(-100),
                at: startedAt.addingTimeInterval(1)
            ),
            in: registry).registry
        return registry
    }

    // MARK: - Discovery-layer candidate turns present (two-layer model)

    /// Build a discovered candidate with a replayed working turn (persisted started builds the candidate first,
    /// persisted turn is replayed into the candidate — the typical shape of disk discovery; a replayed turn has no agent process record).
    private func makeDiscoveredWithWorkingTurn(startedAt: Date) -> AgentPresenceIndex {
        let started = AgentObservation(
            sessionID: sessionID,
            occurredAt: startedAt,
            observedAt: startedAt,
            evidence: .persistedRecord,
            payload: .session(.started)
        )
        let turnStart = AgentObservation(
            sessionID: sessionID,
            occurredAt: startedAt,
            observedAt: startedAt,
            evidence: .persistedRecord,
            payload: .turn(
                turnKey: "gen-turn",
                parentTurnKey: nil,
                observation: .started(TurnStartObservation(taskPrompt: "run"))
            )
        )
        var registry = AgentPresenceIndex()
        registry = AgentObservationReducer.reduce(started, in: registry).registry
        return AgentObservationReducer.reduce(turnStart, in: registry).registry
    }

    enum UnjudgeableWorkingTurn: Sendable, CaseIterable {
        /// Query undecidable (unknown: query failure and process absence are indistinguishable) → conservative skip.
        case launchTimeUnknown
        /// A turn with no record (disk replay / ancestry unavailable) → death judgment does not take effect.
        case unstamped
        /// A discovery-layer candidate with replay-turn presence: likewise no process record, no death judgment, no supplementary "interrupted".
        case replayedPromotion
    }

    @Test(arguments: UnjudgeableWorkingTurn.allCases)
    func unjudgeableWorkingTurnIsNotGenerationChecked(row: UnjudgeableWorkingTurn) {
        // Death judgment applies only to turns that are "recorded and decidable": with no record (replay / ancestry unavailable) or
        // an undecidable query, working is conservatively kept; the fate of the zombie turn is covered by replacement on a new primary-turn start and by
        // zeroing the session-level presence facts.
        let registry: AgentPresenceIndex
        let query: ProcessLaunchTimeQuery
        switch row {
        case .launchTimeUnknown:
            registry = makeRegistryWithWorkingTurn(
                startedAt: baseTime,
                executorLaunch: baseTime.addingTimeInterval(-100))
            query = .unknown
        case .unstamped:
            registry = makeRegistryWithWorkingTurn(startedAt: baseTime)
            query = .gone
        case .replayedPromotion:
            registry = makeDiscoveredWithWorkingTurn(startedAt: baseTime)
            query = .gone
        }

        let reduction = LivenessReducer.reduce(
            guiAlive(
                pid: 9001,
                launchTime: baseTime.addingTimeInterval(100),
                at: baseTime.addingTimeInterval(200)
            ),
            in: registry,
            launchTimeOf: { _ in query }
        )

        guard case .present(let presence, _) = phaseKind(reduction.registry) else {
            Issue.record("expected present phase")
            return
        }
        guard case .working = try! #require(presence.currentMainTurn).state else {
            Issue.record("expected working turn to survive, got \(String(describing: presence.currentMainTurn?.state))")
            return
        }
        if case .replayedPromotion = row {
            #expect(!reduction.effects.contains { effect in
                if case .upsertCompletion = effect { return true }
                return false
            })
        }
    }

    private func guiAlive(
        pid: Int32,
        launchTime: Date,
        at time: Date
    ) -> SessionLivenessEvent {
        SessionLivenessEvent(
            sessionID: sessionID,
            liveness: .alive(
                AgentProcessIdentity(pid: pid, launchTime: launchTime, kind: .guiApp),
                reliability: .authoritative),
            checkedAt: time
        )
    }

    enum DeadExecutorTrigger: Sendable, CaseIterable {
        /// Force-kill → reopen: after the validity window expires and terminates, a new app instance revives as .alive.
        case revivalAfterEnd
        /// Quick reopen: the session never terminated (alive unbroken); the app identity change itself triggers the death judgment.
        case fastReopenWhileActive
    }

    @Test(arguments: DeadExecutorTrigger.allCases)
    func deadExecutorTurnIsAbortedOnNewHostBind(trigger: DeadExecutorTrigger) {
        var registry = makeRegistryWithWorkingTurn(
            startedAt: baseTime,
            executorLaunch: baseTime.addingTimeInterval(-100))
        registry = LivenessReducer.reduce(
            guiAlive(pid: 9001, launchTime: baseTime, at: baseTime),
            in: registry,
            launchTimeOf: executorQuery(.alive(baseTime.addingTimeInterval(-100)))
        ).registry

        let bindAt: Date
        switch trigger {
        case .fastReopenWhileActive:
            bindAt = baseTime.addingTimeInterval(400)
        case .revivalAfterEnd:
            // A direct turn refreshed the activity validity window (5min window): absence wrap-up must wait for the activity window to run out as well.
            let windowOut = baseTime.addingTimeInterval(AgentMonitorConstants.activityWindow + 3)
            registry = LivenessReducer.reduce(
                SessionLivenessEvent(sessionID: sessionID, liveness: .absent(.authoritative), checkedAt: windowOut),
                in: registry).registry
            guard case .ended = phaseKind(registry) else {
                Issue.record("expected ended phase before revival")
                return
            }
            bindAt = baseTime.addingTimeInterval(AgentMonitorConstants.activityWindow + 400)
        }

        let reduction = LivenessReducer.reduce(
            guiAlive(
                pid: 9002,
                launchTime: bindAt.addingTimeInterval(-100),
                at: bindAt
            ),
            in: registry,
            launchTimeOf: executorQuery(.gone)
        )
        guard case .present(let presence, _) = phaseKind(reduction.registry) else {
            Issue.record("expected present phase after new host bind")
            return
        }
        guard case .aborted = try! #require(presence.currentMainTurn).state else {
            Issue.record("expected aborted turn after dead executor check")
            return
        }
    }

    @Test
    func stampedAliveExecutorSurvivesGenerationalHostGap() {
        // Cross-hold structural correctness (the inherent false-kill corner of the time-arithmetic criterion): the GUI-bound host starts hours
        // after the turn started, but the agent process recorded on the turn (the CLI process) is still alive → not declared dead.
        let registry = makeRegistryWithWorkingTurn(
            startedAt: baseTime,
            executorLaunch: baseTime.addingTimeInterval(-100))
        let reduction = LivenessReducer.reduce(
            guiAlive(
                pid: 9001,
                launchTime: baseTime.addingTimeInterval(5_000),
                at: baseTime.addingTimeInterval(6_000)
            ),
            in: registry,
            launchTimeOf: executorQuery(.alive(baseTime.addingTimeInterval(-100)))
        )
        guard case .present(let presence, _) = phaseKind(reduction.registry) else {
            Issue.record("expected present phase")
            return
        }
        guard case .working = try! #require(presence.currentMainTurn).state else {
            Issue.record("expected working turn to survive")
            return
        }
    }

    @Test
    func stampedPidReuseAbortsWorkingTurn() {
        // pid reuse: the pid of the agent process on the turn has been taken over by a new process (the start time returned by the query does not
        // match the record) → the original process must be dead → declared dead.
        let registry = makeRegistryWithWorkingTurn(
            startedAt: baseTime,
            executorLaunch: baseTime.addingTimeInterval(-100))
        let reduction = LivenessReducer.reduce(
            guiAlive(
                pid: 9001,
                launchTime: baseTime.addingTimeInterval(100),
                at: baseTime.addingTimeInterval(200)
            ),
            in: registry,
            launchTimeOf: executorQuery(.alive(baseTime.addingTimeInterval(50)))
        )
        guard case .present(let presence, _) = phaseKind(reduction.registry) else {
            Issue.record("expected present phase")
            return
        }
        guard case .aborted = try! #require(presence.currentMainTurn).state else {
            Issue.record("expected aborted turn on pid reuse")
            return
        }
    }

    @Test
    func abortedTurnDoesNotRefireOnFurtherAlive() {
        // Idempotent: repeated alive after the death declaration does not trigger again (the turn is already terminal and does not hit working).
        var registry = makeRegistryWithWorkingTurn(
            startedAt: baseTime,
            executorLaunch: baseTime.addingTimeInterval(-100))
        registry = LivenessReducer.reduce(
            guiAlive(pid: 9001, launchTime: baseTime, at: baseTime),
            in: registry,
            launchTimeOf: executorQuery(.alive(baseTime.addingTimeInterval(-100)))
        ).registry
        let first = LivenessReducer.reduce(
            guiAlive(
                pid: 9002,
                launchTime: baseTime.addingTimeInterval(300),
                at: baseTime.addingTimeInterval(400)
            ),
            in: registry,
            launchTimeOf: executorQuery(.gone)
        )
        guard case .aborted = try! #require(first.registry.presentPresences[sessionID]?.currentMainTurn).state else {
            Issue.record("expected aborted after first check")
            return
        }
        let second = LivenessReducer.reduce(
            guiAlive(
                pid: 9002,
                launchTime: baseTime.addingTimeInterval(300),
                at: baseTime.addingTimeInterval(403)
            ),
            in: first.registry,
            launchTimeOf: executorQuery(.gone)
        )
        guard case .present(let presence, _) = phaseKind(second.registry) else {
            Issue.record("expected present phase")
            return
        }
        guard case .aborted = try! #require(presence.currentMainTurn).state else {
            Issue.record("expected aborted turn to persist")
            return
        }
    }

    @Test
    func cliBoundSessionEndsAfterWindowExpiryOnNilNotSeen() {
        // CLI window closed → absence carries no process identity and does not trigger the binding guard: wrap-up when the validity period expires (bestEffort
        // three-tick window) (CLI semantics of "leave the reachable domain → disappear from the list"; a window with identity whose
        // PID changes is still rejected by the binding guard).
        var registry = makeRegistry()
        registry = LivenessReducer.reduce(alive(at: baseTime), in: registry).registry

        registry = LivenessReducer.reduce(
            SessionLivenessEvent(sessionID: sessionID, liveness: .absent(.authoritative), checkedAt: baseTime.addingTimeInterval(3)),
            in: registry).registry
        if case .present = phaseKind(registry) {} else {
            Issue.record("expected present phase after first absent")
        }

        let final = LivenessReducer.reduce(
            SessionLivenessEvent(sessionID: sessionID, liveness: .absent(.authoritative), checkedAt: baseTime.addingTimeInterval(9)),
            in: registry)
        switch phaseKind(final.registry) {
        case .ended:
            break
        default:
            Issue.record("expected ended phase after window expiry")
        }
    }

    @Test
    func evidenceTickConsumedByUnknownSessionDoesNotStarveDeadTurnCheck() {
        // Race regression for the SlashVibe restart variant: the first alive arrives before the rescan builds the session →
        // no-op for an unknown session, the binding fact is dropped; only afterwards does the session build a working turn.
        // The binding fact is present every tick (alive reports it), so the next tick's alive can still bind first and declare death — the death declaration
        // cannot hang on a single tick (otherwise it never triggers again, zombie WORKING).
        var registry = LivenessReducer.reduce(
            guiAlive(
                pid: 9001,
                launchTime: baseTime.addingTimeInterval(100),
                at: baseTime
            ),
            in: AgentPresenceIndex(),
            launchTimeOf: executorQuery(.gone)
        ).registry
        #expect(registry.sessions.isEmpty)

        registry = makeRegistryWithWorkingTurn(
            startedAt: baseTime,
            executorLaunch: baseTime.addingTimeInterval(-100))
        let reduction = LivenessReducer.reduce(
            guiAlive(
                pid: 9001,
                launchTime: baseTime.addingTimeInterval(100),
                at: baseTime.addingTimeInterval(3)
            ),
            in: registry,
            launchTimeOf: executorQuery(.gone)
        )
        guard case .present(let presence, _) = phaseKind(reduction.registry) else {
            Issue.record("expected present phase after second alive")
            return
        }
        guard case .aborted = try! #require(presence.currentMainTurn).state else {
            Issue.record("expected aborted turn after race recovery")
            return
        }
    }

    // MARK: - First report is absence

    enum ContactAbsence: Sendable, CaseIterable {
        /// Authoritative absence (no out-of-probe tolerance).
        case authoritative
        /// Absence of a jittery signal (Claude nil identity = pgrep out-of-probe).
        case flakyBestEffort
    }

    @Test(arguments: ContactAbsence.allCases)
    func directContactedSessionSurvivesAbsenceWithinActivityWindow(row: ContactAbsence) {
        // A session contacted by direct activity does not wrap up on absence within the activity window: probe gaps (rollout
        // rename, lsof jitter) do not cause a flash disconnect; after the activity window expires, absence wraps up as usual.
        let contactedID: SessionID
        switch row {
        case .authoritative:
            contactedID = SessionID(product: .codex, productSessionID: "first-report-codex")
        case .flakyBestEffort:
            contactedID = SessionID(product: .claudeCode, productSessionID: "first-report-claude")
        }
        var registry = AgentObservationReducer.reduce(
            directTurn(contactedID, at: baseTime), in: AgentPresenceIndex()).registry
        guard case .present = registry.sessions[contactedID] else {
            Issue.record("expected present session without liveness binding")
            return
        }

        switch row {
        case .authoritative:
            #expect(registry.presenceRecords[contactedID]?.liveness == nil)
            registry = LivenessReducer.reduce(
                SessionLivenessEvent(
                    sessionID: contactedID, liveness: .absent(.authoritative),
                    checkedAt: baseTime.addingTimeInterval(3)),
                in: registry).registry
            guard case .present = registry.sessions[contactedID] else {
                Issue.record("expected present phase within activity window")
                return
            }

            let beyond = LivenessReducer.reduce(
                SessionLivenessEvent(
                    sessionID: contactedID, liveness: .absent(.authoritative),
                    checkedAt: baseTime.addingTimeInterval(AgentMonitorConstants.activityWindow + 3)),
                in: registry)
            guard case .ended(_, let endedAt) = beyond.registry.sessions[contactedID] else {
                Issue.record("expected ended phase after activity window exhausted")
                return
            }
            // End time = the expiry time of the later window (the activity window), not the tick at which its expiry was discovered.
            #expect(endedAt == baseTime.addingTimeInterval(AgentMonitorConstants.activityWindow))
        case .flakyBestEffort:
            registry = LivenessReducer.reduce(
                SessionLivenessEvent(
                    sessionID: contactedID, liveness: .absent(.bestEffort),
                    checkedAt: baseTime.addingTimeInterval(3)),
                in: registry).registry
            guard case .present = registry.sessions[contactedID] else {
                Issue.record("expected present phase after first flaky absent")
                return
            }
            // The binding record stays (identity nil).
            #expect(registry.presenceRecords[contactedID]?.liveness?.processIdentity == nil)
            #expect(registry.presenceRecords[contactedID]?.facts.endedAt == nil)
        }
    }

    // MARK: - No-turn exemption of the revival window gate

    @Test
    func endedSessionWithoutTurnsRevivesBeyondActivityWindow() {
        // A tombstone with no turn evidence (lastActivityAt is nil) is not blocked by the revival window gate —
        // a turn-less session recovers as usual after the GUI reopens. Contrast: a tombstone with a working turn does not revive once out of the window
        // (endedSessionBeyondActivityWindowDoesNotReactivate).
        var registry = makeRegistry()
        registry = LivenessReducer.reduce(alive(at: baseTime), in: registry).registry
        registry = LivenessReducer.reduce(absent(at: baseTime.addingTimeInterval(3)), in: registry).registry
        registry = LivenessReducer.reduce(absent(at: baseTime.addingTimeInterval(9)), in: registry).registry
        guard case .ended(let presence, _) = phaseKind(registry) else {
            Issue.record("expected ended phase before window gate check")
            return
        }
        #expect(presence.lastActivityAt == nil)

        let beyond = LivenessReducer.reduce(
            alive(at: baseTime.addingTimeInterval(AgentMonitorConstants.recentSessionWindow + 3_600)),
            in: registry)
        guard case .present = phaseKind(beyond.registry) else {
            Issue.record("expected revival when no turn evidence bounds the window gate")
            return
        }
    }

    // MARK: - Freeze (a channel is not covered and nothing is held: neither present nor absent is declared)

    private func frozenEvent(at time: Date) -> SessionLivenessEvent {
        SessionLivenessEvent(
            sessionID: sessionID,
            liveness: .frozen,
            checkedAt: time)
    }

    @Test
    func frozenSuspendsExpiryBeyondHoldWindow() {
        // During the freeze the validity period stays at the freeze start: the decision clock moving on (even past the hold window) does not declare death —
        // "not seen is not declared dead".
        var registry = makeRegistry()
        registry = LivenessReducer.reduce(alive(at: baseTime), in: registry).registry
        var frozen = LivenessReducer.reduce(frozenEvent(at: baseTime.addingTimeInterval(3)), in: registry).registry
        frozen = LivenessReducer.reduce(frozenEvent(at: baseTime.addingTimeInterval(600)), in: frozen).registry

        guard case .present = phaseKind(frozen) else {
            Issue.record("expected present phase while frozen beyond hold TTL")
            return
        }
        guard let row = frozen.presenceRecords[sessionID] else {
            Issue.record("expected presence row while frozen")
            return
        }
        #expect(row.facts.frozenSince == baseTime.addingTimeInterval(3))
        #expect(row.facts.endedAt == nil)
    }

    @Test
    func absentAndAliveClearFrozenState() {
        // alive after freeze: freeze is cleared, the hold window refreshes, and real-time evaluation resumes.
        var registry = makeRegistry()
        registry = LivenessReducer.reduce(alive(at: baseTime), in: registry).registry
        registry = LivenessReducer.reduce(frozenEvent(at: baseTime.addingTimeInterval(3)), in: registry).registry

        let recovered = LivenessReducer.reduce(
            alive(at: baseTime.addingTimeInterval(9)), in: registry)
        guard case .present = phaseKind(recovered.registry) else {
            Issue.record("expected present phase after frozen recovery")
            return
        }
        #expect(recovered.registry.presenceRecords[sessionID]?.facts.frozenSince == nil)
        #expect(recovered.registry.presenceRecords[sessionID]?.facts.holdContact?.contactAt == baseTime.addingTimeInterval(9))

        // Absence likewise lifts the freeze: after lifting, it expires on the real-time clock (wrap-up when the holding window ends).
        var absentRegistry = makeRegistry()
        absentRegistry = LivenessReducer.reduce(alive(at: baseTime), in: absentRegistry).registry
        absentRegistry = LivenessReducer.reduce(frozenEvent(at: baseTime.addingTimeInterval(3)), in: absentRegistry).registry
        absentRegistry = LivenessReducer.reduce(absent(at: baseTime.addingTimeInterval(6)), in: absentRegistry).registry
        #expect(absentRegistry.presenceRecords[sessionID]?.facts.frozenSince == nil)

        let expired = LivenessReducer.reduce(absent(at: baseTime.addingTimeInterval(9)), in: absentRegistry)
        guard case .ended = phaseKind(expired.registry) else {
            Issue.record("expected ended phase after freeze lifted and hold window expired")
            return
        }
    }

    @Test
    func frozenBeyondCapEndsAsAbsent() {
        // Continuous freeze beyond the limit = the probe surface has died entirely; handled as absence: wrap up when the validity period expires.
        var registry = makeRegistry()
        registry = LivenessReducer.reduce(alive(at: baseTime), in: registry).registry
        let cap = PresenceWindowPolicy().frozenCap
        let frozen = LivenessReducer.reduce(frozenEvent(at: baseTime.addingTimeInterval(3)), in: registry).registry

        let beyond = LivenessReducer.reduce(
            frozenEvent(at: baseTime.addingTimeInterval(3 + cap + 1)), in: frozen)
        guard case .ended = phaseKind(beyond.registry) else {
            Issue.record("expected ended phase after frozen cap")
            return
        }
    }

    private func directTurn(_ id: SessionID, at time: Date) -> AgentObservation {
        AgentObservation(
            sessionID: id, occurredAt: time, observedAt: time, evidence: .directEvent,
            payload: .turn(
                turnKey: "first-turn", parentTurnKey: nil,
                observation: .started(TurnStartObservation(taskPrompt: "run"))))
    }
}
