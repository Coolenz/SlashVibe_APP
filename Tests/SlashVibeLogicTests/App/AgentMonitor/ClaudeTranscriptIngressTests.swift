import Foundation
import SlashVibeDeviceProtocols
import Testing
import SlashVibeDomain
@testable import SlashVibeInfrastructure

/// ClaudeTranscriptParser single-line parsing: human turn / tool result distinction, sidechain skipping, meta collection.
/// Line structures come from real captures (`~/.claude/projects` transcript, fields trimmed).
@Suite struct ClaudeTranscriptParserTests {

    private let sessionID = SessionID(product: .claudeCode, productSessionID: "sess-1")
    private let observedAt = Date(timeIntervalSince1970: 1_783_000_000)

    @Test
    func humanUserLineStartsTurnWithPromptIDAsTurnKey() {
        let line = """
        {"parentUuid":"a1","isSidechain":false,"promptId":"c1fa70b0-89f0","type":"user",\
        "message":{"content":"fix the login flow"},"timestamp":"2026-07-31T08:28:54.487Z",\
        "origin":{"kind":"human"},"promptSource":"typed","cwd":"/tmp/proj"}
        """
        let output = ClaudeTranscriptParser.parse(line: line, sessionID: sessionID, observedAt: observedAt)
        #expect(output.observations.count == 1)
        guard case .turn(let turnKey, nil, .started(let start))? = output.observations.first?.payload else {
            Issue.record("expected turn started, got \(String(describing: output.observations.first?.payload))")
            return
        }
        #expect(turnKey == "c1fa70b0-89f0")
        #expect(start.taskPrompt == "fix the login flow")
        #expect(output.cwdUpdate == "/tmp/proj")
    }

    @Test
    func toolResultLineWithoutPromptIDIsIgnored() {
        // Tool-result lines go through type:user; the degraded form missing promptId likewise does not build a turn.
        let line = """
        {"type":"user","message":{"content":[{"tool_use_id":"t1","type":"tool_result","content":"ok"}]},\
        "timestamp":"2026-07-31T08:29:00.000Z","cwd":"/tmp/proj"}
        """
        let output = ClaudeTranscriptParser.parse(line: line, sessionID: sessionID, observedAt: observedAt)
        #expect(output.observations.isEmpty)
    }

    @Test
    func toolResultLineWithSharedPromptIDEndsToolWithoutStartingDuplicateTurn() {
        // Real capture shape: the tool-result line carries the same promptId as its human turn and has no origin.
        // It ends the corresponding tool but must not be misjudged as a duplicate turn started.
        let line = """
        {"parentUuid":"a1","isSidechain":false,"promptId":"c1fa70b0-89f0","type":"user",\
        "message":{"content":[{"tool_use_id":"t1","type":"tool_result","content":"ok"}]},\
        "timestamp":"2026-07-31T08:29:00.000Z","cwd":"/tmp/proj"}
        """
        let output = ClaudeTranscriptParser.parse(line: line, sessionID: sessionID, observedAt: observedAt)
        #expect(output.observations.count == 1)
        guard case .activity("c1fa70b0-89f0", .tool(let tool))? = output.observations.first?.payload else {
            Issue.record("expected tool terminal observation")
            return
        }
        #expect(tool.activityKey == "t1")
        #expect(tool.update == .ended)
    }

    @Test
    func sidechainTurnIsSkipped() {
        // Sub-agent lines are embedded in the same file; v1 does not expand them.
        let line = """
        {"type":"user","isSidechain":true,"promptId":"p2",\
        "message":{"content":"subagent prompt"},"origin":{"kind":"human"},\
        "timestamp":"2026-07-31T08:30:00.000Z","cwd":"/tmp/proj"}
        """
        let output = ClaudeTranscriptParser.parse(line: line, sessionID: sessionID, observedAt: observedAt)
        #expect(output.observations.isEmpty)
    }

    // MARK: - Turn terminal states (transcript self-sufficient: end_turn / interrupt line)

