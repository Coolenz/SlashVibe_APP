import Foundation
import SlashVibeDomain

/// The single reduction entry of the presence axis (design/perception.md "A2.1 Bookkeeping"):
/// one `PresenceInput` in, `AgentPresenceIndex` to the next state.
///
/// Every input uniformly goes through "(when there is a content row and the guard passes) per-record bookkeeping → advance the judgment clock → tick-level
/// close-out". Both judgment clocks are on the arrival-time axis: the content clock advances with every input
/// (observation `observedAt`), and the probe tick clock advances only with liveness `checkedAt`.
/// Bookkeeping only writes the presence table (`SessionPresenceRecord`) — after a direct reopen
/// resets the whole record, the content row is rebuilt before this entry, and the revival contact is booked on the rebuilt presence row;
/// booking before the reset would wipe the contact too. The probe's binding guard and binding bookkeeping
/// (`SessionPresenceRecord.liveness`) are also here — a probe failing the guard skips bookkeeping,
/// while the clock and close-out still run (a session rejected within a probe batch does not freeze the global judgment clock).
///
/// It produces no user-visible effects: presence changes are derived into the snapshot through the display formula, and completion notification / withdrawal is decided by
/// `DisplayEffectGate` from the before/after difference of the display set. Content-layer actions on the probe side (zombie-turn
/// death judgment) are not here — the consumer triggers them via `ingestion.boundHost`, see `LivenessReducer`.
public enum PresenceReducer {

    /// Reduction result of a probe tick: the host identity after alive is accepted and (re)bound; for other inputs and
    /// probes rejected by the guard it is nil.
    public struct Ingestion: Sendable, Equatable {
        public let boundHost: AgentProcessIdentity?

        public init(boundHost: AgentProcessIdentity? = nil) {
            self.boundHost = boundHost
        }
    }

    @discardableResult
    public static func ingest(_ input: PresenceInput, into index: inout AgentPresenceIndex) -> Ingestion {
        switch input {
        case let .contact(sessionID, _, arrivedAt):
            if index.contentRecords[sessionID] != nil {
                var row = index.presenceRecords[sessionID] ?? SessionPresenceRecord()
                input.apply(to: &row.facts)
                index.upsertPresence(sessionID, row: row)
            }
            index.advanceClock(to: arrivedAt)
            index.settle()
            return Ingestion()

        case let .probe(event):
            var ingestion = Ingestion()
            if index.contentRecords[event.sessionID] != nil,
               accepts(event, bound: index.presenceRecords[event.sessionID]?.liveness) {
                var row = index.presenceRecords[event.sessionID] ?? SessionPresenceRecord()
                PresenceInput.probe(event).apply(to: &row.facts)
                if case let .alive(identity, _) = event.liveness {
                    ingestion = Ingestion(boundHost: identity)
                    row.liveness = SessionProcessLivenessState(
                        processIdentity: identity,
                        lastCheckedAt: event.checkedAt
                    )
                } else {
                    // Absent / frozen keep the existing binding (absent does not clear the binding).
                    row.liveness = SessionProcessLivenessState(
                        processIdentity: row.liveness?.processIdentity,
                        lastCheckedAt: event.checkedAt
                    )
                }
                index.upsertPresence(event.sessionID, row: row)
            }
            index.advanceClock(to: event.checkedAt)
            index.advanceProbeClock(to: event.checkedAt)
            index.settle()
            return ingestion

        case let .sourceEnd(sessionID, _, arrivedAt):
            if index.contentRecords[sessionID] != nil {
                var row = index.presenceRecords[sessionID] ?? SessionPresenceRecord()
                input.apply(to: &row.facts)
                index.upsertPresence(sessionID, row: row)
            }
            index.advanceClock(to: arrivedAt)
            index.settle()
            return Ingestion()

        case let .tick(arrivedAt):
            index.advanceClock(to: arrivedAt)
            index.settle()
            return Ingestion()
        }
    }

    /// Probe binding guard: a CLI window identity change does not overwrite the binding (a changed pid is a new window, not a rebind);
    /// a probe whose `checkedAt` is earlier than the latest binding tick is ignored entirely. A first binding with no record / no binding is always accepted.
    private static func accepts(
        _ event: SessionLivenessEvent,
        bound: SessionProcessLivenessState?
    ) -> Bool {
        guard let bound else { return true }
        if case let .alive(incoming, _) = event.liveness, incoming.kind == .cliWindow,
           let boundIdentity = bound.processIdentity, boundIdentity.kind == .cliWindow,
           incoming != boundIdentity {
            return false
        }
        return event.checkedAt >= bound.lastCheckedAt
    }
}
