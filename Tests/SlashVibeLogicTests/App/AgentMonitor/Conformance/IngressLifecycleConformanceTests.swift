import Foundation
import SlashVibeDomain
import Testing
@testable import SlashVibeInfrastructure

/// Machine anchor for the `PersistedSessionOwner` lifecycle contract: a gate pause keeps state, and resume
/// does not rebuild (no re-sent session started, tail replay is idempotent); activation after termination is a no-op.
/// Takes the Codex read-layer world as the representative sample; the Claude side is
/// `ClaudeTranscriptIngressTests.restartAfterStopResumesTailForTrackedSessions`
/// anchored correspondingly.
@Suite struct IngressLifecycleConformanceTests {

    private static let now = Date(timeIntervalSince1970: 1_783_000_000)
    private static let idA = "aaaaaaaa-0000-0000-0000-000000000001"

    private func sessionStartedCount(_ observations: [AgentObservation]) -> Int {
        observations.filter {
            if case .session(.started) = $0.payload { return true } else { return false }
        }.count
    }

    private func appendLine(_ line: String, to url: URL) throws {
        let handle = try FileHandle(forWritingTo: url)
        try handle.seekToEnd()
        try handle.write(contentsOf: Data((line + "\n").utf8))
        try handle.close()
    }

    @Test
    func deactivatePreservesStateAndResumeDoesNotRebuild() async throws {
        // Gate pause → resume (logout/login path): tracked is kept and session started is not re-sent;
        // tail re-attached (append a boundary line after resume → the line delta arrives, replay idempotence is guaranteed by the reducer).
        let world = try await CodexReadLayerWorld.make(
            appRunning: AlwaysRunningApp()
        ) { dirs in
            let url = try CodexReadLayerWorld.writeRollout(
                dirs: dirs, threadID: Self.idA, lineTime: Self.now.addingTimeInterval(-60))
            try CodexReadLayerWorld.insertThread(
                dirs: dirs, id: Self.idA, rolloutPath: url.path,
                recencyAt: Self.now.addingTimeInterval(-60))
        }
        defer { Task { await world.teardown() } }
        let initial = await world.flatBatches()
        #expect(sessionStartedCount(initial) == 1)

        await world.ingress.deactivate()
        await world.ingress.activate()

        let afterResume = await world.flatBatches()
        #expect(sessionStartedCount(afterResume) == 0)  // no rebuild: session started is not re-sent

        // tail re-attached: after resume, append a boundary line → the line delta for that session arrives.
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        let line = "{\"timestamp\":\"\(formatter.string(from: Self.now))\","
            + "\"type\":\"event_msg\",\"payload\":{\"type\":\"task_started\",\"turn_id\":\"turn-2\"}}"
        let dirs = world.dirs
        let rolloutURL = dirs.sessionsDir.appendingPathComponent(
            "rollout-2026-09-30T12-00-00-\(Self.idA).jsonl")
        try appendLine(line, to: rolloutURL)
        world.tickTails()
        let observations = await world.flatBatches()
        #expect(!observations.filter { $0.sessionID.productSessionID == Self.idA }.isEmpty)
    }

    @Test
    func shutdownIsTerminalWithNoFurtherOutput() async throws {
        // Termination is irreversible: after shutdown the tail has stopped and nothing is produced any more (appending a boundary line + engine
        // tick driving yield no batch). The revive path of activate has been changed to preconditionFailure
        // (a crash that cannot be tested in-process), guarded by the crash surface and no longer asserted as a no-op.
        let world = try await CodexReadLayerWorld.make(
            appRunning: AlwaysRunningApp()
        ) { dirs in
            let url = try CodexReadLayerWorld.writeRollout(
                dirs: dirs, threadID: Self.idA, lineTime: Self.now.addingTimeInterval(-60))
            try CodexReadLayerWorld.insertThread(
                dirs: dirs, id: Self.idA, rolloutPath: url.path,
                recencyAt: Self.now.addingTimeInterval(-60))
        }
        defer { Task { await world.teardown() } }
        _ = await world.flatBatches()

        await world.ingress.shutdown()

        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        let line = "{\"timestamp\":\"\(formatter.string(from: Self.now))\","
            + "\"type\":\"event_msg\",\"payload\":{\"type\":\"task_started\",\"turn_id\":\"turn-2\"}}"
        let dirs = world.dirs
        let rolloutURL = dirs.sessionsDir.appendingPathComponent(
            "rollout-2026-09-30T12-00-00-\(Self.idA).jsonl")
        try appendLine(line, to: rolloutURL)
        world.tickTails()
        #expect(await world.flatBatches().isEmpty)
    }

    @Test
    func resumeStillDiscoversManifestEntriesAfterDeactivateActivateCycle() async throws {
        // Machine anchor for list consumption staying alive after re-login: after deactivate→activate, a new thread
        // persisted during the disabled window arrives at ingress via one reconciliation and is tracked — when the list consumption stream is dead,
        // activate's for-await receives 0 entries and isTracked stays false.
        let world = try await CodexReadLayerWorld.make(
            appRunning: AlwaysRunningApp()
        ) { dirs in
            let url = try CodexReadLayerWorld.writeRollout(
                dirs: dirs, threadID: Self.idA, lineTime: Self.now.addingTimeInterval(-60))
            try CodexReadLayerWorld.insertThread(
                dirs: dirs, id: Self.idA, rolloutPath: url.path,
                recencyAt: Self.now.addingTimeInterval(-60))
        }
        defer { Task { await world.teardown() } }
        let initial = await world.flatBatches()
        #expect(sessionStartedCount(initial) == 1)

        await world.ingress.deactivate()
        await world.ingress.activate()

        let idB = "bbbbbbbb-0000-0000-0000-000000000002"
        let urlB = try CodexReadLayerWorld.writeRollout(
            dirs: world.dirs, threadID: idB, lineTime: Self.now.addingTimeInterval(-30))
        try CodexReadLayerWorld.insertThread(
            dirs: world.dirs, id: idB, rolloutPath: urlB.path,
            recencyAt: Self.now.addingTimeInterval(-30))
        await world.reconcileThreads()

        let deadline = Date().addingTimeInterval(3)
        var tracked = false
        while Date() < deadline {
            tracked = await world.ingress.isTracked(threadID: idB)
            if tracked { break }
            try? await Task.sleep(for: .milliseconds(20))
        }
        #expect(tracked, "List delivery after reactivation was not tracked — the list consumption stream was not revived")
    }
}

private struct AlwaysRunningApp: AgentAppRunStateSource {
    func isRunning() async -> Bool { true }
    func runningHostProcess() async -> AgentHostProcess? {
        AgentHostProcess(pid: 1000, launchTime: Date(timeIntervalSince1970: 1_783_000_000))
    }
}
