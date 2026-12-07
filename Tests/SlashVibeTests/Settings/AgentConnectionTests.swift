import SlashVibeDomain
import Testing
@testable import SlashVibeApp

/// The agent lists the user sees are explicit mappings over `AgentProduct` (design/data-plane.md "Where an agent is registered").
@Suite struct AgentConnectionTests {

    @Test
    func settingsRowsFollowTheAgentChapters() {
        // Claude Code and Codex connect through hooks, Grok Bot is read-only, and OpenCode has no row because the device
        // dashboard shows none of its sessions (design/agents/opencode.md "Presentation").
        #expect(AgentProduct.allCases.map(\.connection)
            == [.hooks(.claudeCode), .hooks(.codex), .notShown, .readOnly])
    }

    @Test
    func homePromptConnectsTheAgentsItsCopyNames() {
        // The prompt's copy names Claude Code and Codex (`AgentConsentBanner`); OpenCode is turned on only from settings.
        #expect(HookIntegrationStore.Provider.allCases.filter(\.connectedByPrompt) == [.claudeCode, .codex])
    }
}
