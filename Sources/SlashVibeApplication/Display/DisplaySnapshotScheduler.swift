import Foundation
import SlashVibeDeviceProtocols
import SlashVibeDomain

struct DisplaySnapshotSchedulerMetricsSummary: Sendable, Equatable {
    var sampleCount: Int
    var coalescedRequestCount: Int
    var maximumCoalescedRequestCount: Int
    var maximumPendingMilliseconds: UInt64
}

struct DisplaySnapshotSchedulerMetrics: Sendable {
    private static let sampleCapacity = 32
    private static let reportingIntervalNanoseconds: UInt64 = 60_000_000_000

    private var firstSampleUptimeNanoseconds: UInt64?
    private var summary = DisplaySnapshotSchedulerMetricsSummary(
        sampleCount: 0,
        coalescedRequestCount: 0,
        maximumCoalescedRequestCount: 0,
        maximumPendingMilliseconds: 0
    )

    mutating func record(
        pendingMilliseconds: UInt64,
        coalescedRequestCount: Int,
        nowUptimeNanoseconds: UInt64
    ) -> DisplaySnapshotSchedulerMetricsSummary? {
        if firstSampleUptimeNanoseconds == nil {
            firstSampleUptimeNanoseconds = nowUptimeNanoseconds
        }
        summary.sampleCount += 1
        summary.coalescedRequestCount += max(0, coalescedRequestCount)
        summary.maximumCoalescedRequestCount = max(
            summary.maximumCoalescedRequestCount,
            coalescedRequestCount
        )
        summary.maximumPendingMilliseconds = max(
            summary.maximumPendingMilliseconds,
            pendingMilliseconds
        )

        let elapsed = nowUptimeNanoseconds &- (firstSampleUptimeNanoseconds ?? nowUptimeNanoseconds)
        guard summary.sampleCount >= Self.sampleCapacity
                || elapsed >= Self.reportingIntervalNanoseconds else {
            return nil
        }
        let completed = summary
        self = Self()
        return completed
    }
}

@MainActor
final class DisplaySnapshotScheduler {
    typealias Rebuild = @MainActor (_ reason: String, _ forceSend: Bool) -> Void
    typealias Send = @MainActor (_ force: Bool, _ reason: String) async -> Bool

    private let sleepClock: any SleepClock
    private let logHandler: (@Sendable (String, LogLevel) -> Void)?
    private let rebuildDebounceDuration: Duration
    private let rebuildMinimumInterval: TimeInterval
    private var pendingRebuildTask: Task<Void, Never>?
    private var pendingRebuildGeneration: UInt64 = 0
    private var pendingRebuildReason = "update"
    private var pendingSendTask: Task<Void, Never>?
    private var pendingSendGeneration: UInt64 = 0
    private var pendingSendRequested = false
    private var pendingSendForce = false
    private var pendingSendReason = "update"
    private var pendingSendRequestedAt: UInt64?
    private var pendingSendCoalescedRequestCount = 0
    private var sendMetrics = DisplaySnapshotSchedulerMetrics()
    private var lastRebuiltUptime: TimeInterval = 0

    init(
        sleepClock: any SleepClock,
        rebuildDebounceDuration: Duration,
        rebuildMinimumInterval: TimeInterval,
        logHandler: (@Sendable (String, LogLevel) -> Void)? = nil
    ) {
        self.sleepClock = sleepClock
        self.logHandler = logHandler
        self.rebuildDebounceDuration = rebuildDebounceDuration
        self.rebuildMinimumInterval = max(0, rebuildMinimumInterval)
    }

    deinit {
        pendingRebuildTask?.cancel()
        pendingSendTask?.cancel()
    }

