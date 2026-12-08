import Foundation
import SlashVibeApplication
import SlashVibeDomain
import SlashVibeInfrastructure
import Testing
@testable import SlashVibeApp

/// The Claude data plane live in a monitoring runtime as the product assembles it: `AgentMonitorComposition.make` registers Claude's
/// plane with `ClaudeComposition.makeRegistration`, as it does in the product, and takes the sandbox in this scenario's place of the
/// machine. The sandbox holds the directories Claude Code keeps its state in: a real capture of a transcript
/// (`lab/agent-monitoring/fixtures/replay/claude/transcript/`), its entry in Claude Code's session registry, and the answers to what
/// the plane asks the OS: which `claude` process is live, when it started, and that the desktop app is closed. The runtime is
/// `HookLaneScenario`'s, hook lane included. Claude's monitoring switch is on, as it is after onboarding.
///
/// Entry: the runtime's lifecycle verbs, and the transcript as Claude Code appends to it. Exit: the published snapshot, and the
/// completion notifications the outside world receives.
@MainActor
final class ClaudeDataPlaneScenario {
    /// The capture's session, the one its hook lines belong to as well (`HookLaneScenario.sessionID`).
    static let sessionID = HookLaneScenario.sessionID
    /// When the runtime starts, the transcript holds lines 1–145 of the capture: the prompt (139), a Bash call and its result. The turn
    /// is open, and its reply is not written yet.
    static let turnOpenThroughLine = 145
    /// The turn ends at line 150: the reply (147), then the lines Claude Code writes after it.
    static let turnEndsAtLine = 150
    /// The reply, as line 147 of the capture has it and as the card shows it when the turn completes.
    static let reply = "There are two files in the current directory: `hi.txt` and `README.md`."
    /// The working directory the capture's lines carry.
    static let workingDirectory = "/Users/user/claude_fixture_collector"
    /// No process has this pid: macOS hands out pids below 100000. The plane asks the machine about the session's process when it
    /// derives the session's anchor, and finds nothing on whichever machine runs the scenario.
    static let pid: Int32 = 999_999

    /// The transcript Claude Code is writing.
    let transcript: URL
    /// The runtime, and the lane's exits: the coordinator's snapshots, the completion notifications.
    let lane: HookLaneScenario
    private let root: URL
    private let capture: [String]

    private init(transcript: URL, lane: HookLaneScenario, root: URL, capture: [String]) {
        self.transcript = transcript
        self.lane = lane
        self.root = root
        self.capture = capture
    }

    var runtime: AgentMonitoringRuntime { lane.runtime }

    /// The runtime is started, and the lane takes connections.
    static func start() async throws -> ClaudeDataPlaneScenario {
        let root = URL(fileURLWithPath: "/tmp", isDirectory: true)
            .appendingPathComponent("sv-claudeplane-\(UUID().uuidString.prefix(8))", isDirectory: true)
        do {
            return try await start(inSandboxAt: root)
        } catch {
            // A scenario that never started has nothing to stop, so its sandbox goes here.
            try? FileManager.default.removeItem(at: root)
            throw error
        }
    }

