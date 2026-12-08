import Foundation

/// Agent Monitor fixture paths under `Tests/Fixtures/AgentMonitor/` (outside the synced group, to avoid
/// same-name resource copy conflicts; paths are resolved from the repository checkout location rather than
/// as bundle resources).
enum AgentMonitoringFixturePaths {
    static let repoRoot: URL = {
        let file = URL(fileURLWithPath: #filePath)
        // Tests/SlashVibeTests/Support/AgentMonitoring/<file> -> repo root
        return file
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
    }()

    static let fixturesRoot = repoRoot
        .appendingPathComponent("Tests")
        .appendingPathComponent("Fixtures")
        .appendingPathComponent("AgentMonitor")

    /// Organized per-session hook captures: `Tests/Fixtures/AgentMonitor/replay/<provider>/hook/`.
    static func hookFixturesDir(provider: String) -> URL {
        fixturesRoot
            .appendingPathComponent("replay")
            .appendingPathComponent(provider)
            .appendingPathComponent("hook")
    }

    static var claudeHookFixturesDir: URL { hookFixturesDir(provider: "claude") }
    static var codexHookFixturesDir: URL { hookFixturesDir(provider: "codex") }

    static func codexRolloutFixturesDir() -> URL {
        fixturesRoot
            .appendingPathComponent("replay")
            .appendingPathComponent("codex")
            .appendingPathComponent("rollout")
    }

    static func claudeTranscriptFixturesDir() -> URL {
        fixturesRoot
            .appendingPathComponent("replay")
            .appendingPathComponent("claude")
            .appendingPathComponent("transcript")
    }

    /// OpenCode auto-captured replay: `Tests/Fixtures/AgentMonitor/replay/opencode/events/<scenario>.events.jsonl`.
    static func openCodeEventsDir() -> URL {
        fixturesRoot
            .appendingPathComponent("replay")
            .appendingPathComponent("opencode")
            .appendingPathComponent("events")
    }

    /// Contract test scenario fixtures (synthetic, separate from the real captures in replay/):
    /// `Tests/Fixtures/AgentMonitor/conformance/<provider>/`.
    static func conformanceFixturesDir(provider: String) -> URL {
        fixturesRoot
            .appendingPathComponent("conformance")
            .appendingPathComponent(provider)
    }
}
