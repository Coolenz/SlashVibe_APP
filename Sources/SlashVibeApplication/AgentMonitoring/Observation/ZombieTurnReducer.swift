import Foundation
import SlashVibeDeviceProtocols
import SlashVibeDomain

/// Zombie-turn check (content layer, design/perception.md "A2.4 Zombie-turn check"): when a probe reports
/// a "(re)bind" fact and the agent process recorded on the working main turn is dead (no such pid, or the pid
/// has been reused by a new process) → end this turn by reusing `.aborted`.
///
/// Division of labor between trigger and criterion: the probe axis only reports binding facts (`PresenceReducer.Ingestion.boundHost`
/// — the same check at three places: first bind / revival / identity change); this reducer holds the death-judgment invariant — a death judgment is
/// a direct observation of the process record on the turn × the kernel process table, involves no event clock, and has no
/// comparison relationship with the host binding identity (the cross-holding scenario of GUI binding + CLI execution is structurally correct).
/// A death judgment only touches content (turn end handling + pending wrap-up), not presence: session presence
/// refreshes as usual with held contact, and revival is given directly by the presence fold's computed criterion (perception.md "A2.3 Revoking an end").
///
/// A turn with no process record (`executor` nil — non-hook source or ancestry unavailable) is not judged dead: the fallback relies on
/// a new main turn start replacing the old main turn and the session-level presence facts being cleared. A query `unknown` (a query failure is indistinguishable from the process
/// not existing) is conservatively skipped.
///
/// Idempotent: after a death judgment the turn is terminal and no longer matches working. The resulting completion notification is
/// decided by `DisplayEffectGate` whether to let through (a death judgment during hiding is not news).
enum ZombieTurnReducer {

    static func reduce(
        update: SessionLivenessEvent,
        in registry: AgentPresenceIndex,
        launchTimeOf: (Int32) -> ProcessLaunchTimeQuery
    ) -> AgentMonitorReduction? {
        guard let record = registry[update.sessionID],
              let mainTurn = record.presence.currentMainTurn,
              case .working = mainTurn.state,
              let executor = mainTurn.executor,
              let stamped = executor.launchTime else {
            return nil
        }
        switch launchTimeOf(executor.pid) {
        case .alive(let current) where current == stamped:
            return nil
        case .unknown:
            return nil
        case .alive, .gone:
            break
        }

        guard let result = TurnTerminationReducer.terminalize(
            turnID: mainTurn.id,
            outcome: .aborted,
            completionText: nil,
            endedAt: update.checkedAt,
            priority: ObservationPriority(
                occurredAt: update.checkedAt,
                evidence: .persistedRecord
            ),
            presence: record.presence,
            observationState: record.state
        ) else {
            return nil
        }

        var effects: [AgentMonitorEffect] = []
        if !result.drainedRequestIDs.isEmpty {
            effects.append(.drainResponseRoutes(requestIDs: result.drainedRequestIDs))
        }
        if mainTurn.parentTurnID == nil {
            effects.append(.upsertCompletion(presence: result.presence))
        }

        var next = registry
        next.upsert(presence: result.presence, state: result.observationState)
        return AgentMonitorReduction(registry: next, effects: effects)
    }
}