    private static func start(inSandboxAt root: URL) async throws -> ClaudeDataPlaneScenario {
        var claude = ClaudeComposition.Inputs()
        claude.guiSessionStoreDirectories = [root.appendingPathComponent("Claude", isDirectory: true)
            .appendingPathComponent("claude-code-sessions", isDirectory: true)]
        claude.projectsDirectory = root.appendingPathComponent("projects", isDirectory: true)
        claude.sessionsDirectory = root.appendingPathComponent("sessions", isDirectory: true)
        claude.statusLineSocket = root.appendingPathComponent("claude-quota.sock")
        claude.quotaCacheFile = root.appendingPathComponent("claude-quota-cache.json")
        claude.desktopUsageDirectory = root.appendingPathComponent("desktop-usage", isDirectory: true)
        for directory in claude.guiSessionStoreDirectories {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        }
        let capture = try captureLines(endingAt: Date())
        // Claude Code keeps a session's transcript under its projects directory, in the one named after the working directory with
        // every character but letters and digits replaced by `-`; the plane derives the path the same way from the registry entry.
        let transcript = claude.projectsDirectory
            .appendingPathComponent("-Users-user-claude-fixture-collector", isDirectory: true)
            .appendingPathComponent("\(sessionID.productSessionID).jsonl")
        try FileManager.default.createDirectory(
            at: transcript.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data((capture.prefix(turnOpenThroughLine).joined(separator: "\n") + "\n").utf8)
            .write(to: transcript)
        // The process that started the session is the one still holding it.
        let launchedAt = try #require(try capture.compactMap { try timestamp(of: $0)?.date }.min())
        let pid = Self.pid
        try ClaudeReadLayerWorld.writeRegistryEntry(
            dirs: ClaudeReadLayerFixtureDirs(
                projectsRoot: claude.projectsDirectory,
                guiStoreDir: claude.guiSessionStoreDirectories[0],
                sessionsDir: claude.sessionsDirectory),
            pid: pid,
            sessionID: sessionID.productSessionID,
            startedAt: launchedAt,
            updatedAt: Date(),
            cwd: workingDirectory,
            kind: "interactive")
        // What `pgrep` answers is the detector's own input, and the session's process started when the capture did.
        claude.processDetector = ClaudeProcessDetector(runExecutable: { _, _ in "\(pid)\n" })
        claude.appRunning = AppNotRunning()
        claude.processStartTime = { _ in launchedAt }
        let lane = try await HookLaneScenario.start(
            jumpPort: RecordingJumpExecutor(), consented: [.claudeCode], claude: claude)
        return ClaudeDataPlaneScenario(transcript: transcript, lane: lane, root: root, capture: capture)
    }

    /// The gate starts the runtime again. Returns once the lane takes connections again.
    func resume() async throws {
        try await lane.resume()
    }

    /// Process exit as the product's: the runtime shuts down, then the sandbox is gone.
    func stop() async {
        await lane.stop()
        try? FileManager.default.removeItem(at: root)
    }

    /// Claude Code appends the rest of the turn to the transcript: the reply, then the lines it writes after it.
    func agentWritesTheReply() throws {
        let handle = try FileHandle(forWritingTo: transcript)
        defer { try? handle.close() }
        try handle.seekToEnd()
        let rest = capture[Self.turnOpenThroughLine..<Self.turnEndsAtLine].joined(separator: "\n") + "\n"
        try handle.write(contentsOf: Data(rest.utf8))
    }

    /// The session's main turn as the card shows it; nil while the card does not show the session or shows it without a turn.
    func mainTurn() async -> Turn? {
        await lane.lane.coordinator.latestSnapshot()?.presences[Self.sessionID]?.currentMainTurn
    }

    /// The capture's lines with their timestamps moved so that the last of them is at `now`. The plane admits a session only while
    /// the last turn of its transcript is recent (`SessionFreshnessPolicy`), and the capture is months old. One offset moves every
    /// timestamp, so the order of the lines and the gaps between them stay the capture's.
    private static func captureLines(endingAt now: Date) throws -> [String] {
        let url = AgentMonitoringFixturePaths.claudeTranscriptFixturesDir()
            .appendingPathComponent("\(sessionID.productSessionID).jsonl")
        let lines = try String(contentsOf: url, encoding: .utf8)
            .split(separator: "\n", omittingEmptySubsequences: true).map(String.init)
        let lastTimestamp = try #require(try lines.compactMap { try timestamp(of: $0)?.date }.max())
        let offset = now.timeIntervalSince(lastTimestamp)
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return try lines.map { line in
            guard let stamp = try timestamp(of: line) else { return line }
            let moved = formatter.string(from: stamp.date.addingTimeInterval(offset))
            return line.replacingOccurrences(
                of: "\"timestamp\":\"\(stamp.raw)\"", with: "\"timestamp\":\"\(moved)\"")
        }
    }

    /// A line's own `timestamp`, as the capture writes it and as a date; nil for the lines Claude Code writes without one.
    private static func timestamp(of line: String) throws -> (raw: String, date: Date)? {
        guard let object = try JSONSerialization.jsonObject(with: Data(line.utf8)) as? [String: Any],
              let raw = object["timestamp"] as? String else { return nil }
        return (raw, try #require(try? Date(raw, strategy: .iso8601), "the capture's timestamp does not parse: \(raw)"))
    }
}

/// The Claude desktop app as not running: the scenario's session is held by its `claude` process alone.
private struct AppNotRunning: AgentAppRunStateSource {
    func isRunning() async -> Bool { false }

    func runningHostProcess() async -> AgentHostProcess? { nil }
}