    @Test
    func endTurnAssistantLineCompletesTurnWithReplyText() {
        // Completion signal: `message.stop_reason == "end_turn"` → `.completed`, turnKey uses
        // currentTurnKey (assistant lines do not carry promptId). The text takes the first text block of that line.
        let line = """
        {"parentUuid":"a2","isSidechain":false,"type":"assistant","message":{"role":"assistant",\
        "content":[{"type":"text","text":"done - fixed the login flow"}],"stop_reason":"end_turn",\
        "stop_sequence":null},"timestamp":"2026-07-31T08:29:30.000Z","cwd":"/tmp/proj"}
        """
        let output = ClaudeTranscriptParser.parse(
            line: line, sessionID: sessionID, observedAt: observedAt,
            currentTurnKey: "c1fa70b0-89f0")
        #expect(output.observations.count == 1)
        guard case .turn("c1fa70b0-89f0", nil, .completed(let completion))? =
            output.observations.first?.payload else {
            Issue.record("expected turn completed, got \(String(describing: output.observations.first?.payload))")
            return
        }
        #expect(completion.text == "done - fixed the login flow")
    }

    @Test
    func interruptLineAbortsCurrentTurn() {
        // Esc interrupt: a fixed-text user line (promptId = the interrupted turn) → `.aborted(currentTurnKey)`,
        // does not build a new turn — isomorphic to Codex `turn_aborted`.
        let line = """
        {"parentUuid":"a3","isSidechain":false,"promptId":"c1fa70b0-89f0","type":"user",\
        "message":{"content":[{"type":"text","text":"[Request interrupted by user for tool use]"}]},\
        "timestamp":"2026-07-31T08:29:40.000Z","cwd":"/tmp/proj"}
        """
        let output = ClaudeTranscriptParser.parse(
            line: line, sessionID: sessionID, observedAt: observedAt,
            currentTurnKey: "c1fa70b0-89f0")
        #expect(output.observations.count == 1)
        guard case .turn("c1fa70b0-89f0", nil, .aborted)? = output.observations.first?.payload else {
            Issue.record("expected turn aborted, got \(String(describing: output.observations.first?.payload))")
            return
        }
    }

    @Test
    func fractionalSecondTimestampParsesToLineTimestamp() {
        // Real transcript timestamps carry milliseconds (fixture evidence). ISO8601DateFormatter
        // does not parse fractional seconds by default — it once silently degraded occurredAt to observedAt
        // (the poll tick time), polluting the occurredAt baseline of ObservationPriority.
        let line = """
        {"type":"user","promptId":"turn-ts","message":{"content":"hi"},\
        "origin":{"kind":"human"},"timestamp":"2026-07-31T08:28:54.487Z","cwd":"/tmp/proj"}
        """
        let output = ClaudeTranscriptParser.parse(line: line, sessionID: sessionID, observedAt: observedAt)
        let expected = Date(timeIntervalSince1970: 1_785_486_534.487)
        guard let observation = output.observations.first else {
            Issue.record("expected turn started observation")
            return
        }
        #expect(abs(observation.occurredAt.timeIntervalSince(expected)) < 0.001)
    }
}

/// ClaudeTranscriptIngress orchestration (manifest stream + tail pool consumer, design/read-layer.md "Unified read layer"): discovery builds cards,
/// active replay gating, incremental tail, eviction. For the driving surface see `ClaudeReadLayerWorld`.
@Suite struct ClaudeTranscriptIngressTests {

    private static let now = Date(timeIntervalSince1970: 1_783_000_000)
    private static let defaultSessionName = "aaaa1111-1111-1111-1111-111111111111"

    /// Line timestamps must fall within the world of the injected clock: `lastTurnActivity` uses the last turn line's timestamp as
    /// the admission baseline; if a line timestamp is in the injected clock's future, a late re-delivery after out-of-window eviction would treat it as "future activity"
    /// and fool the window gate into re-attaching tracking.
    private static func lineTimestamp(offset: TimeInterval = -3_600) -> String {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return formatter.string(from: now.addingTimeInterval(offset))
    }

    private var humanLine: String {
        """
        {"type":"user","promptId":"turn-1","message":{"content":"hello"},\
        "origin":{"kind":"human"},"timestamp":"\(Self.lineTimestamp())","cwd":"/tmp/proj"}
        """
    }

