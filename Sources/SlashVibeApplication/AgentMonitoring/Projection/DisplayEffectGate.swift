import Foundation
import SlashVibeDeviceProtocols
import SlashVibeDomain

/// Display gate for user-visible effects (design/perception.md A2.1 "user-visible effects are separate from bookkeeping").
///
/// Effects are decided by the before/after difference of the display set, independent of slot phases:
/// - **Completion notification**: `upsertCompletion` is let through ⟺ display_after ∧ (display_before ∨ this input is a direct message).
///   A completion inferred during hiding (persisted replay, zombie-turn death judgment) is not news; a completion brought by a direct message
///   is news even if it happens at the moment of promotion.
/// - **Completion withdrawal**: `removeCompletion` only makes sense for a displayed session; when a session leaves the display set and its main turn is
///   terminal, one is re-issued. A logical clock advance pushing other sessions out of the window also goes through here — withdrawal belongs to a display change,
///   not to the content disposition of some input.
/// - `drainResponseRoutes` is not a user-visible effect and is let through as is.
enum DisplayEffectGate {

    static func reconcile(
        before: AgentPresenceIndex,
        after: AgentPresenceIndex,
        isDirectInput: Bool,
        effects: [AgentMonitorEffect]
    ) -> [AgentMonitorEffect] {
        var gated: [AgentMonitorEffect] = []
        for effect in effects {
            switch effect {
            case .drainResponseRoutes:
                gated.append(effect)
            case .upsertCompletion(let presence):
                let id = presence.id
                if after.isShown(id), before.isShown(id) || isDirectInput {
                    gated.append(effect)
                }
            case .removeCompletion(let turnID):
                if before.isShown(turnID.sessionID) {
                    gated.append(effect)
                }
            }
        }

        for sessionID in before.sessions.keys where before.isShown(sessionID) && !after.isShown(sessionID) {
            guard let presence = after.allPresences[sessionID] ?? before.allPresences[sessionID],
                  let mainTurn = presence.currentMainTurn,
                  mainTurn.state.isTerminal
            else { continue }
            let retraction = AgentMonitorEffect.removeCompletion(turnID: mainTurn.id)
            if !gated.contains(retraction) {
                gated.append(retraction)
            }
        }
        return gated
    }
}
