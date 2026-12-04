import Foundation

/// The ordered collection of all observed activities within one turn.
///
/// activities keep first-appearance order. Later observations with the same ID are merged in place;
/// resolved user inputs are not deleted, so they can still be used for showing the most recent turn's history.
public struct TurnActivityLog: Sendable, Equatable {
    public let turnID: TurnID
    public private(set) var activities: [TurnActivity]

    public init(
        turnID: TurnID,
        activities: [TurnActivity] = []
    ) {
        precondition(
            activities.allSatisfy { $0.id.turnID == turnID },
            "every activity must belong to this turn"
        )
        precondition(
            Set(activities.map(\.id)).count == activities.count,
            "TurnActivityLog cannot contain duplicate activity IDs"
        )
        self.turnID = turnID
        self.activities = activities
    }

    /// The currently unresolved approvals/questions, projected in the order the activity first appeared.
    /// Async questions carry per-question answered state (when partially answered, the card face distinguishes answered / pending).
    public var inputInbox: UserInputInbox {
        var requests: [UserInputRequest] = []
        var questionAnswers: [UserInputID: [QuestionID: String]] = [:]
        for activity in activities {
            guard case .userInput(let input) = activity,
                  input.isPending
            else {
                continue
            }
            requests.append(input.request)
            if !input.answeredQuestions.isEmpty {
                questionAnswers[input.id] = input.answeredQuestions
            }
        }
        return UserInputInbox(requests: requests, questionAnswers: questionAnswers)
    }

    /// Insert a new activity; when the same ID exists, merge in place without changing the first-appearance order.
    public mutating func upsert(_ activity: TurnActivity) {
        precondition(
            activity.id.turnID == turnID,
            "activity must belong to this turn"
        )

        if let index = activities.firstIndex(where: { $0.id == activity.id }) {
            activities[index] = activities[index].merging(activity)
        } else {
            activities.append(activity)
        }
    }

    /// Call only after a writeback succeeds or the source explicitly resolves it.
    @discardableResult
    public mutating func resolveUserInput(
        id: UserInputID,
        resolution: UserInputResolution
    ) -> Bool {
        precondition(id.turnID == turnID, "user input must belong to this turn")
        guard let index = activities.firstIndex(where: { $0.id == id.activityID }) else {
            return false
        }
        guard case .userInput(var input) = activities[index] else {
            preconditionFailure("UserInputID must identify a user input activity")
        }

        input.resolve(resolution)
        activities[index] = .userInput(input)
        return true
    }

    /// Call only after Application has confirmed the response route is invalid.
    ///
    /// Returning false means the request does not exist, is already resolved, or is already `.sourceOnly`.
    @discardableResult
    public mutating func markResponseRouteUnavailable(id: UserInputID) -> Bool {
        precondition(id.turnID == turnID, "user input must belong to this turn")
        guard let index = activities.firstIndex(where: { $0.id == id.activityID }) else {
            return false
        }
        guard case .userInput(var input) = activities[index] else {
            preconditionFailure("UserInputID must identify a user input activity")
        }
        guard input.markResponseRouteUnavailable() else {
            return false
        }

        activities[index] = .userInput(input)
        return true
    }

    /// On turn `.aborted`, force-close running tools to `.aborted` (a soft terminal placeholder).
    /// Tools already `.ended` / `.failed` are not overwritten (they have their own terminal signal).
    /// Returns the number of tools closed.
    @discardableResult
    public mutating func forceCloseRunningTools(at endedAt: Date) -> Int {
        var closed = 0
        for index in activities.indices {
            guard case .tool(var tool) = activities[index] else { continue }
            guard case .running = tool.state else { continue }
            tool.forceCloseToAborted(at: endedAt)
            activities[index] = .tool(tool)
            closed += 1
        }
        return closed
    }
}
