import Foundation
import SlashVibeDeviceProtocols
import Testing
import SlashVibeDomain
import SlashVibeApplication

/// Shared liveness scanner (`SessionLivenessScanner`): evidence → `SessionLivenessEvent`
/// passthrough and silence semantics, provider-agnostic (driven by direct stream push; the scanner only subscribes and stamps, probe cadence
/// belongs to the engine).
///
/// Protocol-level invariants:
/// - **per-session bounded**: one piece of evidence produces exactly one update for the same session; sessions without evidence get
///   zero updates. The global broadcast "any process starts → all sessions alive" cannot be
///   expressed in the protocol shape (the root cause of Claude's pgrep-era zombie cards, design/perception.md "Revoking an end");
/// - **channel weakening = explicit frozen**: a session not covered by a channel and with no holder produces a `.frozen`
///   update (neither present nor absent is decided); omission within a batch = outside this source's coverage domain;
/// - **whole source unavailable = no batch that round**: neither alive nor absent is sent;
/// - **one checkedAt per batch**: one probe round, one instant (the reducer relies on per-session monotonicity),
///   the whole batch is delivered once (one emit per probe round);
/// - **zombie-turn death verdict takes effect through the shared decision**: the host identity carried by the evidence goes straight into `LivenessReducer`'s
///   zombie-turn check (the fact of that process's existence is given by the injected query, not by evidence).
@Suite struct SessionLivenessScannerTests {

    private let now = Date(timeIntervalSince1970: 1_783_000_000)

    final class Collector: @unchecked Sendable {
        private let lock = NSLock()
        private var storage: [SessionLivenessEvent] = []
        private var deliveredBatches = 0

        func add(_ batch: [SessionLivenessEvent]) {
            lock.lock(); defer { lock.unlock() }
            storage.append(contentsOf: batch)
            deliveredBatches += 1
        }

        var values: [SessionLivenessEvent] {
            lock.lock(); defer { lock.unlock() }
            return storage
        }

        var batches: Int {
            lock.lock(); defer { lock.unlock() }
            return deliveredBatches
        }
    }

    private struct Harness {
        let scanner: SessionLivenessScanner
        let continuation: AsyncStream<[SessionLivenessEvidence]>.Continuation
        let collector: Collector

        /// Push a batch and wait for the mapping to settle (stream delivery → scanner mapping is an asynchronous continuation chain).
        func push(_ batch: [SessionLivenessEvidence]) async {
            continuation.yield(batch)
            await waitSettled()
        }

        /// Round with no batch (narrowing for whole-source unavailable): read the value after the quiet window.
        func waitQuietRound() async {
            await waitSettled(emptyTimeout: 0.3)
        }

        private func waitSettled(emptyTimeout: TimeInterval = 1.0) async {
            let deadline = Date().addingTimeInterval(emptyTimeout)
            var lastCount = collector.values.count
            var lastChange = Date()
            while Date() < deadline {
                let count = collector.values.count
                if count != lastCount {
                    lastCount = count
                    lastChange = Date()
                }
                let quiet = Date().timeIntervalSince(lastChange)
                if count > 0, quiet >= 0.03 { return }
                try? await Task.sleep(for: .milliseconds(2))
            }
        }
    }

    private func makeHarness(collector: Collector) async -> Harness {
        let (stream, continuation) = AsyncStream.makeStream(of: [SessionLivenessEvidence].self)
        let scanner = SessionLivenessScanner(
            evidence: stream,
            emit: { batch in collector.add(batch) },
            clock: { self.now }
        )
        await scanner.activate()
        return Harness(scanner: scanner, continuation: continuation, collector: collector)
    }

    private func gui(_ host: AgentHostProcess) -> MergedLiveness {
        .alive(
            AgentProcessIdentity(pid: host.pid, launchTime: host.launchTime, kind: .guiApp),
            reliability: .authoritative)
    }

    private func cli(pid: Int32, launchTime: Date?) -> MergedLiveness {
        .alive(
            AgentProcessIdentity(pid: pid, launchTime: launchTime, kind: .cliWindow),
            reliability: .bestEffort)
    }

    // MARK: - evidence → update passthrough

    enum PassThroughVerdict: Sendable, CaseIterable {
        case held
        case frozen
        case absent
    }

    /// The merged verdict (identity + reliability + frozen) passes through unchanged, only the beat time is overwritten; the reliability of absence
    /// is declared by the evidence source and passes downstream unchanged.
    @Test(arguments: PassThroughVerdict.allCases)
    func verdictPassesThroughWithStampedCheckedAt(verdictRow: PassThroughVerdict) async {
        let session = SessionID(product: .claudeCode, productSessionID: "pass-through")
        let verdict: MergedLiveness
        switch verdictRow {
        case .held:
            verdict = cli(pid: 42, launchTime: now.addingTimeInterval(-60))
        case .frozen:
            verdict = .frozen
        case .absent:
            verdict = .absent(.authoritative)
        }
        let collector = Collector()
        let harness = await makeHarness(collector: collector)
        await harness.push([SessionLivenessEvidence(
            sessionID: session,
            liveness: verdict)])

        let values = collector.values
        #expect(values.count == 1)
        #expect(values[0].sessionID == session)
        #expect(values[0].liveness == verdict)
        #expect(values[0].checkedAt == now)
    }

