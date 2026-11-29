import Foundation
import Testing
import SlashVibeDomain
import SlashVibeApplication

/// Presence lifecycle golden replay: interleaved observation and liveness stream → per-event freeze
/// (phase / display / user-visible effects). Serves as the equivalence baseline for reshaping the reduction pipeline —
/// assertions read only the public view (`sessions` phase, `shownPresences`, `AgentMonitorEffect`),
/// and do not touch the reducer's internal structure.
@Suite struct PresenceLifecycleGoldenTests {

    private let sessionID = SessionID(product: .codex, productSessionID: "golden-session")
    private let base = Date(timeIntervalSince1970: 1_783_000_000)
    private let windowPolicy = PresenceWindowPolicy()

    /// Per-event replay record: one in, one out; the serial folding matches coordinator ingest.
    struct Replay {
        let sessionID = SessionID(product: .codex, productSessionID: "golden-session")
        let base = Date(timeIntervalSince1970: 1_783_000_000)
        var registry = AgentPresenceIndex()

        mutating func obs(
            _ payload: AgentObservationPayload,
            at offset: TimeInterval,
            evidence: AgentObservationEvidence = .directEvent,
            executor: AncestorProcess? = nil
        ) -> [AgentMonitorEffect] {
            let time = base.addingTimeInterval(offset)
            let observation = AgentObservation(
                sessionID: sessionID, occurredAt: time, observedAt: time,
                evidence: evidence, payload: payload, executor: executor)
            let reduction = AgentObservationReducer.reduce(observation, in: registry)
            registry = reduction.registry
            return reduction.effects
        }

        mutating func liveness(
            _ liveness: MergedLiveness,
            at offset: TimeInterval,
            launchTimeOf: (Int32) -> ProcessLaunchTimeQuery = { _ in .unknown }
        ) -> [AgentMonitorEffect] {
            let reduction = LivenessReducer.reduce(
                SessionLivenessEvent(
                    sessionID: sessionID,
                    liveness: liveness,
                    checkedAt: base.addingTimeInterval(offset)),
                in: registry,
                launchTimeOf: launchTimeOf)
            registry = reduction.registry
            return reduction.effects
        }

        mutating func exhaustWithAbsentBeats(startingAt start: TimeInterval) -> TimeInterval {
            var beat = start
            repeat {
                beat += 3
                liveness(.absent(.bestEffort), at: beat)
            } while registry.sessions[sessionID].map({ phase(of: $0) != "ended" }) ?? false
            return beat
        }

        private func phase(of presence: AgentPresenceIndex.PresencePhase) -> String {
            switch presence {
            case .candidate: return "candidate"
            case .present: return "present"
            case .ended: return "ended"
            }
        }
    }

    private func turnStarted(_ key: String) -> AgentObservationPayload {
        .turn(turnKey: key, parentTurnKey: nil,
              observation: .started(TurnStartObservation(taskPrompt: "task")))
    }

    private func aliveAt(launchOffset: TimeInterval?) -> MergedLiveness {
        .alive(
            AgentProcessIdentity(
                pid: 1, launchTime: launchOffset.map { base.addingTimeInterval($0) },
                kind: .cliWindow),
            reliability: .bestEffort)
    }

    private func phaseKind(_ replay: Replay) -> String? {
        switch replay.registry.sessions[sessionID] {
        case .candidate: return "candidate"
        case .present: return "present"
        case .ended: return "ended"
        case nil: return nil
        }
    }

    private func shown(_ replay: Replay) -> Bool {
        replay.registry.shownPresences[sessionID] != nil
    }

    private func describe(_ effects: [AgentMonitorEffect]) -> [String] {
        effects.map {
            switch $0 {
            case .upsertCompletion(let presence):
                return "upsert:\(presence.id.productSessionID)"
            case .removeCompletion(let turnID):
                return "remove:\(turnID.turnKey)"
            case .drainResponseRoutes(let requestIDs):
                return "drain:\(requestIDs.count)"
            }
        }
    }

    // MARK: - A full lifecycle main chain: candidate → contact present → both windows exhausted → ended

    @Test
    func lifecycleFromCandidateThroughContactToEnd() {
        var replay = Replay()
        let holdWindow = windowPolicy.holdWindow(for: .bestEffort)
        let activityWindow = windowPolicy.activityWindow

        // Existence declaration: candidate, never projected.
        #expect(describe(replay.obs(.session(.started), at: 0, evidence: .persistedRecord)) == [])
        #expect(phaseKind(replay) == "candidate")
        #expect(!shown(replay))

        // direct activity: open the record and refresh the activity window → present and shown.
        #expect(describe(replay.obs(turnStarted("t1"), at: 1)) == [])
        #expect(phaseKind(replay) == "present")
        #expect(shown(replay))

        // Probe alive refreshes the hold window.
        #expect(describe(replay.liveness(aliveAt(launchOffset: nil), at: 10)) == [])
        #expect(phaseKind(replay) == "present")

        // After the hold window expires, the activity window is still valid → still present.
        replay.liveness(.absent(.bestEffort), at: 10 + holdWindow)
        #expect(phaseKind(replay) == "present")

        // Both windows passed: ended phase (endedAt = on-the-fly expiry, taking the later activity-window expiry).
        let finalBeat = replay.exhaustWithAbsentBeats(startingAt: 10 + holdWindow)
        #expect(finalBeat >= 1 + activityWindow)
        #expect(phaseKind(replay) == "ended")
        #expect(!shown(replay))
        guard case .ended(_, let endedAt)? = replay.registry.sessions[sessionID] else {
            Issue.record("expected ended phase")
            return
        }
        #expect(endedAt == base.addingTimeInterval(1 + activityWindow))
    }

