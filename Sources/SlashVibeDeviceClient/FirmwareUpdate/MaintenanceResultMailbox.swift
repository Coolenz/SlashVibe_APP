import Foundation
import SlashVibeDeviceProtocols

/// Reply mailbox for the maintenance driver: waits on only one request at a time, and discards the previous request's leftover replies when a new request begins.
actor MaintenanceResultMailbox {
    private struct Waiter {
        let id: UUID
        let continuation: CheckedContinuation<USBMaintenanceResult, Error>
    }

    private let overflowError: any Error
    private var buffered: [USBMaintenanceResult] = []
    private var waiter: Waiter?
    private var failure: (any Error)?

    init(overflowError: any Error) {
        self.overflowError = overflowError
    }

    func beginRequest() throws {
        if let failure { throw failure }
        precondition(waiter == nil, "A maintenance request started while a response wait is active.")
        buffered.removeAll(keepingCapacity: true)
    }

    func yield(_ result: USBMaintenanceResult) {
        guard failure == nil else { return }
        if let waiter {
            self.waiter = nil
            waiter.continuation.resume(returning: result)
        } else {
            guard buffered.count < 256 else {
                finish(overflowError)
                return
            }
            buffered.append(result)
        }
    }

    func finish(_ error: any Error) {
        guard failure == nil else { return }
        failure = error
        if let waiter {
            self.waiter = nil
            waiter.continuation.resume(throwing: error)
        }
    }

    func next() async throws -> USBMaintenanceResult {
        if let failure { throw failure }
        if !buffered.isEmpty { return buffered.removeFirst() }
        let id = UUID()
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                precondition(waiter == nil, "A maintenance request allows one outstanding response wait.")
                waiter = Waiter(id: id, continuation: continuation)
            }
        } onCancel: {
            Task { await self.cancelWaiter(id: id) }
        }
    }

    private func cancelWaiter(id: UUID) {
        guard waiter?.id == id else { return }
        let cancelled = waiter
        waiter = nil
        cancelled?.continuation.resume(throwing: CancellationError())
    }
}
