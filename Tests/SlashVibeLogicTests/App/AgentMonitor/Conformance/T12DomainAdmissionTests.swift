import Foundation
import SlashVibeApplication
import SlashVibeDomain
import Testing

/// Disk records only build candidates; they become present only after contact (design/perception.md "Bookkeeping").
///
/// Invariants (act on the domain reducer layer, **bypassing the producer gate** and feeding the reducer directly — even if some disk
/// source of truth forgot to add an admission gate, the following semantics are still guaranteed by structure):
/// 1. **Persisted discovery is invisible**: persisted started / descriptor / turn replay only builds
///    hidden candidates (`candidatePresences`) — no snapshot projection, no completion notification;
/// 2. **alive contact turns it present**: probe `.alive` turns a candidate present (visible, content kept),
///    and at the moment it turns present a zombie turn is judged dead silently (no historical completion notification is re-sent);
/// 3. **direct events are distinguished by type** (design/perception.md "Bookkeeping"): non-SessionStart direct
///    (.turn/.activity = UserPromptSubmit/PreToolUse/…/PermissionRequest) is real
///    activity proof → turns present immediately; SessionStart direct (.session started/
///    descriptor/jumpAnchor bundle) is a process initialization event that transient processes also trigger (Claude
///    #23932 ghost), so it only builds/updates a candidate (ghost gate), and probe `.alive`
///    turns it present. A ghost session_id never gets a non-SessionStart event → never present → removed without trace;
/// 4. **persisted source-side end**: when a candidate receives persisted `.ended` (ingress eviction) it is removed without trace.
///
/// Assertions are on the reducer layer and apply to every disk-truth provider (no per-provider fixture needed).
@Suite struct T12DomainAdmissionTests {

    private static let baseTime = Date(timeIntervalSince1970: 1_783_000_000)

    // MARK: - Scenario 1: persisted discovery is invisible, alive turns it present

    @Test(arguments: [AgentProduct.codex, AgentProduct.claudeCode])
    func persistedDiscoveryStaysHiddenUntilAlivePromotes(product: AgentProduct) {
        let id = SessionID(product: product, productSessionID: "t12-hidden")
        var registry = AgentPresenceIndex()

        Self.reduce(Self.discoveryBatch(id: id), into: &registry)

        // Discovery-layer candidate: content already reduced (descriptor + working turn) but not projected to the snapshot.
        #expect(registry.candidatePresences[id] != nil)
        #expect(registry.presentPresences.isEmpty)

        // alive contact turns it present: visible, content kept.
        registry = Self.liveness(
            SessionLivenessEvent(
                sessionID: id, liveness: .alive(AgentProcessIdentity(pid: 7001, launchTime: nil, kind: .guiApp), reliability: .authoritative),
                checkedAt: Self.baseTime.addingTimeInterval(60)),
            in: registry)
        let presence = registry.presentPresences[id]
        #expect(presence != nil)
        #expect(presence?.session.workingDirectory == "/tmp/proj")
        #expect(presence?.currentMainTurn?.state.isTerminal == false)
    }

    // MARK: - Scenario 2: SessionStart direct does not turn present (ghost gate)

    @Test(arguments: [AgentProduct.codex, AgentProduct.claudeCode])
    func directSessionStartStaysDiscovered(product: AgentProduct) {
        let id = SessionID(product: product, productSessionID: "t12-sessionstart")
        var registry = AgentPresenceIndex()
        Self.reduce(Self.discoveryBatch(id: id), into: &registry)
        #expect(registry.candidatePresences[id] != nil)
        #expect(registry.presentPresences.isEmpty)

        // The SessionStart bundle (.session) is a process initialization event that transient processes also trigger
        // (Claude #23932 ghost) → only update the candidate metadata and stay a candidate; probe
        // .alive turns it present. The descriptor merges into the candidate and no presence fact is written.
        let hookDescriptor = AgentObservation(
            sessionID: id,
            occurredAt: Self.baseTime.addingTimeInterval(120),
            observedAt: Self.baseTime.addingTimeInterval(120),
            evidence: .directEvent,
            payload: .session(.descriptor(SessionDescriptorObservation(
                title: "fresh title", workingDirectory: nil))))
        Self.reduce([hookDescriptor], into: &registry)

        #expect(registry.presentPresences.isEmpty)
        let candidatePresence = registry.candidatePresences[id]
        #expect(candidatePresence != nil)
        #expect(candidatePresence?.session.title == "fresh title")

        // Only probe .alive turns it present.
        registry = Self.liveness(
            SessionLivenessEvent(
                sessionID: id, liveness: .alive(AgentProcessIdentity(pid: 7001, launchTime: nil, kind: .guiApp), reliability: .authoritative),
                checkedAt: Self.baseTime.addingTimeInterval(130)),
            in: registry)
        #expect(registry.presentPresences[id]?.session.title == "fresh title")
    }

    // MARK: - Scenario 3: ghost invariant — SessionStart/SessionEnd direct is never present

