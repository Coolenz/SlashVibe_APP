import Foundation
import SlashVibeDomain

/// A consolidated projection the Island exposes (the View reads only this struct).
/// Local interaction state such as hover/expand does not enter this struct, to avoid triggering a full presence reprojection for highlighting.
/// Unified list: all sessions sorted by recency, with no cap and no dwell filter.
struct AgentIslandUIState: Equatable {
    var cards: [IslandCard]
    var actionError: String?

    static let empty = AgentIslandUIState(
        cards: [],
        actionError: nil
    )
}

enum AgentIslandSurface: Equatable {
    case idle
    case peek
}

/// One structural presentation commit for the Island.
///
/// Business projection, Peek visibility, and accordion selection must change
/// together so motion never observes an intermediate surface.
struct AgentIslandPresentationState: Equatable {
    var uiState: AgentIslandUIState
    var isPeekOpen: Bool
    var expandedCardID: IslandCardID?

    var surface: AgentIslandSurface {
        isPeekOpen ? .peek : .idle
    }

    static let empty = AgentIslandPresentationState(
        uiState: .empty,
        isPeekOpen: false,
        expandedCardID: nil
    )
}

enum IslandCardID: Hashable, Sendable {
    case answer(UserInputID)
    case session(SessionID)
}

/// Jump control target type: the button always holds its place, and is unavailable when there is no anchor.
enum IslandJumpDestination: Equatable {
    case terminal
    case application
    case unavailable
}

struct IslandCard: Equatable, Identifiable {
    let id: IslandCardID
    let sessionID: SessionID
    let product: AgentProduct
    let status: PresenceStatus
    let taskPrompt: String?
    let body: IslandCardBody
    let toolCount: Int
    let subagentCount: Int
    let tools: [IslandToolRow]
    let subagents: [IslandSubagentRow]
    let todoList: IslandTodoList?
    let jumpAnchor: JumpAnchor?
    /// Session title (live value from the listing stream, same rule for both providers); display always goes through `displayTitle`.
    let title: String?
    /// Current working directory (updated with descriptor observations).
    let workingDirectory: String?
    /// Start of this Working turn; only Working cards have a value, and the live duration is shown on the right of the path row.
    let workStartedAt: Date?
    /// The agent's latest user-visible narration of the current turn (TurnProgress.text); the agent row of the
    /// collapsed summary prefers it, falling back to the tools/subs chips when absent.
    let turnProgressText: String?
    /// Account-level subscription quota (non-nil when the provider has a host-side quota pipeline and a current observation);
    /// the 5H/7D balance is shown at the end of the card header path row. var + default value: injected uniformly by the projection after the card is built;
    /// the build paths (7 body variants) do not thread it through one by one.
    var accountQuota: IslandAccountQuota? = nil
    /// Session approval policy tier (observed from codex turn_context per turn / each claude hook event carrying
    /// permission_mode).
    /// var + default value: same injection point as accountQuota; the UI shows a badge only for non-default tiers.
    var approvalMode: ApprovalMode = .unknown
    /// Has an unread completion (`IslandUnreadTracker` debug synthesis: turn completion establishes ×
    /// read clears × jump clears immediately). var + default value: same injection point as accountQuota;
    /// an unread dot is shown at the end of the title row.
    var hasUnread: Bool = false

    /// Card header approval tier badge text; askAlways/unknown are the default expectation and are not shown.
    var approvalBadgeText: String? {
        switch approvalMode {
        case .autoAll: return AppCopy.islandModeAuto
        case .autoWithExceptions: return AppCopy.islandModeAutoAsk
        case .askAlways, .unknown: return nil
        }
    }

    var providerLabel: String {
        switch product {
        case .codex: return "Codex"
        case .claudeCode: return "Claude"
        case .openCode: return "OpenCode"
        case .grokBot: return "Grok"
        }
    }

    var jumpDestination: IslandJumpDestination {
        switch jumpAnchor {
        case .terminal: return .terminal
        case .application: return .application
        case nil: return .unavailable
        }
    }

    /// Display title (always non-empty): shown whenever the provider listing title (live value, design/read-layer.md "Title Rules") is non-empty
    /// — even a short title is the provider's authoritative value; when empty, falls back in order to the project directory name →
    /// provider name. It does not include the current task — the task goes separately through the collapsed summary / expanded detail, and the title row and
    /// summary do not depend on each other.
    ///
    /// Always non-empty = the title row is always present and the two header rows of the card keep a stable height: arriving metadata such as title/directory only swaps text
    /// and never changes the card's natural height.
    var displayTitle: String {
        if let title, !title.isEmpty { return title }
        if let directory = workingDirectory.map(IslandPathFormatting.directoryName),
           !directory.isEmpty {
            return directory
        }
        return providerLabel
    }

    /// Eyebrow row path: shows only the last directory segment (a home directory shows its directory name), so a long path does not crowd the status slot.
    var displayDirectory: String? {
        guard let workingDirectory, !workingDirectory.isEmpty else { return nil }
        return IslandPathFormatting.directoryName(workingDirectory)
    }
}

