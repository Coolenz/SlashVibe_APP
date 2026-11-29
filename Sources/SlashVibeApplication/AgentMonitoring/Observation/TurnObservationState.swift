import SlashVibeDomain

/// Runtime reconciliation record Application keeps for the current Turn.
///
/// Business content still exists only in the Turn; this only records content-selection priority, plus the results stashed to handle
/// out-of-order observations and the completion-notification suppression state.
/// The whole value should be discarded when the next Turn is created.
public struct TurnObservationState: Sendable, Equatable {
    public let turnID: TurnID

    public var taskPromptPriority: ObservationPriority?
    public var progressPriority: ObservationPriority?
    public var terminalPriority: ObservationPriority?
    public var todoListPriority: ObservationPriority?

    /// When a Resolution arrives before requested, it is first stashed here by UserInputID.
    public var resolutionsWaitingForRequest: [UserInputID: UserInputResolution]

    /// When ended / failed arrives before started, it is first stashed here by Activity ID.
    /// Values in the dictionary may only be .ended or .failed.
    public var terminalsWaitingForStart: [TurnActivityID: ExecutionActivityState]

    public init(
        turnID: TurnID,
        taskPromptPriority: ObservationPriority? = nil,
        progressPriority: ObservationPriority? = nil,
        terminalPriority: ObservationPriority? = nil,
        todoListPriority: ObservationPriority? = nil,
        resolutionsWaitingForRequest: [UserInputID: UserInputResolution] = [:],
        terminalsWaitingForStart: [TurnActivityID: ExecutionActivityState] = [:]
    ) {
        precondition(
            resolutionsWaitingForRequest.keys.allSatisfy { $0.turnID == turnID },
            "every waiting resolution must belong to this turn"
        )
        precondition(
            terminalsWaitingForStart.keys.allSatisfy { $0.turnID == turnID },
            "every waiting activity terminal must belong to this turn"
        )
        precondition(
            terminalsWaitingForStart.values.allSatisfy { state in
                state != .running
            },
            "waiting activity state must be terminal"
        )

        self.turnID = turnID
        self.taskPromptPriority = taskPromptPriority
        self.progressPriority = progressPriority
        self.terminalPriority = terminalPriority
        self.todoListPriority = todoListPriority
        self.resolutionsWaitingForRequest = resolutionsWaitingForRequest
        self.terminalsWaitingForStart = terminalsWaitingForStart
    }
}
