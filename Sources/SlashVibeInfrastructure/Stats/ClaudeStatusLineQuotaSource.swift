import Foundation
import SlashVibeDomain
import SlashVibeDeviceProtocols

/// Claude quota adapter: receives statusLine pushes and the Desktop usage cache, and does not enter the session hook chain.
/// The latest snapshot is still held by the Application's AgentQuotaCoordinator.
public actor ClaudeStatusLineQuotaSource: AgentQuotaSource {
    public nonisolated let snapshots: AsyncStream<AgentQuotaSnapshot>
    private let continuation: AsyncStream<AgentQuotaSnapshot>.Continuation
    private let transport: HookTransport
    private var consumer: Task<Void, Never>?
    private var disconnectConsumer: Task<Void, Never>?
    private var isActive = false
    private var isStopped = false
    private let cache: ClaudeQuotaCache?
    private var latest: AgentQuotaSnapshot?
    private var expirationTask: Task<Void, Never>?
    private let desktopUsage: ClaudeDesktopUsageCacheReader?
    private var usageTask: Task<Void, Never>?
    private var activationID = UUID()
    private var lastBridgeObservation: Date?
    private var latestDesktopScope: String?
    private var hasLoggedDesktopUnavailable = false

    public init(
        transport: HookTransport, cache: ClaudeQuotaCache? = nil,
        desktopUsage: ClaudeDesktopUsageCacheReader? = nil
    ) {
        self.transport = transport
        self.cache = cache
        self.desktopUsage = desktopUsage
        (snapshots, continuation) = AsyncStream.makeStream(bufferingPolicy: .bufferingNewest(1))
    }

    public func activate() async {
        if isStopped {
            preconditionFailure("activate() after shutdown(): quota source has been finalized and cannot be revived")
        }
        guard !isActive else { return }
        isActive = true
        activationID = UUID()
        restoreCache()
        // Keep the single iterator; after deactivate the same AsyncStream cannot be canceled and resubscribed.
        if consumer == nil {
            let frames = transport.frames
            consumer = Task { [weak self] in
                for await (_, frame) in frames {
                    await self?.ingest(frame)
                }
            }
            let disconnects = transport.connectionLost
            disconnectConsumer = Task {
                // Every statusLine is a short-lived connection; EOF does not mean usage is invalid.
                for await _ in disconnects {}
            }
        }
        await transport.activate()
        startUsagePolling()
    }

    public func deactivate() async {
        isActive = false
        activationID = UUID()
        usageTask?.cancel()
        usageTask = nil
        expirationTask?.cancel()
        expirationTask = nil
        latest = nil
        lastBridgeObservation = nil
        latestDesktopScope = nil
        continuation.yield(unavailable())
        await transport.deactivate()
    }

    public func shutdown() async {
        isStopped = true
        isActive = false
        activationID = UUID()
        usageTask?.cancel()
        usageTask = nil
        expirationTask?.cancel()
        await transport.shutdown()
        await consumer?.value
        await disconnectConsumer?.value
        consumer = nil
        disconnectConsumer = nil
        continuation.finish()
    }

    private func ingest(_ frame: HookIngestFrame) {
        guard frame.provider == .claudeCode else { return }
        ingestPayload(frame.payload, observedAt: frame.observedAt)
    }

    func ingestPayload(_ payload: Data, observedAt: Date) {
        guard isActive, !isStopped,
              let body = try? JSONSerialization.jsonObject(with: payload) as? [String: Any],
              body["rate_limits"] is [String: Any],
              let snapshot = ClaudeStatusLineQuotaParser.parse(payload, observedAt: observedAt)
        else { return }
        if let latest, latest.observedAt > observedAt { return }
        do { try cache?.save(snapshot) } catch {
            SlashVibeLog.log("Claude quota cache write failed", category: .agent, level: .warning)
        }
        latest = snapshot
        lastBridgeObservation = observedAt
        latestDesktopScope = nil
        continuation.yield(snapshot)
        scheduleExpiration()
    }

    private func restoreCache() {
        guard isActive else { return }
        do {
            let restored = try cache?.restore(
                now: Date(), desktopScope: try? desktopUsage?.currentScope()
            )
            latest = restored?.snapshot
            latestDesktopScope = restored?.desktopScope
        } catch {
            latest = nil
            latestDesktopScope = nil
            SlashVibeLog.log("Claude quota cache unavailable", category: .agent, level: .warning)
        }
        continuation.yield(latest ?? unavailable())
        scheduleExpiration()
    }

    func expireWindows(at now: Date) {
        guard isActive, var snapshot = latest else { return }
        if let reset = snapshot.primary?.resetsAt, reset <= now { snapshot.primary = nil }
        if let reset = snapshot.secondary?.resetsAt, reset <= now { snapshot.secondary = nil }
        guard snapshot.primary != latest?.primary || snapshot.secondary != latest?.secondary else {
            scheduleExpiration()
            return
        }
        snapshot.observedAt = now
        latest = snapshot
        continuation.yield(snapshot)
        scheduleExpiration()
    }

    private func scheduleExpiration() {
        expirationTask?.cancel()
        expirationTask = nil
        guard isActive,
              let reset = [latest?.primary?.resetsAt, latest?.secondary?.resetsAt].compactMap({ $0 }).min()
        else { return }
        expirationTask = Task { [weak self] in
            do {
                try await Task.sleep(for: .seconds(min(86_400, max(0.05, reset.timeIntervalSinceNow))))
            } catch { return }
            guard !Task.isCancelled else { return }
            await self?.expireWindows(at: Date())
        }
    }

    private func unavailable() -> AgentQuotaSnapshot {
        AgentQuotaSnapshot(agentId: ClaudeStatusLineQuotaParser.agentID, observedAt: Date())
    }

    private func startUsagePolling() {
        guard isActive, !isStopped, desktopUsage != nil, usageTask == nil else { return }
        let id = activationID
        usageTask = Task { [weak self] in
            while !Task.isCancelled {
                guard let self else { return }
                let delay = await self.refreshDesktopUsage(activationID: id)
                do { try await Task.sleep(for: .seconds(delay)) } catch { return }
            }
        }
    }

    @discardableResult
    func refreshDesktopUsage(activationID expectedID: UUID? = nil) async -> TimeInterval {
        let id = expectedID ?? activationID
        guard isActive, !isStopped, id == activationID, let desktopUsage else { return 15 }
        if let lastBridgeObservation, lastBridgeObservation.timeIntervalSinceNow > -120,
           latest?.primary != nil, latest?.secondary != nil { return 15 }
        let previousBridgeObservation = lastBridgeObservation
        do {
            let observation = try await desktopUsage.readObservation()
            let snapshot = observation.snapshot
            guard isActive, !isStopped, id == activationID,
                  previousBridgeObservation == lastBridgeObservation else { return 15 }
            guard observation.scope == (try desktopUsage.currentScope()) else {
                throw ClaudeDesktopUsageCacheReader.Failure.unavailable
            }
            hasLoggedDesktopUnavailable = false
            if latest?.primary == snapshot.primary, latest?.secondary == snapshot.secondary,
               latestDesktopScope == observation.scope { return 15 }
            do { try cache?.save(snapshot, desktopScope: observation.scope) } catch {
                SlashVibeLog.log("Claude quota cache write failed", category: .agent, level: .warning)
            }
            latest = snapshot
            latestDesktopScope = observation.scope
            continuation.yield(snapshot)
            SlashVibeLog.log(
                "Claude Desktop quota observed primary_used=\(snapshot.primary?.usedPercent ?? -1) secondary_used=\(snapshot.secondary?.usedPercent ?? -1)",
                category: .agent, level: .info
            )
            scheduleExpiration()
        } catch {
            guard isActive, !isStopped, id == activationID, !Task.isCancelled else { return 15 }
            if !hasLoggedDesktopUnavailable {
                SlashVibeLog.log("Claude Desktop usage cache unavailable", category: .agent, level: .info)
                hasLoggedDesktopUnavailable = true
            }
            if let latestDesktopScope, let currentScope = try? desktopUsage.currentScope(),
               latestDesktopScope != currentScope {
                latest = nil
                self.latestDesktopScope = nil
                continuation.yield(unavailable())
                scheduleExpiration()
            } else {
                expireWindows(at: Date())
            }
        }
        return 15
    }
}
