import AppKit
import Foundation
import SlashVibeDomain

/// Jump anchor executor — the platform landing of the outbound write-back chain's `JumpAnchorExecutionPort`.
///
/// Maps each `JumpAnchor` case to a platform execution (NSWorkspace / Process / NSAppleScript); when the exact target
/// is invalid it reports `.targetNotFound` and does not silently degrade to just opening the app. Platform calls are injected via `JumpPlatformCalls`
/// to ease test stubs.
public struct JumpAnchorExecutor: JumpAnchorExecutionPort {
    let calls: JumpPlatformCalls
    /// Claude Desktop session jump: cliSessionId → GUI `sessionId` (`local_<uuid>` with the prefix stripped).
    /// Only the GUI sessionId hits the de-dup key of `importCliSession`; passing cliSessionId triggers
    /// import to create a new one (a duplicate "General coding session"). Resolution failure → the executor degrades to activating the app.
    let claudeGuiSessionIdResolver: @Sendable (String) async -> String?
    /// Step one of an OpenCode session jump: sessionID → the TUI that performs the switch (terminal anchor + landing point of the switch command).
    /// For the TUI selection rule see `OpenCodeViewerRegistry.jumpTarget(sessionID:)`; nil → `.targetNotFound`.
    let openCodeTuiResolver: @Sendable (String) async -> OpenCodeTUIJumpTarget?

    public init(
        calls: JumpPlatformCalls,
        claudeGuiSessionIdResolver: @escaping @Sendable (String) async -> String?,
        openCodeTuiResolver: @escaping @Sendable (String) async -> OpenCodeTUIJumpTarget?
    ) {
        self.calls = calls
        self.claudeGuiSessionIdResolver = claudeGuiSessionIdResolver
        self.openCodeTuiResolver = openCodeTuiResolver
    }

    public func open(_ anchor: JumpAnchor) async throws(JumpAnchorExecutionError) {
        switch anchor {
        case .terminal(let terminal):
            try await openTerminal(terminal)
        case .application(let app):
            try await openApplication(app)
        }
    }

    // MARK: - Terminal

    private func openTerminal(_ anchor: TerminalJumpAnchor) async throws(JumpAnchorExecutionError) {
        switch anchor {
        case .application(let host):
            try await activate(host: host)

        case .iTermSession(let sessionID):
            let script = """
            tell application "iTerm"
                repeat with w in windows
                    repeat with t in tabs of w
                        if id of current session of t is "\(escaped(sessionID))" then
                            select t
                            activate
                            return "ok"
                        end if
                    end repeat
                end repeat
            end tell
            return "not-found"
            """
            try await runSelectScript(script)

        case .iTermSessionByTty(let tty):
            let script = """
            tell application "iTerm"
                activate
                repeat with w in windows
                    repeat with t in tabs of w
                        if tty of current session of t is "\(escaped(tty))" then
                            select t
                            return "ok"
                        end if
                    end repeat
                end repeat
            end tell
            return "not-found"
            """
            try await runSelectScript(script)

        case .appleTerminalTab(let tty):
            // Terminal tabs have no `select` command; use `set selected tab of w to t` +
            // `set index of matchedWindow to 1` to raise the window.
            let script = """
            tell application "Terminal"
                activate
                set matchedWindow to missing value
                repeat with w in windows
                    repeat with t in tabs of w
                        if (tty of t) = "\(escaped(tty))" then
                            set selected tab of w to t
                            set matchedWindow to w
                            exit repeat
                        end if
                    end repeat
                end repeat
                if matchedWindow is missing value then return "not-found"
                set index of matchedWindow to 1
                return "ok"
            end tell
            """
            try await runSelectScript(script)

        case .tmuxPane(let host, let paneID):
            let tmuxOK = await runTmuxSelectPane(paneID: paneID)
            guard tmuxOK else { throw JumpAnchorExecutionError.hostUnavailable }
            try await activate(host: host)

        case .openCodeSession(_, let sessionID):
            // Two-step jump: first locate the terminal hosting the TUI, then write the switch command so the TUI switches to the target session.
            // If no TUI can be selected → `.targetNotFound`, and do not degrade to just activating the terminal (the no-silent-degradation contract).
            guard let target = await openCodeTuiResolver(sessionID) else {
                throw JumpAnchorExecutionError.targetNotFound
            }
            try await openTerminal(target.terminal)
            guard let command = openCodeSwitchCommand(sessionID: sessionID),
                  await calls.writeFileAtomic(target.commandPath, command) else {
                throw JumpAnchorExecutionError.executionFailed
            }
        }
    }

    // MARK: - Application

