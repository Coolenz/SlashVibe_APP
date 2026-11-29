/// The complete reduction result of AgentObservationReducer for a single observation.
public struct AgentObservationReduction: Sendable, Equatable {
    public let reduction: AgentMonitorReduction
    public let disposition: AgentObservationDisposition

    public var registry: AgentPresenceIndex {
        reduction.registry
    }

    public var effects: [AgentMonitorEffect] {
        reduction.effects
    }

    public init(
        registry: AgentPresenceIndex,
        disposition: AgentObservationDisposition,
        effects: [AgentMonitorEffect] = []
    ) {
        switch disposition {
        case .applied:
            break

        case .ignored, .rejected:
            precondition(
                effects.isEmpty,
                "ignored or rejected observation cannot produce effects"
            )
        }

        self.reduction = AgentMonitorReduction(
            registry: registry,
            effects: effects
        )
        self.disposition = disposition
    }

    /// Result after the display gate (`DisplayEffectGate`): effects belong to changes of the display set (a logical clock
    /// advance can push other sessions out of the window and re-issue withdrawals), and have nothing to do with this observation's content disposition, so they are not bound by the
    /// "ignored / rejected produce no effects" constraint.
    public init(
        registry: AgentPresenceIndex,
        disposition: AgentObservationDisposition,
        gatedEffects: [AgentMonitorEffect]
    ) {
        self.reduction = AgentMonitorReduction(registry: registry, effects: gatedEffects)
        self.disposition = disposition
    }
}
