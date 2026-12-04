import Foundation
import SlashVibeDeviceProtocols
import SlashVibeDomain
import Testing
@testable import SlashVibeInfrastructure

/// `CodexRolloutIngress` manifest-stream discovery semantics: CLI-mode scan-domain gate (design/agents/codex.md "Discovery"),
/// GUI-mode reachability, live cap, resume tail switch, archive eviction, over-age eviction, title refresh.
@Suite struct CodexRolloutIngressDiscoveryTests {

    private static let now = Date(timeIntervalSince1970: 1_783_000_000)
    private static let idA = "aaaaaaaa-0000-0000-0000-000000000001"
    private static let idB = "bbbbbbbb-0000-0000-0000-000000000002"
    private static let idC = "cccccccc-0000-0000-0000-000000000003"

    /// Writes a session world: threads rows + rollout file (returns the rollout URL). In-row timestamps
    /// are aligned with recency (in-row time is only parser replay content; the criterion reads the recency column).
    /// `loadedTouchAt` constructs the "thread was loaded" shape: updated_at is pushed to the load moment,
    /// recency stays unchanged.
    private func prepareSession(
        dirs: CodexReadLayerFixtureDirs,
        id: String,
        recencyAt: Date,
        runSuffix: String? = nil,
        loadedTouchAt: Date? = nil
    ) throws -> URL {
        let url = try CodexReadLayerWorld.writeRollout(
            dirs: dirs, threadID: id, runSuffix: runSuffix, lineTime: recencyAt)
        try CodexReadLayerWorld.insertThread(
            dirs: dirs, id: id, rolloutPath: url.path,
            name: "Session \(id.prefix(8))", recencyAt: recencyAt)
        if let loadedTouchAt {
            try CodexReadLayerWorld.execSQL(
                dirs: dirs,
                "UPDATE threads SET updated_at = \(Int(loadedTouchAt.timeIntervalSince1970)), "
                    + "updated_at_ms = \(Int(loadedTouchAt.timeIntervalSince1970 * 1000)) "
                    + "WHERE id = '\(id)';")
        }
        return url
    }

    private func mappedFileName(_ mapped: [SessionID: URL], _ id: String) -> String? {
        mapped[SessionID(product: .codex, productSessionID: id)]?.lastPathComponent
    }

    private func endedThreadIDs(_ observations: [AgentObservation]) -> [String] {
        observations.compactMap { obs in
            guard case .session(.ended) = obs.payload else { return nil }
            return obs.sessionID.productSessionID
        }
    }

    @Test
    func cliModeTracksOnlyHeldSession() async throws {
        // GUI not open: only track sessionA held by a CLI window; sessionB, not held, gets no card
        // (design/agents/codex.md "Discovery": no flash-on-launch rule).
        let held = LockedBox<URL?>(nil)
        let shell: CodexCLIWindowDetector.ShellRunner = { [held] executable, _ in
            if executable.path == "/usr/sbin/lsof" {
                guard let heldURL = held.value else { return nil }
                return "p42\nf0\nn/dev/ttys000\nf1\nn\(heldURL.path)"
            }
            if executable.path == "/bin/ps" { return "ttys000\n" }
            return nil
        }
        let world = try await CodexReadLayerWorld.make(
            appRunning: NeverRunningApp(),
            cliWindowDetector: CodexCLIWindowDetector(runShell: shell)
        ) { dirs in
            let a = try self.prepareSession(dirs: dirs, id: Self.idA, recencyAt: Self.now.addingTimeInterval(-60))
            _ = try self.prepareSession(dirs: dirs, id: Self.idB, recencyAt: Self.now.addingTimeInterval(-30))
            held.value = a
        }
        defer { Task { await world.teardown() } }
        await world.reconcileThreads()
        _ = await world.flatBatches()

        let mapped = await world.ingress.mappedRolloutFiles()
        #expect(mappedFileName(mapped, Self.idA) != nil)  // window-held → track
        #expect(mappedFileName(mapped, Self.idB) == nil)  // not held and no GUI → no card
    }