    private func openApplication(_ anchor: ApplicationJumpAnchor) async throws(JumpAnchorExecutionError) {
        switch anchor {
        case .application(let host):
            try await activate(host: host)

        case .codexThread(let threadID):
            let url = URL(string: "codex://threads/\(threadID)")!
            guard await calls.openURL(url) else {
                throw JumpAnchorExecutionError.hostUnavailable
            }

        case .visualStudioCodeWindow(let cwd):
            try await raiseWindow(matchingWorkingDirectory: cwd, appName: "Code")

        case .grokBot(let botID):
            // The deep link only switches the bot and does not guarantee bringing the window to the front; Grok Bot is then explicitly activated.
            guard let url = GrokBotJumpLink.url(botID: botID), await calls.openURL(url) else {
                throw JumpAnchorExecutionError.hostUnavailable
            }
            try await activate(host: .grokBot)

        case .claudeDesktopSession(let sessionID):
            // fire-only: the open-url handler of `claude://resume` itself activates Claude
            // and focuses the window (V.show()/focus() at the end), so no raise is needed; Claude Desktop is a
            // single-window Electron app with no per-session window to raise. sessionID is cliSessionId,
            // and it is looked up in the GUI store before firing and resolved to the GUI sessionId (strip local_) — only the GUI sessionId
            // hits the importCliSession de-dup key; using cliSessionId would trigger an import that creates a new one (a duplicate).
            // Resolution failure (store missing or unreadable / entry missing) → degrade to activating the app, and do not fire a duplicate.
            if let fireID = await claudeGuiSessionIdResolver(sessionID) {
                let url = URL(string: "claude://resume?session=\(fireID)")!
                guard await calls.openURL(url) else {
                    throw JumpAnchorExecutionError.hostUnavailable
                }
            } else {
                guard let bundleID = applicationBundleID(.claudeDesktop),
                      await calls.activate(bundleID) else {
                    throw JumpAnchorExecutionError.hostUnavailable
                }
            }
        }
    }

    // MARK: - Shared platform actions

    private func activate(host: TerminalHost) async throws(JumpAnchorExecutionError) {
        guard let bundleID = terminalBundleID(host) else {
            throw JumpAnchorExecutionError.hostUnavailable
        }
        guard await calls.activate(bundleID) else {
            throw JumpAnchorExecutionError.hostUnavailable
        }
    }

    private func activate(host: ApplicationHost) async throws(JumpAnchorExecutionError) {
        guard let bundleID = applicationBundleID(host) else {
            throw JumpAnchorExecutionError.hostUnavailable
        }
        guard await calls.activate(bundleID) else {
            throw JumpAnchorExecutionError.hostUnavailable
        }
    }

    /// Exact selection script (iTerm session / Terminal tab): script execution failure = execution error;
    /// `targetNotFound` is triggered by the script's `"not-found"` return when no matching tab or window exists.
    private func runSelectScript(_ source: String) async throws(JumpAnchorExecutionError) {
        switch await calls.runAppleScript(source) {
        case .success:
            return
        case .targetNotFound:
            throw JumpAnchorExecutionError.targetNotFound
        case .failed:
            throw JumpAnchorExecutionError.executionFailed
        }
    }

    private func runTmuxSelectPane(paneID: String) async -> Bool {
        let candidates = ["/opt/homebrew/bin/tmux", "/usr/local/bin/tmux", "tmux"]
        for path in candidates {
            if await calls.runProcess(path, ["select-pane", "-t", paneID]) {
                return true
            }
        }
        return false
    }

    /// TUI session switch command, consistent with the cmd.json contract of the OpenCode TUI plugin:
    /// `{"select":<session id>,"issuedAt":<Unix milliseconds>}`; the TUI side accepts only commands within 10 s.
    private func openCodeSwitchCommand(sessionID: String) -> Data? {
        let object: [String: Any] = [
            "select": sessionID,
            "issuedAt": Int(Date().timeIntervalSince1970 * 1_000),
        ]
        guard JSONSerialization.isValidJSONObject(object) else { return nil }
        return try? JSONSerialization.data(withJSONObject: object, options: [.sortedKeys])
    }

    private func raiseWindow(matchingWorkingDirectory cwd: String, appName: String) async throws(JumpAnchorExecutionError) {
        let script = """
        tell application "System Events"
            repeat with p in (processes whose name is "\(escaped(appName))")
                repeat with w in windows of p
                    if (name of w) contains "\(escaped(cwd))" then
                        perform action "AXRaise" of w
                        set frontmost of p to true
                        return "ok"
                    end if
                end repeat
            end repeat
        end tell
        return "not-found"
        """
        switch await calls.runAppleScript(script) {
        case .success:
            return
        case .targetNotFound:
            throw JumpAnchorExecutionError.targetNotFound
        case .failed:
            throw JumpAnchorExecutionError.executionFailed
        }
    }

    /// osascript prints the script's return value on stdout. The selection scripts return `"not-found"`
    /// when the target tab/window no longer exists; any other output keeps the success default.
    static func interpretAppleScriptResult(
        exitStatus: Int32,
        output: String
    ) -> JumpPlatformCalls.AppleScriptResult {
        guard exitStatus == 0 else { return .failed }
        return output.trimmingCharacters(in: .whitespacesAndNewlines) == "not-found"
            ? .targetNotFound
            : .success
    }

    // MARK: - Bundle ID maps

    private func terminalBundleID(_ host: TerminalHost) -> String? {
        JumpAnchorDestination.bundleIdentifier(for: host)
    }

