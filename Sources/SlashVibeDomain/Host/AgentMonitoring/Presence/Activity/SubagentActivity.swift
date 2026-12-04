import Foundation

/// A lightweight record in the parent turn's activityLog of one subagent spawn.
///
/// The full lifecycle (role / taskPrompt / state) lives on the subagent turn's own Turn;
/// only the link is kept here, and UI projection looks it up from AgentPresence.turns[spawnedTurnID].
public struct SubagentActivity: Sendable, Equatable {
    public let id: TurnActivityID
    public let subagentID: SubagentID
    public let spawnedTurnID: TurnID
    public let startedAt: Date

    public init(
        id: TurnActivityID,
        subagentID: SubagentID,
        spawnedTurnID: TurnID,
        startedAt: Date
    ) {
        precondition(id.kind == .subagent, "SubagentActivity requires a subagent activity ID")
        precondition(
            subagentID.sessionID == id.turnID.sessionID,
            "subagent and activity must belong to the same session"
        )
        precondition(
            spawnedTurnID.sessionID == id.turnID.sessionID,
            "spawned turn must belong to the same session"
        )
        precondition(
            subagentID.productSubagentID == spawnedTurnID.turnKey,
            "subagent productSubagentID and spawnedTurnID.turnKey must derive from the same source value"
        )
        self.id = id
        self.subagentID = subagentID
        self.spawnedTurnID = spawnedTurnID
        self.startedAt = startedAt
    }

    /// The spawn record does not change once created; an empty merging is kept to be compatible with repeated arrivals in TurnActivityLog.upsert.
    public func merging(_ incoming: Self) -> Self {
        precondition(id == incoming.id, "cannot merge different subagent activities")
        precondition(
            subagentID == incoming.subagentID,
            "one activity ID cannot describe different subagents"
        )
        precondition(
            spawnedTurnID == incoming.spawnedTurnID,
            "one activity ID cannot point to different spawned turns"
        )
        return self
    }
}