    /// This suite focuses on replay / tail / eviction semantics: discovery goes through registry entries (CLI mode, isomorphic to the production discovery
    /// predicate — registry held means discovered). For the semantics of the discovery domain itself see
    /// `ClaudeDiscoveryDomainTests`.
    private func makeWorld(
        reachable: Bool = true,
        registryLivePIDs: @escaping @Sendable () -> [Int32] = { [] },
        prepare: @escaping (ClaudeReadLayerFixtureDirs) throws -> Void = { _ in }
    ) async throws -> ClaudeReadLayerWorld {
        try await ClaudeReadLayerWorld.make(
            isToolReachable: { reachable },
            isGuiRunning: { false },
            registryLivePIDs: registryLivePIDs,
            clock: { Self.now },
            prepare: prepare)
    }

    /// A world holding session 6001: transcript + registry entry (livePIDs contains 6001).
    private func makeWorldWithHeldTranscript(
        lines: [String],
        reachable: Bool = true
    ) async throws -> ClaudeReadLayerWorld {
        try await makeWorld(reachable: reachable, registryLivePIDs: { [6001] }) { dirs in
            _ = try ClaudeReadLayerWorld.writeTranscript(
                dirs: dirs,
                name: Self.defaultSessionName,
                lines: lines,
                modifiedAt: Self.now.addingTimeInterval(-3_600))
            try ClaudeReadLayerWorld.writeRegistryEntry(
                dirs: dirs,
                pid: 6001,
                sessionID: Self.defaultSessionName,
                startedAt: Self.now.addingTimeInterval(-3_600))
        }
    }

