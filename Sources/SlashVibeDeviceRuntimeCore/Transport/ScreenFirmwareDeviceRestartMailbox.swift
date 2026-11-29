import Foundation
import SlashVibeDomain
import SlashVibeDeviceProtocols

actor ScreenFirmwareDeviceRestartMailbox {
    private struct Waiter {
        let id: UUID
        let continuation: CheckedContinuation<Void, Error>
    }

    private var result: Result<Void, ScreenFirmwareDeviceRestartError>?
    private var waiter: Waiter?

    func acknowledge() {
        resolve(.success(()))
    }

    func finish(_ error: ScreenFirmwareDeviceRestartError) {
        resolve(.failure(error))
    }

    func wait(timeout: Duration) async throws {
        if let result { return try result.get() }
        let id = UUID()
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                if let result {
                    continuation.resume(with: result)
                } else {
                    precondition(waiter == nil, "Firmware restart allows one waiter.")
                    waiter = Waiter(id: id, continuation: continuation)
                    Task {
                        try? await Task.sleep(for: timeout)
                        self.timeout(id: id)
                    }
                }
            }
        } onCancel: {
            Task { await self.cancelWaiter(id: id) }
        }
    }

    private func resolve(_ result: Result<Void, ScreenFirmwareDeviceRestartError>) {
        guard self.result == nil else { return }
        self.result = result
        if let waiter {
            self.waiter = nil
            waiter.continuation.resume(with: result)
        }
    }

    private func cancelWaiter(id: UUID) {
        guard waiter?.id == id else { return }
        let cancelled = waiter
        waiter = nil
        cancelled?.continuation.resume(throwing: CancellationError())
    }

    private func timeout(id: UUID) {
        guard waiter?.id == id, result == nil else { return }
        resolve(.failure(.responseTimeout))
    }
}
