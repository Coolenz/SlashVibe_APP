import Foundation
import SlashVibeDeviceProtocols
import SlashVibeDomain

/// On-disk path resolution for agent state/sockets/session files.
///
/// Shared paths utility consumed by the embedded board transport, diagnostics,
/// and usage stats token sync.
public enum AgentMonitorPaths {
    public static func baseDirectory(fileManager: FileManager = .default) -> URL {
        AppSupportPaths.root(fileManager: fileManager)
            .appendingPathComponent("AgentMonitor", isDirectory: true)
    }

    /// App data directory (`AppSupportPaths.root`) — where the relay binary and manifest live.
    public static func slashvibeSupportDirectoryURL(fileManager: FileManager = .default) -> URL {
        AppSupportPaths.root(fileManager: fileManager)
    }

    /// Path of the deployed shared relay binary (shared by all providers).
    public static func hookRelayURL(fileManager: FileManager = .default) -> URL {
        slashvibeSupportDirectoryURL(fileManager: fileManager).appendingPathComponent("hook-relay", isDirectory: false)
    }

    /// Path of SlashVibe's self-recorded hook install manifest.
    public static func hookManifestURL(fileManager: FileManager = .default) -> URL {
        slashvibeSupportDirectoryURL(fileManager: fileManager).appendingPathComponent("hook-manifest.json", isDirectory: false)
    }

    public static func stateDirectory(fileManager: FileManager = .default) -> URL {
        baseDirectory(fileManager: fileManager).appendingPathComponent("state", isDirectory: true)
    }

    public static func claudeCodeSocketURL(fileManager: FileManager = .default) -> URL {
        stateDirectory(fileManager: fileManager).appendingPathComponent("claude-code.sock", isDirectory: false)
    }

    /// Dedicated socket of the Claude statusLine usage integration; it shares install, uninstall and the consent lifecycle with the hooks.
    public static func claudeStatusLineSocketURL(fileManager: FileManager = .default) -> URL {
        stateDirectory(fileManager: fileManager).appendingPathComponent("claude-quota.sock", isDirectory: false)
    }

    /// The socket the relay calls for an agent's hook frames; nil for an agent without hooks
    /// (design/data-plane.md "Where an agent is registered"). The switch is exhaustive, so an agent must decide its socket here.
    public static func hookSocketURL(for product: AgentProduct, fileManager: FileManager = .default) -> URL? {
        switch product {
        case .claudeCode: claudeCodeSocketURL(fileManager: fileManager)
        case .codex: codexCLISocketURL(fileManager: fileManager)
        case .openCode: openCodeSocketURL(fileManager: fileManager)
        case .grokBot: nil
        }
    }

    /// `~/.claude/settings.json` — Claude Code user-level config (hooks section).
    public static func claudeUserSettingsURL(fileManager: FileManager = .default) -> URL {
        fileManager.homeDirectoryForCurrentUser
            .appendingPathComponent(".claude/settings.json", isDirectory: false)
    }

    public static func codexCLISocketURL(fileManager: FileManager = .default) -> URL {
        stateDirectory(fileManager: fileManager).appendingPathComponent("codex-cli.sock", isDirectory: false)
    }

    // MARK: - OpenCode

    public static func openCodeSocketURL(fileManager: FileManager = .default) -> URL {
        stateDirectory(fileManager: fileManager).appendingPathComponent("opencode.sock", isDirectory: false)
    }

    /// `~/.config/opencode` — default location of the OpenCode global config root. OpenCode honors
    /// `$OPENCODE_CONFIG_DIR` / `$XDG_CONFIG_HOME` overrides (`packages/util/src/global-roots.ts`),
    /// but those live in the background service's environment; a GUI-launched SlashVibe cannot see them, so the plugin is installed under the default root only.
    public static func openCodeConfigDirectoryURL(fileManager: FileManager = .default) -> URL {
        fileManager.homeDirectoryForCurrentUser
            .appendingPathComponent(".config/opencode", isDirectory: true)
    }

    /// `~/.config/opencode/plugins/slashvibe/` — SlashVibe plugin directory (server.js + tui.js).
    public static func openCodePluginDirectoryURL(fileManager: FileManager = .default) -> URL {
        openCodeConfigDirectoryURL(fileManager: fileManager)
            .appendingPathComponent("plugins/slashvibe", isDirectory: true)
    }

    /// `~/.local/share/opencode/opencode.db` — authoritative session database of the OpenCode background service
    /// (manifest is read-only; SlashVibe does not track `OPENCODE_DB` / self-built variants).
    public static func openCodeDatabaseURL(fileManager: FileManager = .default) -> URL {
        fileManager.homeDirectoryForCurrentUser
            .appendingPathComponent(".local/share/opencode/opencode.db", isDirectory: false)
    }

    /// `<state>/opencode-viewers/` — holder-report directory of the TUI plugin (`<pid>.json`, deleted when the TUI exits).
    public static func openCodeViewersDirectoryURL(fileManager: FileManager = .default) -> URL {
        stateDirectory(fileManager: fileManager).appendingPathComponent("opencode-viewers", isDirectory: true)
    }

