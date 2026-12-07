import Foundation
import SlashVibeDeviceProtocols
import SlashVibeDomain
import Testing
@testable import SlashVibeInfrastructure

/// The agent-program-running gate of discovery, run against every agent's real ingress (design/read-layer.md "Unified admission and
/// lifecycle"). The decision is `SessionAdmission.decide`; this suite checks that each ingress hands it the right facts: a new
/// session waits while no agent program runs and is discovered on the next round, and a tracked session is kept meanwhile.
/// `IngressWorlds.make` is an exhaustive switch over `AgentProduct`, so a new agent cannot skip the scenario.
@Suite struct IngressGateConformanceTests {

    private func startedIDs(_ batches: [[AgentObservation]]) -> Set<String> {
        Set(batches.flatMap { $0 }.compactMap { observation in
            if case .session(.started) = observation.payload { return observation.sessionID.productSessionID }
            return nil
        })
    }

    @Test(arguments: AgentProduct.allCases)
    func newSessionWaitsForAgentProgramWhileTrackedOnesAreKept(product: AgentProduct) async throws {
        let world = try await IngressWorlds.make(product: product)
        defer { Task { await world.teardown() } }

        // A persisted record alone builds no card.
        await world.reconcile()
        #expect(await world.drainBatches().allSatisfy(\.isEmpty))
        #expect(await world.trackedSessionIDs().isEmpty)

        await world.setAgentProgramRunning(true)
        await world.reconcile()
        #expect(startedIDs(await world.drainBatches()) == [IngressWorlds.firstSessionID])
        #expect(await world.trackedSessionIDs() == [IngressWorlds.firstSessionID])

        // With the agent program off again the tracked session stays, and the new one waits.
        await world.setAgentProgramRunning(false)
        try await world.addSecondSession()
        await world.reconcile()
        #expect(startedIDs(await world.drainBatches()).isEmpty)
        #expect(await world.trackedSessionIDs() == [IngressWorlds.firstSessionID])

        await world.setAgentProgramRunning(true)
        await world.reconcile()
        #expect(startedIDs(await world.drainBatches()) == [IngressWorlds.secondSessionID])
        #expect(await world.trackedSessionIDs() == [IngressWorlds.firstSessionID, IngressWorlds.secondSessionID])
    }
}