    @Test(arguments: [AgentProduct.codex, AgentProduct.claudeCode])
    func directSessionStartOnUnknownBuildsDiscoveredNotActive(product: AgentProduct) {
        // Simulate the Claude #23932 ghost: send a spurious SessionStart direct for a session_id that does not exist on disk.
        // A ghost session_id never gets a non-SessionStart event.
        let ghostID = SessionID(product: product, productSessionID: "t12-ghost-startup")
        var registry = AgentPresenceIndex()

        let sessionStart = AgentObservation(
            sessionID: ghostID,
            occurredAt: Self.baseTime,
            observedAt: Self.baseTime,
            evidence: .directEvent,
            payload: .session(.started))
        Self.reduce([sessionStart], into: &registry)

        // SessionStart direct only builds a hidden candidate and does not enter the present set — the ghost is invisible.
        #expect(registry.presentPresences.isEmpty)
        #expect(registry.candidatePresences[ghostID] != nil)

        // A ghost may resend SessionStart (a transient process triggers multiple times) — on a known session .started
        // is .duplicate and still not present.
        Self.reduce([sessionStart], into: &registry)
        #expect(registry.presentPresences.isEmpty)
        #expect(registry.candidatePresences[ghostID] != nil)

        // Ghost terminal SessionEnd direct: the discovery-layer candidate is removed without trace (no tombstone), never active.
        let sessionEnd = AgentObservation(
            sessionID: ghostID,
            occurredAt: Self.baseTime.addingTimeInterval(1),
            observedAt: Self.baseTime.addingTimeInterval(1),
            evidence: .directEvent,
            payload: .session(.ended))
        Self.reduce([sessionEnd], into: &registry)
        #expect(registry.presentPresences.isEmpty)
        #expect(registry.sessions[ghostID] == nil)
    }

    // MARK: - Scenario 4: non-SessionStart direct is admitted directly on an unknown session (sub-second display)

    @Test(arguments: [AgentProduct.codex, AgentProduct.claudeCode])
    func directTurnOnUnknownAdmitsActive(product: AgentProduct) {
        // resume / first-message scenario: after a tombstone pass-through or when a hook arrives before the ingress rescan,
        // the first direct event is UserPromptSubmit (.turn), not SessionStart.
        // Non-SessionStart direct is real activity proof → turns present directly (design/perception.md "Bookkeeping"),
        // no need to wait for probe .alive — sub-second display.
        let id = SessionID(product: product, productSessionID: "t12-turn-admit")
        var registry = AgentPresenceIndex()

        let promptSubmit = AgentObservation(
            sessionID: id,
            occurredAt: Self.baseTime,
            observedAt: Self.baseTime,
            evidence: .directEvent,
            payload: .turn(
                turnKey: "first-turn", parentTurnKey: nil,
                observation: .started(TurnStartObservation(taskPrompt: "first message"))))
        Self.reduce([promptSubmit], into: &registry)

        #expect(registry.candidatePresences.isEmpty)
        let present = registry.presentPresences[id]
        #expect(present != nil)
        #expect(present?.currentMainTurn?.id.turnKey == "first-turn")
        #expect(present?.currentMainTurn?.state.isTerminal == false)
    }

    // MARK: - Scenario 5: persisted source-side end is removed without trace

    @Test()
    func persistedEndedDiscardsCandidateWithoutTombstone() {
        let id = SessionID(product: .codex, productSessionID: "t12-evicted")
        var registry = AgentPresenceIndex()
        Self.reduce(Self.discoveryBatch(id: id), into: &registry)

        let ended = AgentObservation(
            sessionID: id,
            occurredAt: Self.baseTime.addingTimeInterval(10),
            observedAt: Self.baseTime.addingTimeInterval(10),
            evidence: .persistedRecord,
            payload: .session(.ended))
        Self.reduce([ended], into: &registry)

        // ingress evicts the candidate: removed without a tombstone (the ended semantics of the active path are unchanged,
        // covered by LivenessReducerTests / EndedRevivalTests).
        #expect(registry.sessions[id] == nil)
    }

    // MARK: - Helpers

    private static func reduce(
        _ observations: [AgentObservation],
        into registry: inout AgentPresenceIndex
    ) {
        for observation in observations {
            registry = AgentObservationReducer.reduce(observation, in: registry).registry
        }
    }

    private static func liveness(
        _ update: SessionLivenessEvent,
        in registry: AgentPresenceIndex
    ) -> AgentPresenceIndex {
        LivenessReducer.reduce(update, in: registry).registry
    }

    /// Disk discovery batch: started + descriptor + replayed working turn.
    private static func discoveryBatch(id: SessionID) -> [AgentObservation] {
        let started = AgentObservation(
            sessionID: id, occurredAt: baseTime, observedAt: baseTime,
            evidence: .persistedRecord, payload: .session(.started))
        let descriptor = AgentObservation(
            sessionID: id, occurredAt: baseTime, observedAt: baseTime,
            evidence: .persistedRecord,
            payload: .session(.descriptor(SessionDescriptorObservation(
                title: nil, workingDirectory: "/tmp/proj"))))
        let turnStart = AgentObservation(
            sessionID: id, occurredAt: baseTime.addingTimeInterval(1),
            observedAt: baseTime.addingTimeInterval(1),
            evidence: .persistedRecord,
            payload: .turn(
                turnKey: "replayed-turn", parentTurnKey: nil,
                observation: .started(TurnStartObservation(taskPrompt: "replayed"))))
        return [started, descriptor, turnStart]
    }
}
