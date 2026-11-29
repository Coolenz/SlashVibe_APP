import Foundation
import SlashVibeDeviceProtocols
import Testing
@testable import SlashVibeInfrastructure
@testable import SlashVibeDeviceRuntimeCore

/// Guards the fan-out contract of StreamFanout (AsyncStream single-consumer semantics, single source of rules see
/// SlashVibeInfrastructure/AGENTS.md): independent new streams do not steal from each other, snapshot replay comes before live
/// delivery, cancelling only terminates its own subscription, and finish on a lock-holding path does not self-deadlock.
@Suite struct StreamFanoutTests {

    /// Subscription collector (lock-protected array + polling wait).
    final class Collector<Element>: @unchecked Sendable {
        private let lock = NSLock()
        private var storage: [Element] = []

        func append(_ element: Element) {
            lock.lock()
            storage.append(element)
            lock.unlock()
        }

        var values: [Element] {
            lock.lock()
            defer { lock.unlock() }
            return storage
        }

        func waitForCount(_ expected: Int, timeout: TimeInterval = 2) async throws {
            let deadline = Date().addingTimeInterval(timeout)
            while Date() < deadline {
                if values.count >= expected { return }
                try await Task.sleep(for: .milliseconds(5))
            }
        }
    }

    /// Pull the lock-holding section into a synchronous method: NSLock is unavailable in an async context, matching the
    /// call shape of the real owner (subscription / producer threads enter holding the lock, the consumer side only holds the stream).
    private func subscribe(
        _ fanout: StreamFanout<Int>,
        lock: NSLock
    ) -> AsyncStream<Int> {
        lock.lock()
        defer { lock.unlock() }
        return fanout.subscribeLocked(replay: [], bufferingPolicy: .bufferingNewest(8))
    }

    private func publish(_ fanout: StreamFanout<Int>, lock: NSLock, _ element: Int) {
        lock.lock()
        defer { lock.unlock() }
        fanout.publishLocked(element)
    }

    private func replaceCancelledAdmissionOwner(
        _ fanout: StreamFanout<Int>, lock: NSLock,
        consumer: Task<Void, Never>, exited: DispatchSemaphore
    ) throws -> AsyncStream<Int> {
        try lock.withLock {
            consumer.cancel()
            try #require(exited.wait(timeout: .now() + 2) == .success)
            return fanout.subscribeLocked(replay: [], bufferingPolicy: .bufferingNewest(2), admissionCapacity: 2)
        }
    }

    @Test
    func replacementAdmissionOwnerReceivesReliableEventsBeforeOldCleanupCanRun() async throws {
        let lock = NSLock()
        let fanout = StreamFanout<Int>(lock: lock)
        let first = lock.withLock {
            fanout.subscribeLocked(replay: [], bufferingPolicy: .bufferingNewest(2), admissionCapacity: 2)
        }
        let exited = DispatchSemaphore(value: 0)
        let consumer = Task.detached {
            defer { exited.signal() }
            var iterator = first.makeAsyncIterator()
            _ = await iterator.next()
        }
        let replacement = try replaceCancelledAdmissionOwner(fanout, lock: lock, consumer: consumer, exited: exited)
        await consumer.value
        try #require(lock.withLock { fanout.publishAdmittedLocked(1) })
        try #require(lock.withLock { fanout.publishAdmittedLocked(2) })
        #expect(lock.withLock { fanout.publishAdmittedLocked(3) } == false)
        var iterator = replacement.makeAsyncIterator()
        #expect(await iterator.next() == 1)
        #expect(await iterator.next() == 2)
        for _ in 0..<10 { await Task.yield() }
        try #require(lock.withLock { fanout.publishAdmittedLocked(4) })
        #expect(await iterator.next() == 4)
        lock.withLock { fanout.finishAllLocked() }
    }


    private func subscribeWithReplayThenPublish(
        _ fanout: StreamFanout<Int>,
        lock: NSLock
    ) -> AsyncStream<Int> {
        lock.lock()
        defer { lock.unlock() }
        let stream = fanout.subscribeLocked(replay: [1, 2], bufferingPolicy: .bufferingNewest(8))
        fanout.publishLocked(3)
        return stream
    }

