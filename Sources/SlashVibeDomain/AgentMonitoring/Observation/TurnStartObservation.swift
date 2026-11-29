import Foundation

/// Content provided when a source explicitly reports that a turn has started.
///
/// Turn identity is provided by the turnKey of AgentObservationPayload.turn; identity is not carried
/// again here, only content unique to the start observation is stored.
/// For a main turn, taskPrompt = the prompt the user submitted; for a subagent turn, taskPrompt = the task description.
/// role has a value only for subagent turns (agent_type / subagent_type); it is nil for main turns.
public struct TurnStartObservation: Sendable, Equatable, Codable {
    public let taskPrompt: String?
    public let role: String?

    public init(taskPrompt: String? = nil, role: String? = nil) {
        precondition(
            taskPrompt?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty != true,
            "taskPrompt must be nil or contain visible text"
        )
        precondition(
            role?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty != true,
            "role must be nil or contain visible text"
        )
        self.taskPrompt = taskPrompt
        self.role = role
    }
}
