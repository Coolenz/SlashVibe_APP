import Foundation
import SlashVibeApplication
import SlashVibeDomain
import SlashVibeInfrastructure
import Testing
@testable import SlashVibeApp

/// A monitoring runtime as the product assembles it (`AgentMonitoringRuntimeComposition.makeRuntime`), with the hook lane
/// live: the lane is `AgentMonitorComposition.make`'s, started in a sandbox of its own, and the lines of a real capture of
/// Claude Code's hooks (`lab/agent-monitoring/fixtures/replay/claude/hook/`) run through the packaged relay.
///
/// A scenario hands in the agent it exercises and the consent that starts its plane (`ClaudeDataPlaneScenario` hands in Claude's).
/// What no scenario hands in is inert: no hook is checked, no plane runs, and the Island is replaced because the real one opens the
/// simulated device's window.
///
/// Entry: the runtime's lifecycle verbs, and the hook stdin Claude Code hands to its hook command. Exit: the published snapshot,
/// the JSON the relay prints for the agent, and the completion notifications the outside world receives.
@MainActor
final class HookLaneScenario {
    /// Lines 30–34 of the capture: the prompt, the tool start, a question, the tool end, the turn's end. Lines 11–15: the prompt,
    /// a tool start, its permission request, the tool end, the turn's end.
    static let capture = "session-6e3c1524-781f-48f1-8196-7b40b6e4c289"
    /// The capture file is named after the session; the session id Claude Code sends carries no `session-` prefix.
    static let sessionID = SessionID(
        product: .claudeCode, productSessionID: "6e3c1524-781f-48f1-8196-7b40b6e4c289")
    static let questionText = "Choose Alpha or Beta:"

    let lane: AgentMonitorComposition.Result
    /// Starts, suspends and stops the lane, as the product's launch gate does.
    let runtime: AgentMonitoringRuntime
    /// The lane's completion notifications, as the outside world receives them.
    let completions: Arrivals<CompletionNotificationAdapter.CompletionEvent>
    private let root: URL
    private var isStopped = false

    private init(
        lane: AgentMonitorComposition.Result,
        runtime: AgentMonitoringRuntime,
        completions: Arrivals<CompletionNotificationAdapter.CompletionEvent>,
        root: URL
    ) {
        self.lane = lane
        self.runtime = runtime
        self.completions = completions
        self.root = root
    }

    var claudeSocket: URL { root.appendingPathComponent("claude.sock") }

