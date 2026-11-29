import Foundation
import SlashVibeDomain
import Testing
@testable import SlashVibeInfrastructure

/// `ClaudeContextAnchor`: routes the jump anchor by the hook context's `bundleIdentifier`.
/// Claude Desktop (`com.anthropic.claudefordesktop`) → session deep link; everything else → terminal anchor
/// (reusing `TerminalContextAnchor`), the same routing shape as `CodexContextAnchor` by bundle id.
@Suite struct ClaudeContextAnchorTests {

    private let now = Date(timeIntervalSince1970: 1_783_000_000)

    @Test
    func claudeDesktopBundleYieldsSessionAnchor() {
        // Claude Desktop bundle → session-level anchor (sessionID = cliSessionId; the executor looks up the GUI store before fire
        // and resolves it to the GUI sessionId). cwd is no longer carried on the anchor (fire-only does not need it).
        let context = HookInvocationContext(
            bundleIdentifier: "com.anthropic.claudefordesktop",
            capturedAt: now, cwd: "/Users/me/proj",
            parentPid: nil, termProgram: nil, termSessionId: nil, tmuxPane: nil, tty: nil
        )

        let anchor = ClaudeContextAnchor.jumpAnchor(from: context, sessionID: "abc-123")

        #expect(anchor == .application(.claudeDesktopSession(sessionID: "abc-123")))
    }

    @Test(arguments: ["nilBundle", "otherBundle"])
    func nonClaudeDesktopBundleDelegatesToTerminalAnchor(scenario: String) {
        // Non-Claude-Desktop bundle id (nil / another app) → goes through terminal routing.
        let isNilBundle = scenario == "nilBundle"
        let context = HookInvocationContext(
            bundleIdentifier: isNilBundle ? nil : "com.some.other.app",
            capturedAt: now,
            cwd: isNilBundle ? "/Users/me/proj" : "/p",
            parentPid: nil,
            termProgram: isNilBundle ? "Apple_Terminal" : "iTerm.app",
            termSessionId: isNilBundle ? nil : "session-9",
            tmuxPane: nil,
            tty: isNilBundle ? "/dev/ttys004" : nil
        )

        let anchor = ClaudeContextAnchor.jumpAnchor(from: context, sessionID: "abc-123")

        let expected: JumpAnchor = isNilBundle
            ? .terminal(.appleTerminalTab(tty: "/dev/ttys004"))
            : .terminal(.iTermSession(id: "session-9"))
        #expect(anchor == expected)
    }
}
