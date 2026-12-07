import SlashVibeDomain

/// How an agent connects to SlashVibe, and so how Settings › Agent connections shows it
/// (design/data-plane.md "Where an agent is registered").
enum AgentConnection: Equatable {
    /// Through its hooks. The row's switch is the user's consent to install and remove them.
    case hooks(HookIntegrationStore.Provider)

    /// By reading the agent's local records only. The row's switch starts and stops the reading and needs no consent.
    case readOnly

    /// No row. OpenCode has hooks and a plane, but the device dashboard shows none of its sessions
    /// (design/agents/opencode.md "Presentation"), so a switch would turn on something the user cannot see.
    case notShown
}

extension AgentProduct {
    /// The switch is exhaustive: an agent added to `AgentProduct` says how it connects before the settings page builds again.
    var connection: AgentConnection {
        switch self {
        case .claudeCode: .hooks(.claudeCode)
        case .codex: .hooks(.codex)
        case .openCode: .notShown
        case .grokBot: .readOnly
        }
    }
}
