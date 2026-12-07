import Foundation
import SlashVibeDomain
import Testing
@testable import SlashVibeInfrastructure

/// `MergingEvidenceSource`, the evidence source of every agent (design/mechanisms.md "Liveness evidence source protocol"): one
/// batch per probe round with the channels merged at the outlet, the sessions of a round read on every round, and the lifecycle
/// of its stream.
@Suite struct MergingEvidenceSourceTests {

    private final class StubMapping: RolloutSessionLocationSource, @unchecked Sendable {
        var files: [SessionID: URL]
        init(files: [SessionID: URL]) { self.files = files }
        func mappedRolloutFiles() async -> [SessionID: URL] { files }
    }

    /// A probe whose channel results the test sets per session, in the order the channels are given.
    private final class StubProbe: ChannelProbe, @unchecked Sendable {
        var channels: [SessionID: [ProbeResult]] = [:]
        private(set) var probedSessionIDs: [String] = []

        func probe(_ targets: [LivenessProbeTarget]) async -> [SessionProbeResult] {
            probedSessionIDs = targets.map(\.sessionID.productSessionID)
            return targets.compactMap { target in
                channels[target.sessionID].map { SessionProbeResult(sessionID: target.sessionID, channels: $0) }
            }
        }
    }

    private func session(_ key: String) -> SessionID {
        SessionID(product: .codex, productSessionID: key)
    }

    private let held = ProbeResult.held(
        AgentProcessIdentity(pid: 9001, launchTime: nil, kind: .guiApp), reliability: .authoritative)

    /// Starts the consumer of the source's stream; every batch that arrives is recorded.
    private func record(_ source: MergingEvidenceSource) -> EvidenceBatchRecorder {
        let recorder = EvidenceBatchRecorder()
        let stream = source.evidence
        Task { for await batch in stream { await recorder.record(batch) } }
        return recorder
    }