    /// - Parameters:
    ///   - jumpPort: opens a session's jump anchor; the product's executor starts the agent's app.
    ///   - consented: the providers whose monitoring switch is on, as a user's preferences hold them.
    ///   - claude: registers Claude's plane with these inputs, for a scenario that keeps Claude Code's state in a sandbox of its
    ///     own; nil registers no plane.
    static func start(
        jumpPort: any JumpAnchorExecutionPort,
        consented: Set<HookIntegrationStore.Provider> = [],
        claude: ClaudeComposition.Inputs? = nil
    ) async throws -> HookLaneScenario {
        let root = URL(fileURLWithPath: "/tmp", isDirectory: true)
            .appendingPathComponent("sv-hooklane-\(UUID().uuidString.prefix(8))", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let claudeSocket = root.appendingPathComponent("claude.sock")
        var inputs = AgentMonitorComposition.Inputs()
        inputs.products = claude == nil ? [] : [.claudeCode]
        inputs.claude = claude ?? ClaudeComposition.Inputs()
        inputs.hookSockets = [.claudeCode: claudeSocket]
        inputs.codexIpcSocketPath = root.appendingPathComponent("codex-ipc.sock").path
        inputs.jumpPort = jumpPort
        inputs.processLaunchTime = { _ in .unknown }
        inputs.hookProviders = []
        inputs.hookRelayDestinationURL = root.appendingPathComponent("relay")
        inputs.hookManifestURL = root.appendingPathComponent("manifest.json")
        let defaults = makeEphemeralDefaults().defaults
        defaults.set(consented.map(\.rawValue).sorted(), forKey: AppPreferenceKeys.HookIntegration.enabledProviders)
        inputs.defaults = defaults
        let lane = AgentMonitorComposition.make(
            inputs: inputs,
            providerTokenUsageReader: NoProviderTokenUsage(),
            usageStatsStore: TestUsageStatsStore()
        )
        // Subscribed before anything starts: the streams replay nothing.
        let completions = Arrivals(await lane.completionAdapter.makeEventsStream())
        // The runtime as the product assembles it, on an Island that opens nothing.
        let runtime = AgentMonitoringRuntimeComposition.makeRuntime(
            lane,
            islandUnreadTracker: AgentMonitoringRuntimeComposition.makeUnreadTracker(lane),
            islandOverlay: InertIsland())
        // The runtime starts the lane itself: consumers first, then the transport's frames, then the socket listener.
        await runtime.start()
        let scenario = HookLaneScenario(lane: lane, runtime: runtime, completions: completions, root: root)
        do {
            try await scenario.waitUntilTheLaneTakesConnections()
        } catch {
            // A scenario that never started is nobody's to stop: it stops itself here, its sandbox included.
            await scenario.stop()
            throw error
        }
        return scenario
    }

    /// Sign-in: the gate starts the runtime again. Returns once the lane takes connections again.
    func resume() async throws {
        await runtime.start()
        try await waitUntilTheLaneTakesConnections()
    }

    /// Process exit as the product's: the runtime shuts down, then the sandbox is gone. A second call does nothing.
    func stop() async {
        guard !isStopped else { return }
        isStopped = true
        await runtime.shutdown()
        try? FileManager.default.removeItem(at: root)
    }

    /// Whether the outside world has been told that the session's main turn completed.
    func hasNotifiedCompletedTurn(of sessionID: SessionID) -> Bool {
        completions.values.contains { event in
            guard case .upsert(let presence) = event, presence.id == sessionID else { return false }
            guard case .completed = presence.currentMainTurn?.state else { return false }
            return true
        }
    }

    /// The agent submits a prompt and a tool starts: two hooks that only report. Returns once the card shows the tool.
    ///
    /// The agent runs one hook after another, and so does a test: a relay's exit says its frame was sent, not that the lane has
    /// taken it in, and a permission request binds to a tool the card already holds.
    func openTurnAndStartTool(promptLine: Int, toolLine: Int) async throws {
        let coordinator = lane.coordinator
        let turnBefore = await Self.mainTurnID(on: coordinator)
        try await observe(line: promptLine, event: "UserPromptSubmit")
        let opened = await eventuallyHolds("line \(promptLine) opens a turn on the card") {
            await Self.mainTurnID(on: coordinator) != turnBefore
        }
        if !opened {
            let report = await cardReport()
            Issue.record(Comment(rawValue: report))
        }
        try #require(opened)
        let toolsBefore = await Self.runningTools(on: coordinator)
        try await observe(line: toolLine, event: "PreToolUse")
        let started = await eventuallyHolds("the tool start of line \(toolLine) reaches the card") {
            await Self.runningTools(on: coordinator) > toolsBefore
        }
        if !started {
            let report = await cardReport()
            Issue.record(Comment(rawValue: report))
        }
        try #require(started)
    }

    /// A connection proves the lane's listener; its socket's file only proves the bind (`UnixSocketProbe`).
    private func waitUntilTheLaneTakesConnections() async throws {
        try await UnixSocketProbe.waitUntilTakingConnections(
            atPath: claudeSocket.path, "the transport takes connections on the sandbox socket")
    }

    /// What the card shows, for a frame that is missing from it: per session, its turns with their keys, states and activities.
    func cardReport() async -> String {
        let presences = await lane.coordinator.latestSnapshot()?.presences ?? [:]
        guard !presences.isEmpty else { return "the card shows no session" }
        let shown = presences.keys.sorted { $0.productSessionID < $1.productSessionID }.map { id -> String in
            let turns = presences[id]!.turns.values.sorted { $0.id.turnKey < $1.id.turnKey }
                .map { "turn \($0.id.turnKey.prefix(8)) \($0.state), activities=\($0.activityLog.activities.count)" }
            return "\(id.productSessionID): \(turns.isEmpty ? "no turns" : turns.joined(separator: "; "))"
        }
        return "the card shows \(shown.joined(separator: " | "))"
    }

    /// The session's current main turn on the card.
    private static func mainTurnID(on coordinator: AgentMonitorCoordinator) async -> TurnID? {
        await coordinator.latestSnapshot()?.presences[sessionID]?.currentMainTurn?.id
    }

    /// How many of the session's tools the card shows as running.
    private static func runningTools(on coordinator: AgentMonitorCoordinator) async -> Int {
        guard let turns = await coordinator.latestSnapshot()?.presences[sessionID]?.turns.values else { return 0 }
        return turns.reduce(0) { count, turn in
            count + turn.activityLog.activities.filter { activity in
                guard case .tool(let tool) = activity else { return false }
                return tool.state == .running
            }.count
        }
    }

    /// Runs one captured line through a relay that only observes: it delivers its frame and exits.
    func observe(line: Int, event: String) async throws {
        let relay = try HookRelayDriver.start(source: "claude", socketPath: claudeSocket.path, blocking: false)
        try relay.send(try capturedHookInput(line: line, event: event))
        let output = try await relay.finish()
        #expect(output.exitStatus == 0, "relay stderr: \(String(decoding: output.stderr, as: UTF8.self))")
    }

    /// Starts the relay of a hook that blocks until the answer comes back, and hands it one captured line.
    func blockingRelay(line: Int, event: String) async throws -> HookRelayDriver.Running {
        let relay = try HookRelayDriver.start(source: "claude", socketPath: claudeSocket.path, blocking: true)
        try relay.send(try capturedHookInput(line: line, event: event))
        return relay
    }

    /// One captured frame: the hook stdin Claude Code handed to its hook command, byte for byte.
    private func capturedHookInput(line: Int, event: String) throws -> Data {
        let url = AgentMonitoringFixturePaths.claudeHookFixturesDir
            .appendingPathComponent("\(Self.capture).payloads.jsonl")
        let lines = try String(contentsOf: url, encoding: .utf8)
            .split(separator: "\n", omittingEmptySubsequences: true)
        let data = Data(lines[line - 1].utf8)
        let name = try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])["hook_event_name"] as? String
        #expect(name == event, "line \(line) of the capture should be \(event)")
        return data
    }
}

/// The Island as far as the runtime can tell: it is told what the gate does, and opens nothing.
@MainActor
private final class InertIsland: AgentIslandLifecycle {
    func activate() {}
    func deactivate() {}
}

/// The provider usage of a machine that is asked for none: the assembly needs a reader, and no scenario of the hook lane reads one.
private struct NoProviderTokenUsage: ProviderTokenUsageSource {
    func monthlyTokenUsage(provider: String, at date: Date) async throws -> ProviderTokenUsageSnapshot? { nil }
}

extension HookRelayDriver.Output {
    /// What the relay prints for the agent as the hook's output; nil when the relay printed none.
    var hookSpecificOutput: [String: Any]? {
        guard let output = try? JSONSerialization.jsonObject(with: stdout) as? [String: Any] else { return nil }
        return output["hookSpecificOutput"] as? [String: Any]
    }

    /// The tool input the relay hands back to the agent, with the user's answers merged in; nil when the relay printed none.
    var updatedToolInput: [String: Any]? {
        guard let decision = hookSpecificOutput?["decision"] as? [String: Any] else { return nil }
        return decision["updatedInput"] as? [String: Any]
    }
}
