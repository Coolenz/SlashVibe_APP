import Foundation
import SlashVibeDomain

/// Source of truth for microphone subscription service admission (ADR 0008 decision 4 "microphone subscription service"): multiple subscribers
/// coexist, with no preemption and no busy rejection; official dictation and plugin listening run in parallel. Each plugin subscribes to one source at a time,
/// a subscription only expresses access rights, and the audio byte stream is carried by the transport adaptation layer. Subscriptions and display sessions are not coupled to each other, and only end when
/// the subscriber itself exits or the subscribed source becomes invalid; the termination fact is only issued for source invalidation — voluntary unsubscription
/// needs no notification, since the recipient no longer exists when a subscriber exits.
public actor DeviceMicAccessCoordinator {
    private let logHandler: @Sendable (String, LogLevel) -> Void

    /// Plugins currently subscribed and their sources, stably ordered by subscription order; at most one entry per plugin.
    private var listeners: [DeviceMicListener] = []
    private var snapshotContinuations: [UUID: AsyncStream<DeviceMicAccessSnapshot>.Continuation] = [:]
    private var terminationContinuations: [UUID: AsyncStream<DeviceMicTermination>.Continuation] = [:]

    public init(logHandler: @escaping @Sendable (String, LogLevel) -> Void = { _, _ in }) {
        self.logHandler = logHandler
    }

    /// Create a new snapshot subscription stream with an independent buffer; a new subscriber immediately receives the current snapshot.
    public func makeSnapshotStream() -> AsyncStream<DeviceMicAccessSnapshot> {
        let id = UUID()
        let initial = DeviceMicAccessSnapshot(listeners: listeners)
        return AsyncStream(bufferingPolicy: .bufferingNewest(1)) { continuation in
            snapshotContinuations[id] = continuation
            continuation.onTermination = { [weak self] _ in
                Task { await self?.removeSnapshotContinuation(id) }
            }
            continuation.yield(initial)
        }
    }

    /// Termination event stream: subscriptions terminated by the host, order-preserving and lossless, with a bounded buffer as a fallback for extreme backlog.
    public func makeTerminationStream() -> AsyncStream<DeviceMicTermination> {
        let id = UUID()
        return AsyncStream(bufferingPolicy: .bufferingOldest(64)) { continuation in
            terminationContinuations[id] = continuation
            continuation.onTermination = { [weak self] _ in
                Task { await self?.removeTerminationContinuation(id) }
            }
        }
    }

    /// The only write entry of the subscription roster; authorization and source availability are judged in `DeviceMicPluginIngress`, and only after passing do they reach here.
    /// Re-subscribing to the same source is idempotent; re-subscribing with a different source is a switch, with the roster position unchanged.
    public func subscribe(_ pluginID: String, origin: DeviceMicOrigin) async {
        if let index = listeners.firstIndex(where: { $0.pluginID == pluginID }) {
            guard listeners[index].origin != origin else { return }
            listeners[index] = DeviceMicListener(pluginID: pluginID, origin: origin)
        } else {
            listeners.append(DeviceMicListener(pluginID: pluginID, origin: origin))
        }
        publishSnapshot()
        logHandler("micAccess subscribed plugin=\(pluginID) origin=\(origin.rawValue)", .info)
    }

    /// Unsubscribe: voluntary unsubscription and connection closure both go through here, and no termination event is sent.
    public func unsubscribe(_ pluginID: String) async {
        guard listeners.contains(where: { $0.pluginID == pluginID }) else { return }
        listeners.removeAll { $0.pluginID == pluginID }
        publishSnapshot()
        logHandler("micAccess unsubscribed plugin=\(pluginID)", .info)
    }

    /// Terminate all subscriptions of a source, each termination going into the termination stream: the device is unavailable (disconnected, maintenance), or this source's
    /// capture failed to start or ended midway while subscribers still exist.
    public func endAll(origin: DeviceMicOrigin, reason: DeviceMicReason) async {
        let ended = listeners.filter { $0.origin == origin }
        guard !ended.isEmpty else { return }
        listeners.removeAll { $0.origin == origin }
        publishSnapshot()
        for listener in ended {
            for continuation in terminationContinuations.values {
                continuation.yield(DeviceMicTermination(pluginID: listener.pluginID, reason: reason))
            }
        }
        logHandler(
            "micAccess endedAll origin=\(origin.rawValue) reason=\(reason.rawValue) count=\(ended.count)",
            .info)
    }

    private func publishSnapshot() {
        let snapshot = DeviceMicAccessSnapshot(listeners: listeners)
        for continuation in snapshotContinuations.values {
            continuation.yield(snapshot)
        }
    }

    private func removeSnapshotContinuation(_ id: UUID) {
        snapshotContinuations[id] = nil
    }

    private func removeTerminationContinuation(_ id: UUID) {
        terminationContinuations[id] = nil
    }
}
