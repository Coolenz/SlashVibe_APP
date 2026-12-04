import Foundation
import SlashVibeDeviceProtocols
import SlashVibeDomain
@testable import SlashVibeInfrastructure
import Testing

/// Regression: platform script generation and error mapping of `JumpAnchorExecutor`.
///
/// Key regression: a Terminal.app tab has no `select` command (-1708); precise selection must use
/// `set selected tab of w to t` + `set index of matchedWindow to 1`; `select t` fails on a tab (-1708)
/// and must never be generated.
@Suite struct JumpAnchorExecutorTests {

    // MARK: - Terminal.app precise jump

    @Test
    func appleTerminalTabUsesSelectedTabNotSelectCommand() async {
        let capture = ScriptCapture()
        let executor = makeExecutor(capture: capture)

        await #expect(throws: Never.self) {
            try await executor.open(.terminal(.appleTerminalTab(tty: "/dev/ttys004")))
        }

        let script = capture.scripts.first ?? ""
        #expect(script.contains("set selected tab of w to t"))
        #expect(script.contains("set index of matchedWindow to 1"))
        #expect(script.contains("return \"not-found\""))
        #expect(!script.contains("select t"))
        #expect(script.contains("/dev/ttys004"))
    }

    // MARK: - osascript result mapping

    /// The selection scripts print `"not-found"` when no target exists; the production mapping must not
    /// turn that silent success into `.success` (and a non-zero exit is still a failure).
    @Test
    func appleScriptOutputDistinguishesMissingTargetFromSuccess() {
        #expect(
            JumpAnchorExecutor.interpretAppleScriptResult(exitStatus: 0, output: "not-found\n")
                == .targetNotFound
        )
        #expect(
            JumpAnchorExecutor.interpretAppleScriptResult(exitStatus: 0, output: "ok\n")
                == .success
        )
        #expect(
            JumpAnchorExecutor.interpretAppleScriptResult(exitStatus: 0, output: "")
                == .success
        )
        #expect(
            JumpAnchorExecutor.interpretAppleScriptResult(exitStatus: 1, output: "not-found")
                == .failed
        )
    }

    @Test
    func appleTerminalTabScriptFailureThrowsExecutionFailed() async {
        let executor = JumpAnchorExecutor(calls: JumpPlatformCalls(
            runAppleScript: { _ in .failed },
            activate: { _ in true },
            openURL: { _ in true },
            runProcess: { _, _ in true }
        ), claudeGuiSessionIdResolver: { _ in nil }, openCodeTuiResolver: { _ in nil })

        await #expect(throws: JumpAnchorExecutionError.executionFailed) {
            try await executor.open(.terminal(.appleTerminalTab(tty: "/dev/ttys004")))
        }
    }

    // MARK: - iTerm precise jump

    @Test
    func iTermSessionByTtyActivatesFirstThenMatchesTty() async {
        let capture = ScriptCapture()
        let executor = makeExecutor(capture: capture)

        await #expect(throws: Never.self) {
            try await executor.open(.terminal(.iTermSessionByTty(tty: "/dev/ttys007")))
        }

        let script = capture.scripts.first ?? ""
        // Only an iTerm session supports `select t`; the script must activate first and then match by tty.
        let activateIndex = script.range(of: "activate")?.lowerBound
        let ttyIndex = script.range(of: "tty of current session of t")?.lowerBound
        #expect(activateIndex != nil)
        #expect(ttyIndex != nil)
        #expect(activateIndex! < ttyIndex!)
        #expect(script.contains("/dev/ttys007"))
    }

    // MARK: - Grok Bot

    @Test
    func grokBotOpensDeepLinkThenActivatesApp() async {
        let activated = ActivatedCapture()
        let opened = ActivatedCapture()
        let executor = JumpAnchorExecutor(calls: JumpPlatformCalls(
            runAppleScript: { _ in .success },
            activate: { activated.append($0); return true },
            openURL: { opened.append($0.absoluteString); return true },
            runProcess: { _, _ in true }
        ), claudeGuiSessionIdResolver: { _ in nil }, openCodeTuiResolver: { _ in nil })

        await #expect(throws: Never.self) {
            try await executor.open(.application(.grokBot(id: "bot-1")))
        }

        #expect(opened.bundles == ["grokbot://app/v1/agent?id=bot-1"])
        #expect(activated.bundles == ["com.anysphere.sand"])
    }

    enum HostFailure: Sendable, CaseIterable {
        /// The Grok Bot deep link cannot be opened.
        case grokDeepLink
        /// The Claude session id resolves but fire fails.
        case claudeResolvedFire
        /// The Claude session id fails to resolve and activating the app fails too.
        case claudeFallbackActivate
    }

    /// A platform action failure always reports hostUnavailable (no silent downgrade).
    @Test(arguments: HostFailure.allCases)
    func hostOperationFailureThrowsHostUnavailable(failure: HostFailure) async {
        let executor: JumpAnchorExecutor
        let anchor: JumpAnchor
        switch failure {
        case .grokDeepLink:
            executor = JumpAnchorExecutor(calls: JumpPlatformCalls(
                runAppleScript: { _ in .success },
                activate: { _ in true },
                openURL: { _ in false },
                runProcess: { _, _ in true }
            ), claudeGuiSessionIdResolver: { _ in nil }, openCodeTuiResolver: { _ in nil })
            anchor = .application(.grokBot(id: "bot-1"))
        case .claudeResolvedFire:
            executor = JumpAnchorExecutor(calls: JumpPlatformCalls(
                runAppleScript: { _ in .success },
                activate: { _ in true },
                openURL: { _ in false },
                runProcess: { _, _ in true }
            ), claudeGuiSessionIdResolver: { _ in "gui-uuid" }, openCodeTuiResolver: { _ in nil })
            anchor = .application(.claudeDesktopSession(sessionID: "abc-123"))
        case .claudeFallbackActivate:
            executor = JumpAnchorExecutor(calls: JumpPlatformCalls(
                runAppleScript: { _ in .success },
                activate: { _ in false },
                openURL: { _ in true },
                runProcess: { _, _ in true }
            ), claudeGuiSessionIdResolver: { _ in nil }, openCodeTuiResolver: { _ in nil })
            anchor = .application(.claudeDesktopSession(sessionID: "abc-123"))
        }

        await #expect(throws: JumpAnchorExecutionError.hostUnavailable) {
            try await executor.open(anchor)
        }
    }

    // MARK: - Coarse-grained host activation

    @Test
    func coarseTerminalHostActivatesBundle() async {
        let activated = ActivatedCapture()
        let executor = JumpAnchorExecutor(calls: JumpPlatformCalls(
            runAppleScript: { _ in .success },
            activate: { activated.append($0); return true },
            openURL: { _ in true },
            runProcess: { _, _ in true }
        ), claudeGuiSessionIdResolver: { _ in nil }, openCodeTuiResolver: { _ in nil })

        await #expect(throws: Never.self) {
            try await executor.open(.terminal(.application(.appleTerminal)))
        }
        #expect(activated.bundles == ["com.apple.Terminal"])
    }

    // MARK: - GUI deep link

    @Test
    func codexThreadOpensDeepLinkURL() async {
        let opened = OpenedCapture()
        let executor = JumpAnchorExecutor(calls: JumpPlatformCalls(
            runAppleScript: { _ in .success },
            activate: { _ in true },
            openURL: { opened.append($0); return true },
            runProcess: { _, _ in true }
        ), claudeGuiSessionIdResolver: { _ in nil }, openCodeTuiResolver: { _ in nil })

        await #expect(throws: Never.self) {
            try await executor.open(.application(.codexThread(id: "019fb7bf-5b5b")))
        }
        #expect(opened.urls.map(\.absoluteString) == ["codex://threads/019fb7bf-5b5b"])
    }

    // MARK: - Claude Desktop session deep link (fire-only, cliSessionId → GUI sessionId resolution)

    @Test
    func claudeDesktopSessionFiresResolvedGuiSessionID() async {
        // The resolver resolves cliSessionId to a GUI sessionId (strip local_) → fire that id;
        // no longer raises (no AppleScript call). Only a GUI sessionId hits importCliSession dedup.
        let scripts = ScriptCapture()
        let opened = OpenedCapture()
        let executor = JumpAnchorExecutor(
            calls: JumpPlatformCalls(
                runAppleScript: { source in scripts.append(source); return .success },
                activate: { _ in true },
                openURL: { opened.append($0); return true },
                runProcess: { _, _ in true }
            ),
            claudeGuiSessionIdResolver: { _ in "4634a63e-4c1b-478a-8124-f01628748dad" },
            openCodeTuiResolver: { _ in nil }
        )

        await #expect(throws: Never.self) {
            try await executor.open(.application(.claudeDesktopSession(sessionID: "538a40a7-91a3-417a-9520-9c73070437b1")))
        }

        #expect(scripts.scripts.isEmpty)
        #expect(opened.urls.map(\.absoluteString) == ["claude://resume?session=4634a63e-4c1b-478a-8124-f01628748dad"])
    }

    @Test
    func claudeDesktopSessionFallsBackToActivateWhenUnresolved() async {
        // The resolver returns nil (store unavailable / entry missing) → degrade to activating the app, no fire
        // (firing with cliSessionId would trigger import to create a duplicate; forbidden).
        let opened = OpenedCapture()
        let activated = ActivatedCapture()
        let executor = JumpAnchorExecutor(
            calls: JumpPlatformCalls(
                runAppleScript: { _ in .success },
                activate: { activated.append($0); return true },
                openURL: { opened.append($0); return true },
                runProcess: { _, _ in true }
            ),
            claudeGuiSessionIdResolver: { _ in nil },
            openCodeTuiResolver: { _ in nil }
        )

        await #expect(throws: Never.self) {
            try await executor.open(.application(.claudeDesktopSession(sessionID: "abc-123")))
        }

        #expect(opened.urls.isEmpty)
        #expect(activated.bundles == ["com.anthropic.claudefordesktop"])
    }

    // MARK: - Helpers

    private func makeExecutor(capture: ScriptCapture) -> JumpAnchorExecutor {
        JumpAnchorExecutor(
            calls: JumpPlatformCalls(
                runAppleScript: { source in
                    capture.append(source)
                    return .success
                },
                activate: { _ in true },
                openURL: { _ in true },
                runProcess: { _, _ in true }
            ),
            claudeGuiSessionIdResolver: { _ in nil },
            openCodeTuiResolver: { _ in nil }
        )
    }
}

// MARK: - Capture helpers

private final class ScriptCapture: @unchecked Sendable {
    private let lock = NSLock()
    private var stored: [String] = []

    var scripts: [String] {
        lock.lock()
        defer { lock.unlock() }
        return stored
    }

    func append(_ script: String) {
        lock.lock()
        stored.append(script)
        lock.unlock()
    }
}

private final class ActivatedCapture: @unchecked Sendable {
    private let lock = NSLock()
    private var stored: [String] = []

    var bundles: [String] {
        lock.lock()
        defer { lock.unlock() }
        return stored
    }

    func append(_ bundleID: String) {
        lock.lock()
        stored.append(bundleID)
        lock.unlock()
    }
}

private final class OpenedCapture: @unchecked Sendable {
    private let lock = NSLock()
    private var stored: [URL] = []

    var urls: [URL] {
        lock.lock()
        defer { lock.unlock() }
        return stored
    }

    func append(_ url: URL) {
        lock.lock()
        stored.append(url)
        lock.unlock()
    }
}