    // MARK: - B probe resurrection: the ended verdict flips back, content unchanged

    @Test
    func probeResurrectionKeepsContent() {
        var replay = Replay()
        replay.obs(turnStarted("t1"), at: 1)
        replay.liveness(aliveAt(launchOffset: nil), at: 10)
        replay.exhaustWithAbsentBeats(startingAt: 10)
        #expect(phaseKind(replay) == "ended")

        // alive later than the end: a hold contact refresh resurrects; the working turn is preserved as is.
        #expect(describe(replay.liveness(aliveAt(launchOffset: nil), at: 400)) == [])
        #expect(phaseKind(replay) == "present")
        #expect(replay.registry[sessionID]?.presence.currentMainTurn?.id.turnKey == "t1")
    }

    // MARK: - C direct reopen (hard reopen): reset the whole record, the old turn does not linger

    @Test
    func directReopenResetsRecord() {
        var replay = Replay()
        replay.obs(turnStarted("t1"), at: 1)
        let firstEnd = replay.exhaustWithAbsentBeats(startingAt: 0)

        // direct later than the end: delete the record and rebuild, the new turn is present, the old turn does not linger.
        #expect(describe(replay.obs(turnStarted("t2"), at: firstEnd + 100)) == [])
        #expect(phaseKind(replay) == "present")
        #expect(replay.registry[sessionID]?.presence.currentMainTurn?.id.turnKey == "t2")
        #expect(replay.registry[sessionID]?.presence.turns.count == 1)

        // direct earlier than expiry is stale: ignored, no reopen and no rebuild.
        let secondEnd = replay.exhaustWithAbsentBeats(startingAt: firstEnd + 100)
        replay.obs(turnStarted("t3"), at: secondEnd - 10)
        #expect(phaseKind(replay) == "ended")
        #expect(replay.registry[sessionID]?.presence.currentMainTurn?.id.turnKey == "t2")
    }

    // MARK: - D ghost sweep: a never-contacted candidate is deleted once out of the window

    @Test
    func neverContactedCandidateIsSweptOutOfWindow() {
        var replay = Replay()
        replay.obs(.session(.started), at: 0, evidence: .persistedRecord)
        #expect(phaseKind(replay) == "candidate")

        // Clock passes the discovery window (content clock advances with liveness checkedAt) → sweep deletes the record.
        let window = SessionFreshnessPolicy().recentWindow
        replay.liveness(.absent(.bestEffort), at: window + 10)
        #expect(phaseKind(replay) == nil)
    }

    // MARK: - E candidate receives source-side end: removed without trace

    @Test
    func sourceEndOnNeverContactedCandidateRemovesSilently() {
        var replay = Replay()
        replay.obs(.session(.started), at: 0, evidence: .persistedRecord)
        #expect(describe(replay.obs(.session(.ended), at: 1)) == [])
        #expect(phaseKind(replay) == nil)
    }

    // MARK: - F zombie-turn death verdict: kill the turn, not the card (agent process)

    private func stampedExecutor(launchedAt offset: TimeInterval) -> AncestorProcess {
        AncestorProcess(
            pid: 4242, launchTime: base.addingTimeInterval(offset),
            executable: "agent", command: "agent run")
    }

    @Test
    func generationCheckAbortsWorkingTurnOfGoneExecutor() {
        // agent process still alive (query returns the same start time): keep working.
        var aliveExecutor = Replay()
        aliveExecutor.obs(turnStarted("g1"), at: 10, executor: stampedExecutor(launchedAt: 9))
        #expect(describe(aliveExecutor.liveness(
            aliveAt(launchOffset: 11), at: 11,
            launchTimeOf: { _ in .alive(self.base.addingTimeInterval(9)) })) == [])
        #expect(aliveExecutor.registry[sessionID]?.presence.status == .working)

        // agent process dead (queried on first bind): turn aborted, session still present, completion card released.
        var deadExecutor = Replay()
        deadExecutor.obs(turnStarted("g1"), at: 10, executor: stampedExecutor(launchedAt: 8))
        #expect(shown(deadExecutor))
        let effects = describe(deadExecutor.liveness(
            aliveAt(launchOffset: 12), at: 12,
            launchTimeOf: { _ in .gone }))
        #expect(effects == ["upsert:golden-session"])
        #expect(phaseKind(deadExecutor) == "present")
        #expect(deadExecutor.registry[sessionID]?.presence.status == .aborted)
    }

    // MARK: - G unknown session probe: no record is built, the clock still advances

    @Test
    func probeForUnknownSessionAdvancesClocksWithoutRecord() {
        var replay = Replay()
        replay.liveness(aliveAt(launchOffset: nil), at: 5)
        #expect(phaseKind(replay) == nil)
        #expect(replay.registry.allPresences.isEmpty)
        #expect(replay.registry.latestInputAt == base.addingTimeInterval(5))
    }
}
