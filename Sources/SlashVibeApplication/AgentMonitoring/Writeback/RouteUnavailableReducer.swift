import Foundation
import SlashVibeDomain

/// Reduce `ResponseRouteUnavailable` into the Registry: downgrade requests that are still pending and `.writeBack`
/// to `.sourceOnly`. Produces no effect — the capability downgrade is reflected to the UI by the next snapshot publish;
/// no drain (`AgentWritebackCoordinator` has already removed the route); does not touch completion.
public enum RouteUnavailableReducer {

    public static func reduce(
        _ unavailable: ResponseRouteUnavailable,
        in registry: AgentPresenceIndex
    ) -> AgentMonitorReduction {
        guard case .present(let presence, let observationState) = registry.sessions[unavailable.sessionID] else {
            return AgentMonitorReduction(registry: registry, effects: [])
        }
        guard let turn = presence.turns[unavailable.inputID.turnID] else {
            return AgentMonitorReduction(registry: registry, effects: [])
        }

        var log = turn.activityLog
        guard log.markResponseRouteUnavailable(id: unavailable.inputID) else {
            return AgentMonitorReduction(registry: registry, effects: [])
        }

        var nextTurn = turn
        nextTurn.activityLog = log

        let nextPresence = presence.replacingTurn(nextTurn)

        var next = registry
        next.upsert(presence: nextPresence, state: observationState)
        return AgentMonitorReduction(registry: next, effects: [])
    }
}
