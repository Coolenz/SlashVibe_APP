import Foundation
import SlashVibeDeviceProtocols
@testable import SlashVibeApplication
import SlashVibeDomain
import Testing

@MainActor
@Suite
struct DisplaySnapshotSchedulerTests {
    @Test
    func updateArrivingDuringSendIsDeliveredAsLatestFollowUp() async {
        let clock = SnapshotSchedulerImmediateClock()
        let gate = SnapshotSchedulerGate()
        let scheduler = DisplaySnapshotScheduler(
            sleepClock: clock,
            rebuildDebounceDuration: .zero,
            rebuildMinimumInterval: 0
        )
        var reasons: [String] = []

        scheduler.scheduleSend(force: false, reason: "first") { _, reason in
            reasons.append(reason)
            if reasons.count == 1 {
                await gate.wait()
            }
            return false
        }
        await waitUntil { reasons.count == 1 }
        scheduler.scheduleSend(force: false, reason: "second") { _, reason in
            reasons.append(reason)
            return false
        }
        await gate.release()
        await waitUntil { reasons.count == 2 }

        #expect(reasons == ["first", "second"])
    }

    @Test
    func pendingRequestsUseLatestReasonAndPreserveForce() async {
        let clock = SnapshotSchedulerManualClock()
        let scheduler = DisplaySnapshotScheduler(
            sleepClock: clock,
            rebuildDebounceDuration: .zero,
            rebuildMinimumInterval: 0
        )
        var sends: [(Bool, String)] = []

        scheduler.scheduleSend(force: false, reason: "first") { force, reason in
            sends.append((force, reason))
            return false
        }
        scheduler.scheduleSend(force: true, reason: "latest") { force, reason in
            sends.append((force, reason))
            return false
        }
        await clock.waitUntilSleeping()
        await clock.advance()
        await waitUntil { sends.count == 1 }

        #expect(sends.first?.0 == true)
        #expect(sends.first?.1 == "latest")
    }

    @Test
    func changedContentRetainsFollowUpWithoutExplicitRequest() async {
        let scheduler = DisplaySnapshotScheduler(
            sleepClock: SnapshotSchedulerImmediateClock(),
            rebuildDebounceDuration: .zero,
            rebuildMinimumInterval: 0
        )
        var sendCount = 0
        scheduler.scheduleSend(force: false, reason: "changed") { _, _ in
            sendCount += 1
            return sendCount == 1
        }
        await waitUntil { sendCount == 2 }
        #expect(sendCount == 2)
        for task in scheduler.cancel() {
            await task.value
        }
    }

    private func waitUntil(
        _ condition: @escaping @MainActor () -> Bool
    ) async {
        for _ in 0..<1_000 {
            if condition() { return }
            await Task.yield()
        }
        Issue.record("timed out waiting for scheduler condition")
    }
}

struct SnapshotSchedulerImmediateClock: SleepClock {
    func sleep(for duration: Duration) async throws {
        try Task.checkCancellation()
    }
}

actor SnapshotSchedulerManualClock: SleepClock {
    private var continuation: CheckedContinuation<Void, Error>?

    func sleep(for duration: Duration) async throws {
        try Task.checkCancellation()
        try await withCheckedThrowingContinuation { continuation in
            self.continuation = continuation
        }
    }

    func waitUntilSleeping() async {
        for _ in 0..<1_000 {
            if continuation != nil { return }
            await Task.yield()
        }
        Issue.record("timed out waiting for scheduler sleep")
    }

    func advance() {
        continuation?.resume()
        continuation = nil
    }
}

actor SnapshotSchedulerGate {
    private var continuation: CheckedContinuation<Void, Never>?
    private var released = false

    func wait() async {
        if released { return }
        await withCheckedContinuation { continuation in
            self.continuation = continuation
        }
    }

    func release() {
        released = true
        continuation?.resume()
        continuation = nil
    }
}
