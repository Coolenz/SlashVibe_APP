import Foundation
import SlashVibeDeviceProtocols
import SlashVibeDomain

/// Account subscription quota source with the Codex app-server as the source of truth.
///
/// Reads once immediately after startup and updates the 5h / 7d windows by low-frequency polling. A read failure publishes an explicit
/// "unavailable" snapshot, never keeping a stale balance that looks valid, and does not fall back to a local token estimate.
public final class CodexAppServerQuotaSource: AgentQuotaSource, @unchecked Sendable {
    public let snapshots: AsyncStream<AgentQuotaSnapshot>

    private let continuation: AsyncStream<AgentQuotaSnapshot>.Continuation
    private let client: any CodexRateLimitsSource
    private let refreshInterval: Duration
    private var task: Task<Void, Never>?
    private var isStopped = false

    public init(
        client: any CodexRateLimitsSource,
        refreshInterval: Duration = .seconds(60)
    ) {
        self.client = client
        self.refreshInterval = refreshInterval
        let (stream, continuation) = AsyncStream.makeStream(of: AgentQuotaSnapshot.self)
        snapshots = stream
        self.continuation = continuation
    }

    public func activate() {
        if isStopped {
            preconditionFailure("activate() after shutdown(): quota source has been finalized and cannot be revived")
        }
        guard task == nil else { return }
        task = Task { [weak self, client, refreshInterval] in
            while !Task.isCancelled {
                guard let self else { return }
                if let payload = try? await client.readRateLimits(),
                   let snapshot = CodexIPCQuotaPayloadParser.parseReadResponse(payload: payload) {
                    guard !Task.isCancelled else { return }
                    continuation.yield(snapshot)
                } else {
                    guard !Task.isCancelled else { return }
                    continuation.yield(CodexIPCQuotaPayloadParser.unavailableSnapshot())
                }
                try? await Task.sleep(for: refreshInterval)
            }
        }
    }

    /// Gate deactivation: stop polling and the app-server subprocess, but keep the snapshot stream for reactivation to reuse.
    public func deactivate() async {
        let runningTask = task
        task = nil
        runningTask?.cancel()
        await runningTask?.value
        await client.deactivate()
    }

    /// Process exit path: permanently ends the snapshot stream. Terminal state: afterwards a revive via activate() crashes directly.
    public func shutdown() async {
        isStopped = true
        await deactivate()
        continuation.finish()
    }
}