    @Test
    func batchSharesSingleCheckedAtAndOmissionStaysSilent() async {
        // Multiple sessions in the same batch share the same checkedAt (one probe round, one instant) and the whole batch is delivered once;
        // sessions omitted from the next batch get zero updates (omission = outside this source's coverage domain).
        let a = SessionID(product: .claudeCode, productSessionID: "a")
        let b = SessionID(product: .claudeCode, productSessionID: "b")
        let host = AgentHostProcess(pid: 7001, launchTime: now.addingTimeInterval(-120))
        let collector = Collector()
        let harness = await makeHarness(collector: collector)
        await harness.push([
            SessionLivenessEvidence(sessionID: a, liveness: gui(host)),
            SessionLivenessEvidence(sessionID: b, liveness: gui(host)),
        ])
        let afterFirst = collector.values
        #expect(afterFirst.count == 2)
        #expect(Set(afterFirst.map(\.checkedAt)).count == 1)
        #expect(collector.batches == 1, "one probe round delivers once")

        // Second batch only reports a: b gets zero new updates.
        await harness.push([SessionLivenessEvidence(sessionID: a, liveness: gui(host))])
        #expect(collector.values.count == 3)
        #expect(collector.batches == 2)
        #expect(collector.values.filter { $0.sessionID == b }.count == 1)
    }

    @Test
    func emptyRoundEmitsNothing() async {
        // A whole round with no batch (source-unavailable narrowing) = zero updates: neither alive nor absent is sent
        //(no admission, no eviction); same for an empty batch.
        let collector = Collector()
        let harness = await makeHarness(collector: collector)
        await harness.waitQuietRound()
        #expect(collector.values.isEmpty)
        await harness.push([])
        #expect(collector.values.isEmpty)
    }

    @Test
    func deactivateDropsBatchesAndReactivationResumesDelivery() async {
        // Gate-deactivation guard (logout → re-login): deactivate only flips the suspend flag and does not cancel the consumer task —
        // batches within the deactivation window are discarded as a whole, and after re-activate later batches are delivered as usual. Deactivating by
        // cancelling the consumer task would burn the evidence stream out, and re-activation would receive 0.
        let session = SessionID(product: .claudeCode, productSessionID: "gate")
        let collector = Collector()
        // A bounded buffer: a yield reports its free room, which is how the test sees the consumer come back to wait.
        let (stream, continuation) = AsyncStream.makeStream(
            of: [SessionLivenessEvidence].self, bufferingPolicy: .bufferingNewest(Self.bufferCapacity))
        let scanner = SessionLivenessScanner(
            evidence: stream,
            emit: { batch in collector.add(batch) },
            clock: { self.now }
        )
        await scanner.activate()
        continuation.yield([SessionLivenessEvidence(sessionID: session, liveness: .absent(.authoritative))])
        await Self.waitForUpdateCount(collector, expected: 1)
        #expect(collector.values.count == 1)

        await scanner.deactivate()
        continuation.yield([SessionLivenessEvidence(sessionID: session, liveness: .absent(.authoritative))])
        // The consumer takes a batch on its own schedule, and a discarded batch leaves no trace: wait until it has handled
        // this one before judging the suspended window.
        await Self.waitForConsumerToDrain(continuation)
        #expect(collector.values.count == 1, "batches within the suspend window should be discarded as a whole")

        await scanner.activate()
        continuation.yield([SessionLivenessEvidence(sessionID: session, liveness: .absent(.authoritative))])
        await Self.waitForUpdateCount(collector, expected: 2)
        #expect(collector.values.count == 2, "evidence batches should continue to be received after re-activation")
        continuation.finish()
    }