    private func applicationBundleID(_ host: ApplicationHost) -> String? {
        JumpAnchorDestination.bundleIdentifier(for: host)
    }

    private func escaped(_ value: String) -> String {
        value.replacingOccurrences(of: "\\", with: "\\\\")
            .replacingOccurrences(of: "\"", with: "\\\"")
    }
}

// MARK: - Platform calls

/// The injectable set of platform calls of this executor. Production uses NSWorkspace / Process / NSAppleScript; tests inject stubs.
public struct JumpPlatformCalls: Sendable {
    public enum AppleScriptResult: Sendable, Equatable {
        case success
        case targetNotFound
        case failed
    }

    public let runAppleScript: @Sendable (String) async -> AppleScriptResult
    public let activate: @Sendable (String) async -> Bool
    public let openURL: @Sendable (URL) async -> Bool
    public let runProcess: @Sendable (String, [String]) async -> Bool
    /// Atomically write a small file (`.partial` + rename). Used only by the OpenCode TUI switch command;
    /// fails by default, so tests that do not care about this path need not inject it.
    public let writeFileAtomic: @Sendable (String, Data) async -> Bool

    public init(
        runAppleScript: @escaping @Sendable (String) async -> AppleScriptResult,
        activate: @escaping @Sendable (String) async -> Bool,
        openURL: @escaping @Sendable (URL) async -> Bool,
        runProcess: @escaping @Sendable (String, [String]) async -> Bool,
        writeFileAtomic: @escaping @Sendable (String, Data) async -> Bool = { _, _ in false }
    ) {
        self.runAppleScript = runAppleScript
        self.activate = activate
        self.openURL = openURL
        self.runProcess = runProcess
        self.writeFileAtomic = writeFileAtomic
    }
}

/// Parse result of step one of an OpenCode session jump: the anchor of the terminal hosting the TUI + the landing point of the switch command.
public struct OpenCodeTUIJumpTarget: Sendable {
    public let terminal: TerminalJumpAnchor
    public let commandPath: String

    public init(terminal: TerminalJumpAnchor, commandPath: String) {
        self.terminal = terminal
        self.commandPath = commandPath
    }
}

extension JumpAnchorExecutor {
    /// Production platform calls: NSWorkspace activation / Process runs the CLI / an `osascript` subprocess runs scripts.
    ///
    /// AppleScript uses an `/usr/bin/osascript` subprocess
    /// rather than in-process `NSAppleScript`: when script compilation fails, `NSAppleScript(source:)` returns
    /// nil, which would be silently swallowed as success and mask the real failure; osascript reports faithfully via exit code + stderr.
    public static func makeProduction(
        claudeGuiSessionIdResolver: @escaping @Sendable (String) async -> String?,
        openCodeTuiResolver: @escaping @Sendable (String) async -> OpenCodeTUIJumpTarget?
    ) -> JumpAnchorExecutor {
        let calls = JumpPlatformCalls(
            runAppleScript: { source in
                let task = Process()
                task.executableURL = URL(fileURLWithPath: "/usr/bin/osascript")
                task.arguments = ["-e", source]
                let pipe = Pipe()
                task.standardOutput = pipe
                task.standardError = pipe
                do {
                    try task.run()
                } catch {
                    return .failed
                }
                let output = String(
                    data: pipe.fileHandleForReading.readDataToEndOfFile(),
                    encoding: .utf8
                ) ?? ""
                task.waitUntilExit()
                return JumpAnchorExecutor.interpretAppleScriptResult(
                    exitStatus: task.terminationStatus,
                    output: output
                )
            },
            activate: { bundleID in
                guard let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID) else {
                    return false
                }
                do {
                    try await NSWorkspace.shared.openApplication(at: url, configuration: .init())
                    return true
                } catch {
                    return false
                }
            },
            openURL: { url in
                NSWorkspace.shared.open(url)
            },
            runProcess: { executable, arguments in
                let task = Process()
                task.executableURL = URL(fileURLWithPath: executable)
                task.arguments = arguments
                let devNull = FileHandle(forWritingAtPath: "/dev/null")
                task.standardOutput = devNull ?? Pipe().fileHandleForWriting
                task.standardError = devNull ?? Pipe().fileHandleForWriting
                do {
                    try task.run()
                    task.waitUntilExit()
                    return task.terminationStatus == 0
                } catch {
                    return false
                }
            },
            writeFileAtomic: { path, data in
                let url = URL(fileURLWithPath: path)
                let partial = url.deletingLastPathComponent()
                    .appendingPathComponent(".\(url.lastPathComponent).partial")
                do {
                    try FileManager.default.createDirectory(
                        at: url.deletingLastPathComponent(),
                        withIntermediateDirectories: true
                    )
                    try data.write(to: partial)
                    try? FileManager.default.removeItem(at: url)
                    try FileManager.default.moveItem(at: partial, to: url)
                    return true
                } catch {
                    return false
                }
            }
        )
        return JumpAnchorExecutor(
            calls: calls,
            claudeGuiSessionIdResolver: claudeGuiSessionIdResolver,
            openCodeTuiResolver: openCodeTuiResolver
        )
    }
}