    @Test
    func replayArrivesBeforeLivePublishes() async throws {
        let lock = NSLock()
        let fanout = StreamFanout<Int>(lock: lock)

        // Take by count rather than for-await until the stream ends: in the normal case of the subscriber disconnecting actively the stream does not terminate,
        // and unbounded iteration would hang forever.
        let stream = subscribeWithReplayThenPublish(fanout, lock: lock)
        var received: [Int] = []
        var iterator = stream.makeAsyncIterator()
        for _ in 0..<3 {
            received.append(await iterator.next() ?? -1)
        }
        #expect(received == [1, 2, 3])
    }

    @Test
    func cancelledSubscriberIsSweptWhileOthersKeepReceiving() async throws {
        let lock = NSLock()
        let fanout = StreamFanout<Int>(lock: lock)

        let collectedA = Collector<Int>()
        let collectedB = Collector<Int>()
        let consumerA = Task { [collectedA] in
            for await element in subscribe(fanout, lock: lock) {
                collectedA.append(element)
            }
        }
        let consumerB = Task { [collectedB] in
            for await element in subscribe(fanout, lock: lock) {
                collectedB.append(element)
            }
        }
        try await Task.sleep(for: .milliseconds(20))

        publish(fanout, lock: lock, 1)
        try await collectedA.waitForCount(1)
        consumerA.cancel()
        try await Task.sleep(for: .milliseconds(20))

        publish(fanout, lock: lock, 2)

        try await collectedB.waitForCount(2)
        consumerB.cancel()
        #expect(collectedA.values == [1])
        #expect(collectedB.values == [1, 2])

        // Several independent subscribers do not contend: each receives every element.
        let sharedLock = NSLock()
        let sharedFanout = StreamFanout<Int>(lock: sharedLock)
        let fanoutA = Collector<Int>()
        let fanoutB = Collector<Int>()
        let sharedConsumerA = Task { [fanoutA] in
            for await element in subscribe(sharedFanout, lock: sharedLock) {
                fanoutA.append(element)
            }
        }
        let fanoutConsumerB = Task { [fanoutB] in
            for await element in subscribe(sharedFanout, lock: sharedLock) {
                fanoutB.append(element)
            }
        }
        try await Task.sleep(for: .milliseconds(20))
        publish(sharedFanout, lock: sharedLock, 1)
        publish(sharedFanout, lock: sharedLock, 2)
        try await fanoutA.waitForCount(2)
        try await fanoutB.waitForCount(2)
        sharedConsumerA.cancel()
        fanoutConsumerB.cancel()
        #expect(fanoutA.values == [1, 2])
        #expect(fanoutB.values == [1, 2])
    }

    /// Deadlock guard: the owner's termination path (shutdown / drift terminal state) finishes
    /// all subscribers on a lock-holding path. This case hangs when the removal discipline regresses (onTermination synchronously re-acquires the borrowed lock).
    private func lifecycleFinishedUnderLock(
        _ fanout: StreamFanout<Int>,
        lock: NSLock
    ) -> AsyncStream<Int> {
        lock.lock()
        defer { lock.unlock() }
        let stream = fanout.subscribeLocked(replay: [], bufferingPolicy: .bufferingNewest(4))
        fanout.publishLocked(1)
        fanout.finishAllLocked()
        return stream
    }

    @Test
    func finishAllUnderHeldLockTerminatesWithoutDeadlock() async throws {
        let lock = NSLock()
        let fanout = StreamFanout<Int>(lock: lock)

        let stream = lifecycleFinishedUnderLock(fanout, lock: lock)
        var received: [Int] = []
        for await element in stream {
            received.append(element)
        }
        #expect(received == [1])

        // The admission channel likewise: subscribe + finishAll inside the locked section must not self-deadlock, and the subscriber ends immediately.
        let admissionLock = NSLock()
        let admissionFanout = StreamFanout<Int>(lock: admissionLock)
        let admissionStream = admissionLock.withLock {
            let stream = admissionFanout.subscribeLocked(
                replay: [], bufferingPolicy: .bufferingNewest(1), admissionCapacity: 1)
            admissionFanout.finishAllLocked()
            return stream
        }
        var admissionIterator = admissionStream.makeAsyncIterator()
        #expect(await admissionIterator.next() == nil)
    }

}