    @Test
    func probeRoundDeliversOneBatchWithTheMergedVerdictOfEveryTarget() async {
        let mapping = StubMapping(files: [
            session("held"): URL(fileURLWithPath: "/tmp/held.jsonl"),
            session("unheld"): URL(fileURLWithPath: "/tmp/unheld.jsonl"),
        ])
        let probe = StubProbe()
        probe.channels = [session("held"): [held], session("unheld"): [.absent(.authoritative)]]
        let source = MergingEvidenceSource(
            targets: { await LivenessProbeTarget.tracked(by: mapping) }, probe: probe, logLabel: "test.liveness")
        await source.activate()
        let recorder = await record(source)

        await source.probeOnce()
        #expect(await recorder.waitFor { $0.count == 1 })

        let batches = await recorder.all()
        #expect(batches.count == 1)
        #expect(batches.first?.map(\.sessionID.productSessionID).sorted() == ["held", "unheld"])
        #expect(batches.first?.first { $0.sessionID == session("held") }?.liveness
            == .alive(AgentProcessIdentity(pid: 9001, launchTime: nil, kind: .guiApp), reliability: .authoritative))
        #expect(batches.first?.first { $0.sessionID == session("unheld") }?.liveness == .absent(.authoritative))
        #expect(probe.probedSessionIDs.sorted() == ["held", "unheld"])
    }

    @Test
    func channelsMergeInTheirDeclaredOrderAtTheOutlet() async {
        // Two channels hold the session: the first one in the agent's order binds it.
        let cli = ProbeResult.held(
            AgentProcessIdentity(pid: 42, launchTime: nil, kind: .cliWindow), reliability: .bestEffort)
        let mapping = StubMapping(files: [session("both"): URL(fileURLWithPath: "/tmp/both.jsonl")])
        let probe = StubProbe()
        probe.channels = [session("both"): [cli, held]]
        let source = MergingEvidenceSource(
            targets: { await LivenessProbeTarget.tracked(by: mapping) }, probe: probe, logLabel: "test.liveness")
        await source.activate()

        let batch = await source.makeBatch()

        #expect(batch.map(\.liveness) == [.alive(
            AgentProcessIdentity(pid: 42, launchTime: nil, kind: .cliWindow), reliability: .bestEffort)])
    }

    @Test
    func roundWithoutTargetsDeliversAnEmptyBatchAndAsksNoProbe() async {
        let mapping = StubMapping(files: [:])
        let probe = StubProbe()
        let source = MergingEvidenceSource(
            targets: { await LivenessProbeTarget.tracked(by: mapping) }, probe: probe, logLabel: "test.liveness")
        await source.activate()
        let recorder = await record(source)

        await source.probeOnce()
        #expect(await recorder.waitFor { $0.count == 1 })

        #expect(await recorder.all() == [[]])
        #expect(probe.probedSessionIDs.isEmpty)
    }

    @Test
    func sessionsTrackedAfterOneRoundEnterTheNextBatch() async {
        let mapping = StubMapping(files: [session("first"): URL(fileURLWithPath: "/tmp/first.jsonl")])
        let probe = StubProbe()
        probe.channels = [session("first"): [held], session("second"): [held]]
        let source = MergingEvidenceSource(
            targets: { await LivenessProbeTarget.tracked(by: mapping) }, probe: probe, logLabel: "test.liveness")
        await source.activate()

        #expect(await source.makeBatch().map(\.sessionID.productSessionID) == ["first"])

        mapping.files[session("second")] = URL(fileURLWithPath: "/tmp/second.jsonl")
        #expect(await source.makeBatch().map(\.sessionID.productSessionID).sorted() == ["first", "second"])
    }

    @Test
    func deactivatedSourceDeliversNothingAndAsksNoProbe() async {
        let mapping = StubMapping(files: [session("held"): URL(fileURLWithPath: "/tmp/held.jsonl")])
        let probe = StubProbe()
        probe.channels = [session("held"): [held]]
        let source = MergingEvidenceSource(
            targets: { await LivenessProbeTarget.tracked(by: mapping) }, probe: probe, logLabel: "test.liveness")
        await source.activate()
        await source.deactivate()
        let recorder = await record(source)

        await source.probeOnce()
        await recorder.settle()

        #expect(await recorder.all().isEmpty)
        #expect(probe.probedSessionIDs.isEmpty)
    }

    @Test(.timeLimit(.minutes(1)))
    func shutdownEndsTheStreamAndLaterRoundsDeliverNothing() async {
        let mapping = StubMapping(files: [session("held"): URL(fileURLWithPath: "/tmp/held.jsonl")])
        let probe = StubProbe()
        probe.channels = [session("held"): [held]]
        let source = MergingEvidenceSource(
            targets: { await LivenessProbeTarget.tracked(by: mapping) }, probe: probe, logLabel: "test.liveness")
        await source.activate()
        let recorder = EvidenceBatchRecorder()
        let stream = source.evidence
        let consumer = Task { for await batch in stream { await recorder.record(batch) } }

        await source.probeOnce()
        await source.shutdown()
        await source.probeOnce()
        await consumer.value

        #expect(await recorder.all().count == 1)
    }
}

/// The evidence batches that reached a source's stream.
private actor EvidenceBatchRecorder {
    private(set) var batches: [[SessionLivenessEvidence]] = []

    func record(_ batch: [SessionLivenessEvidence]) {
        batches.append(batch)
    }

    func all() -> [[SessionLivenessEvidence]] {
        batches
    }

    /// Waits until the predicate holds, or the timeout passes.
    func waitFor(_ predicate: @escaping ([[SessionLivenessEvidence]]) -> Bool, timeout: TimeInterval = 3) async -> Bool {
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            if predicate(batches) { return true }
            try? await Task.sleep(for: .milliseconds(10))
        }
        return predicate(batches)
    }

    /// Waits until no batch has arrived for `quietMilliseconds`.
    func settle(quietMilliseconds: Int = 200) async {
        var last = -1
        while batches.count != last {
            last = batches.count
            try? await Task.sleep(for: .milliseconds(quietMilliseconds))
        }
    }
}
