/// The common result of one Application state change in Agent Monitor.
///
/// Observation, route invalidation, completion dismiss and liveness update
/// all return the same shape, so the outer layer can execute effects and then publish one consolidated snapshot.
public struct AgentMonitorReduction: Sendable, Equatable {
    public let registry: AgentPresenceIndex
    public let effects: [AgentMonitorEffect]

    public init(
        registry: AgentPresenceIndex,
        effects: [AgentMonitorEffect] = []
    ) {
        self.registry = registry
        self.effects = effects
    }
}
