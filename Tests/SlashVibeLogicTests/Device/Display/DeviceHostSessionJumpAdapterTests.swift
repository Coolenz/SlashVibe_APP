import Foundation
import SlashVibeDeviceProtocols
import Testing
import SlashVibeDomain
@testable import SlashVibeInfrastructure

@Suite
struct DeviceHostSessionJumpAdapterTests {
    private let anchor = JumpAnchor.application(.claudeDesktopSession(sessionID: "cli-session"))

    @Test func unresolvedClaudeSessionDoesNotOpenApplicationOrFocusOldSession() async {
        let calls = HandoffCalls()
        let adapter = DeviceHostSessionJumpAdapter(otherHosts: calls, claudeGuiSessionID: { _ in nil },
            focusClaudeSession: { id in await calls.focus(id); return true })
        await #expect(throws: JumpAnchorExecutionError.targetNotFound) { try await adapter.open(anchor) }
        #expect(await calls.events.isEmpty)
    }

    @Test func resolvedClaudeSessionWaitsForExactSessionComposer() async throws {
        let calls = HandoffCalls()
        let adapter = DeviceHostSessionJumpAdapter(otherHosts: calls, claudeGuiSessionID: { id in
            #expect(id == "cli-session")
            return "gui-session"
        }, focusClaudeSession: { id in await calls.focus(id); return true })
        try await adapter.open(anchor)
        #expect(await calls.events == ["open", "focus:gui-session"])
    }

    @Test func acceptedURLWithoutReadyComposerIsNotSuccessfulHandoff() async {
        let calls = HandoffCalls()
        let adapter = DeviceHostSessionJumpAdapter(otherHosts: calls, claudeGuiSessionID: { _ in "gui-session" },
            focusClaudeSession: { id in await calls.focus(id); return false })
        await #expect(throws: JumpAnchorExecutionError.executionFailed) { try await adapter.open(anchor) }
        #expect(await calls.events == ["open", "focus:gui-session"])
    }

    @Test func failedNavigationNeverFocusesComposer() async {
        let calls = HandoffCalls(fails: true)
        let adapter = DeviceHostSessionJumpAdapter(otherHosts: calls, claudeGuiSessionID: { _ in "gui-session" },
            focusClaudeSession: { id in await calls.focus(id); return true })
        await #expect(throws: JumpAnchorExecutionError.hostUnavailable) { try await adapter.open(anchor) }
        #expect(await calls.events == ["open"])
    }

    @Test func otherHostsKeepExistingNavigation() async throws {
        let calls = HandoffCalls()
        let adapter = DeviceHostSessionJumpAdapter(otherHosts: calls, claudeGuiSessionID: { _ in
            Issue.record("Other hosts must not resolve Claude sessions")
            return nil
        }, focusClaudeSession: { _ in
            Issue.record("Other hosts must not focus Claude")
            return false
        })
        try await adapter.open(.application(.application(.claudeDesktop)))
        #expect(await calls.events == ["open"])
    }

    @Test(arguments: [
        ("https://claude.ai/epitaxy/local_GUI", true),
        ("app://localhost/epitaxy/local_GUI", true),
        ("app://localhost.evil.example/epitaxy/local_GUI", false),
        ("https://localhost/epitaxy/local_GUI", false),
        ("https://claude.ai/epitaxy/local_other", false),
        ("https://claude.ai/chat/GUI", false),
        ("https://claude.ai/epitaxy/local_GUI/other", false),
        ("https://claude.ai.evil.example/epitaxy/local_GUI", false),
        ("http://claude.ai/epitaxy/local_GUI", false)
    ])
    func composerMustBelongToExactCodeSession(_ value: (String, Bool)) throws {
        let url = try #require(URL(string: value.0))
        #expect(ClaudeDesktopSessionFocus.matchesSession(contextURL: url, guiSessionID: "GUI") == value.1)
        #expect(ClaudeDesktopSessionFocus.matchesSession(contextURL: url, guiSessionID: "local_GUI") == value.1)
    }

    @Test(arguments: [
        ("AXTextArea", true, true, true),
        ("AXTextArea", false, true, false),
        ("AXTextArea", true, false, false),
        ("AXTextField", true, true, false),
        ("AXStaticText", true, true, false)
    ])
    func focusedComposerMustBeAnEnabledEditableTextArea(_ value: (String, Bool, Bool, Bool)) throws {
        let url = try #require(URL(string: "app://localhost/epitaxy/local_GUI"))
        #expect(ClaudeDesktopSessionFocus.acceptsComposer(role: value.0, enabled: value.1,
            valueSettable: value.2, contextURL: url, guiSessionID: "GUI") == value.3)
        #expect(!ClaudeDesktopSessionFocus.acceptsComposer(role: value.0, enabled: value.1,
            valueSettable: value.2, contextURL: url, guiSessionID: "other"))
    }
}

actor HandoffCalls: JumpAnchorExecutionPort {
    let fails: Bool
    var events: [String] = []
    init(fails: Bool = false) { self.fails = fails }
    func open(_ anchor: JumpAnchor) async throws(JumpAnchorExecutionError) {
        events.append("open")
        if fails { throw .hostUnavailable }
    }
    func focus(_ sessionID: String) { events.append("focus:\(sessionID)") }
}
