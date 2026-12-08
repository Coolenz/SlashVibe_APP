import Foundation
import SlashVibeDomain

public enum BoardState: String, Sendable, Equatable, Hashable, Codable {
    case idle = "IDLE"
    case run = "RUN"
    case check = "CHECK"
    case input = "INPUT"
    case approve = "APPROVE"
    case error = "ERROR"

    public var priority: Int {
        switch self {
        case .error: 6
        case .approve: 5
        case .input: 4
        case .run: 3
        case .idle: 2
        case .check: 1
        }
    }
}

public enum TaskCardInteractionKind: String, Sendable, Equatable, Codable {
    case waiting
    case approval
    case hostHandoff
}

public enum TaskCardInteractionOptionKind: String, Sendable, Equatable, Codable {
    case normal
    case other
    case navigationBack
}

public struct TaskCardInteractionOptionSnapshot: Sendable, Equatable, Codable, Identifiable {
    public var id: UInt64
    public var label: String
    public var kind: TaskCardInteractionOptionKind

    public init(id: UInt64, label: String, kind: TaskCardInteractionOptionKind) {
        self.id = id
        self.label = label
        self.kind = kind
    }
}

public struct TaskCardInteractionSnapshot: Sendable, Equatable, Codable {
    public var kind: TaskCardInteractionKind
    public var waitingID: UInt64
    public var question: String
    public var options: [TaskCardInteractionOptionSnapshot]
    /// Question type, swipe-right meaning and draft of an answerable surface; field 8 is not sent when `.waiting` is omitted.
    public var waiting: TaskCardWaitingPresentation?

    public init(
        kind: TaskCardInteractionKind,
        waitingID: UInt64,
        question: String,
        options: [TaskCardInteractionOptionSnapshot],
        waiting: TaskCardWaitingPresentation? = nil
    ) {
        self.kind = kind
        self.waitingID = waitingID
        self.question = question
        self.options = options
        self.waiting = waiting
    }
}

public enum TaskCardInteractionIdentifiers {
    public static func taskID(for cardID: String) -> UInt64 {
        var hash: UInt64 = 14_695_981_039_346_656_037
        for byte in cardID.utf8 {
            hash ^= UInt64(byte)
            hash = hash &* 1_099_511_628_211
        }
        return hash == 0 ? 1 : hash
    }

    public static func waitingID(taskID: String, requestID: String, question: String) -> UInt64 {
        stableHash(["waiting", taskID, requestID, question])
    }

    public static func optionID(waitingID: UInt64, index: Int, label: String) -> UInt64 {
        stableHash(["option", String(waitingID), String(index), label])
    }

    public static func optionID(waitingID: UInt64, optionKey: String) -> UInt64 {
        stableHash(["option", String(waitingID), optionKey])
    }

    public static func navigationOptionID(waitingID: UInt64, action: String) -> UInt64 {
        stableHash(["navigation", String(waitingID), action])
    }

    private static func stableHash(_ components: [String]) -> UInt64 {
        var hash: UInt64 = 14_695_981_039_346_656_037
        for component in components {
            for byte in component.utf8 {
                hash ^= UInt64(byte)
                hash = hash &* 1_099_511_628_211
            }
            hash ^= 0x1F
            hash = hash &* 1_099_511_628_211
        }
        return hash == 0 ? 1 : hash
    }
}

public struct TaskCardSnapshot: Sendable, Equatable, Codable, Identifiable {
    public let id: String
    public var providerCode: ScreenTaskProviderCode
    // Host session identity for Settings. The firmware receives only the provider code.
    public private(set) var agentProduct: AgentProduct?
    public var title: String
    public var boardState: BoardState
    public var progressText: String
    public var promptText: String
    public var replyText: String
    public var interaction: TaskCardInteractionSnapshot?
    public var elapsedSeconds: Int
    public var isSelected: Bool

    private enum CodingKeys: String, CodingKey {
        case id, title, boardState, progressText, promptText, replyText, interaction, elapsedSeconds, isSelected
        case providerCode = "provider"
    }

    public init(
        id: String,
        providerCode: ScreenTaskProviderCode,
        title: String,
        boardState: BoardState,
        progressText: String,
        promptText: String = "",
        replyText: String = "",
        interaction: TaskCardInteractionSnapshot? = nil,
        elapsedSeconds: Int = 0,
        isSelected: Bool = false,
        agentProduct: AgentProduct? = nil
    ) {
        self.id = id
        self.providerCode = providerCode
        self.agentProduct = agentProduct
        self.title = title
        self.boardState = boardState
        self.progressText = progressText
        self.promptText = promptText
        self.replyText = replyText
        self.interaction = interaction
        self.elapsedSeconds = elapsedSeconds
        self.isSelected = isSelected
    }
}

public struct TaskBoardSnapshot: Sendable, Equatable, Codable {
    public var cards: [TaskCardSnapshot]
    public var hiddenCount: Int
    public var selectedCardID: String?
    public var isGlobalBrowseMode: Bool
    public var tokenMetrics: TokenMetricsSnapshot?
    public var generatedAt: Date

    public init(
        cards: [TaskCardSnapshot] = [],
        hiddenCount: Int = 0,
        selectedCardID: String? = nil,
        isGlobalBrowseMode: Bool = false,
        tokenMetrics: TokenMetricsSnapshot? = nil,
        generatedAt: Date = Date()
    ) {
        self.cards = cards
        self.hiddenCount = hiddenCount
        self.selectedCardID = selectedCardID
        self.isGlobalBrowseMode = isGlobalBrowseMode
        self.tokenMetrics = tokenMetrics
        self.generatedAt = generatedAt
    }

    /// Provider codes accepted by the bundled macOS Screen renderer. See
    /// docs/modules/Device/links/SV-cdc-display-downlink.md, “Snapshot downlink and acknowledgement”.
    /// Remove the Grok Bot rewrite once the bundled renderer accepts `.grokBot` (Screen firmware 0.3.193 and later).
    public func usingBundledRendererTaskProviderCodes() -> Self {
        var board = self
        for index in cards.indices where cards[index].providerCode == .grokBot {
            board.cards[index].providerCode = .geminiCLI
        }
        return board
    }
}