    func scheduleRebuild(reason: String, forceSend: Bool, perform: @escaping Rebuild) {
        if forceSend {
            pendingRebuildGeneration &+= 1
            pendingRebuildTask?.cancel()
            pendingRebuildTask = nil
            pendingRebuildReason = reason
            perform(reason, true)
            return
        }
        pendingRebuildReason = reason
        guard pendingRebuildTask == nil else { return }
        pendingRebuildGeneration &+= 1
        let generation = pendingRebuildGeneration
        pendingRebuildTask = Task { [weak self] in
            guard let self else { return }
            do {
                try await sleepClock.sleep(for: rebuildDebounceDuration)
                let remaining = rebuildMinimumInterval
                    - (ProcessInfo.processInfo.systemUptime - lastRebuiltUptime)
                if remaining > 0 {
                    try await sleepClock.sleep(
                        for: .milliseconds(Int64((remaining * 1_000).rounded(.up)))
                    )
                }
            } catch {
                if pendingRebuildGeneration == generation {
                    pendingRebuildTask = nil
                }
                return
            }
            guard pendingRebuildGeneration == generation else { return }
            let reason = pendingRebuildReason
            pendingRebuildTask = nil
            perform(reason, false)
        }
    }

    func noteRebuilt() {
        lastRebuiltUptime = ProcessInfo.processInfo.systemUptime
    }

    func scheduleSend(force: Bool, reason: String, perform: @escaping Send) {
        let now = DispatchTime.now().uptimeNanoseconds
        if pendingSendRequested {
            pendingSendCoalescedRequestCount += 1
        } else {
            pendingSendRequestedAt = now
        }
        pendingSendRequested = true
        pendingSendForce = pendingSendForce || force
        pendingSendReason = reason
        guard pendingSendTask == nil else { return }
        pendingSendGeneration &+= 1
        let generation = pendingSendGeneration
        pendingSendTask = Task { [weak self] in
            guard let self else { return }
            do {
                try await sleepClock.sleep(for: .milliseconds(80))
            } catch {
                if pendingSendGeneration == generation {
                    pendingSendTask = nil
                }
                return
            }
            guard !Task.isCancelled, pendingSendGeneration == generation else { return }
            while !Task.isCancelled, pendingSendGeneration == generation {
                let force = pendingSendForce
                let reason = pendingSendReason
                let requestedAt = pendingSendRequestedAt
                let coalescedRequestCount = pendingSendCoalescedRequestCount
                let startedAt = DispatchTime.now().uptimeNanoseconds
                let pendingMilliseconds = requestedAt.map {
                    (startedAt &- $0) / 1_000_000
                } ?? 0
                pendingSendRequested = false
                pendingSendForce = false
                pendingSendRequestedAt = nil
                pendingSendCoalescedRequestCount = 0
                if let summary = sendMetrics.record(
                    pendingMilliseconds: pendingMilliseconds,
                    coalescedRequestCount: coalescedRequestCount,
                    nowUptimeNanoseconds: startedAt
                ) {
                    logHandler?(
                        "Screen snapshot scheduler aggregate samples=\(summary.sampleCount) coalesced=\(summary.coalescedRequestCount) coalesced_max=\(summary.maximumCoalescedRequestCount) pending_ms_max=\(summary.maximumPendingMilliseconds)",
                        .info
                    )
                }
                let contentChanged = await perform(force, reason)
                guard pendingSendGeneration == generation, !Task.isCancelled else { return }
                guard contentChanged || pendingSendRequested else { break }
                await Task.yield()
            }
            if pendingSendGeneration == generation {
                pendingSendTask = nil
            }
        }
    }

    func cancel() -> [Task<Void, Never>] {
        let tasks = [pendingRebuildTask, pendingSendTask].compactMap { $0 }
        tasks.forEach { $0.cancel() }
        pendingRebuildTask = nil
        pendingRebuildGeneration &+= 1
        pendingSendGeneration &+= 1
        pendingSendTask = nil
        pendingSendRequested = false
        pendingSendForce = false
        pendingSendRequestedAt = nil
        pendingSendCoalescedRequestCount = 0
        return tasks
    }
}
