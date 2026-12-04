import Foundation

/// The Presence aggregate root of one agent session in the Island.
///
/// The main turn and all active subagent turns live together in the turns map, distinguished by Turn.parentTurnID.
/// status and inputInbox are always derived from the current main turn and not stored separately.
public struct AgentPresence: Sendable, Equatable, Identifiable {
    public static let maximumPromptHistoryEntries = 5

    public var session: SessionDescriptor
    public var turns: [TurnID: Turn]
    public private(set) var promptHistory: [SessionPromptEntry]
    public var jumpAnchor: JumpAnchor?

    /// The session's approval policy tier (the latest policy snapshot; `.unknown` when unknown).
    public var approvalMode: ApprovalMode

    /// Escalation-approval arbiter (codex `approvals_reviewer`; always `.unknown` for claude).
    public var approvalsReviewer: ApprovalsReviewer

    /// The raw policy string before normalization (for diagnostic display; nil when not observed).
    public var rawApprovalPolicy: RawApprovalPolicy?

    /// Session surface (whether the user interacts with this session in the GUI desktop app or the terminal; `.unknown` when undetermined).
    /// Determined once when rollout discovery registers; consumed by hook lane yielding and jump-anchor derivation.
    public var surface: SessionSurface

    /// This session's escalation approvals are decided by an automatic process (codex `never` or reviewer = `auto_review`).
    /// A blocking hook card on such a session would hang the automatic process;
    /// hook lane yield decisions, notification noise reduction and verification monitoring consume this predicate, and it is not stored.
    public var approvalsAutoDecided: Bool {
        approvalMode == .autoAll || approvalsReviewer == .autoReview
    }

    public var id: SessionID {
        session.id
    }

    /// The current main turn (the one with parentTurnID == nil, at most 1).
    public var currentMainTurn: Turn? {
        turns.values.first { $0.parentTurnID == nil }
    }

    /// Subagent turns still running (state == .working).
    public var activeSubagentTurns: [TurnID: Turn] {
        turns.filter { $0.value.isSubagent && $0.value.state.isTerminal == false }
    }

    public var inputInbox: UserInputInbox {
        currentMainTurn?.inputInbox ?? UserInputInbox()
    }

    public var status: PresenceStatus {
        PresenceStatus(turn: currentMainTurn)
    }

    /// Latest activity time — the max activity/completion time across all turns.
    /// Used for UI ordering and persistence trimming; nil when there is no turn evidence.
    public var lastActivityAt: Date? {
        turns.values.map { turn -> Date in
            switch turn.state {
            case .working(let last): return last
            case .completed(let c): return c.endedAt
            case .failed(let c): return c.endedAt
            case .aborted(let c): return c.endedAt
            }
        }.max()
    }

    public init(
        session: SessionDescriptor,
        turns: [TurnID: Turn] = [:],
        promptHistory: [SessionPromptEntry] = [],
        jumpAnchor: JumpAnchor? = nil,
        approvalMode: ApprovalMode = .unknown,
        approvalsReviewer: ApprovalsReviewer = .unknown,
        rawApprovalPolicy: RawApprovalPolicy? = nil,
        surface: SessionSurface = .unknown
    ) {
        for (turnID, turn) in turns {
            precondition(
                turn.id == turnID,
                "turn key must match turn id"
            )
            precondition(
                turn.sessionID == session.id,
                "turn and presence must belong to the same session"
            )
        }

        // At most 1 main turn
        let mainTurnCount = turns.values.filter { $0.parentTurnID == nil }.count
        precondition(
            mainTurnCount <= 1,
            "at most one main turn per session"
        )
        precondition(
            promptHistory.count <= Self.maximumPromptHistoryEntries,
            "prompt history exceeds the product capacity"
        )
        precondition(
            Set(promptHistory.map(\.turnID)).count == promptHistory.count,
            "prompt history cannot contain duplicate turns"
        )
        precondition(
            promptHistory.allSatisfy { $0.turnID.sessionID == session.id },
            "prompt history must belong to the same session"
        )
        precondition(
            zip(promptHistory, promptHistory.dropFirst()).allSatisfy {
                $0.0.occurredAt <= $0.1.occurredAt
            },
            "prompt history must be ordered oldest to newest"
        )

        self.session = session
        self.turns = turns
        self.promptHistory = promptHistory
        self.jumpAnchor = jumpAnchor
        self.approvalMode = approvalMode
        self.approvalsReviewer = approvalsReviewer
        self.rawApprovalPolicy = rawApprovalPolicy
        self.surface = surface
    }

    /// Replace the corresponding entry in the turns map with the updated turn.
    public func replacingTurn(_ turn: Turn) -> AgentPresence {
        var next = self
        next.turns[turn.id] = turn
        return next
    }

    /// Record the main-turn prompt; a late fill-in for the same Turn is updated in place and does not create duplicate history.
    public func recordingMainPrompt(
        turnID: TurnID,
        text: String,
        occurredAt: Date
    ) -> AgentPresence {
        precondition(turnID.sessionID == session.id, "prompt turn must belong to the session")
        let normalized = text.trimmingCharacters(in: .whitespacesAndNewlines)
        precondition(!normalized.isEmpty, "prompt history cannot contain empty text")

        var next = self
        if let index = next.promptHistory.firstIndex(where: { $0.turnID == turnID }) {
            next.promptHistory[index] = SessionPromptEntry(
                turnID: turnID,
                text: normalized,
                occurredAt: min(next.promptHistory[index].occurredAt, occurredAt)
            )
            return next
        }

        let entry = SessionPromptEntry(turnID: turnID, text: normalized, occurredAt: occurredAt)
        let insertion = next.promptHistory.firstIndex { $0.occurredAt > occurredAt }
            ?? next.promptHistory.endIndex
        next.promptHistory.insert(entry, at: insertion)
        if next.promptHistory.count > Self.maximumPromptHistoryEntries {
            next.promptHistory.removeFirst(
                next.promptHistory.count - Self.maximumPromptHistoryEntries
            )
        }
        return next
    }
}