    private static func waitForUpdateCount(
        _ collector: Collector,
        expected: Int,
        timeout: TimeInterval = 2
    ) async {
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            if collector.values.count >= expected { return }
            try? await Task.sleep(for: .milliseconds(5))
        }
    }

    /// The room of the evidence stream's buffer in the deactivation test, whose drain is read from a yield.
    private static let bufferCapacity = 16

    /// Waits until the consumer has handled every batch yielded before now and waits for the next: an empty batch yielded then
    /// goes straight to it, so the stream reports the buffer as free. An empty batch produces no update.
    private static func waitForConsumerToDrain(
        _ continuation: AsyncStream<[SessionLivenessEvidence]>.Continuation,
        timeout: TimeInterval = 2
    ) async {
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            if case .enqueued(let free) = continuation.yield([]), free == bufferCapacity { return }
            try? await Task.sleep(for: .milliseconds(5))
        }
    }

    // MARK: - per-session bounded and zombie-turn death verdict takes effect through the shared decision

    @Test
    func evidenceIsPerSessionBoundedNoGlobalBroadcast() async {
        // Behavior surface that a global broadcast cannot express: evidence covers only the gui session, and the cli session already bound in the same registry
        // gets zero updates ("one process is alive → all alive" cannot reach through this protocol).
        let gui = SessionID(product: .claudeCode, productSessionID: "gui")
        let cli = SessionID(product: .claudeCode, productSessionID: "cli")
        let host = AgentHostProcess(pid: 7001, launchTime: now.addingTimeInterval(-120))
        let collector = Collector()
        let harness = await makeHarness(collector: collector)

        var registry = Self.makeActiveRegistry(sessionIDs: [gui, cli])
        await harness.push([SessionLivenessEvidence(sessionID: gui, liveness: self.gui(host))])
        for update in collector.values {
            registry = LivenessReducer.reduce(update, in: registry).registry
        }

        #expect(collector.values.count == 1)
        #expect(collector.values[0].sessionID == gui)
        // The cli session is not affected: still active and the liveness binding stays as first reported.
        guard case .present = registry.sessions[cli] else {
            Issue.record("expected cli session to remain active")
            return
        }
        #expect(registry.presenceRecords[cli]?.facts.holdContact != nil)
        #expect(registry.presenceRecords[cli]?.liveness?.processIdentity?.pid == 11)
    }

    @Test
    func generationDeadTurnIsTerminalizedThroughSharedJudgment() async {
        // Force-kill → reopen variant: the agent process recorded by the working turn is no longer in the kernel process table →
        // evidence alive carries the new host identity, and through scanner → LivenessReducer the verdict is
        // `.aborted`; the verdict is entirely in the shared layer, and the provider only supplies evidence.
        let session = SessionID(product: .claudeCode, productSessionID: "gen-dead")
        let hostStart = now.addingTimeInterval(100)
        let host = AgentHostProcess(pid: 7001, launchTime: hostStart)
        let collector = Collector()
        let harness = await makeHarness(collector: collector)

        // The session was active first (the turn carries an agent process record, and that process is dead — the old turn from before the host restart).
        var registry = Self.makeWorkingRegistry(sessionID: session, turnStartedAt: now)
        await harness.push([SessionLivenessEvidence(
            sessionID: session,
            liveness: gui(host))])
        for update in collector.values {
            registry = LivenessReducer.reduce(
                update, in: registry, launchTimeOf: { _ in .gone }).registry
        }

        #expect(collector.values.count == 1)
        guard case .present(let presence, _) = registry.sessions[session] else {
            Issue.record("expected session to stay active (terminalized, not ended)")
            return
        }
        #expect(presence.currentMainTurn?.state == .aborted(
            TurnCompletion(text: nil, endedAt: now)))
    }

    // MARK: - Registry fixtures

    private static func cliAlive(_ id: SessionID, at time: Date) -> SessionLivenessEvent {
        SessionLivenessEvent(
            sessionID: id,
            liveness: .alive(
                AgentProcessIdentity(pid: 11, launchTime: nil, kind: .cliWindow),
                reliability: .bestEffort),
            checkedAt: time)
    }

    private static func makeActiveRegistry(
        sessionIDs: [SessionID]
    ) -> AgentPresenceIndex {
        var registry = AgentPresenceIndex()
        let time = Date(timeIntervalSince1970: 1_783_000_000)
        for id in sessionIDs {
            registry = AgentObservationReducer.reduce(
                AgentObservation(
                    sessionID: id,
                    occurredAt: time,
                    observedAt: time,
                    evidence: .directEvent,
                    payload: .session(.started)),
                in: registry).registry
            registry = LivenessReducer.reduce(cliAlive(id, at: time), in: registry).registry
        }
        return registry
    }

    private static func makeWorkingRegistry(
        sessionID: SessionID,
        turnStartedAt: Date
    ) -> AgentPresenceIndex {
        var registry = AgentPresenceIndex()
        let started = AgentObservation(
            sessionID: sessionID,
            occurredAt: turnStartedAt,
            observedAt: turnStartedAt,
            evidence: .directEvent,
            payload: .session(.started))
        let turn = AgentObservation(
            sessionID: sessionID,
            occurredAt: turnStartedAt,
            observedAt: turnStartedAt,
            evidence: .directEvent,
            payload: .turn(
                turnKey: "t1", parentTurnKey: nil,
                observation: .started(TurnStartObservation(taskPrompt: "working"))),
            executor: AncestorProcess(
                pid: 4242, launchTime: turnStartedAt.addingTimeInterval(-100),
                executable: "agent", command: "agent run"))
        for observation in [started, turn] {
            registry = AgentObservationReducer.reduce(observation, in: registry).registry
        }
        // checkedAt <= scanner clock avoids later batches being judged stale; the query defaults to unknown
        // (conservatively skipped) to avoid a false death verdict during the ledger-building phase.
        registry = LivenessReducer.reduce(cliAlive(sessionID, at: turnStartedAt), in: registry).registry
        return registry
    }
}
