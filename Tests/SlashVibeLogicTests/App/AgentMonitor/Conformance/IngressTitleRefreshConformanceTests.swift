import Foundation
import SlashVibeDeviceProtocols
import SlashVibeDomain
import Testing
@testable import SlashVibeInfrastructure

/// Machine anchor for the `PersistedSessionOwner` live title contract: a title change in a re-projected manifest
/// must land as a descriptor observation and must not be blocked by the tool-reachability gate (the gate only blocks creating cards for new discoveries).
/// A manual user rename arrives through the provider index (threads name / GUI store title / registry name)
/// re-projection; this suite guarantees it propagates to already-built sessions. Rule text:
/// docs/modules/AgentMonitoring/design/read-layer.md, section "Title rules".
@Suite struct IngressTitleRefreshConformanceTests {

    private static let now = Date(timeIntervalSince1970: 1_783_000_000)
    private static let idA = "aaaaaaaa-0000-0000-0000-000000000001"

    private func descriptorTitles(
        _ observations: [AgentObservation], sessionID: SessionID
    ) -> [String] {
        observations.compactMap { obs in
            guard obs.sessionID == sessionID,
                  case .session(.descriptor(let desc)) = obs.payload,
                  let title = desc.title else { return nil }
            return title
        }
    }

    // MARK: - Codex

    @Test
    func codexRenameThroughThreadsNameRefreshesTitle() async throws {
        let world = try await CodexReadLayerWorld.make(
            appRunning: MutableAppRunning(true)
        ) { dirs in
            let url = try CodexReadLayerWorld.writeRollout(
                dirs: dirs, threadID: Self.idA, lineTime: Self.now.addingTimeInterval(-60))
            try CodexReadLayerWorld.insertThread(
                dirs: dirs, id: Self.idA, rolloutPath: url.path,
                recencyAt: Self.now.addingTimeInterval(-60))
        }
        defer { Task { await world.teardown() } }
        let initial = await world.flatBatches()
        #expect(initial.contains { $0.payload == .session(.started) })

        try CodexReadLayerWorld.execSQL(
            dirs: world.dirs,
            "UPDATE threads SET name = 'Renamed title' WHERE id = '\(Self.idA)'")
        await world.reconcileThreads()

        let sessionID = SessionID(product: .codex, productSessionID: Self.idA)
        #expect(descriptorTitles(await world.flatBatches(), sessionID: sessionID)
                == ["Renamed title"])
    }

    @Test
    func codexTitleRefreshBypassesReachabilityGate() async throws {
        let appRunning = MutableAppRunning(true)
        let world = try await CodexReadLayerWorld.make(appRunning: appRunning) { dirs in
            let url = try CodexReadLayerWorld.writeRollout(
                dirs: dirs, threadID: Self.idA, lineTime: Self.now.addingTimeInterval(-60))
            try CodexReadLayerWorld.insertThread(
                dirs: dirs, id: Self.idA, rolloutPath: url.path,
                recencyAt: Self.now.addingTimeInterval(-60))
        }
        defer { Task { await world.teardown() } }
        let initial = await world.flatBatches()
        #expect(initial.contains { $0.payload == .session(.started) })

        appRunning.running = false
        try CodexReadLayerWorld.execSQL(
            dirs: world.dirs,
            "UPDATE threads SET name = 'Rename arriving after close' WHERE id = '\(Self.idA)'")
        await world.reconcileThreads()

        let sessionID = SessionID(product: .codex, productSessionID: Self.idA)
        #expect(descriptorTitles(await world.flatBatches(), sessionID: sessionID)
                == ["Rename arriving after close"])
    }

    // MARK: - Claude

    /// Registry discovery creates a card (no name) -> GUI store rename arrives -> descriptor observation.
    @Test
    func claudeGuiStoreTitleChangeRefreshesTrackedSession() async throws {
        let world = try await ClaudeReadLayerWorld.make(
            appRunning: MutableAppRunning(true),
            registryLivePIDs: { [42] },
            clock: { Self.now },
            prepare: { dirs in
                _ = try ClaudeReadLayerWorld.writeTranscript(
                    dirs: dirs, name: Self.idA, lines: [],
                    modifiedAt: Self.now.addingTimeInterval(-60))
                try ClaudeReadLayerWorld.writeRegistryEntry(
                    dirs: dirs, pid: 42, sessionID: Self.idA,
                    startedAt: Self.now.addingTimeInterval(-120),
                    updatedAt: Self.now.addingTimeInterval(-60))
            }
        )
        defer { Task { await world.teardown() } }
        _ = await world.flatBatches()

        try ClaudeReadLayerWorld.writeGuiEntry(
            dirs: world.dirs, cliSessionID: Self.idA, title: "Desktop rename",
            lastActivityAt: Self.now.addingTimeInterval(-30))
        await world.reconcileSources()

        let sessionID = SessionID(product: .claudeCode, productSessionID: Self.idA)
        #expect(descriptorTitles(await world.flatBatches(), sessionID: sessionID)
                == ["Desktop rename"])
    }

    /// A GUI store rename still arrives after all tools are turned off (updates to tracked sessions precede the reachability gate).
    @Test
    func claudeTitleRefreshBypassesReachabilityGate() async throws {
        let appRunning = MutableAppRunning(true)
        let world = try await ClaudeReadLayerWorld.make(
            livePIDs: { [] },
            appRunning: appRunning,
            registryLivePIDs: { [42] },
            clock: { Self.now },
            prepare: { dirs in
                _ = try ClaudeReadLayerWorld.writeTranscript(
                    dirs: dirs, name: Self.idA, lines: [],
                    modifiedAt: Self.now.addingTimeInterval(-60))
                try ClaudeReadLayerWorld.writeRegistryEntry(
                    dirs: dirs, pid: 42, sessionID: Self.idA,
                    startedAt: Self.now.addingTimeInterval(-120),
                    updatedAt: Self.now.addingTimeInterval(-60))
            }
        )
        defer { Task { await world.teardown() } }
        _ = await world.flatBatches()

        // All tools are off: no `claude` process and the desktop app has quit. The next round reads it.
        appRunning.running = false
        world.nextProbeRound()
        try ClaudeReadLayerWorld.writeGuiEntry(
            dirs: world.dirs, cliSessionID: Self.idA, title: "Rename arriving after close",
            lastActivityAt: Self.now.addingTimeInterval(-30))
        await world.reconcileSources()

        let sessionID = SessionID(product: .claudeCode, productSessionID: Self.idA)
        #expect(descriptorTitles(await world.flatBatches(), sessionID: sessionID)
                == ["Rename arriving after close"])
    }

    /// A title change on a GUI-only card (no transcript) also lands as a descriptor observation.
    @Test
    func claudeGuiOnlyTitleChangeEmitsDescriptor() async throws {
        let world = try await ClaudeReadLayerWorld.make(
            appRunning: MutableAppRunning(true),
            prepare: { dirs in
                try ClaudeReadLayerWorld.writeGuiEntry(
                    dirs: dirs, cliSessionID: Self.idA, title: "Old title")
            }
        )
        defer { Task { await world.teardown() } }
        _ = await world.flatBatches()

        try ClaudeReadLayerWorld.writeGuiEntry(
            dirs: world.dirs, cliSessionID: Self.idA, title: "New title")
        await world.reconcileSources()

        let sessionID = SessionID(product: .claudeCode, productSessionID: Self.idA)
        #expect(descriptorTitles(await world.flatBatches(), sessionID: sessionID)
                == ["New title"])
    }
}
