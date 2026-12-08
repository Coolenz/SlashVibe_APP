import Foundation
import SlashVibeDeviceProtocols
import SlashVibeDomain

/// Token usage derivation consumer (design/read-layer.md "Unified read layer").
///
/// Subscribes to every registered `UsageProvider`: its manifest streams and the line-increment stream of its tail pool,
/// with zero loops, zero directory enumeration, and zero direct file access — all physical reads belong to owners.
///
/// Counting scope (**only lines observed while the app runs**, source:
/// docs/modules/AgentMonitoring/design/read-layer.md "Unified Tick Engine and Read Scope"):
/// - Following always starts from the current end (`FileTailSource.joinAtEnd`) — no history replay, attach
///   has zero catch-up cost; periods when SlashVibe is offline are not counted and not backfilled afterwards; while the provider monitoring
///   switch (consent) is off the same scope applies: following is released and manifest entries are not admitted, and after re-enabling counting continues from
///   the end, with lines from the off period not backfilled.
/// - A provider's reader emits either additive usage (added directly) or cumulative usage (differenced per session;
///   the first sighting is the baseline, 0). The tracker applies only that normalization and never a provider-specific rule.
/// - Booking time is the owning month: each batch of changed lines is atomically accumulated into the store's "month × provider"
///   row, followed by one `updates` pulse for `HomeStatsCoordinator` to re-read the monthly snapshot.
///
/// Session-level state is only subscription management and the cumulative baseline: no admission window (joining at the end has zero IO cost, and the tracked
/// set is bounded by the manifest cap), no cumulative ledger, no replay-idempotency burden. Known gaps (accepted and
/// recorded): a few lines in the following gap and in the compaction-rename resubscription gap are not counted; when a transcript
/// is truncated in place the pool replays the whole file and additive counting double-counts (should not happen under append-only semantics).
public actor SessionTokenUsageTracker {

    private struct TrackedSession {
        let providerID: String
        var recordPath: URL
        /// Subscription generation: resubscribing with a changed path rebuilds the whole tracked entry, and the teardown /
        /// consume callbacks of the old subscription use it to recognize "I am already the previous generation" and must not harm the new subscription.
        let subscriptionID: UUID
        /// Cumulative diff baseline (the session's most recent total usage); nil until the first cumulative signal.
        var lastCumulative: (inputTokens: Int, outputTokens: Int, totalTokens: Int)?
        var tailTask: Task<Void, Never>?
    }

    private let providers: [UsageProvider]
    private let providersByID: [String: UsageProvider]
    private let store: any UsageStatsStore
    private let clock: @Sendable () -> Date

    private var tracked: [String: TrackedSession] = [:]
    private var consumerTasks: [Task<Void, Never>] = []
    private var isShutdown = false
    /// Monitoring switches (consent) gate bookkeeping per provider id; all on by default (matching the
    /// fresh-install default), updated at runtime via `applyConsent` through the same funnel as the plane.
    private var consentedProviderIDs: Set<String>

    /// Emitted after each persist (coalesced to the latest); `HomeStatsCoordinator` uses it to trigger a re-read.
    /// A Sendable stream, nonisolated for the composition root to take directly.
    public nonisolated let updates: AsyncStream<Void>
    private let updatesContinuation: AsyncStream<Void>.Continuation

    public init(
        providers: [UsageProvider],
        store: any UsageStatsStore,
        clock: @escaping @Sendable () -> Date = { Date() }
    ) {
        precondition(
            Set(providers.map(\.id)).count == providers.count,
            "usage provider ids must be unique"
        )
        self.providers = providers
        self.providersByID = Dictionary(uniqueKeysWithValues: providers.map { ($0.id, $0) })
        self.consentedProviderIDs = Set(providers.map(\.id))
        self.store = store
        self.clock = clock

        let (stream, continuation) = AsyncStream.makeStream(
            of: Void.self,
            bufferingPolicy: .bufferingOldest(1)
        )
        self.updates = stream
        self.updatesContinuation = continuation
    }

    /// Start manifest stream consumption (design/mechanisms.md "Startup, pause and exit": Runtime calls this before all manifest owners activate,
    /// so the cold-start batch goes into the buffer without loss). Gate suspension (suspend) does not stop subscriptions: after the engine stops ticking the line streams
    /// go naturally silent, subscriptions stay continuous, and there is no replay or double counting after resuming. Manifest subscriptions are wrapped up only on owner terminal state
    /// (drift / shutdown) — the `consumerTasks` non-empty guard only provides idempotency.
    public func activate() {
        if isShutdown {
            preconditionFailure("activate() after shutdown(): token tracker has terminated and cannot be revived")
        }
        guard consumerTasks.isEmpty else { return }

        var tasks: [Task<Void, Never>] = []
        for provider in providers {
            for source in provider.manifests {
                tasks.append(manifestTask(source: source, providerID: provider.id))
            }
        }
        consumerTasks = tasks
    }

    /// Monitoring switches land on the bookkeeping surface (same funnel as `AgentMonitoringRuntime.applyConsent`):
    /// a removed provider releases all its following — the tail pool stops reading when the subscription count drops to zero; re-enabling
    /// needs no action, since after manifest owners reactivate they redeliver at cold start and `admit` rebuilds with `joinAtEnd`,
    /// and lines from the off period are not backfilled. Unknown strings are ignored (consistent with the plane's contains matching semantics).
    public func applyConsent(_ consented: Set<String>) {
        let parsed = Set(consented.filter { providersByID[$0] != nil })
        consentedProviderIDs = parsed
        let removable = tracked
            .filter { !parsed.contains($0.value.providerID) }
            .map(\.key)
        for key in removable {
            release(key)
        }
    }

    /// Process exit path: stop manifest consumption and all tail subscriptions, and terminate the updates pulse.
    public func shutdown() async {
        guard !isShutdown else { return }
        isShutdown = true
        let tasks = consumerTasks
        consumerTasks = []
        let tailTasks = tracked.values.compactMap(\.tailTask)
        for task in tasks + tailTasks {
            task.cancel()
        }
        for task in tasks + tailTasks {
            await task.value
        }
        updatesContinuation.finish()
    }

    // MARK: - Manifest consumption

    private func manifestTask(
        source: any SessionManifestSource,
        providerID: String
    ) -> Task<Void, Never> {
        Task { [weak self, source] in
            for await entry in await source.makeEntriesStream() {
                guard let self else { return }
                await self.admit(entry, providerID: providerID)
            }
        }
    }

    private func admit(_ entry: SessionManifestEntry, providerID: String) {
        let key = entry.sessionID.productSessionID

        // A provider with consent off is dropped wholesale (including entries already in the buffer at the instant of switching off);
        // tracked has already been released in applyConsent, so there is nothing to clean up.
        guard consentedProviderIDs.contains(providerID) else { return }

        // Archived = the sole removal signal: stopping the subscription stops counting (no ledger to clean up).
        if entry.isArchived {
            if tracked[key] != nil {
                release(key)
            }
            return
        }
        // A session without a record file (recordPath == nil: a GUI-only session, or one whose file is not on disk) has no
        // transcript to derive.
        guard let recordPath = entry.recordPath else { return }

        if let existing = tracked[key] {
            guard existing.recordPath != recordPath else { return }
            // compaction rename: resubscribe with the changed path (joining at the end, naturally not double-counting; the baseline is rebuilt,
            // and the few lines in the rename gap are not counted — a known gap within the scope).
            release(key)
        }
        startTail(key: key, providerID: providerID, recordPath: recordPath)
    }

    private func release(_ key: String) {
        tracked[key]?.tailTask?.cancel()
        tracked[key] = nil
    }

    // MARK: - Line-increment consumption

    private func startTail(key: String, providerID: String, recordPath: URL) {
        guard let provider = providersByID[providerID] else { return }
        let pool = provider.tailPool
        let subscriptionID = UUID()
        tracked[key] = TrackedSession(
            providerID: providerID,
            recordPath: recordPath,
            subscriptionID: subscriptionID
        )
        let task = Task { [weak self] in
            // End sentinel: receive only lines added after subscribing (delivering on the "count only while running" scope).
            let increments = pool.increments(for: recordPath, startingAt: FileTailStart.joinAtEnd)
            for await increment in increments {
                guard let self else { return }
                await self.consume(lines: increment.lines, key: key, subscriptionID: subscriptionID)
            }
            guard let self else { return }
            await self.tailEnded(key: key, subscriptionID: subscriptionID)
        }
        tracked[key]?.tailTask = task
    }

    private func tailEnded(key: String, subscriptionID: UUID) {
        // On subscription break, drop the tracked state (including the cancel path — release has already removed it, and this backstops the vanish path);
        // after resubscribing with a changed path, the old subscription's teardown arrives late and, by generation, does not harm the new entry. A manifest
        // redelivery of the same path re-admits.
        guard tracked[key]?.subscriptionID == subscriptionID else { return }
        tracked[key]?.tailTask?.cancel()
        tracked[key] = nil
    }

    private func consume(lines: [String], key: String, subscriptionID: UUID) async {
        guard let session = tracked[key], session.subscriptionID == subscriptionID,
              let provider = providersByID[session.providerID]
        else { return }

        var inputDelta = 0
        var outputDelta = 0
        var totalDelta = 0
        var promptDelta = 0

        for line in lines {
            guard let signal = provider.lineSignal(line) else { continue }
            if let usage = signal.usage {
                switch usage {
                case .increment(let input, let output, let total):
                    inputDelta += input
                    outputDelta += output
                    totalDelta += total
                case .cumulative(let input, let output, let total):
                    if let last = tracked[key]?.lastCumulative {
                        inputDelta += max(0, input - last.inputTokens)
                        outputDelta += max(0, output - last.outputTokens)
                        totalDelta += max(0, total - last.totalTokens)
                    }
                    tracked[key]?.lastCumulative = (input, output, total)
                }
            }
            if signal.isHumanPrompt {
                promptDelta += 1
            }
        }

        guard inputDelta > 0 || outputDelta > 0 || totalDelta > 0 || promptDelta > 0 else {
            return
        }

        do {
            try await store.addTokenUsage(
                provider: session.providerID,
                at: clock(),
                inputTokens: inputDelta,
                outputTokens: outputDelta,
                totalTokens: totalDelta,
                promptCount: promptDelta
            )
            updatesContinuation.yield()
        } catch {
            SlashVibeLog.log(
                "tokenTracker store write failed session=\(key.prefix(12)) error=\(error.localizedDescription)",
                category: .stats,
                level: .error
            )
        }
    }
}
