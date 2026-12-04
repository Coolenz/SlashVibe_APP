import Foundation
import SlashVibeDeviceProtocols
import SlashVibeApplication
import SlashVibeDomain

/// Island unread debug synthesizer (design/read-layer.md "Star Structure"): a **device stand-in** —
/// it consumes the same input signals as the ESP32 Screen (the read-signal outlet stream) and the same semantics (cleared
/// on receipt), simulating the effect of "completion lights up × read clears" when there is no device. The product-level hasUnread
/// source of truth is not in Application: Application only carries the read signal (`SessionViewedFanout`),
/// and unread state is managed by each consumer itself.
///
/// Four inputs:
/// - **Establish** = turn completion (completion notification stream; discovered candidates are already suppressed by the discovery layer).
/// - **Clear** = read signal (outlet stream = the GUI direct-read probe edge).
/// - **Clear** = Island jump succeeded (local immediate read, simulating the device's jump self-read;
///   the jump-triggered GUI navigation echo edge arrives late, and the double clear is idempotent).
/// - **Revoke** = the session leaves the snapshot (sessionEnded / liveness miss / eviction) —
///   the unread dot cannot outlive the card.
///
/// Known gaps (same structure as the device, not bugs): local CLI sessions have no viewing signal source and can only be cleared by
/// jump; reading while staying in the GUI produces no edge (Claude `lastFocusedAt` is written only on navigation entry).
@MainActor
final class IslandUnreadTracker {

    private let completionAdapter: CompletionNotificationAdapter
    private let viewedOutlet: SessionViewedFanout
    private let makeSnapshotStream: @MainActor @Sendable () async -> AsyncStream<AgentMonitorSnapshot>

    private var tasks: [Task<Void, Never>] = []

    private var unread: Set<SessionID> = []

    private var continuations: [UUID: AsyncStream<Set<SessionID>>.Continuation] = [:]
    private var latestPublishedUnread: Set<SessionID> = []

    init(
        completionAdapter: CompletionNotificationAdapter,
        viewedOutlet: SessionViewedFanout,
        makeSnapshotStream: @escaping @MainActor @Sendable () async -> AsyncStream<AgentMonitorSnapshot>
    ) {
        self.completionAdapter = completionAdapter
        self.viewedOutlet = viewedOutlet
        self.makeSnapshotStream = makeSnapshotStream
    }

    /// Subscribe to the three input streams (completion notification / read signal / monitor snapshot), idempotent. Must be called before all
    /// input producers start (design/mechanisms.md "Startup, pause and exit": consumers before producers) — the completion
    /// notification stream has no buffered replay, so a late subscription loses events. Input streams are created anew on each subscription, and after deactivation
    /// they can be resubscribed.
    func activate() {
        guard tasks.isEmpty else { return }

        tasks.append(Task { [weak self, completionAdapter] in
            let events = await completionAdapter.makeEventsStream()
            for await event in events {
                guard let self, !Task.isCancelled else { return }
                self.ingestCompletion(event)
            }
        })
        tasks.append(Task { [weak self, viewedOutlet] in
            let events = await viewedOutlet.makeViewedStream()
            for await event in events {
                guard let self, !Task.isCancelled else { return }
                self.ingestViewed(event)
            }
        })
        tasks.append(Task { [weak self, makeSnapshotStream] in
            let stream = await makeSnapshotStream()
            for await snapshot in stream {
                guard let self, !Task.isCancelled else { return }
                self.ingestSnapshot(snapshot)
            }
        })
    }

    /// Gate disabled: stop input consumption and clear unread (all sessions are offline; the last tick before the snapshot terminates
    /// also reconciles and clears, and here a definite reset to zero is guaranteed). The output stream is kept and remains usable after reactivation.
    func deactivate() {
        for task in tasks { task.cancel() }
        tasks = []
        unread = []
        publishIfNeeded()
    }

    /// Local immediate read after an Island jump succeeds (simulates the device's jump self-read).
    func markViewed(_ sessionID: SessionID) {
        unread.remove(sessionID)
        publishIfNeeded()
    }

    /// Create a new unread-set subscription stream (a state stream; subscribers only want the latest full set). A new subscriber
    /// immediately receives the current set and does not miss existing unread items.
    func makeUnreadStream() -> AsyncStream<Set<SessionID>> {
        let id = UUID()
        let initial = latestPublishedUnread
        return AsyncStream(bufferingPolicy: .bufferingNewest(1)) { continuation in
            continuations[id] = continuation
            continuation.onTermination = { [weak self] _ in
                Task { @MainActor [weak self] in
                    self?.continuations.removeValue(forKey: id)
                }
            }
            continuation.yield(initial)
        }
    }

    // MARK: - Input handling

    func ingestCompletion(_ event: CompletionNotificationAdapter.CompletionEvent) {
        guard case .upsert(let presence) = event else { return }
        unread.insert(presence.id)
        publishIfNeeded()
    }

    func ingestViewed(_ event: SessionViewedEvent) {
        unread.remove(event.sessionID)
        publishIfNeeded()
    }

    func ingestSnapshot(_ snapshot: AgentMonitorSnapshot) {
        let pruned = unread.intersection(Set(snapshot.presences.keys))
        guard pruned != unread else { return }
        unread = pruned
        publishIfNeeded()
    }

    // MARK: - Publishing

    private func publishIfNeeded() {
        guard unread != latestPublishedUnread else { return }
        latestPublishedUnread = unread
        for continuation in continuations.values {
            continuation.yield(unread)
        }
    }
}
