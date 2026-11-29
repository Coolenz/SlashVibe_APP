import Foundation
@testable import SlashVibeApplication
import SlashVibeDomain
import SlashVibeDeviceProtocols
@testable import SlashVibeInfrastructure
import Testing

@Suite struct ClaudeTranscriptLocatorTests {
    @Test(arguments: [
        ("/tmp/project", "-tmp-project"),
        ("/tmp/Project Folder", "-tmp-Project-Folder"),
        ("/tmp/\u{4E2D}\u{6587}", "-tmp---"),
        ("/tmp/a_b.c", "-tmp-a-b-c"),
        ("/tmp/a@b+c", "-tmp-a-b-c"),
    ])
    func projectDirectoryUsesASCIIEncoding(cwd: String, directory: String) throws {
        let root = URL(fileURLWithPath: "/fixture/projects", isDirectory: true)
        let url = try #require(ClaudeTranscriptLocator.transcriptURL(
            cliSessionID: "session", cwd: cwd, projectsRoot: root
        ))
        #expect(url == root.appendingPathComponent(directory).appendingPathComponent("session.jsonl"))
    }

    @Test
    func missingWorkingDirectoryDoesNotInventTranscriptLocation() {
        #expect(ClaudeTranscriptLocator.transcriptURL(cliSessionID: "session", cwd: nil) == nil)
        #expect(ClaudeTranscriptLocator.transcriptURL(cliSessionID: "session", cwd: "") == nil)
    }

    @Test(arguments: [
        ("/tmp/Project Folder", "-tmp-Project-Folder"),
        ("/tmp/\u{4E2D}\u{6587}", "-tmp---"),
    ])
    func officialGuiColdStartReplaysHistoryWithoutNewHook(cwd: String, directory: String) async throws {
        let now = Date(timeIntervalSince1970: 1_783_000_000)
        let started = now.addingTimeInterval(-3_600)
        let ended = started.addingTimeInterval(30)
        let sessionID = SessionID(product: .claudeCode, productSessionID: "official-history")
        let world = try await ClaudeReadLayerWorld.make(
            isGuiRunning: { true }, clock: { now }
        ) { dirs in
            let project = dirs.projectsRoot.appendingPathComponent(directory, isDirectory: true)
            try FileManager.default.createDirectory(at: project, withIntermediateDirectories: true)
            let lines: [[String: Any]] = [
                ["type": "ai-title", "aiTitle": "Official history", "sessionId": "official-history"],
                ["type": "user", "promptId": "historical-turn", "origin": ["kind": "human"],
                 "message": ["content": "Review this project"], "cwd": cwd,
                 "timestamp": ISO8601DateFormatter().string(from: started)],
                ["type": "assistant", "message": ["role": "assistant", "stop_reason": "end_turn",
                 "content": [["type": "text", "text": "Historical review complete"]]],
                 "timestamp": ISO8601DateFormatter().string(from: ended)],
            ]
            let data = try lines.map { try JSONSerialization.data(withJSONObject: $0) }
                .reduce(into: Data()) { result, line in result.append(line); result.append(10) }
            try data.write(to: project.appendingPathComponent("official-history.jsonl"))
            try ClaudeReadLayerWorld.writeGuiEntry(
                dirs: dirs, cliSessionID: "official-history", title: "Official history", cwd: cwd,
                lastActivityAt: ended, createdAt: started
            )
        }
        defer { Task { await world.teardown() } }

        var registry = AgentPresenceIndex()
        for observation in await world.flatBatches() {
            registry = AgentObservationReducer.reduce(observation, in: registry).registry
        }
        world.tickTails()               // replay
        for observation in await world.flatBatches() {
            registry = AgentObservationReducer.reduce(observation, in: registry).registry
        }
        #expect(registry.presentPresences.isEmpty)
        let candidate = try #require(registry.candidatePresences[sessionID])
        #expect(candidate.status == .completed)

        let evidence = ClaudeEvidenceSource(
            mapping: world.ingress,
            registrySnapshot: { await world.registrySource.rawSnapshot() },
            guiSnapshot: { await world.guiSource.guiSnapshot() },
            appRunning: RunningDesktop(launchTime: now.addingTimeInterval(-60)),
            livePIDs: { [] }
        )
        for fact in await evidence.makeBatch() {
            registry = LivenessReducer.reduce(
                SessionLivenessScanner.update(for: fact, checkedAt: now), in: registry
            ).registry
        }
        let snapshot = AgentMonitorSnapshot(presences: registry.presentPresences)
        let board = AgentMonitorDisplayProjection(readyCompletionAfter: now)
            .makeTaskBoard(from: snapshot, generatedAt: now)
        let card = try #require(board.cards.first)
        #expect(board.cards.count == 1)
        #expect(card.title == "Official history")
        #expect(card.boardState == .idle)
        #expect(card.promptText == "Review this project")
        #expect(card.replyText == "Historical review complete")
        #expect(card.elapsedSeconds == 30)
        #expect(AgentMonitorDisplayProjection.jumpAnchor(
            forTaskID: TaskCardInteractionIdentifiers.taskID(for: card.id), in: snapshot
        ) == .application(.claudeDesktopSession(sessionID: "official-history")))
    }

    private struct RunningDesktop: AgentAppRunStateSource {
        let launchTime: Date
        func isRunning() async -> Bool { true }
        func runningHostProcess() async -> AgentHostProcess? {
            AgentHostProcess(pid: 7_001, launchTime: launchTime)
        }
    }
}
