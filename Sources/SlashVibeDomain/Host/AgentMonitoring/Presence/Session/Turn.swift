import Foundation

/// The complete business state of one turn in an agent session.
///
/// Main turns (parentTurnID == nil) and subagent turns (parentTurnID != nil) reuse the same type.
/// A Turn stays in AgentPresence.turns after it completes or fails; a new main-turn start replaces the old main turn,
/// but subagent turns survive independently until terminal. A subagent turn can spawn further subagent turns (nesting).
public struct Turn: Sendable, Equatable, Identifiable {
    public let id: TurnID

    /// nil = main turn; non-nil = subagent turn, pointing to the parent turn that spawned it.
    public let parentTurnID: TurnID?

    /// Which .subagent activity in the parent turn's activityLog spawned this subagent turn.
    /// nil for a main turn; non-nil for a subagent turn, providing a two-way association together with parentTurnID.
    public let spawnedByActivityID: TurnActivityID?

    public let startedAt: Date

    /// The agent process that executed this turn (design/perception.md "Zombie-turn check"):
    /// the process record carried by the turn-start observation (the relay's direct parent in the ancestry chain, pid + launch time). nil =
    /// no record (non-hook source or ancestry unavailable), and death verdicts do not apply to turns with no record.
    public let executor: AncestorProcess?

    /// Set when a persisted replay created this working turn without an executor: the value is the replay
    /// time. The turn's process is unknown until later turn/activity evidence arrives; status reports ready
    /// rather than working in that window.
    public var executorUnverifiedAt: Date?

    /// The input text that drove this turn. Main turn = the user prompt; subagent turn = the task description.
    public var taskPrompt: String?

    /// The subagent turn's type (agent_type / subagent_type, e.g. "explore"). nil for a main turn.
    public var role: String?

    public var progress: TurnProgress?
    public var todoList: TodoList?
    public var activityLog: TurnActivityLog
    public var state: TurnState

    public var sessionID: SessionID {
        id.sessionID
    }

    public var isSubagent: Bool {
        parentTurnID != nil
    }

    /// Ordered read-only projection of unresolved user-input activities.
    public var inputInbox: UserInputInbox {
        activityLog.inputInbox
    }

    public init(
        id: TurnID,
        parentTurnID: TurnID? = nil,
        spawnedByActivityID: TurnActivityID? = nil,
        startedAt: Date,
        executor: AncestorProcess? = nil,
        executorUnverifiedAt: Date? = nil,
        taskPrompt: String? = nil,
        role: String? = nil,
        progress: TurnProgress? = nil,
        todoList: TodoList? = nil,
        activityLog: TurnActivityLog? = nil,
        state: TurnState
    ) {
        precondition(
            taskPrompt?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty != true,
            "taskPrompt must be nil or contain visible text"
        )
        precondition(
            role?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty != true,
            "role must be nil or contain visible text"
        )

        // Parent and child are in the same session (a main turn's parentTurnID is nil; skip the check)
        precondition(
            parentTurnID == nil || parentTurnID?.sessionID == id.sessionID,
            "parent turn must belong to the same session"
        )

        // A spawn record implies a parent turn
        precondition(
            spawnedByActivityID == nil || parentTurnID != nil,
            "spawned subagent turn must have a parent turn"
        )

        // The spawn record is in the parent turn (for a main turn both are nil, and nil == nil passes)
        precondition(
            spawnedByActivityID?.turnID == parentTurnID,
            "spawned activity must belong to the parent turn"
        )

        // The spawn record is of subagent kind (a main turn's spawnedByActivityID is nil; skip)
        precondition(
            spawnedByActivityID == nil || spawnedByActivityID?.kind == .subagent,
            "spawned activity must be a subagent activity"
        )

        let resolvedActivityLog = activityLog ?? TurnActivityLog(turnID: id)
        precondition(
            resolvedActivityLog.turnID == id,
            "activity log must belong to this turn"
        )

        self.id = id
        self.parentTurnID = parentTurnID
        self.spawnedByActivityID = spawnedByActivityID
        self.startedAt = startedAt
        self.executor = executor
        self.executorUnverifiedAt = executorUnverifiedAt
        self.taskPrompt = taskPrompt
        self.role = role
        self.progress = progress
        self.todoList = todoList
        self.activityLog = resolvedActivityLog
        self.state = state
    }
}
