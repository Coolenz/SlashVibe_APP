import Foundation
import SlashVibeDeviceProtocols
import SlashVibeDomain

/// Probes the rollout files held by "CLI window" codex processes (activity signal).
///
/// The process signal for activity judgment must distinguish TTY (design/perception.md "A2 Derivation rules"):
/// - A `codex` process attached to a TTY (`TT != ??` in `ps`) = CLI window → active / idle signal.
/// - A TTY-less resident `app-server` (child process of Codex.app) = resource cache, not counted as active.
///
/// The same `lsof -c codex -F pfn` output also provides the tty device (`n/dev/ttys<N>`) and the rollout
/// path — one probe yields both the liveness signal and the primary terminal signal needed to rebuild the jump anchor
/// (see design/perception.md "A2.5 JumpAnchor").
///
/// Implementation: one `lsof -c codex -F pfn` fetches all codex-related fds (measured ~0.02s, negligible cost),
/// and after parsing the "process ↔ open rollout path" mapping, only TTY-attached processes are kept.
/// The executor is injectable (default runs `/usr/sbin/lsof` + `/bin/ps` via `Process`), which eases testing.
public struct CodexCLIWindowDetector: Sendable {

    /// The rollout file held by one CLI window process, plus the tty device observed in the same lsof run.
    public struct CLIWindow: Sendable, Equatable {
        public let pid: pid_t
        public let rolloutURL: URL
        /// The terminal tty device mounted by the process (`/dev/ttys<N>`); nil when lsof did not observe it.
        public let tty: String?

        public init(pid: pid_t, rolloutURL: URL, tty: String? = nil) {
            self.pid = pid
            self.rolloutURL = rolloutURL
            self.tty = tty
        }
    }

    /// Run a shell command and return stdout (nil means failure). `executableURL` + `arguments`.
    public typealias ShellRunner = @Sendable (URL, [String]) -> String?

    private let lsofExecutable: URL
    private let psExecutable: URL
    private let runShell: ShellRunner

    public init(
        lsofExecutable: URL = URL(fileURLWithPath: "/usr/sbin/lsof"),
        psExecutable: URL = URL(fileURLWithPath: "/bin/ps"),
        runShell: ShellRunner? = nil
    ) {
        self.lsofExecutable = lsofExecutable
        self.psExecutable = psExecutable
        self.runShell = runShell ?? Self.defaultRunShell
    }

    /// Probe the rollout files held by currently TTY-attached codex processes.
    /// On failure (lsof unavailable, etc.) returns an empty array — the process signal is best-effort, and the growth signal can still judge activity.
    /// `sessionRootURL` controls the rollout path ownership judgment; ingress passes its own root when rebuilding anchors.
    public func detect(sessionRootURL: URL = AgentMonitorPaths.codexSessionsDirectoryURL()) -> [CLIWindow] {
        guard let output = runShell(lsofExecutable, ["-c", "codex", "-F", "pfn"]) else {
            return []
        }
        let heldByPid = Self.parseHeldRollouts(from: output, sessionRootURL: sessionRootURL)
        guard !heldByPid.isEmpty else { return [] }

        return heldByPid
            .filter { isCliWindow(pid: $0.key) }
            .flatMap { pid, facts in facts.rollouts.map { CLIWindow(pid: pid, rolloutURL: $0, tty: facts.tty) } }
    }

    /// Parse `lsof -F pfn` output into "PID ↔ open rollout path + tty device".
    /// Stream format: `p<pid>` starts a process section; `f<fd>`; `n<path>` is the file of the current fd.
    /// Keep only entries whose path falls under `~/.codex/sessions/**/rollout-*.jsonl`; `/dev/ttys<N>`
    /// entries are recorded together as the primary terminal signal for jump anchor rebuild.
    static func parseHeldRollouts(
        from output: String,
        sessionRootURL: URL = AgentMonitorPaths.codexSessionsDirectoryURL()
    ) -> [pid_t: ParsedProcess] {
        var result: [pid_t: ParsedProcess] = [:]
        var currentPID: pid_t?
        var awaitingNameForFD = false

        for line in output.split(separator: "\n") {
            let line = String(line)
            if line.hasPrefix("p") {
                currentPID = pid_t(line.dropFirst())
                awaitingNameForFD = false
                continue
            }
            if line.hasPrefix("f") {
                // `f<fd>` is followed by one or more `n<path>` describing that fd's file.
                awaitingNameForFD = true
                continue
            }
            guard line.hasPrefix("n"), awaitingNameForFD, let pid = currentPID else {
                continue
            }
            awaitingNameForFD = false

            let path = String(line.dropFirst())
            var process = result[pid, default: ParsedProcess()]
            if isRolloutFile(path: path, sessionRootURL: sessionRootURL) {
                process.rollouts.append(URL(fileURLWithPath: path))
            } else if isTerminalTTY(path: path) {
                process.tty = path
            }
            result[pid] = process
        }
        return result
    }

