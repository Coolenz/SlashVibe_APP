import Foundation
import SlashVibeDomain

/// Probe entry point (design/perception.md "Bookkeeping",
/// "End and presence contact").
///
/// All presence-side bookkeeping — binding guard, validity period, probe binding, dual judgment clocks, and the wrap-up
/// after each probe — is centralized in `PresenceReducer.ingest(.probe)`. This type only composes:
/// - forwards the binding fact reported by the fold to the content axis's zombie-turn check (`ZombieTurnReducer`,
///   design/perception.md "Zombie-turn check");
/// - assembles the user-visible effect gate (`DisplayEffectGate`): a death judgment during hiding is not news.
///
/// An alive arriving after the end is a revival — holding a contact refresh is the revival, with no dedicated branch needed.
/// (design/perception.md "Revoking an end").
public enum LivenessReducer {

    public static func reduce(
        _ update: SessionLivenessEvent,
        in registry: AgentPresenceIndex,
        launchTimeOf: (Int32) -> ProcessLaunchTimeQuery = { _ in .unknown }
    ) -> AgentMonitorReduction {
        var next = registry
        let ingestion = PresenceReducer.ingest(.probe(update), into: &next)
        var effects: [AgentMonitorEffect] = []
        if ingestion.boundHost != nil,
           let reduction = ZombieTurnReducer.reduce(
               update: update, in: next, launchTimeOf: launchTimeOf) {
            next = reduction.registry
            effects = reduction.effects
        }
        let gated = DisplayEffectGate.reconcile(
            before: registry,
            after: next,
            isDirectInput: false,
            effects: effects
        )
        return AgentMonitorReduction(registry: next, effects: gated)
    }
}