    @Test
    func guiModeTracksRecentSessions() async throws {
        // GUI open: all recent sessions are reachable (CLI detection is used only for anchors).
        let world = try await CodexReadLayerWorld.make(appRunning: AlwaysRunningApp()) { dirs in
            _ = try self.prepareSession(dirs: dirs, id: Self.idA, recencyAt: Self.now.addingTimeInterval(-60))
            _ = try self.prepareSession(dirs: dirs, id: Self.idB, recencyAt: Self.now.addingTimeInterval(-30))
        }
        defer { Task { await world.teardown() } }

        let observations = await world.flatBatches()

        let mapped = await world.ingress.mappedRolloutFiles()
        #expect(mappedFileName(mapped, Self.idA) != nil)
        #expect(mappedFileName(mapped, Self.idB) != nil)
        // discovered ⇒ actionable: claim pairing delivers started.
        #expect(observations.contains { obs in
            obs.sessionID.productSessionID == Self.idA
                && obs.payload == .session(.started)
        })
    }

    @Test
    func fullManifestTailingTracksAllWindowSessions() async throws {
        // Full manifest follow: all gate-passing sessions in the manifest are tracked (no slot cap), and the liveness scope covers all of them.
        let world = try await CodexReadLayerWorld.make(
            appRunning: AlwaysRunningApp()
        ) { dirs in
            _ = try self.prepareSession(dirs: dirs, id: Self.idA, recencyAt: Self.now.addingTimeInterval(-300))
            _ = try self.prepareSession(dirs: dirs, id: Self.idB, recencyAt: Self.now.addingTimeInterval(-200))
            _ = try self.prepareSession(dirs: dirs, id: Self.idC, recencyAt: Self.now.addingTimeInterval(-100))
        }
        defer { Task { await world.teardown() } }

        _ = await world.flatBatches()

        let mapped = await world.ingress.mappedRolloutFiles()
        #expect(mappedFileName(mapped, Self.idA) != nil)  // all in manifest are tracked
        #expect(mappedFileName(mapped, Self.idB) != nil)
        #expect(mappedFileName(mapped, Self.idC) != nil)
    }

    @Test
    func resumeSwitchesTailToNewerFileForSameThread() async throws {
        // resume / continue run: when the manifest delivers a new recordPath for the same thread (`<thread>_<run>.jsonl`),
        // the tail switches to the new file — the session is not rebuilt.
        let world = try await CodexReadLayerWorld.make(appRunning: AlwaysRunningApp()) { dirs in
            _ = try self.prepareSession(dirs: dirs, id: Self.idA, recencyAt: Self.now.addingTimeInterval(-60))
        }
        defer { Task { await world.teardown() } }
        _ = await world.flatBatches()

        let resumedURL = try CodexReadLayerWorld.writeRollout(
            dirs: world.dirs, threadID: Self.idA, runSuffix: "dddddddd-0000-0000-0000-000000000004")
        try CodexReadLayerWorld.execSQL(
            dirs: world.dirs,
            "UPDATE threads SET rollout_path = '\(resumedURL.path)' WHERE id = '\(Self.idA)';")

        await world.reconcileThreads()
        _ = await world.flatBatches()

        let mapped = await world.ingress.mappedRolloutFiles()
        #expect(mappedFileName(mapped, Self.idA) == resumedURL.lastPathComponent)
    }

    @Test
    func archivedManifestEntryEndsSession() async throws {
        // Archive flag = the only removal signal: manifest isArchived → sessionEnded.
        let world = try await CodexReadLayerWorld.make(appRunning: AlwaysRunningApp()) { dirs in
            _ = try self.prepareSession(dirs: dirs, id: Self.idA, recencyAt: Self.now.addingTimeInterval(-60))
        }
        defer { Task { await world.teardown() } }
        _ = await world.flatBatches()
        let mapped = await world.ingress.mappedRolloutFiles()
        #expect(mappedFileName(mapped, Self.idA) != nil)

        try CodexReadLayerWorld.execSQL(
            dirs: world.dirs, "UPDATE threads SET archived = 1 WHERE id = '\(Self.idA)';")
        await world.reconcileThreads()
        let observations = await world.flatBatches()

        #expect(endedThreadIDs(observations) == [Self.idA])
        let mappedAfter = await world.ingress.mappedRolloutFiles()
        #expect(mappedFileName(mappedAfter, Self.idA) == nil)
    }

    @Test
    func staleSessionEvictedBeyondActivityWindow() async throws {
        // Over-age stop reading: activity time (the manifest recency at admission, not renewed by boundary lines) beyond the window → stop tail,
        // remove from tracking, and emit no events to the reducer (hiding is covered by the display formula's freshness). For boundary renewal see
        // turnBoundaryIncrementRenewsActivityAndDefersEviction.
        let clockBox = ClockBox(now: Self.now)
        let world = try await CodexReadLayerWorld.make(
            appRunning: AlwaysRunningApp(),
            clockBox: clockBox
        ) { dirs in
            _ = try self.prepareSession(dirs: dirs, id: Self.idA, recencyAt: Self.now.addingTimeInterval(-3_600))
        }
        defer { Task { await world.teardown() } }
        let initial = await world.flatBatches()
        #expect(initial.contains { $0.payload == .session(.started) })

        clockBox.now = Self.now.addingTimeInterval(AgentMonitorConstants.recentSessionWindow + 3_600)
        await world.evictStale(now: clockBox.now)
        let observations = await world.flatBatches()

        #expect(observations.isEmpty)
    }

    @Test
    func turnBoundaryIncrementRenewsActivityAndDefersEviction() async throws {
        // Turn boundary lines seen by tail renew the activity time (eviction criterion): after the clock advances past the window, the rollout
        // still writes boundary lines → eviction does not hold; once writing stops and activity falls out of the window → eviction holds again.
        let clockBox = ClockBox(now: Self.now)
        var rolloutURL: URL!
        let world = try await CodexReadLayerWorld.make(
            appRunning: AlwaysRunningApp(),
            clockBox: clockBox
        ) { dirs in
            rolloutURL = try self.prepareSession(dirs: dirs, id: Self.idA, recencyAt: Self.now.addingTimeInterval(-3_600))
        }
        defer { Task { await world.teardown() } }
        _ = await world.flatBatches()

        clockBox.now = Self.now.addingTimeInterval(AgentMonitorConstants.recentSessionWindow + 3_600)
        // Boundary-line timestamp = Self.now + window length (the in-row time is the renewal moment, independent of the test clock):
        // right after the clock passes the boundary-line moment, activity is within the window (not evicted); advancing another window length takes it out (evicted).
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        let boundaryTime = formatter.string(from: Self.now.addingTimeInterval(AgentMonitorConstants.recentSessionWindow))
        let extraLine = """
        {"timestamp":"\(boundaryTime)","type":"event_msg","payload":{"type":"task_started","turn_id":"turn-2"}}
        """
        let handle = try FileHandle(forWritingTo: rolloutURL)
        try handle.seekToEnd()
        try handle.write(contentsOf: Data((extraLine + "\n").utf8))
        try handle.close()

        world.tickTails()
        _ = await world.flatBatches()
        await world.evictStale(now: clockBox.now)
        #expect(await world.ingress.isTracked(threadID: Self.idA))

        clockBox.now = Self.now.addingTimeInterval(2 * AgentMonitorConstants.recentSessionWindow + 3_600)
        await world.evictStale(now: clockBox.now)
        #expect(!(await world.ingress.isTracked(threadID: Self.idA)))
        #expect(endedThreadIDs(await world.flatBatches()).isEmpty)
    }

    @Test
    func loadMarkerIncrementDoesNotRenewActivity() async throws {
        // Renewal only recognizes turn boundary lines: when a thread is loaded and session-context lines are appended to the old rollout
        // (thread_settings_applied / turn_context) — a load touch does not renew, over-window is still evicted,
        // and a dead card cannot stay alive by auto-recovering when the GUI reopens.
        let clockBox = ClockBox(now: Self.now)
        var rolloutURL: URL!
        let world = try await CodexReadLayerWorld.make(
            appRunning: AlwaysRunningApp(),
            clockBox: clockBox
        ) { dirs in
            rolloutURL = try self.prepareSession(dirs: dirs, id: Self.idA, recencyAt: Self.now.addingTimeInterval(-3_600))
        }
        defer { Task { await world.teardown() } }
        _ = await world.flatBatches()

        clockBox.now = Self.now.addingTimeInterval(AgentMonitorConstants.recentSessionWindow + 3_600)
        let loadMarkerLine = """
        {"timestamp":"2026-09-30T05:00:00.000Z","type":"thread_settings_applied","payload":{"setting":"baseURL","value":"https://api.openai.com"}}
        """
        let handle = try FileHandle(forWritingTo: rolloutURL)
        try handle.seekToEnd()
        try handle.write(contentsOf: Data((loadMarkerLine + "\n").utf8))
        try handle.close()

        world.tickTails()
        _ = await world.flatBatches()
        await world.evictStale(now: clockBox.now)
        #expect(!(await world.ingress.isTracked(threadID: Self.idA)))
    }

    @Test
    func loadedThreadWithStaleRecencyStaysUnadmitted() async throws {
        // "Thread was loaded" touch shape: updated_at is fresh, recency (the real turn start moment)
        // is out of the window → not admitted — updated_at does not take part in the criterion, a dead thread cannot revive via a load touch.
        let world = try await CodexReadLayerWorld.make(appRunning: AlwaysRunningApp()) { dirs in
            _ = try self.prepareSession(
                dirs: dirs, id: Self.idA,
                recencyAt: Self.now.addingTimeInterval(-AgentMonitorConstants.recentSessionWindow - 6 * 3_600),
                loadedTouchAt: Self.now.addingTimeInterval(-60))
        }
        defer { Task { await world.teardown() } }

        _ = await world.flatBatches()
        let mapped = await world.ingress.mappedRolloutFiles()
        #expect(mapped.isEmpty)
    }

    @Test
    func toolsClosedAdmitsNothing() async throws {
        // Flash-on-launch rule (design/agents/codex.md "Discovery"): there are recent sessions on disk, all tools closed (no GUI ∧ no CLI window) →
        // a manifest entry arriving still builds no card.
        let world = try await CodexReadLayerWorld.make(appRunning: NeverRunningApp()) { dirs in
            _ = try self.prepareSession(dirs: dirs, id: Self.idA, recencyAt: Self.now.addingTimeInterval(-60))
        }
        defer { Task { await world.teardown() } }

        let observations = await world.flatBatches()
        #expect(observations.isEmpty)
        let mapped = await world.ingress.mappedRolloutFiles()
        #expect(mapped.isEmpty)
    }

    @Test
    func evictSkippedWhileDeactivated() async throws {
        // The eviction tick must idle while the gate is disabled: no eviction, no reachability probe (lsof / GUI
        // process introspection) — the eviction tick is registered globally by the engine, and the guard is the only
        // read-stop gate after a provider is turned off.
        let clockBox = ClockBox(now: Self.now)
        let app = CountingRunningApp()
        let world = try await CodexReadLayerWorld.make(
            appRunning: app,
            clockBox: clockBox
        ) { dirs in
            _ = try self.prepareSession(dirs: dirs, id: Self.idA, recencyAt: Self.now.addingTimeInterval(-3_600))
        }
        defer { Task { await world.teardown() } }
        _ = await world.flatBatches()
        let probesBeforeDeactivate = await app.count

        await world.ingress.deactivate()
        clockBox.now = Self.now.addingTimeInterval(2 * AgentMonitorConstants.recentSessionWindow + 3_600)
        await world.evictStale(now: clockBox.now)
        #expect(endedThreadIDs(await world.flatBatches()).isEmpty)
        let probesAfterEvict = await app.count
        #expect(probesAfterEvict == probesBeforeDeactivate)
    }

    @Test
    func toolsClosedSkipsStaleEviction() async throws {
        // Eviction tick reachability gate up front: when all tools are closed, a tracked
        // session is not evicted even if over the window — a persisted record alone cannot prove the session is alive, and clearing belongs to
        // liveness miss; after tools reopen, the same session is evicted as usual.
        let clockBox = ClockBox(now: Self.now)
        let app = ToggleRunningApp(running: true)
        let world = try await CodexReadLayerWorld.make(
            appRunning: app,
            clockBox: clockBox
        ) { dirs in
            _ = try self.prepareSession(dirs: dirs, id: Self.idA, recencyAt: Self.now.addingTimeInterval(-3_600))
        }
        defer { Task { await world.teardown() } }
        _ = await world.flatBatches()
        #expect(await world.ingress.isTracked(threadID: Self.idA))

        await app.set(running: false)
        clockBox.now = Self.now.addingTimeInterval(AgentMonitorConstants.recentSessionWindow + 3_600)
        await world.evictStale(now: clockBox.now)
        #expect(endedThreadIDs(await world.flatBatches()).isEmpty)
        #expect(await world.ingress.isTracked(threadID: Self.idA))

        await app.set(running: true)
        clockBox.now = clockBox.now.addingTimeInterval(10)
        await world.evictStale(now: clockBox.now)
        #expect(!(await world.ingress.isTracked(threadID: Self.idA)))
    }
}

