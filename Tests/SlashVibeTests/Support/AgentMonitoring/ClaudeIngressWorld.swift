import Foundation
import SlashVibeDeviceProtocols
import SlashVibeDomain
@testable import SlashVibeInfrastructure

/// Claude's entry in `IngressWorlds`: `ClaudeReadLayerWorld` in registry-held CLI mode, where an agent program is a live `claude`
/// process or the desktop app (design/agents/claude.md "Discovery").
struct ClaudeIngressWorld: IngressWorld {
    let world: ClaudeReadLayerWorld
    let agentProgramRunning: MutableFlag

    static func make() async throws -> ClaudeIngressWorld {
        let agentProgramRunning = MutableFlag(false)
        let world = try await ClaudeReadLayerWorld.make(
            livePIDs: { agentProgramRunning.isSet ? [6001] : [] },
            registryLivePIDs: { [6001, 6002] },
            clock: { IngressWorlds.now }
        ) { dirs in
            try writeSession(dirs: dirs, name: IngressWorlds.firstSessionID, pid: 6001)
        }
        return ClaudeIngressWorld(world: world, agentProgramRunning: agentProgramRunning)
    }

    func setAgentProgramRunning(_ running: Bool) async {
        agentProgramRunning.isSet = running
        world.nextProbeRound()
    }

    func addSecondSession() async throws {
        try Self.writeSession(dirs: world.dirs, name: IngressWorlds.secondSessionID, pid: 6002)
    }

    func reconcile() async {
        await world.reconcileSources()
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

    /// A held CLI session: a transcript with one human turn an hour ago, and the registry entry of the process holding it.
    private static func writeSession(dirs: ClaudeReadLayerFixtureDirs, name: String, pid: Int32) throws {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        let line = """
        {"type":"user","promptId":"turn-1","message":{"content":"hello"},"origin":{"kind":"human"},\
        "timestamp":"\(formatter.string(from: IngressWorlds.now.addingTimeInterval(-3_600)))","cwd":"/tmp/proj"}
        """
        _ = try ClaudeReadLayerWorld.writeTranscript(
            dirs: dirs,
            name: name,
            lines: [line],
            modifiedAt: IngressWorlds.now.addingTimeInterval(-3_600))
        try ClaudeReadLayerWorld.writeRegistryEntry(
            dirs: dirs,
            pid: pid,
            sessionID: name,
            startedAt: IngressWorlds.now.addingTimeInterval(-3_600),
            updatedAt: IngressWorlds.now.addingTimeInterval(-3_600))
    }
}