    /// Process facts parsed from one lsof run: open rollout files + observed tty device.
    public struct ParsedProcess: Sendable, Equatable {
        public var rollouts: [URL] = []
        public var tty: String? = nil

        public init(rollouts: [URL] = [], tty: String? = nil) {
            self.rollouts = rollouts
            self.tty = tty
        }
    }

    /// Terminal tty device judgment: the pty character device of a macOS terminal session, `/dev/ttys<N>`.
    static func isTerminalTTY(path: String) -> Bool {
        path.hasPrefix("/dev/ttys")
    }

    /// Walk up the process tree to identify the host terminal (verified `codex → shell → login → Terminal.app`).
    /// Returns nil when no known terminal app is found (e.g. the process is inside tmux and the host is unknown).
    public func resolveHost(for pid: pid_t) -> TerminalHost? {
        var current: pid_t = pid
        for _ in 0..<12 {
            guard let command = runShell(psExecutable, ["-p", String(current), "-o", "command="]) else {
                return nil
            }
            if let host = Self.host(from: command) { return host }
            guard let rawParent = runShell(psExecutable, ["-p", String(current), "-o", "ppid="]),
                  let parent = pid_t(rawParent.trimmingCharacters(in: .whitespacesAndNewlines)),
                  parent > 0, parent != current else { return nil }
            current = parent
        }
        return nil
    }

    /// Identify the host terminal from the process command (by `.app` path substring; the top of the process tree is the terminal app).
    public static func host(from command: String) -> TerminalHost? {
        if command.contains("Terminal.app") { return .appleTerminal }
        if command.contains("iTerm.app") || command.contains("iTerm2.app") { return .iTerm }
        if command.contains("Ghostty.app") { return .ghostty }
        if command.contains("Warp.app") { return .warp }
        if command.contains("WezTerm.app") { return .wezTerm }
        return nil
    }

    /// Build a `JumpAnchor` from rebuild signals (host + tty) (see design/perception.md "A2.5 JumpAnchor").
    /// Aligned with the semantics of the hook path `TerminalContextAnchor`;
    /// returns nil for an unknown host, and no dead anchor is constructed.
    public static func reconstructJumpAnchor(host: TerminalHost?, tty: String?) -> JumpAnchor? {
        guard let host else { return nil }
        switch host {
        case .appleTerminal:
            guard let tty else { return .terminal(.application(host)) }
            return .terminal(.appleTerminalTab(tty: tty))
        case .iTerm:
            guard let tty else { return .terminal(.application(host)) }
            return .terminal(.iTermSessionByTty(tty: tty))
        case .ghostty, .warp, .wezTerm:
            return .terminal(.application(host))
        }
    }

    /// rollout file judgment: `~/.codex/sessions/**/rollout-*.jsonl`.
    /// No provider knowledge beyond hardcoded absolute paths — only directory + prefix + suffix are recognized.
    static func isRolloutFile(path: String, sessionRootURL: URL) -> Bool {
        let rootPath = sessionRootURL.standardizedFileURL.path
        let standardized = URL(fileURLWithPath: path).standardizedFileURL.path
        guard standardized.hasPrefix(rootPath) else { return false }
        let name = URL(fileURLWithPath: standardized).lastPathComponent
        return name.hasPrefix("rollout-") && name.hasSuffix(".jsonl")
    }

    /// Determine whether a process is attached to a TTY (CLI window). `ps -o tty=` output `??` / `-` / empty = no TTY.
    private func isCliWindow(pid: pid_t) -> Bool {
        guard let raw = runShell(psExecutable, ["-p", String(pid), "-o", "tty="]) else {
            return false
        }
        let tty = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        return !tty.isEmpty && tty != "??" && tty != "-"
    }

    nonisolated static func defaultRunShell(_ executable: URL, _ arguments: [String]) -> String? {
        let task = Process()
        task.executableURL = executable
        task.arguments = arguments
        let pipe = Pipe()
        task.standardOutput = pipe
        task.standardError = Pipe()
        do {
            try task.run()
        } catch {
            return nil
        }
        task.waitUntilExit()
        guard task.terminationStatus == 0 else { return nil }
        return String(data: pipe.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8)
    }
}
