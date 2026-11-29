import Foundation
import SlashVibeDeviceProtocols
import SlashVibeApplication
import SlashVibeDomain
import Testing

/// `SessionViewedFanout` outlet semantics verification: multi-source fan-in passthrough, subscription lifecycle.
/// Synthesis (establish × clear) is not at this layer — it belongs to the consumers (Island debug synthesizer / device).
@Suite struct SessionViewedFanoutTests {

    private let codexA = SessionID(product: .codex, productSessionID: "conv-a")
    private let claudeA = SessionID(product: .claudeCode, productSessionID: "sess-a")

    @Test func forwardsEventsFromAllSources() async throws {
        let sourceA = ViewedSourceStub()
        let sourceB = ViewedSourceStub()
        let outlet = SessionViewedFanout(viewedSources: [sourceA, sourceB])
        await outlet.activate()

        let recorder = ViewedRecorder()
        await recorder.start(outlet: outlet)
        await sourceA.yield(viewed(codexA, at: 1))
        await sourceB.yield(viewed(claudeA, at: 2))

        #expect(
            await recorder.waitFor { $0.count == 2 },
            "events from both sources pass through the outlet without distinguishing the source"
        )
    }

    @Test func multipleSubscribersEachReceiveEveryEvent() async throws {
        let source = ViewedSourceStub()
        let outlet = SessionViewedFanout(viewedSources: [source])
        await outlet.activate()

        let first = ViewedRecorder()
        let second = ViewedRecorder()
        await first.start(outlet: outlet)
        await second.start(outlet: outlet)
        await source.yield(viewed(codexA, at: 1))

        #expect(await first.waitFor { $0.count == 1 })
        #expect(await second.waitFor { $0.count == 1 }, "fan-out: each subscriber independently receives the full set")
    }

    @Test func shutdownFinishesStreams() async throws {
        let source = ViewedSourceStub()
        let outlet = SessionViewedFanout(viewedSources: [source])
        await outlet.activate()
        await outlet.shutdown()

        let recorder = ViewedRecorder()
        await recorder.start(outlet: outlet)
        await outlet.ingestViewed(viewed(codexA, at: 1))
        try await Task.sleep(nanoseconds: 100_000_000)

        let values = await recorder.snapshot()
        #expect(values.isEmpty, "a new subscription after termination ends immediately with zero values delivered")
    }

    // MARK: - Harness

    private func viewed(_ id: SessionID, at offset: TimeInterval) -> SessionViewedEvent {
        SessionViewedEvent(sessionID: id, viewedAt: Date(timeIntervalSince1970: 1_783_000_000 + offset))
    }
}

/// A viewed-source double that can inject events: the `viewed` stream is one-shot and is subscribed by the outlet after activation.
private final class ViewedSourceStub: SessionViewedSource, @unchecked Sendable {

    let viewed: AsyncStream<SessionViewedEvent>
    private let continuation: AsyncStream<SessionViewedEvent>.Continuation

    init() {
        (viewed, continuation) = AsyncStream.makeStream(
            of: SessionViewedEvent.self,
            bufferingPolicy: .bufferingNewest(64)
        )
    }

    func yield(_ event: SessionViewedEvent) {
        continuation.yield(event)
    }
}

/// Collector of the outlet stream subscription (Task inherits actor isolation, waitFor polls with a timeout).
/// start suspends until the subscription is actually registered (makeViewedStream returns) before releasing — events published before the subscription
/// is ready are dropped unbuffered by the outlet, so the test must set up the subscription first and then inject.
private actor ViewedRecorder {
    private var values: [SessionViewedEvent] = []

    func start(outlet: SessionViewedFanout) async {
        await withCheckedContinuation { (ready: CheckedContinuation<Void, Never>) in
            Task {
                let stream = await outlet.makeViewedStream()
                ready.resume()
                for await event in stream {
                    values.append(event)
                }
            }
        }
    }

    func snapshot() -> [SessionViewedEvent] {
        values
    }

    func waitFor(
        _ condition: @Sendable ([SessionViewedEvent]) -> Bool,
        timeout: TimeInterval = 2
    ) async -> Bool {
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            if condition(values) { return true }
            try? await Task.sleep(nanoseconds: 20_000_000)
        }
        return condition(values)
    }
}
