import Foundation
import SlashVibeDeviceProtocols
import SlashVibeApplication
import SlashVibeDomain
import Testing

/// Publishing invariant of the Coordinator probe batch entry (docs/architecture/state-and-data-flow.md, "One mutation, one
/// publish"): one probe round yields one batch of events (sharing the beat time within the batch), reduced one by one with
/// one consolidated publish — snapshot subscribers receive a new snapshot only once per beat.
@Suite struct AgentMonitorCoordinatorLivenessIngestTests {

    private let sessionID = SessionID(product: .codex, productSessionID: "beat")
    private let startedAt = Date(timeIntervalSince1970: 1_783_000_000)

    @Test
    func livenessBatchIngestPublishesSingleSnapshot() async throws {
        let coordinator = makeAgentMonitorCoordinatorForTest()
        let source = BufferedObservationSource()
        await coordinator.attach(source)
        source.emit(startupClaim())
        try await waitUntil { await coordinator.latestSnapshot() != nil }

        // A new subscription first receives the current state (1 item); a batch of three alive events (same beat) adds only one publish.
        let stream = await coordinator.makeSnapshotStream()
        let counter = SnapshotCountBox()
        let consumer = Task { for await _ in stream { counter.add() } }
        defer { consumer.cancel() }

        let beat = startedAt.addingTimeInterval(10)
        let alive = SessionLivenessEvent(
            sessionID: sessionID,
            liveness: .alive(
                AgentProcessIdentity(pid: 7001, launchTime: nil, kind: .guiApp),
                reliability: .authoritative),
            checkedAt: beat)
        await coordinator.ingest([alive, alive, alive])

        try await waitUntil { counter.value >= 2 }
        // Nothing more may come for the batch. The stream is ended once the count has stood still for a moment, and the count
        // is final when the consumer has seen the stream end.
        await waitUntilTheCountStandsStill(counter)
        source.finish()
        await coordinator.shutdown()
        await consumer.value
        #expect(counter.value == 2, "One batch of probe events = one publish (initial state + this beat)")
    }

    private func startupClaim() -> [AgentObservation] {
        AgentPresenceClaim(
            sessionID: sessionID,
            operability: .anchorable(.application(.codexThread(id: "beat"))),
            descriptor: SessionDescriptorObservation(
                title: "Beat publish",
                workingDirectory: "/Users/user"
            ),
            occurredAt: startedAt
        ).persistedObservations(observedAt: startedAt.addingTimeInterval(1))
    }

    private func waitUntil(
        _ predicate: @escaping @Sendable () async -> Bool
    ) async throws {
        for _ in 0..<100 {
            if await predicate() { return }
            try await Task.sleep(for: .milliseconds(10))
        }
        throw WaitTimeoutError()
    }

    /// Waits until a quarter of a second passed without a new snapshot.
    private func waitUntilTheCountStandsStill(_ counter: SnapshotCountBox) async {
        var last = counter.value
        var lastChange = Date()
        while Date().timeIntervalSince(lastChange) < 0.25 {
            try? await Task.sleep(for: .milliseconds(10))
            let count = counter.value
            if count != last {
                last = count
                lastChange = Date()
            }
        }
    }
}

private struct WaitTimeoutError: Error {}

private final class SnapshotCountBox: @unchecked Sendable {
    private let lock = NSLock()
    private var count = 0

    func add() {
        lock.lock(); defer { lock.unlock() }
        count += 1
    }

    var value: Int {
        lock.lock(); defer { lock.unlock() }
        return count
    }
}
