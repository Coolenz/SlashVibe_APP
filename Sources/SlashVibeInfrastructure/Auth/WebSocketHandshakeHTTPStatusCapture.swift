import Foundation
import SlashVibeDeviceProtocols

/// Captures the HTTP status code from a failed WebSocket upgrade handshake.
final class WebSocketHandshakeHTTPStatusCapture: NSObject, URLSessionTaskDelegate, @unchecked Sendable {
    private let completionGrace: TimeInterval
    private let lock = NSLock()
    private var httpStatusCode: Int?
    private var completionContinuations: [CheckedContinuation<Void, Never>] = []

    init(completionGrace: TimeInterval = 2) {
        self.completionGrace = completionGrace
    }

    func urlSession(_: URLSession, task: URLSessionTask, didCompleteWithError _: Error?) {
        guard let response = task.response as? HTTPURLResponse else { return }

        lock.lock()
        httpStatusCode = response.statusCode
        lock.unlock()
        resumeAllContinuations()
    }

    func waitForTaskCompletion() async {
        if httpStatusCode != nil {
            return
        }

        await withTaskGroup(of: Void.self) { group in
            group.addTask {
                await self.waitForDelegateCallback()
            }
            group.addTask {
                try? await Task.sleep(for: .seconds(self.completionGrace))
                self.resumeAllContinuations()
            }
            await group.waitForAll()
        }
    }

    private func waitForDelegateCallback() async {
        await withTaskCancellationHandler {
            await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
                lock.lock()
                if httpStatusCode != nil {
                    lock.unlock()
                    continuation.resume()
                    return
                }
                completionContinuations.append(continuation)
                lock.unlock()
            }
        } onCancel: {
            self.resumeAllContinuations()
        }
    }

    private func resumeAllContinuations() {
        lock.lock()
        let continuations = completionContinuations
        completionContinuations = []
        lock.unlock()

        for continuation in continuations {
            continuation.resume()
        }
    }

    func unauthorizedErrorIfNeeded() -> AuthenticatedURLSessionError? {
        lock.lock()
        defer { lock.unlock() }
        guard httpStatusCode == 401 else { return nil }
        return .unauthorized(httpStatusCode: 401)
    }
}
