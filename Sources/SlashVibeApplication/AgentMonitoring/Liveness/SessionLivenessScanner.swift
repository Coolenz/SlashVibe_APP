import Foundation
import SlashVibeDeviceProtocols
import SlashVibeDomain

/// Shared liveness scanner: subscribes to each round's batch of the evidence stream, stamps the per-session evidence with a uniform probe tick
/// time, then delivers the whole batch to the consumer (`AgentMonitorCoordinator.ingest` → `LivenessReducer`:
/// one probe round, one reduction close-out and one publish).
///
/// Probe cadence belongs to the unified tick engine (Composition registers `codex.liveness` /
/// `claude.liveness` to drive the evidence owner's `probeOnce()`), and immediate probes (app activation /
/// Island opening) are likewise carried by the owner; this type only does "subscribe → stamp → deliver", knows nothing of
/// probe cadence, and does not interpret judgments — merged judgments, identity and reliability pass through as is, with each piece of evidence yielding exactly
/// one same-session update.
///
/// A session omitted from a batch gets zero updates this round (not in this source's coverage domain); a whole round with no batch = the source is unavailable
/// and silent.
///
/// `working` / `idle` / `attention` are not produced by this scanner: status is derived by the reducer from
/// observations (hook + file parsing), and this type only carries "reachable or not".
public actor SessionLivenessScanner {

    private let evidence: AsyncStream<[SessionLivenessEvidence]>
    private let emit: @Sendable ([SessionLivenessEvent]) async -> Void
    private let clock: @Sendable () -> Date

    /// The consumer task is resident (the evidence stream is a single-consumer sequence; cancelling the consumer task ends the stream instance,
    /// and iterating the same stream again yields 0 items): deactivation only flips the suspend flag and does not cancel the task; when the evidence stream ends
    /// (owner shutdown), the for-await finishes naturally.
    private var subscriberTask: Task<Void, Never>?
    /// Consumption suspend flag (sign-out gate): batches arriving while suspended are dropped whole.
    private var isSuspended = false

    public init(
        evidence: AsyncStream<[SessionLivenessEvidence]>,
        emit: @escaping @Sendable ([SessionLivenessEvent]) async -> Void,
        clock: @escaping @Sendable () -> Date = { Date() }
    ) {
        self.evidence = evidence
        self.emit = emit
        self.clock = clock
    }

    /// Start consuming the evidence stream (the subscriber starts before the evidence owner — the assembly-order invariant, design/mechanisms.md "Startup, pause and exit"). Idempotent; reactivation
    /// only clears the suspend flag, and the consumer task is not rebuilt.
    public func activate() {
        isSuspended = false
        guard subscriberTask == nil else { return }
        // The task holds self strongly from creation: subscription lifetime = scanner lifetime (when external references
        // are released does not affect stream consumption).
        subscriberTask = Task {
            await self.consume(evidence)
        }
    }

    /// Suspend consumption: batches within the deactivation window are dropped whole (evidence after sign-out is not delivered); the consumer
    /// task is not cancelled and the evidence stream is not ended. There is no separate terminal phase: the runtime's deactivate / shutdown
    /// share this method, and the consumption loop finishes along with the evidence stream ending (owner shutdown).
    public func deactivate() async {
        isSuspended = true
    }

    /// Batch consumption loop. Each batch calls `clock()` once to stamp a uniform `checkedAt` (the same moment for the same probe round,
    /// the reducer relies on per-session monotonicity), and the whole batch emits once; the suspend flag is rechecked between batches and per item within a batch
    /// — serialized on the same actor as activate / deactivate, so reads have no race. When suspended
    /// midway through a batch, the already-checked prefix is delivered as usual and the rest is dropped.
    private func consume(_ evidence: AsyncStream<[SessionLivenessEvidence]>) async {
        for await facts in evidence {
            guard !Task.isCancelled, !isSuspended else { continue }
            let now = clock()
            var updates: [SessionLivenessEvent] = []
            updates.reserveCapacity(facts.count)
            for fact in facts {
                guard !Task.isCancelled, !isSuspended else { break }
                updates.append(Self.update(for: fact, checkedAt: now))
            }
            guard !updates.isEmpty else { continue }
            await emit(updates)
        }
    }

    /// Evidence → judgment input: only stamps the tick time, never changes the judgment.
    static func update(
        for fact: SessionLivenessEvidence,
        checkedAt: Date
    ) -> SessionLivenessEvent {
        SessionLivenessEvent(
            sessionID: fact.sessionID,
            liveness: fact.liveness,
            checkedAt: checkedAt
        )
    }
}
