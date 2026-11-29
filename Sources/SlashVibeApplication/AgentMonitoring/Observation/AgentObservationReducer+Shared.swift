import Foundation
import SlashVibeDomain

extension AgentObservationReducer {
    // MARK: - Priority helpers

    enum ReplaceDecision {
        case replace
        case keep
        case conflict
    }

    static func shouldReplace<T: Equatable>(
        new: (T, ObservationPriority),
        existing: (T?, ObservationPriority?)
    ) -> ReplaceDecision {
        guard let existingValue = existing.0, let existingPriority = existing.1 else {
            return .replace
        }
        let (newValue, newPriority) = new
        if newValue == existingValue {
            return .keep
        }
        if newPriority.occurredAt == existingPriority.occurredAt
            && newPriority.evidence == existingPriority.evidence {
            return .conflict
        }
        return newPriority.isHigher(than: existingPriority) ? .replace : .keep
    }

    /// JumpAnchor-specific comparison: **kind first** (CLI always beats GUI — "jump to the CLI if there is one,
    /// otherwise jump to the GUI"), and within the same kind still "newer time wins, at the same time direct wins".
    static func shouldReplaceJumpAnchor(
        new: (JumpAnchor, ObservationPriority),
        existing: (JumpAnchor?, ObservationPriority?)
    ) -> ReplaceDecision {
        guard let existingValue = existing.0, let existingPriority = existing.1 else {
            return .replace
        }
        let (newValue, newPriority) = new
        if newValue == existingValue {
            return .keep
        }
        let newKind = jumpAnchorKind(newValue)
        let existingKind = jumpAnchorKind(existingValue)
        if newKind != existingKind {
            return newKind == .cli ? .replace : .keep
        }
        if newPriority.occurredAt == existingPriority.occurredAt
            && newPriority.evidence == existingPriority.evidence {
            return .conflict
        }
        return newPriority.isHigher(than: existingPriority) ? .replace : .keep
    }

    enum JumpAnchorKind {
        case cli
        case gui
    }

    static func jumpAnchorKind(_ anchor: JumpAnchor) -> JumpAnchorKind {
        switch anchor {
        case .terminal:
            return .cli
        case .application:
            return .gui
        }
    }

    static func advanceClock(
        _ observation: AgentObservation,
        state: SessionObservationState
    ) -> SessionObservationState {
        var next = state
        if observation.occurredAt > next.latestAcceptedOccurredAt {
            next.latestAcceptedOccurredAt = observation.occurredAt
        }
        return next
    }
}

// MARK: - SessionObservation value accessors

extension SessionObservation {
    var descriptorValue: SessionDescriptorObservation? {
        if case .descriptor(let value) = self { return value }
        return nil
    }

    var jumpAnchorValue: JumpAnchor? {
        if case .jumpAnchor(let value) = self { return value }
        return nil
    }
}

// MARK: - TurnActivityObservation

extension TurnActivityObservation {
    var isTerminalUpdate: Bool {
        switch self {
        case .tool(let toolObs):
            switch toolObs.update {
            case .started: return false
            case .ended, .failed: return true
            }
        case .userInput(let uiObs):
            switch uiObs.update {
            case .requested, .questionAnswers: return false
            case .resolved: return true
            }
        }
    }
}

// MARK: - TurnActivityLog lookups

extension TurnActivityLog {
    func contains(activityID: TurnActivityID) -> Bool {
        activities.contains { $0.id == activityID }
    }

    func findTool(activityID: TurnActivityID) -> ToolActivity? {
        for activity in activities {
            if case .tool(let tool) = activity, tool.id == activityID {
                return tool
            }
        }
        return nil
    }

    func findUserInput(activityID: TurnActivityID) -> UserInputActivity? {
        for activity in activities {
            if case .userInput(let input) = activity, input.activityID == activityID {
                return input
            }
        }
        return nil
    }
}

// MARK: - ToolActivity state mutation

extension ToolActivity {
    func withState(_ state: ExecutionActivityState) -> ToolActivity {
        ToolActivity(
            id: id, startedAt: startedAt, operation: operation,
            approvalRequestID: approvalRequestID, state: state
        )
    }

    func withApprovalRequestID(_ requestID: UserInputID) -> ToolActivity {
        ToolActivity(
            id: id, startedAt: startedAt, operation: operation,
            approvalRequestID: requestID, state: state
        )
    }
}

// MARK: - UserInputRequest identity

extension UserInputRequest {
    func hasSameIdentity(as other: UserInputRequest) -> Bool {
        switch (self, other) {
        case (.approval(let a), .approval(let b)):
            return a.toolActivityKey == b.toolActivityKey
                && a.resolutionAuthority == b.resolutionAuthority
                && a.prompt.operation == b.prompt.operation
        case (.question(let a), .question(let b)):
            return a.anchor == b.anchor
                && a.prompt.questions.map(\.text) == b.prompt.questions.map(\.text)
        case (.planApproval(let a), .planApproval(let b)):
            return a.anchor == b.anchor
                && a.prompt.plan == b.prompt.plan
        case (.userAction(let a), .userAction(let b)):
            return a.server == b.server
                && a.prompt == b.prompt
        default:
            return false
        }
    }
}