    @Test(arguments: ["completed", "aborted"])
    func staleTranscriptReplaysTerminalState(terminal: String) async throws {
        // Unconditional replay (same reading as Codex): an idle old file likewise replays its last main turn — the transcript
        // Carries its own turn-terminal state (end_turn / interruption line), so there is no more "idle session pinned as working" risk.
        // Interruption line: the replay start must land on the last real prompt (the predicate excludes interruption lines),
        // otherwise currentTurnKey is empty and abort has nowhere to land — the same logic as Codex `turn_aborted`, which must
        // land within the replay window after the turn start.
        let assistantLine = """
        {"parentUuid":"a2","isSidechain":false,"type":"assistant","message":{"role":"assistant",\
        "content":[{"type":"text","text":"done"}],"stop_reason":"end_turn"},\
        "timestamp":"\(Self.lineTimestamp(offset: -3_590))","cwd":"/tmp/proj"}
        """
        let interruptLine = """
        {"parentUuid":"a3","isSidechain":false,"promptId":"turn-1","type":"user",\
        "message":{"content":[{"type":"text","text":"[Request interrupted by user for tool use]"}]},\
        "timestamp":"\(Self.lineTimestamp(offset: -3_580))","cwd":"/tmp/proj"}
        """
        let world = try await makeWorldWithHeldTranscript(
            lines: terminal == "completed" ? [humanLine, assistantLine] : [humanLine, interruptLine])
        defer { Task { await world.teardown() } }

        _ = await world.flatBatches()   // cold-start discovery builds the card
        world.tickTails()               // replay
        let observations = await world.flatBatches()

        #expect(observations.contains {
            if case .turn("turn-1", _, .started) = $0.payload { return true }
            return false
        })
        if terminal == "completed" {
            #expect(observations.contains {
                if case .turn("turn-1", _, .completed(let completion)) = $0.payload {
                    return completion.text == "done"
                }
                return false
            })
        } else {
            #expect(observations.contains {
                if case .turn("turn-1", _, .aborted) = $0.payload { return true }
                return false
            })
        }
    }

    @Test
    func restartAfterStopResumesTailForTrackedSessions() async throws {
        // Gate deactivation → reactivation (logout / login path): stop halts subscriptions but keeps tracked, and start
        // must re-attach the tail — otherwise incremental lines of already-tracked sessions are permanently lost after reactivation. Re-attachment follows the
        // "replay on discovery" starting point, and the reducer is idempotent for the same turnKey; this case does not assert replay duplication.
        let world = try await makeWorldWithHeldTranscript(lines: [humanLine])
        defer { Task { await world.teardown() } }

        _ = await world.flatBatches()   // cold-start discovery builds the card
        world.tickTails()               // replay: turn-1 started
        _ = await world.flatBatches()

        await world.ingress.deactivate()    // Runtime.suspend path (gate pause)
        let transcriptURL = world.dirs.projectsRoot
            .appendingPathComponent("-tmp-proj", isDirectory: true)
            .appendingPathComponent("\(Self.defaultSessionName).jsonl")
        let appendedLine = """
        {"parentUuid":"a2","isSidechain":false,"type":"assistant","message":{"role":"assistant",\
        "content":[{"type":"text","text":"after resume"}],"stop_reason":"end_turn"},\
        "timestamp":"\(Self.lineTimestamp(offset: -3_570))","cwd":"/tmp/proj"}
        """
        let handle = try FileHandle(forWritingTo: transcriptURL)
        try handle.seekToEnd()
        try handle.write(contentsOf: Data((appendedLine + "\n").utf8))
        try handle.close()

        await world.ingress.activate()     // reactivation: re-attach tail (does not depend on the manifest stream re-delivering)
        world.tickTails()
        let observations = await world.flatBatches()

        #expect(observations.contains {
            if case .turn("turn-1", _, .completed(let completion)) = $0.payload {
                return completion.text == "after resume"
            }
            return false
        })
    }

    @Test
    func discoveryBackfillsTitleFromLastTitleLineBeyondHeader() async throws {
        // Title back-fill: ai-title is written asynchronously and often exceeds the 64KB head scan window — scanMeta uses
        // `RolloutFileLocator` to reverse-scan for the last title line (the discovery-time reading of Codex title back-fill).
        let filler = String(repeating: "x", count: 220)
        let fillerLines = (0..<400).map { _ in
            #"{"type":"attachment","content":"\#(filler)"}"#
        }
        var lines = [humanLine]
        lines.append(contentsOf: fillerLines)
        lines.append(#"{"type":"ai-title","aiTitle":"Fix login flow"}"#)
        let (world, url) = try await makeTranscriptWorld(lines: lines)
        defer { Task { await world.teardown() } }

        let meta = ClaudeTranscriptIngress.scanMeta(of: url)
        #expect(meta.title == "Fix login flow")
        #expect(meta.cwd == "/tmp/proj")

        // Discovery card-building descriptor likewise carries the title.
        let observations = await world.flatBatches()
        #expect(observations.contains {
            if case .session(.descriptor(let d)) = $0.payload { return d.title == "Fix login flow" }
            return false
        })
    }

    /// Convenience: build a world and return the transcript path (title cases need to read the file directly).
    private func makeTranscriptWorld(lines: [String]) async throws -> (ClaudeReadLayerWorld, URL) {
        var transcriptURL: URL?
        let world = try await makeWorld(registryLivePIDs: { [6001] }) { dirs in
            transcriptURL = try ClaudeReadLayerWorld.writeTranscript(
                dirs: dirs,
                name: Self.defaultSessionName,
                lines: lines,
                modifiedAt: Self.now.addingTimeInterval(-10))
            try ClaudeReadLayerWorld.writeRegistryEntry(
                dirs: dirs,
                pid: 6001,
                sessionID: Self.defaultSessionName,
                startedAt: Self.now.addingTimeInterval(-10))
        }
        return (world, try #require(transcriptURL))
    }

    @Test
    func customTitleWinsWhenWrittenAfterAiTitle() async throws {
        // "Last write" wins: when custom-title is later than ai-title, the reverse scan takes customTitle.
        let lines = [
            humanLine,
            #"{"type":"ai-title","aiTitle":"Auto title"}"#,
            #"{"type":"custom-title","customTitle":"My title"}"#,
        ]
        let (world, url) = try await makeTranscriptWorld(lines: lines)
        defer { Task { await world.teardown() } }
        let meta = ClaudeTranscriptIngress.scanMeta(of: url)
        #expect(meta.title == "My title")
    }

    @Test
    func sessionStartedOccursAtFirstLineTimestampNotDiscoveryTime() async throws {
        // scanMeta's startedAt takes the first timestamp in the head (with milliseconds), which is likewise a
        // ISO8601DateFormatter parsing blind spot — after degradation the card-building occurredAt becomes the discovery time.
        let world = try await makeWorldWithHeldTranscript(lines: [humanLine])
        defer { Task { await world.teardown() } }

        let observations = await world.flatBatches()

        let expected = Self.now.addingTimeInterval(-3_600)
        let started = observations.first { $0.payload == .session(.started) }
        #expect(started.map { abs($0.occurredAt.timeIntervalSince(expected)) < 0.001 } == true)
    }

    @Test
    func replayStartsAtHumanLineNotTrailingToolResult() async throws {
        // The active file ends with a tool_result line (carrying the same promptId as the main turn): replay positioning must land on this turn's
        // human line, otherwise the replayed current turn lacks the prompt text.
        let toolResultLine = """
        {"parentUuid":"a2","isSidechain":false,"promptId":"turn-1","type":"user",\
        "message":{"content":[{"tool_use_id":"t1","type":"tool_result","content":"ok"}]},\
        "timestamp":"2026-07-31T08:29:00.000Z","cwd":"/tmp/proj"}
        """
        let world = try await makeWorldWithHeldTranscript(
            lines: [humanLine, toolResultLine])
        defer { Task { await world.teardown() } }

        _ = await world.flatBatches()
        world.tickTails()
        let observations = await world.flatBatches()

        let started = observations.first {
            if case .turn("turn-1", _, .started(let start)) = $0.payload { return start.taskPrompt != nil }
            return false
        }
        guard case .turn(_, _, .started(let start))? = started?.payload else {
            Issue.record("expected replayed turn with prompt text")
            return
        }
        #expect(start.taskPrompt == "hello")
    }

    @Test
    func removedFileIsEvictedWithSessionEnded() async throws {
        let world = try await makeWorldWithHeldTranscript(lines: [humanLine])
        defer { Task { await world.teardown() } }
        _ = await world.flatBatches()

        let url = world.dirs.projectsRoot
            .appendingPathComponent("-tmp-proj", isDirectory: true)
            .appendingPathComponent("\(Self.defaultSessionName).jsonl")
        try FileManager.default.removeItem(at: url)
        world.tickTails()   // the tail pool finds the file gone → stream ends → ingress evicts

        let observations = await world.flatBatches()
        #expect(observations.contains { $0.payload == .session(.ended) })
    }

    @Test
    func unreachableSourceDiscoversNothing() async throws {
        // Cold-start flash ban (design/agents/claude.md "Discovery"): when the scan domain is empty (tools off), manifest entries arriving neither build cards nor evict.
        // A persisted record alone cannot prove the session is alive; the precondition for building a card is a non-empty reachable domain.
        let world = try await makeWorldWithHeldTranscript(
            lines: [humanLine], reachable: false)
        defer { Task { await world.teardown() } }

        let observations = await world.flatBatches()
        #expect(observations.isEmpty)
        #expect(await world.ingress.mappedRolloutFiles().isEmpty)
    }

    /// Reachability switch (read by a cross-actor closure; the unit-test thread writes sequentially).
    private final class MutableReachable: @unchecked Sendable {
        var reachable: Bool
        init(initial: Bool) { self.reachable = initial }
    }

    @Test
    func reachabilityGateReopensDiscoveryOnNextReconcile() async throws {
        // While tools are off, manifest entries do not build cards; after tools reopen, the next round of TTL reconciliation (reconcile re-delivers
        // unchanged entries) back-fills discovery.
        let state = MutableReachable(initial: false)
        let world = try await ClaudeReadLayerWorld.make(
            isToolReachable: { state.reachable },
            isGuiRunning: { false },
            registryLivePIDs: { [6001] },
            clock: { Self.now }
        ) { dirs in
            _ = try ClaudeReadLayerWorld.writeTranscript(
                dirs: dirs,
                name: Self.defaultSessionName,
                lines: [humanLine],
                modifiedAt: Self.now.addingTimeInterval(-3_600))
            try ClaudeReadLayerWorld.writeRegistryEntry(
                dirs: dirs,
                pid: 6001,
                sessionID: Self.defaultSessionName,
                startedAt: Self.now.addingTimeInterval(-3_600))
        }
        defer { Task { await world.teardown() } }

        #expect(await world.flatBatches().isEmpty)
        #expect(await world.ingress.mappedRolloutFiles().isEmpty)

        state.reachable = true
        await world.reconcileSources()
        let observations = await world.flatBatches()
        #expect(observations.contains { $0.payload == .session(.started) })
        #expect(await world.ingress.mappedRolloutFiles().count == 1)
    }

    @Test
    func staleTrackedSessionIsEvictedAfterWindow() async throws {
        // Over-age stop-reading (direct drive of the engine's 10s closure): latest activity is out of the window → stop tail, remove from tracking,
        // send no events to the reducer layer (hiding falls to the display formula's freshness item). Registry entries are re-delivered by TTL continuously, and the
        // latest activity is taken from the entry's updatedAt.
        // The clock box can advance: the eviction tick and the admission evaluation (windowEligible) of manifest re-delivery must read
        // the same clock — after the eviction time advances, a late re-delivery judges out-of-window at the same instant and no longer re-attaches tracking.
        let clockBox = ClockBox(now: Self.now)
        let world = try await ClaudeReadLayerWorld.make(
            isGuiRunning: { false },
            registryLivePIDs: { [6001] },
            clock: { clockBox.now }
        ) { dirs in
            _ = try ClaudeReadLayerWorld.writeTranscript(
                dirs: dirs,
                name: Self.defaultSessionName,
                lines: [humanLine],
                modifiedAt: Self.now.addingTimeInterval(-3_600))
            try ClaudeReadLayerWorld.writeRegistryEntry(
                dirs: dirs,
                pid: 6001,
                sessionID: Self.defaultSessionName,
                startedAt: Self.now.addingTimeInterval(-3_600),
                updatedAt: Self.now.addingTimeInterval(-3_600))
        }
        defer { Task { await world.teardown() } }

        #expect(await world.flatBatches().contains { $0.payload == .session(.started) })

        await world.evictStale(now: Self.now)
        let fresh = await world.flatBatches()
        #expect(!fresh.contains { $0.payload == .session(.ended) })

        let staleNow = Self.now.addingTimeInterval(AgentMonitorConstants.recentSessionWindow + 60)
        clockBox.now = staleNow
        await world.evictStale(now: staleNow)
        let stale = await world.flatBatches()
        #expect(!stale.contains { $0.payload == .session(.ended) })
        #expect(!(await world.ingress.isTracked(sessionKey: Self.defaultSessionName)))
    }

    @Test
    func evictSkippedWhileDeactivated() async throws {
        // While the gate is deactivated the eviction tick must idle: no eviction, no reachability probe (pgrep, etc.) —
        // the eviction tick is globally registered by the engine, and the guard is the only stop-reading gate after the provider closes.
        let probes = ReachabilityProbeCounter()
        let world = try await ClaudeReadLayerWorld.make(
            isToolReachable: { probes.increment(); return true },
            isGuiRunning: { false },
            registryLivePIDs: { [6001] },
            clock: { Self.now }
        ) { dirs in
            _ = try ClaudeReadLayerWorld.writeTranscript(
                dirs: dirs,
                name: Self.defaultSessionName,
                lines: [humanLine],
                modifiedAt: Self.now.addingTimeInterval(-3_600))
            try ClaudeReadLayerWorld.writeRegistryEntry(
                dirs: dirs,
                pid: 6001,
                sessionID: Self.defaultSessionName,
                startedAt: Self.now.addingTimeInterval(-3_600),
                updatedAt: Self.now.addingTimeInterval(-3_600))
        }
        defer { Task { await world.teardown() } }

        #expect(await world.flatBatches().contains { $0.payload == .session(.started) })
        let probesBeforeDeactivate = probes.value

        await world.ingress.deactivate()
        await world.evictStale(now: Self.now.addingTimeInterval(AgentMonitorConstants.recentSessionWindow + 60))
        let afterEvict = await world.flatBatches()
        #expect(!afterEvict.contains { $0.payload == .session(.ended) })
        #expect(probes.value == probesBeforeDeactivate)
    }
}

/// Used by the gate-deactivated eviction assertion: counts whether a reachability probe happened.
private final class ReachabilityProbeCounter: @unchecked Sendable {
    private let lock = NSLock()
    private var count = 0
    var value: Int {
        lock.lock(); defer { lock.unlock() }
        return count
    }
    func increment() {
        lock.lock(); defer { lock.unlock() }
        count += 1
    }

}