    public static func claudeProjectsDirectoryURL(fileManager: FileManager = .default) -> URL {
        fileManager.homeDirectoryForCurrentUser
            .appendingPathComponent(".claude/projects", isDirectory: true)
    }

    /// `~/.claude/sessions` — the live-session registry Claude Code maintains itself: one
    /// `<pid>.json` per live process (with sessionId / entrypoint / startedAt), cleaned up when the process exits.
    /// Internal files with no compatibility promise; consumers must parse defensively.
    public static func claudeSessionsRegistryDirectoryURL(fileManager: FileManager = .default) -> URL {
        fileManager.homeDirectoryForCurrentUser
            .appendingPathComponent(".claude/sessions", isDirectory: true)
    }

    /// All candidate roots of the Claude desktop app GUI session store (`<root>/claude-code-sessions`):
    /// under each root the Code list has one `<accountUuid>/<orgUuid>/local_*.json` per active session (with
    /// cliSessionId / title / cwd / isArchived). Internal files with no compatibility promise; consumers
    /// must parse defensively. The CoWork list lives in `local-agent-mode-sessions/` (separate sandbox),
    /// outside the scan scope of the candidate roots.
    ///
    /// The userData root forks by subscription type; do not assume a single directory: official login writes
    /// `~/Library/Application Support/Claude`; third-party providers (custom-3p) switch wholesale
    /// to `Claude-3p` (Claude.app `index.pre.js` "custom-3p" userData switch,
    /// suffix `-3p`); non-packaged dev builds have other variants such as `Claude-dev` (`-dev` is appended only when
    /// `app.isPackaged == false`). Both forms can coexist — a machine that switched subscription type
    /// has history sessions on both sides.
    ///
    /// Returns the canonical roots (`Claude`, `Claude-3p`, **whether or not they exist at launch** — the owner stays alive silently for a missing
    /// directory and the TTL recovers once it appears) plus existing `Claude`-prefixed directories (name ascending,
    /// to catch dev variants), de-duplicated. Custom roots set via `CLAUDE_USER_DATA_DIR` are not listed.
    public static func claudeGuiSessionStoreDirectoryURLs(
        applicationSupportRoot: URL? = nil,
        fileManager: FileManager = .default
    ) -> [URL] {
        let applicationSupport = applicationSupportRoot
            ?? fileManager.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? URL(fileURLWithPath: NSHomeDirectory()).appendingPathComponent("Library/Application Support", isDirectory: true)
        var rootNames = ["Claude", "Claude-3p"]
        let existing = (try? fileManager.contentsOfDirectory(
            at: applicationSupport,
            includingPropertiesForKeys: [.isDirectoryKey],
            options: [.skipsHiddenFiles])) ?? []
        let variantNames = existing
            .filter { url in
                url.lastPathComponent.hasPrefix("Claude")
                    && (try? url.resourceValues(forKeys: [.isDirectoryKey]))?.isDirectory == true
            }
            .map(\.lastPathComponent)
            .sorted()
        for name in variantNames where !rootNames.contains(name) {
            rootNames.append(name)
        }
        return rootNames.map { name in
            applicationSupport
                .appendingPathComponent(name, isDirectory: true)
                .appendingPathComponent("claude-code-sessions", isDirectory: true)
        }
    }

    public static func codexConfigURL(fileManager: FileManager = .default) -> URL {
        fileManager.homeDirectoryForCurrentUser
            .appendingPathComponent(".codex/config.toml", isDirectory: false)
    }

    public static func codexHooksURL(fileManager: FileManager = .default) -> URL {
        fileManager.homeDirectoryForCurrentUser
            .appendingPathComponent(".codex/hooks.json", isDirectory: false)
    }

    /// `~/.codex/ipc/ipc.sock` — listening socket of the ChatGPT.app main-process IPCRouter.
    /// SlashVibe connects as a dedicated write-capable follower client; the owner is Codex desktop,
    /// and SlashVibe never creates or takes over this path.
    public static func codexIpcSocketURL(fileManager: FileManager = .default) -> URL {
        fileManager.homeDirectoryForCurrentUser
            .appendingPathComponent(".codex/ipc/ipc.sock", isDirectory: false)
    }

    /// `~/.codex/sessions` — Codex writes `rollout-*.jsonl` here, nested under
    /// `YYYY/MM/DD/` for both CLI and Codex.app GUI sessions.
    public static func codexSessionsDirectoryURL(fileManager: FileManager = .default) -> URL {
        fileManager.homeDirectoryForCurrentUser
            .appendingPathComponent(".codex/sessions", isDirectory: true)
    }

    /// `~/.codex/.codex-global-state.json` — global state snapshot of Codex desktop (Electron),
    /// fully rewritten by the GUI. `electron-thread-read-state-v1.unreadByIdentity`
    /// is the persisted source of truth for GUI unread marks (identity → host → list of unread thread ids).
    /// The owner is Codex desktop; SlashVibe is read-only.
    public static func codexGlobalStateFileURL(fileManager: FileManager = .default) -> URL {
        fileManager.homeDirectoryForCurrentUser
            .appendingPathComponent(".codex/.codex-global-state.json", isDirectory: false)
    }

}
