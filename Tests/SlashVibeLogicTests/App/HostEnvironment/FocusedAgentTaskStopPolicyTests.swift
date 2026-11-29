import Testing
@testable import SlashVibeInfrastructure

@Suite struct FocusedAgentTaskStopPolicyTests {
    @Test func codexRequiresFocusedInput() {
        #expect(FocusedAgentTaskStopPolicy.escapePressCount(bundleIdentifier: "com.openai.codex", isTextInput: true) == 2)
        #expect(FocusedAgentTaskStopPolicy.escapePressCount(bundleIdentifier: "com.openai.codex", isTextInput: false) == nil)
    }
    @Test func claudeCodeUsesSingleEscape() {
        #expect(FocusedAgentTaskStopPolicy.escapePressCount(bundleIdentifier: "com.anthropic.claudefordesktop", isTextInput: true, contextURL: "app://localhost/epitaxy/local_test", contextTitle: "Test - Claude Code") == 1)
    }
    @Test(arguments: ["https://claude.ai/chat/test", "app://localhost/chat/test", "app://localhost/cowork/test", "app://other/epitaxy/test", "app://localhost/epitaxy/"])
    func unrelatedClaudeContextsAreExcluded(url: String) {
        #expect(FocusedAgentTaskStopPolicy.escapePressCount(bundleIdentifier: "com.anthropic.claudefordesktop", isTextInput: true, contextURL: url, contextTitle: "Test - Claude Code") == nil)
    }
    @Test func missingCodeTitleOrWrongApplicationIsExcluded() {
        #expect(FocusedAgentTaskStopPolicy.escapePressCount(bundleIdentifier: "com.anthropic.claudefordesktop", isTextInput: true, contextURL: "app://localhost/epitaxy/local_test", contextTitle: "Claude") == nil)
        #expect(FocusedAgentTaskStopPolicy.escapePressCount(bundleIdentifier: "com.google.Chrome", isTextInput: true, contextURL: "app://localhost/epitaxy/local_test", contextTitle: "Test - Claude Code") == nil)
    }
}