enum IslandCardBody: Equatable {
    case approval(IslandApprovalBody)
    case planApproval(IslandPlanApprovalBody)
    case answer(IslandAnswerBody)
    case userAction(IslandUserActionBody)
    case working
    case ready
    case completed(reply: String)
    case failed(error: String)
    case aborted
}

/// Card projection of the account-level subscription quota (session card header row). Values are **remaining** percentages (100 − used),
/// on the same basis as the hardware token widget reading; the window structure varies with source and plan (Claude statusLine
/// has fixed 5h/7d dual windows; the primary/secondary durations of the Codex app-server are determined by the subscription, and a monthly
/// plan was observed to have a single 43200-minute window). No data (signed out / unavailable) = nil, and the card header row does not appear.
struct IslandAccountQuota: Equatable, Sendable {
    /// Remaining percentage of the primary window (0…100).
    let primaryRemainingPercent: Double
    /// Primary window duration (minutes); nil = not provided by the source.
    let primaryWindowMinutes: Int?
    /// Remaining percentage of the secondary window (0…100); nil = the server did not provide this window.
    let secondaryRemainingPercent: Double?
    /// Secondary window duration (minutes); nil = not provided by the source or no such window.
    let secondaryWindowMinutes: Int?
    /// Reset time of the primary window; nil = no countdown shown.
    let primaryResetsAt: Date?
}

/// Approval details of one card: all parallel approvals of the same session are collected in this card
/// (each session has only one card; the approve buttons and details are all inside the card,
/// and approve all is session-level).
struct IslandApprovalBody: Equatable {
    /// All pending approvals, in request arrival order (sourceOnly and writeBack coexist).
    let items: [IslandApprovalItem]
    /// Number of approvals of this session that can be written back (have an Approve/Deny channel); when ≥ 2, the card shows
    /// a session-level Approve All bar.
    let approveAllCount: Int
}

struct IslandApprovalItem: Equatable, Identifiable {
    let request: ApprovalRequest
    let canWriteBack: Bool

    var id: UserInputID { request.id }
}

/// Plan approval details of one card: multiple parallel plan approvals of the same session are collected in this card.
/// Key differences from `IslandApprovalBody`:
/// - No Approve All (different responses cannot be safely folded into a batch).
/// - Claude `.writeBack` shows multiple response actions in the adapter's declared order and wording;
///   Codex `.sourceOnly` shows no guessed options, only the hint "handle in the corresponding agent".
struct IslandPlanApprovalBody: Equatable {
    /// All pending plan approvals, in request arrival order.
    let items: [IslandPlanApprovalItem]
}

struct IslandPlanApprovalItem: Equatable, Identifiable {
    let request: PlanApprovalRequest
    let canWriteBack: Bool

    var id: UserInputID { request.id }
}

/// Details of one card's external-handling reminder (userAction): requests such as an MCP form jumping to the main window / verifying in the original app,
/// where "the main action is completed elsewhere". The island only carries the reminder (server attribution + explanation + destination)
/// and the card header jump, and does not render the main action; with dismissOnly, a single button submits the cancel write-back.
struct IslandUserActionBody: Equatable {
    /// All pending userActions, in request arrival order.
    let items: [IslandUserActionItem]
}

struct IslandUserActionItem: Equatable, Identifiable {
    let request: UserActionRequest
    /// capability == .dismissOnly: a cancel write-back can be submitted (decline/cancel).
    let canDismiss: Bool

    var id: UserInputID { request.id }
}

struct IslandAnswerBody: Equatable {
    let request: QuestionRequest
    let canWriteBack: Bool
    /// Async question by answered state (when partly answered, answered questions collapse into small gray rows and only the pending inputs are shown).
    var answeredQuestions: [QuestionID: String] = [:]
}

/// One row of the expanded detail TOOLS area: one running tool, possibly awaiting a user decision.
/// The row carries the approval directly:
/// - `pendingApproval != nil` → orange dot, inline Approve/Deny (writeBack) or
///   "Handle in the agent host" hint (sourceOnly);
/// - `pendingApproval == nil` → cyan dot, purely running, no inline action.
/// An approval with no matching tool (unbound) is presented as a standalone row: no tool identity,
/// and the row id uses the approval requestKey (unique within the same turn).
struct IslandToolRow: Equatable, Identifiable {
    /// Stable row identity: real tool row = tool activityKey; standalone approval row = approval requestKey.
    let id: String
    let name: String
    let summary: String?
    /// The approval this row is awaiting a user decision on; nil = purely running (or approved and running).
    let pendingApproval: IslandApprovalItem?
}

struct IslandSubagentRow: Equatable, Identifiable {
    let id: TurnID
    let label: String
    let detail: String
}

/// UI projection of the current turn's task list (snapshot, three states per item).
struct IslandTodoList: Equatable {
    let summary: String?
    let items: [IslandTodoItem]
    let completedCount: Int

    var currentItem: IslandTodoItem? {
        items.first { $0.status == .inProgress } ?? items.first { $0.status == .pending }
    }
}

struct IslandTodoItem: Equatable, Identifiable {
    /// Positional order (provider list items have no native ID).
    let id: Int
    let content: String
    let status: TodoItemStatus
}
