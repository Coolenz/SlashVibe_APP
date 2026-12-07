import Foundation
import SlashVibeDomain

/// Claude jump anchor reverse derivation: take session ↔ pid from the session registry, then reuse the generic components of
/// the Codex rebuild path (`CodexCLIWindowDetector.resolveHost` / `reconstructJumpAnchor`)
/// to derive the pid into a `JumpAnchor` — solving the problem that when claude is opened first and SlashVibe afterwards, the pushed anchor
/// (SessionStart) has already been missed and there is no anchor to jump to.
///
/// Holding judgment reuses `ClaudeSessionHolding` (same answer as the liveness probe and the registry source);
/// the session-level discovery-domain signal is carried by the registry source (the manifest delivery of `ClaudeSessionRegistryOwner`),
/// and this type is responsible only for the anchor.
///
/// Derivation chain (see design/agents/claude.md "JumpAnchor"):
///
/// ```text
/// registry entry (sessionId → pid, interactive entrypoint + live process + same process instance)
///   ├── lsof the process stdio → tty device /dev/ttys<N>
///   └── ps process tree upward → host terminal (Terminal.app / iTerm / …)
///         └── reconstructJumpAnchor(host, tty) → JumpAnchor
/// ```
///
/// claude holds no transcript handle (lsof holding detection does not apply), but the process's fd 0/1/2 are attached to the
/// controlling terminal `/dev/ttys<N>` (verified), so the tty is obtainable — the same evidence surface as the Codex rebuild.
/// Registry unavailable (directory missing / all entries broken) → no derivation, an honest nil.
public struct ClaudeTerminalAnchorResolver: Sendable {

    public typealias Executor = ProcessToolRunner.Executor

    /// The facts of a Claude round: the live processes, the desktop app, the registry entries and the GUI store entries.
    private let reachability: ClaudeReachabilityDetector
    private let ttyForPID: @Sendable (pid_t) -> String?
    private let detector: CodexCLIWindowDetector

    public init(
        reachability: ClaudeReachabilityDetector,
        ttyForPID: @escaping @Sendable (pid_t) -> String? = { pid in
            ClaudeTerminalAnchorResolver.ttyDevice(pid: pid)
        },
        detector: CodexCLIWindowDetector = CodexCLIWindowDetector()
    ) {
        self.reachability = reachability
        self.ttyForPID = ttyForPID
        self.detector = detector
    }

    /// The derived anchor of a session. CLI first (registry holding → tty → terminal anchor); when the CLI has no holding,
    /// fall back to the GUI (desktop app running ∧ cliSessionId in the GUI list → session deep link).
    /// Registry unavailability no longer blocks the GUI branch (the GUI list is an independent evidence surface). Neither available → nil (an honest none).
    public func anchor(for sessionID: SessionID) async -> JumpAnchor? {
        if let terminal = await cliTerminalAnchor(for: sessionID) {
            return terminal
        }
        return await guiSessionAnchor(for: sessionID)
    }

    /// CLI derivation: registry entry → holding pid → tty → host terminal anchor.
    private func cliTerminalAnchor(for sessionID: SessionID) async -> JumpAnchor? {
        guard let pid = await reachability.holdingPID(for: sessionID.productSessionID) else { return nil }
        let host = detector.resolveHost(for: pid)
        return CodexCLIWindowDetector.reconstructJumpAnchor(host: host, tty: ttyForPID(pid))
    }

    /// GUI derivation: desktop app running ∧ cliSessionId in the GUI list (unarchived) → session deep link.
    /// App not running → do not claim a GUI target (the session is not open in the GUI, an honest none). sessionID is passed as
    /// cliSessionId (the ownership key), and the executor looks up the GUI store before firing to resolve the GUI sessionId.
    private func guiSessionAnchor(for sessionID: SessionID) async -> JumpAnchor? {
        guard await reachability.snapshot().guiRunning else { return nil }
        let store = await reachability.guiStore()
        guard store.available,
              let entry = store.entries.first(where: {
                  $0.cliSessionID == sessionID.productSessionID && !$0.isArchived
              })
        else { return nil }
        return .application(.claudeDesktopSession(sessionID: entry.cliSessionID))
    }

    // MARK: - tty resolution

    /// Process controlling-terminal device: the `n/dev/ttys<N>` entry of `lsof -a -p <pid> -d 0,1,2 -F n`.
    /// claude's stdio is attached to a pty; with no tty (piped input, etc.) returns nil, degrading to a host-level anchor.
    /// lsof exit 1 = no match (normal semantics), not a failure.
    public static func ttyDevice(
        pid: pid_t,
        lsofExecutable: URL = URL(fileURLWithPath: "/usr/sbin/lsof"),
        runExecutable: Executor = { ProcessToolRunner.run($0, $1) }
    ) -> String? {
        guard let output = runExecutable(
            lsofExecutable,
            ["-a", "-p", String(pid), "-d", "0,1,2", "-F", "n"]
        ) else { return nil }
        for line in output.split(whereSeparator: \.isNewline) {
            let field = String(line)
            if field.hasPrefix("n/dev/ttys") {
                return String(field.dropFirst())
            }
        }
        return nil
    }
}
