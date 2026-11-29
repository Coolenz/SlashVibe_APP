import Foundation
import SlashVibeDeviceProtocols
import Testing
import SlashVibeDomain
import SlashVibeApplication
@testable import SlashVibeInfrastructure

/// Codex liveness evidence source + shared decision (`CodexEvidenceSource` → `SessionLivenessScanner`):
/// scan domain = tool-reachable domain. Driving surface = owner `probeOnce()` produces a batch →
/// scanner subscription mapping; reachability state goes through the `CodexReachabilityDetector` memo (TTL controlled by a manual clock).
///
/// Corresponds to design/codex.md "Perception channels delivered":
/// - GUI open (Codex.app running) → all known sessions alive (app host process identity,
///   CLI ignored; each round attaches rollout mtime guard evidence)
/// - CLI only (GUI not open) → window-held sessions alive (PID + launchTime), the rest absent
/// - All tools closed → all absent (finalized by validity-period expiry after absence)
@Suite struct CodexEvidenceSourceTests {

    private let sessionID = SessionID(product: .codex, productSessionID: "cli-session")
    private let host = AgentHostProcess(
        pid: 9001, launchTime: Date(timeIntervalSince1970: 1_783_000_000)
    )

    /// The fake rollout path must fall within the detector's session root domain
    /// (`~/.codex/sessions/**/rollout-*.jsonl`); the file itself need not exist.
    private var rolloutURL: URL {
        AgentMonitorPaths.codexSessionsDirectoryURL()
            .appendingPathComponent("2026/08/23/rollout-fixture.jsonl")
    }

    private final class StubMapping: RolloutSessionLocationSource, @unchecked Sendable {
        var files: [SessionID: URL]
        init(files: [SessionID: URL]) { self.files = files }
        func mappedRolloutFiles() async -> [SessionID: URL] { files }
    }

    private final class FakeAppRunning: AgentAppRunStateSource, @unchecked Sendable {
        var host: AgentHostProcess?
        init(host: AgentHostProcess?) { self.host = host }
        func isRunning() async -> Bool { host != nil }
        func runningHostProcess() async -> AgentHostProcess? { host }
    }

    final class ManualClock: @unchecked Sendable {
        private let lock = NSLock()
        private var _now: Date
        init(_ now: Date) { self._now = now }
        var now: Date {
            lock.lock(); defer { lock.unlock() }
            return _now
        }
        func advance(_ seconds: TimeInterval) {
            lock.lock(); defer { lock.unlock() }
            _now = _now.addingTimeInterval(seconds)
        }
    }

    final class EmittedBox: @unchecked Sendable {
        private let lock = NSLock()
        private var _values: [SessionLivenessEvent] = []
        var values: [SessionLivenessEvent] {
            lock.lock(); defer { lock.unlock() }
            return _values
        }
        func append(_ batch: [SessionLivenessEvent]) {
            lock.lock(); defer { lock.unlock() }
            _values.append(contentsOf: batch)
        }
    }

    /// World: evidence owner + scanner + a manual clock for the reachability memo. `probe()` advances the clock
    /// so the memo expires (production = the engine's 3s tick expires it naturally), giving a fresh probe every tick.
    private struct World {
        let source: CodexEvidenceSource
        let scanner: SessionLivenessScanner
        let clock: ManualClock
        let emitted: EmittedBox

        func probe() async {
            clock.advance(2)
            await source.probeOnce()
            await waitSettled(emitted)
        }

        /// probeOnce → stream delivery → scanner mapping is an async continuation chain; take the value after delivery goes quiet
        /// (an empty-batch round returns after 0.3s of quiet).
        private func waitSettled(_ box: EmittedBox) async {
            let deadline = Date().addingTimeInterval(1.0)
            var lastCount = box.values.count
            var lastChange = Date()
            while Date() < deadline {
                let count = box.values.count
                if count != lastCount {
                    lastCount = count
                    lastChange = Date()
                }
                let quiet = Date().timeIntervalSince(lastChange)
                if count > 0, quiet >= 0.03 { return }
                if count == 0, quiet >= 0.3 { return }
                try? await Task.sleep(for: .milliseconds(2))
            }
        }
    }

    /// Fakes lsof (window holding) and ps (TTY exists) output; when holdingPID is nil both probes are empty.
    private func detector(
        holdingPID: pid_t?,
        holding url: URL
    ) -> CodexCLIWindowDetector {
        CodexCLIWindowDetector(runShell: { _, arguments in
            if arguments.contains("tty=") {
                return holdingPID != nil ? "ttys001" : nil
            }
            guard let holdingPID else { return nil }
            return "p\(holdingPID)\nf3\nn\(url.standardizedFileURL.path)\n"
        })
    }

