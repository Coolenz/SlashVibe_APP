import Foundation
import SlashVibeDeviceProtocols
import SlashVibeDomain

/// What a cross-ingress scenario needs from one agent's read-layer world. Each scenario runs against every agent through this
/// surface; an agent's own behavior beyond it stays in that agent's tests.
protocol IngressWorld: Sendable {
    /// Flips whether an agent program of this product is running: the fact `SessionAdmission.decide` gates on.
    func setAgentProgramRunning(_ running: Bool) async
    /// Adds a second discoverable session, `IngressWorlds.secondSessionID`, to the agent's index.
    func addSecondSession() async throws
    /// Drives one discovery round: the manifest TTL reconciliation, or the read tick for an agent without a manifest stream.
    func reconcile() async
    /// Waits for the pipeline to settle and takes every observation batch that arrived since the last call.
    func drainBatches() async -> [[AgentObservation]]
    /// Product session ids the ingress tracks right now.
    func trackedSessionIDs() async -> Set<String>
    func teardown() async
}

/// One world per agent, for the scenarios that run against every agent. The switch is exhaustive: a new `AgentProduct` case must
/// provide a world here before the scenarios compile again.
enum IngressWorlds {
    static let now = Date(timeIntervalSince1970: 1_783_000_000)
    static let firstSessionID = "gate-first"
    static let secondSessionID = "gate-second"

    /// A world with no agent program running and one discoverable session, `firstSessionID`, already in the agent's index.
    static func make(product: AgentProduct) async throws -> any IngressWorld {
        switch product {
        case .claudeCode:
            return try await ClaudeIngressWorld.make()
        case .codex:
            return try await CodexIngressWorld.make()
        case .openCode:
            return try await OpenCodeReadLayerWorld.make(
                sessions: [(id: firstSessionID, idleMSAgo: 10_000, archived: false)])
        case .grokBot:
            let world = try GrokBotReadLayerWorld(running: false)
            try world.writeRoster([GrokBotReadLayerWorld.row(firstSessionID, name: "first")])
            await world.ingress.activate()
            return world
        }
    }
}
