import Foundation
import SlashVibeDeviceProtocols
import SlashVibeApplication
import SlashVibeDomain
import Testing

/// Coordinator lifecycle regression: terminal shutdown drains the buffered
/// batches after source finish, then ends the outbound stream; a direct turn does not lose claim fields after a claim creates the card.
@Suite struct AgentMonitorCoordinatorLifecycleTests {

    private let sessionID = SessionID(product: .codex, productSessionID: "lifecycle-thread")
    private let startedAt = Date(timeIntervalSince1970: 1_783_000_000)
    private let anchor = JumpAnchor.application(.codexThread(id: "lifecycle-thread"))

    @Test
    func startupClaimSurvivesDirectTurnStart() async throws {
        let coordinator = makeAgentMonitorCoordinatorForTest()
        let source = BufferedObservationSource()
        await coordinator.attach(source)

        source.emit(startupClaim())
        try await waitUntil { await coordinator.latestSnapshot() != nil }
        await coordinator.ingest([directTurnStart()])

        let presence = try #require(await coordinator.latestSnapshot()?.presences[sessionID])
        #expect(presence.session.workingDirectory == "/Users/user")
        #expect(presence.jumpAnchor == anchor)

        source.finish()
        await coordinator.shutdown()
    }

    @Test
    func shutdownDrainsFinishedSourceBeforeBecomingTerminal() async throws {
        let coordinator = makeAgentMonitorCoordinatorForTest()
        let source = BufferedObservationSource()

        // First put the batch into the AsyncStream buffer, then attach and shutdown immediately, deterministically covering
        // the terminal drain window where "the producer has finished and the consumer has not yet reduced".
        source.emit(startupClaim() + [directTurnStart()])
        source.finish()
        await coordinator.attach(source)
        await coordinator.shutdown()

        let presence = try #require(await coordinator.latestSnapshot()?.presences[sessionID])
        #expect(presence.session.workingDirectory == "/Users/user")
        #expect(presence.jumpAnchor == anchor)
    }

    private func startupClaim() -> [AgentObservation] {
        AgentPresenceClaim(
            sessionID: sessionID,
            operability: .anchorable(anchor),
            descriptor: SessionDescriptorObservation(
                title: "Lifecycle regression",
                workingDirectory: "/Users/user"
            ),
            occurredAt: startedAt
        ).persistedObservations(observedAt: startedAt.addingTimeInterval(1))
    }

    private func directTurnStart() -> AgentObservation {
        AgentObservation(
            sessionID: sessionID,
            occurredAt: startedAt.addingTimeInterval(2),
            observedAt: startedAt.addingTimeInterval(2),
            evidence: .directEvent,
            payload: .turn(
                turnKey: "turn-1",
                parentTurnKey: nil,
                observation: .started(TurnStartObservation(taskPrompt: "Keep the claim complete"))
            )
        )
    }

    private func waitUntil(
        _ predicate: @escaping @Sendable () async -> Bool
    ) async throws {
        for _ in 0..<100 {
            if await predicate() { return }
            try await Task.sleep(for: .milliseconds(10))
        }
        throw LifecycleTimeoutError()
    }
}

private struct LifecycleTimeoutError: Error {}
