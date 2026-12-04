import Foundation

/// A structured activity performed by the Agent within one turn.
public enum TurnActivity: Sendable, Equatable, Identifiable {
    case tool(ToolActivity)
    case subagent(SubagentActivity)
    case userInput(UserInputActivity)

    public var id: TurnActivityID {
        switch self {
        case .tool(let activity):
            return activity.id
        case .subagent(let activity):
            return activity.id
        case .userInput(let activity):
            return activity.activityID
        }
    }

    public var startedAt: Date {
        switch self {
        case .tool(let activity):
            return activity.startedAt
        case .subagent(let activity):
            return activity.startedAt
        case .userInput(let activity):
            return activity.requestedAt
        }
    }

    public func merging(_ incoming: Self) -> Self {
        precondition(id == incoming.id, "cannot merge different turn activities")

        switch (self, incoming) {
        case (.tool(let existing), .tool(let incoming)):
            return .tool(existing.merging(incoming))
        case (.subagent(let existing), .subagent(let incoming)):
            return .subagent(existing.merging(incoming))
        case (.userInput(let existing), .userInput(let incoming)):
            return .userInput(existing.merging(incoming))
        default:
            preconditionFailure("one TurnActivityID cannot change activity kind")
        }
    }
}
