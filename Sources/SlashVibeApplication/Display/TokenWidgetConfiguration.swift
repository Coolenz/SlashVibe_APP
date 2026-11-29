import SlashVibeDomain

public enum TokenWidgetProvider: String, Sendable, CaseIterable {
    case codex
    case claude

    public var agentProvider: AgentProvider {
        switch self {
        case .codex: .codexApp
        case .claude: .claudeCode
        }
    }

    public var usageProviderKey: String { rawValue }
}

public enum TokenWidgetUsageKind: Sendable {
    case account
    case api
}

public struct TokenWidgetSlot: Sendable, Equatable {
    public var provider: TokenWidgetProvider
    public var usageKind: TokenWidgetUsageKind

    public init(
        provider: TokenWidgetProvider,
        usageKind: TokenWidgetUsageKind
    ) {
        self.provider = provider
        self.usageKind = usageKind
    }
}

public struct TokenWidgetConfiguration: Sendable, Equatable {
    public var first: TokenWidgetSlot
    public var second: TokenWidgetSlot

    public init(
        first: TokenWidgetSlot,
        second: TokenWidgetSlot
    ) {
        self.first = first
        self.second = second
    }

    public var slots: [TokenWidgetSlot] { [first, second] }
}
