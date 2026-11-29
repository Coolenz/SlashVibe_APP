import Foundation
import SlashVibeDomain
import SlashVibeDeviceProtocols

final class CDCTimedResponse<Value: Sendable>: @unchecked Sendable {
    private struct Waiter {
        let id: UUID
        let deadline: UInt64
        let continuation: CheckedContinuation<Value?, Never>
        let timer: DispatchSourceTimer
    }

    private let lock = NSLock()
    private var response: (value: Value, receivedAt: UInt64)?
    private var waiter: Waiter?

    func wait(timeout: Duration) async -> Value? {
        await withCheckedContinuation { continuation in
            lock.lock()
            if let response {
                lock.unlock()
                continuation.resume(returning: response.value)
                return
            }
            precondition(waiter == nil, "A reliable request may have only one active waiter.")
            let id = UUID()
            let components = timeout.components
            let seconds = max(0, Double(components.seconds) + Double(components.attoseconds) / 1e18)
            let interval = UInt64(min(seconds * 1e9, Double(Int.max)))
            let deadline = DispatchTime.now().uptimeNanoseconds &+ interval
            let timer = DispatchSource.makeTimerSource(queue: .global(qos: .userInitiated))
            timer.schedule(deadline: DispatchTime(uptimeNanoseconds: deadline))
            timer.setEventHandler { [weak self] in self?.expire(id: id) }
            waiter = Waiter(id: id, deadline: deadline, continuation: continuation, timer: timer)
            timer.resume()
            lock.unlock()
        }
    }

    /// The value received so far; nil when there is no result yet. A long transaction uses it before teardown to observe a terminal state that arrived early.
    func recordedValue() -> Value? {
        lock.withLock { response?.value }
    }

    func record(_ value: Value, receivedAt: UInt64) {
        lock.lock()
        guard response == nil else {
            lock.unlock()
            return
        }
        response = (value, receivedAt)
        let pending = waiter
        waiter = nil
        pending?.timer.cancel()
        lock.unlock()
        // Timeout arbitration uses the moment the I/O was recorded; the caller resuming scheduling does not change a result already received.
        if let pending {
            pending.continuation.resume(returning: receivedAt <= pending.deadline ? value : nil)
        }
    }

    private func expire(id: UUID) {
        lock.lock()
        guard let pending = waiter, pending.id == id else {
            lock.unlock()
            return
        }
        waiter = nil
        pending.timer.cancel()
        let value = response.flatMap { $0.receivedAt <= pending.deadline ? $0.value : nil }
        lock.unlock()
        pending.continuation.resume(returning: value)
    }
}
