import Foundation
import SlashVibeDomain
import SlashVibeDeviceProtocols

/// Single-response slot shared by light maintenance queries: registered before the write, and either the reply or the timeout may arrive first.
actor CDCLightQueryResponse<Value: Sendable> {
    private var result: Result<Value, Error>?
    private var continuation: CheckedContinuation<Value, Error>?

    func resolve(_ result: Result<Value, Error>) {
        guard self.result == nil else { return }
        self.result = result
        continuation?.resume(with: result)
        continuation = nil
    }

    func wait() async throws -> Value {
        try Task.checkCancellation()
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                if let result { continuation.resume(with: result) }
                else {
                    precondition(self.continuation == nil)
                    self.continuation = continuation
                }
            }
        } onCancel: {
            Task { await self.resolve(.failure(CancellationError())) }
        }
    }
}
