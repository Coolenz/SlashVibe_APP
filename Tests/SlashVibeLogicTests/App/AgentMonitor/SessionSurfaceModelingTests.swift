import Foundation
import Testing
import SlashVibeDomain
import SlashVibeApplication

/// Regression tests for the unified `SessionSurface` modeling: presence defaults + `mergeSurface` reduction
/// (last-writer-wins, idempotent for equal values, a completing attribute does not create a session on its own, dual-slot write-back).
/// Derivation (rollout registration branch) and consumption (yield / anchor) are covered by CodexJumpAnchorTests and
/// HookLaneApprovalYieldTests.
@Suite struct SessionSurfaceModelingTests {

    private let sessionID = SessionID(product: .codex, productSessionID: "surface-thread")
    private let base = Date(timeIntervalSince1970: 1_783_000_000)

    private func reduce(
        _ registry: AgentPresenceIndex,
        _ surface: SessionSurface,
        at time: Date,
        evidence: AgentObservationEvidence
    ) -> AgentObservationReduction {
        let observation = AgentObservation(
            sessionID: sessionID, occurredAt: time, observedAt: time,
            evidence: evidence, payload: .session(.surface(surface)))
        return AgentObservationReducer.reduce(observation, in: registry)
    }

    private func presence(_ registry: AgentPresenceIndex) -> AgentPresence? {
        guard case .present(let presence, _) = registry.sessions[sessionID] else { return nil }
        return presence
    }

    private func makeActiveRegistry() -> AgentPresenceIndex {
        let start = AgentObservation(
            sessionID: sessionID, occurredAt: base, observedAt: base,
            evidence: .directEvent, payload: .session(.started))
        var registry = AgentObservationReducer.reduce(start, in: AgentPresenceIndex()).registry
        registry = LivenessReducer.reduce(
            SessionLivenessEvent(
                sessionID: sessionID,
                liveness: .alive(
                    AgentProcessIdentity(pid: 7001, launchTime: nil, kind: .guiApp),
                    reliability: .authoritative),
                checkedAt: base.addingTimeInterval(0.5)),
            in: registry).registry
        return registry
    }

    @Test func surfaceObservationAloneDoesNotCreateSession() {
        // A completing attribute is not evidence of liveness: an unknown session receiving .surface does not create a card (same as approvalPolicy).
        let reduction = reduce(AgentPresenceIndex(), .gui, at: base, evidence: .persistedRecord)
        #expect(reduction.registry.sessions[sessionID] == nil)
    }

    @Test func claimSurfaceWritesActiveSlotAndLatestWins() {
        var registry = makeActiveRegistry()
        #expect(presence(registry)?.surface == .unknown)

        registry = reduce(registry, .gui, at: base.addingTimeInterval(1), evidence: .persistedRecord).registry
        #expect(presence(registry)?.surface == .gui)

        // last-writer-wins: a later discovery that revises the verdict (e.g. a GUI session resumed into a terminal and then held by a window)
        // overrides the old value — both definite values come from liveness evidence at discovery time, and there is no out-of-order old value to guard against rollback.
        registry = reduce(registry, .cli, at: base.addingTimeInterval(2), evidence: .persistedRecord).registry
        #expect(presence(registry)?.surface == .cli)
    }

}