    private func makeWorld(
        files: [SessionID: URL],
        holdingPID: pid_t?,
        appRunning: FakeAppRunning,
        processStartTime: @escaping @Sendable (pid_t) -> Date? = { _ in
            Date(timeIntervalSince1970: 1_783_100_000)
        }
    ) async -> World {
        let heldURL = files.values.first ?? rolloutURL
        let clock = ManualClock(Date(timeIntervalSince1970: 1_783_000_000))
        let source = CodexEvidenceSource(
            mapping: StubMapping(files: files),
            reachability: CodexReachabilityDetector(
                detector: detector(holdingPID: holdingPID, holding: heldURL),
                appRunning: appRunning,
                clock: { clock.now }
            ),
            processStartTime: processStartTime
        )
        let emitted = EmittedBox()
        let scanner = SessionLivenessScanner(
            evidence: source.evidence,
            emit: { batch in emitted.append(batch) }
        )
        await source.activate()
        await scanner.activate()
        return World(source: source, scanner: scanner, clock: clock, emitted: emitted)
    }

    @Test
    func guiOpenMarksAllSessionsAliveWithAppIdentityIgnoringCli() async {
        // GUI open: all non-archived sessions reachable (CLI ignored), identity = app host process (pid + launchTime).
        let held = SessionID(product: .codex, productSessionID: "held")
        let unheld = SessionID(product: .codex, productSessionID: "unheld")
        let world = await makeWorld(
            files: [held: rolloutURL, unheld: rolloutURL],
            holdingPID: 42,
            appRunning: FakeAppRunning(host: host)
        )
        await world.probe()
        let values = world.emitted.values
        #expect(values.count == 2)
        #expect(values.allSatisfy { $0.boundIdentity != nil })
        #expect(values.allSatisfy { $0.boundIdentity?.kind == .guiApp })
        #expect(values.allSatisfy { $0.boundIdentity?.pid == host.pid })
        #expect(values.allSatisfy { $0.boundIdentity?.launchTime == host.launchTime })
    }

    @Test
    func cliHeldSessionEmitsAliveWithPIDAndStartTime() async {
        // CLI only: window-held sessions alive (PID + launchTime).
        let world = await makeWorld(
            files: [sessionID: rolloutURL],
            holdingPID: 42,
            appRunning: FakeAppRunning(host: nil)
        )
        await world.probe()
        let values = world.emitted.values
        #expect(values.count == 1)
        #expect(values[0].boundIdentity != nil)
        #expect(values[0].boundIdentity?.kind == .cliWindow)
        #expect(values[0].boundIdentity?.pid == 42)
        #expect(values[0].boundIdentity?.launchTime == Date(timeIntervalSince1970: 1_783_100_000))
    }

    @Test
    func unheldSessionWithoutGuiEmitsAbsent() async {
        // CLI-only mode: sessions not held by a window are outside the reachable domain → absent (authoritative).
        let world = await makeWorld(
            files: [sessionID: rolloutURL],
            holdingPID: nil,
            appRunning: FakeAppRunning(host: nil)
        )
        await world.probe()
        let values = world.emitted.values
        #expect(values.count == 1)
        #expect(values[0].liveness == .absent(.authoritative))
        #expect(values[0].boundIdentity == nil)
    }

    @Test
    func guiReopenFlipsSessionsBackToAliveWithNewIdentity(
    ) async {
        // GUI closes → reopens: a new app instance (new pid + launchTime) → alive carries the new identity.
        let appRunning = FakeAppRunning(host: nil)
        let world = await makeWorld(
            files: [sessionID: rolloutURL],
            holdingPID: 42,
            appRunning: appRunning
        )

        await world.probe()          // CLI alive(42)
        appRunning.host = AgentHostProcess(pid: 9003, launchTime: Date(timeIntervalSince1970: 1_783_200_000))
        await world.probe()          // GUI reopens → alive(new app identity), CLI ignored
        let values = world.emitted.values
        #expect(values.count == 2)
        #expect(values[1].boundIdentity != nil)
        #expect(values[1].boundIdentity?.kind == .guiApp)
        #expect(values[1].boundIdentity?.pid == 9003)
        #expect(values[1].boundIdentity?.launchTime == Date(timeIntervalSince1970: 1_783_200_000))
    }
}

private extension SessionLivenessEvent {
    /// Binding identity when the merged decision is alive.
    var boundIdentity: AgentProcessIdentity? {
        if case let .alive(identity, _) = liveness { return identity }
        return nil
    }
}
