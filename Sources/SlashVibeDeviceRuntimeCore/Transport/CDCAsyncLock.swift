import Foundation
import SlashVibeDeviceProtocols
import OSLog

actor CDCAsyncLock {
    private struct Waiter {
        let id: UUID
        let resume: (Result<Void, Error>, UInt64) -> Void
    }

    private var locked = false
    private var interactiveWaiters: [Waiter] = []
    private var backgroundWaiters: [Waiter] = []

    func acquire(priority: CDCWritePriority = .snapshot) async -> UInt64 {
        if !locked {
            locked = true
            return DispatchTime.now().uptimeNanoseconds
        }
        return await withCheckedContinuation { continuation in
            enqueue(
                Waiter(id: UUID(), resume: { _, grantedAt in
                    continuation.resume(returning: grantedAt)
                }),
                priority: priority
            )
        }
    }

    func acquireCancellable(priority: CDCWritePriority) async throws -> UInt64 {
        try Task.checkCancellation()
        if !locked {
            locked = true
            return DispatchTime.now().uptimeNanoseconds
        }
        let id = UUID()
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<UInt64, Error>) in
                enqueue(
                    Waiter(id: id, resume: { result, grantedAt in
                        continuation.resume(with: result.map { grantedAt })
                    }),
                    priority: priority
                )
            }
        } onCancel: {
            Task { await self.cancelWaiter(id) }
        }
    }

    private func enqueue(_ waiter: Waiter, priority: CDCWritePriority) {
        switch priority {
        case .control: interactiveWaiters.append(waiter)
        case .snapshot: backgroundWaiters.append(waiter)
        }
    }

    private func cancelWaiter(_ id: UUID) {
        let now = DispatchTime.now().uptimeNanoseconds
        if let index = interactiveWaiters.firstIndex(where: { $0.id == id }) {
            interactiveWaiters.remove(at: index).resume(.failure(CancellationError()), now)
        } else if let index = backgroundWaiters.firstIndex(where: { $0.id == id }) {
            backgroundWaiters.remove(at: index).resume(.failure(CancellationError()), now)
        }
    }

    func release() {
        let grantedAt = DispatchTime.now().uptimeNanoseconds
        if !interactiveWaiters.isEmpty {
            interactiveWaiters.removeFirst().resume(.success(()), grantedAt)
            return
        }
        if !backgroundWaiters.isEmpty {
            backgroundWaiters.removeFirst().resume(.success(()), grantedAt)
            return
        }
        locked = false
    }
}