/// For discovery tests: GUI is always closed (CLI mode).
private struct NeverRunningApp: AgentAppRunStateSource {
    func isRunning() async -> Bool { false }
    func runningHostProcess() async -> AgentHostProcess? { nil }
}

/// For discovery tests: GUI is always open.
private struct AlwaysRunningApp: AgentAppRunStateSource {
    func isRunning() async -> Bool { true }
    func runningHostProcess() async -> AgentHostProcess? {
        AgentHostProcess(pid: 1000, launchTime: Date(timeIntervalSince1970: 1_783_000_000))
    }
}

/// For gate-disabled-period eviction assertions: GUI is always open and counts whether a reachability probe happens.
actor CountingRunningApp: AgentAppRunStateSource {
    private(set) var count = 0
    func isRunning() async -> Bool {
        count += 1
        return true
    }
    func runningHostProcess() async -> AgentHostProcess? {
        AgentHostProcess(pid: 1000, launchTime: Date(timeIntervalSince1970: 1_783_000_000))
    }
}

/// For reachability gate assertions: the GUI running state can be switched in tests.
actor ToggleRunningApp: AgentAppRunStateSource {
    private var running: Bool
    init(running: Bool) { self.running = running }
    func set(running: Bool) { self.running = running }
    func isRunning() async -> Bool { running }
    func runningHostProcess() async -> AgentHostProcess? {
        running ? AgentHostProcess(pid: 1000, launchTime: Date(timeIntervalSince1970: 1_783_000_000)) : nil
    }
}

/// Holder box for paths: test thread writes sequentially, detector closure reads asynchronously.
private final class LockedBox<T: Sendable>: @unchecked Sendable {
    private let lock = NSLock()
    private var _value: T
    init(_ value: T) { self._value = value }
    var value: T {
        get { lock.lock(); defer { lock.unlock() }; return _value }
        set { lock.lock(); defer { lock.unlock() }; _value = newValue }
    }
}
