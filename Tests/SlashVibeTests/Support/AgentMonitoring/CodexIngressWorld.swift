import Foundation
import SlashVibeDeviceProtocols
import SlashVibeDomain
@testable import SlashVibeInfrastructure

/// Codex's entry in `IngressWorlds`: `CodexReadLayerWorld` in GUI mode, where an agent program is the desktop app or a CLI window
/// (design/agents/codex.md "Discovery"). The world opens no CLI window, so the desktop app alone decides the gate.
struct CodexIngressWorld: IngressWorld {
    let world: CodexReadLayerWorld
    let appRunning: MutableAppRunning

    static func make() async throws -> CodexIngressWorld {
        let appRunning = MutableAppRunning(false)
        let world = try await CodexReadLayerWorld.make(appRunning: appRunning) { dirs in
            try writeSession(dirs: dirs, id: IngressWorlds.firstSessionID)
        }
        return CodexIngressWorld(world: world, appRunning: appRunning)
    }

    func setAgentProgramRunning(_ running: Bool) async {
        appRunning.running = running
        // The reachability memo lives one second on the world clock; move past it so the next round sees the new state.
        world.clockBox.now = world.clockBox.now.addingTimeInterval(5)
    }

    func addSecondSession() async throws {
        try Self.writeSession(dirs: world.dirs, id: IngressWorlds.secondSessionID)
    }

    func reconcile() async {
        await world.reconcileThreads()
    }

    func drainBatches() async -> [[AgentObservation]] {
        await world.drainBatches()
    }

    func trackedSessionIDs() async -> Set<String> {
        Set(await world.ingress.mappedRolloutFiles().keys.map(\.productSessionID))
    }

    func teardown() async {
        await world.teardown()
    }

    /// A listed thread: a rollout file and a threads row whose recency is one minute before the world clock.
    private static func writeSession(dirs: CodexReadLayerFixtureDirs, id: String) throws {
        let url = try CodexReadLayerWorld.writeRollout(
            dirs: dirs, threadID: id, lineTime: IngressWorlds.now.addingTimeInterval(-60))
        try CodexReadLayerWorld.insertThread(
            dirs: dirs, id: id, rolloutPath: url.path,
            recencyAt: IngressWorlds.now.addingTimeInterval(-60))
    }
}
