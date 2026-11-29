import Foundation
import Testing
import SlashVibeDomain
import SlashVibeApplication

/// `mergeJumpAnchor` kind-priority merge: a CLI anchor always overrides a GUI anchor
/// ("prefer jumping to the CLI if there is one, otherwise jump to the GUI").
/// Within the same kind it is still "newer time wins, and at the same time direct wins".
@Suite struct JumpAnchorMergeTests {

    private let sessionID = SessionID(product: .codex, productSessionID: "merge-anchor")
    private let base = Date(timeIntervalSince1970: 1_783_000_000)

    private func reduce(_ registry: AgentPresenceIndex, _ anchor: JumpAnchor,
                        at time: Date, evidence: AgentObservationEvidence) -> AgentPresenceIndex {
        let observation = AgentObservation(
            sessionID: sessionID, occurredAt: time, observedAt: time,
            evidence: evidence, payload: .session(.jumpAnchor(anchor)))
        return AgentObservationReducer.reduce(observation, in: registry).registry
    }

    private func presence(_ registry: AgentPresenceIndex) -> AgentPresence? {
        guard case .present(let presence, _) = registry.sessions[sessionID] else { return nil }
        return presence
    }

    private func makeRegistry() -> AgentPresenceIndex {
        let start = AgentObservation(
            sessionID: sessionID, occurredAt: base, observedAt: base,
            evidence: .directEvent, payload: .session(.started))
        var registry = AgentObservationReducer.reduce(start, in: AgentPresenceIndex()).registry
        // direct .started builds a candidate, and the probe's .alive moves it to present.
        registry = LivenessReducer.reduce(
            SessionLivenessEvent(
                sessionID: sessionID, liveness: .alive(AgentProcessIdentity(pid: 7001, launchTime: nil, kind: .guiApp), reliability: .authoritative),
                checkedAt: base.addingTimeInterval(0.5)),
            in: registry).registry
        return registry
    }

    enum AnchorArrivalOrder: Sendable, CaseIterable {
        case guiFirstThenCli
        case cliFirstThenGui
    }

    @Test(arguments: AnchorArrivalOrder.allCases)
    func cliAnchorWinsOverGuiAnchorRegardlessOfArrivalOrder(order: AnchorArrivalOrder) {
        var registry = makeRegistry()
        let guiAnchor = JumpAnchor.application(.codexThread(id: "t1"))
        let cliAnchor = JumpAnchor.terminal(.appleTerminalTab(tty: "/dev/ttys000"))
        switch order {
        case .guiFirstThenCli:
            // The hook gives the GUI deep link first (direct); after the rebuild it gives the CLI terminal anchor (persisted, older).
            registry = reduce(registry, guiAnchor,
                              at: base.addingTimeInterval(100), evidence: .directEvent)
            #expect(presence(registry)?.jumpAnchor == guiAnchor)
            registry = reduce(registry, cliAnchor, at: base, evidence: .persistedRecord)
        case .cliFirstThenGui:
            registry = reduce(registry, cliAnchor, at: base, evidence: .directEvent)
            #expect(presence(registry)?.jumpAnchor == cliAnchor)
            // A newer GUI deep link arrives → keep the CLI one.
            registry = reduce(registry, guiAnchor,
                              at: base.addingTimeInterval(100), evidence: .directEvent)
        }
        #expect(presence(registry)?.jumpAnchor == cliAnchor)
    }

    @Test
    func sameKindNewerWinsWithinKind() {
        var registry = makeRegistry()
        registry = reduce(registry, .application(.codexThread(id: "old")),
                          at: base, evidence: .directEvent)
        registry = reduce(registry, .application(.codexThread(id: "new")),
                          at: base.addingTimeInterval(100), evidence: .directEvent)
        #expect(presence(registry)?.jumpAnchor == .application(.codexThread(id: "new")))
    }

}
