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

    public typealias Executor = @Sendable (URL, [String]) -> String?

    /// Snapshot of raw registry entries (read through the manifest source's snapshot port rather than reading the disk directly — the owner is an actor and the snapshot port
    /// is an async method).
    private let registrySnapshot: @Sendable () async -> (entries: [ClaudeSessionRegistryEntry], available: Bool)
    private let livePIDs: @Sendable () -> [Int32]
    /// Full snapshot of GUI store entries (including archived; the GUI branch filters to unarchived).
    private let guiSnapshot: @Sendable () async -> (entries: [ClaudeCodeGUISessionEntry], available: Bool)
    private let isAppRunning: @Sendable () -> Bool
    private let processStartTime: @Sendable (pid_t) -> Date?
    private let ttyForPID: @Sendable (pid_t) -> String?
    private let detector: CodexCLIWindowDetector

    public init(
        registrySnapshot: @escaping @Sendable () async -> (entries: [ClaudeSessionRegistryEntry], available: Bool),
        livePIDs: @escaping @Sendable () -> [Int32],
        guiSnapshot: @escaping @Sendable () async -> (entries: [ClaudeCodeGUISessionEntry], available: Bool),
        isAppRunning: @escaping @Sendable () -> Bool = { false },
        processStartTime: @escaping @Sendable (pid_t) -> Date? = { ProcessStartTime.forPID($0) },
        ttyForPID: @escaping @Sendable (pid_t) -> String? = { pid in
            ClaudeTerminalAnchorResolver.ttyDevice(pid: pid)
        },
        detector: CodexCLIWindowDetector = CodexCLIWindowDetector()
    ) {
        self.registrySnapshot = registrySnapshot
        self.livePIDs = livePIDs
        self.guiSnapshot = guiSnapshot
        self.isAppRunning = isAppRunning
        self.processStartTime = processStartTime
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
        let (entries, available) = await registrySnapshot()
        guard available else { return nil }
        let livePIDSet = Set(livePIDs())
        guard let pid = ClaudeSessionHolding.holdingPID(
            for: sessionID.productSessionID,
            entries: entries,
            livePIDs: livePIDSet,
            processStartTime: processStartTime
        ) else { return nil }
        let host = detector.resolveHost(for: pid)
        return CodexCLIWindowDetector.reconstructJumpAnchor(host: host, tty: ttyForPID(pid))
    }

    /// GUI derivation: desktop app running ∧ cliSessionId in the GUI list (unarchived) → session deep link.
    /// App not running → do not claim a GUI target (the session is not open in the GUI, an honest none). sessionID is passed as
    /// cliSessionId (the ownership key), and the executor looks up the GUI store before firing to resolve the GUI sessionId.
    private func guiSessionAnchor(for sessionID: SessionID) async -> JumpAnchor? {
        guard isAppRunning() else { return nil }
        let (entries, available) = await guiSnapshot()
        guard available,
              let entry = entries.first(where: {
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
        runExecutable: Executor = ClaudeTerminalAnchorResolver.shellOutput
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

    public static func shellOutput(executableURL: URL, arguments: [String]) -> String? {
        let task = Process()
        task.executableURL = executableURL
        task.arguments = arguments
        let pipe = Pipe()
        task.standardOutput = pipe
        task.standardError = Pipe()
        do { try task.run() } catch { return nil }
        task.waitUntilExit()
        guard task.terminationStatus == 0 || task.terminationStatus == 1 else { return nil }
        return String(data: pipe.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8)
    }
}
