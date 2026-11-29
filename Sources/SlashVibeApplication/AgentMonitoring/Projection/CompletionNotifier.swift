import SlashVibeDomain

/// Port Application uses when creating, updating or removing an Agent Turn completion card.
public protocol CompletionNotifier: Sendable {
    /// The Presence must contain a terminal Turn; the same TurnID should update the original card.
    func upsert(presence: AgentPresence) async

    /// Removing again or a nonexistent target both count as success.
    func remove(turnID: TurnID) async
}
