import Foundation
import SlashVibeDeviceProtocols
import SlashVibeApplication
import SlashVibeDomain
@testable import SlashVibeInfrastructure
import Testing

/// Zombie card admission regression (measured bug): several long-finished transcripts are left on disk
/// (one-off probe sessions), while the registry points only at sessions that are really active now. CLI discovery = the registry source's
/// list stream (entries have already passed the holding check: interactive entry ∧ live pid ∧ same process instance).
///
/// Invariants:
/// 1. A transcript with no ownership evidence (even with a stale mtime) is **not discovered** — the session-level discovery domain
///    (mirroring Codex `cliHeldPaths`) moves "build a candidate that never turns present" forward to "never build a card at all";
/// 2. The only session held by the registry with a fresh transcript is admitted normally;
/// 3. After the holding process exits, it is cleared once the validity period runs out;
/// 4. A headless entry (sdk-cli) is not admitted even if alive;
/// 5. bg / daemon entries (the registry kind's self-description) are not admitted even if alive.
@Suite struct ClaudeSessionRegistryAdmissionTests {

    private static let now = Date(timeIntervalSince1970: 1_783_000_000)

    @Test
    func staleUnheldTranscriptsNeverGetAdmitted() async throws {
        let world = try await Self.makeWorld(
            zombieCount: 3,
            liveSessionName: "cccccccc-0000-0000-0000-000000000001",
            liveEntrypoint: "cli")
        defer { Task { await world.teardown() } }
        var registry = AgentPresenceIndex()

        Self.reduce(await world.discoverBatches(), into: &registry)
        #expect(registry.candidatePresences.count == 1)
        #expect(registry.presentPresences.isEmpty)

        registry = await world.scanTick(registry)
        #expect(registry.presentPresences.count == 1)

        for _ in 0..<2 {
            registry = await world.scanTick(registry)
        }
        #expect(registry.presentPresences.count == 1)
    }

    @Test
    func holdingProcessExitClearsCardAfterWindowExpiry() async throws {
        let world = try await Self.makeWorld(
            zombieCount: 1,
            liveSessionName: "cccccccc-0000-0000-0000-000000000002",
            liveEntrypoint: "cli")
        defer { Task { await world.teardown() } }
        var registry = AgentPresenceIndex()
        Self.reduce(await world.discoverBatches(), into: &registry)
        registry = await world.scanTick(registry)
        #expect(registry.presentPresences.count == 1)

        // Holding process exits → external probe absent wrap-up: the bestEffort holding window = (2+1)×3s,
        // cleared after three absent ticks.
        world.setLive(false)
        for _ in 0..<3 {
            registry = await world.scanTick(registry)
        }
        #expect(registry.presentPresences.isEmpty)
    }

    @Test(arguments: ["headlessEntrypoint", "backgroundKind"])
    func nonInteractiveHoldingNeverAdmits(scenario: String) async throws {
        let headless = scenario == "headlessEntrypoint"
        let world = try await Self.makeWorld(
            zombieCount: 0,
            liveSessionName: headless
                ? "cccccccc-0000-0000-0000-000000000003"
                : "cccccccc-0000-0000-0000-000000000004",
            liveEntrypoint: headless ? "sdk-cli" : "claude-desktop",
            liveKind: headless ? nil : "bg")
        defer { Task { await world.teardown() } }
        var registry = AgentPresenceIndex()
        Self.reduce(await world.discoverBatches(), into: &registry)
        registry = await world.scanTick(registry)
        registry = await world.scanTick(registry)

        #expect(registry.presentPresences.isEmpty)
    }

    // MARK: - World

    final class LiveToggle: @unchecked Sendable {
        var isLive = true
    }

    /// A probe clock that advances every tick: the holding window decays as time advances, and with a constant clock absence
    /// would never age past the validity period. Each tick advances one probe interval (3s).
    final class ProbeClock: @unchecked Sendable {
        var offset: TimeInterval = 0
    }

    /// A desktop app check that is always "not running" (this suite does not test the GUI list path).
    private struct StubAppNotRunning: AgentAppRunStateSource {
        func isRunning() async -> Bool { false }
        func runningHostProcess() async -> AgentHostProcess? { nil }
    }

    actor UpdateBuffer {
        var updates: [SessionLivenessEvent] = []
        func append(_ batch: [SessionLivenessEvent]) { updates.append(contentsOf: batch) }
        func takeAll() -> [SessionLivenessEvent] {
            let taken = updates
            updates = []
            return taken
        }
        var count: Int { updates.count }

        /// probeOnce → stream delivery → scanner mapping is a chain of async continuations: wait for delivery to go quiet before taking
        /// (an empty batch round returns after waiting the full emptyCapMs).
        func takeAllWhenSettled(quietMs: Int = 40, emptyCapMs: Int = 400) async -> [SessionLivenessEvent] {
            let start = Date()
            var lastCount = updates.count
            var lastChange = Date()
            while Date().timeIntervalSince(start) < Double(emptyCapMs) / 1000 + 1.0 {
                let current = updates.count
                if current != lastCount {
                    lastCount = current
                    lastChange = Date()
                }
                let quiet = Date().timeIntervalSince(lastChange)
                if current > 0, quiet >= Double(quietMs) / 1000 { break }
                if current == 0, quiet >= Double(emptyCapMs) / 1000 { break }
                try? await Task.sleep(for: .milliseconds(3))
            }
            return takeAll()
        }
    }

    private final class World: @unchecked Sendable {
        let readLayer: ClaudeReadLayerWorld
        let toggle: LiveToggle
        let probeClock: ProbeClock
        let evidenceSource: ClaudeEvidenceSource
        let scanner: SessionLivenessScanner
        let buffer: UpdateBuffer

        func setLive(_ isLive: Bool) { toggle.isLive = isLive }

        func discoverBatches() async -> [AgentObservation] {
            readLayer.tickTails()
            return await readLayer.flatBatches()
        }

        func scanTick(_ registry: AgentPresenceIndex) async -> AgentPresenceIndex {
            probeClock.offset += AgentMonitorConstants.probeInterval
            await evidenceSource.probeOnce()
            var next = registry
            for update in await buffer.takeAllWhenSettled() {
                next = LivenessReducer.reduce(update, in: next).registry
            }
            return next
        }

        func teardown() async {
            await readLayer.teardown()
        }

        init(
            readLayer: ClaudeReadLayerWorld,
            toggle: LiveToggle,
            probeClock: ProbeClock,
            evidenceSource: ClaudeEvidenceSource,
            scanner: SessionLivenessScanner,
            buffer: UpdateBuffer
        ) {
            self.readLayer = readLayer
            self.toggle = toggle
            self.probeClock = probeClock
            self.evidenceSource = evidenceSource
            self.scanner = scanner
            self.buffer = buffer
        }
    }

    /// Build a world of "N stale zombie transcripts + 1 live session held by the registry".
    /// Zombie sessions have no holding process (the process exited long ago); the live session is held by the registry.
    private static func makeWorld(
        zombieCount: Int,
        liveSessionName: String,
        liveEntrypoint: String,
        liveKind: String? = nil
    ) async throws -> World {
        let toggle = LiveToggle()
        let probeClock = ProbeClock()
        let readLayer = try await ClaudeReadLayerWorld.make(
            isToolReachable: { true },
            isGuiRunning: { false },
            // The registry source's holding check uses the same live process set as evidenceSource (isomorphic to production).
            registryLivePIDs: { toggle.isLive ? [6001] : [] },
            clock: { Self.now }
        ) { dirs in
            for index in 0..<zombieCount {
                let name = "dddddddd-0000-0000-0000-\(String(format: "%012d", index))"
                try writeTranscript(dirs: dirs, name: name, modifiedAt: now.addingTimeInterval(-3_600))
            }
            try writeTranscript(dirs: dirs, name: liveSessionName, modifiedAt: now.addingTimeInterval(-10))
            try ClaudeReadLayerWorld.writeRegistryEntry(
                dirs: dirs,
                pid: 6001,
                sessionID: liveSessionName,
                entrypoint: liveEntrypoint,
                startedAt: now,
                kind: liveKind)
        }

        let buffer = UpdateBuffer()
        // GUI list path inert: desktop app not running + empty store (this suite tests only registry ownership).
        // Registry / GUI store reads go through snapshot closures (production = the list source's snapshot port).
        let registryReader = ClaudeSessionRegistryReader(directoryURL: readLayer.dirs.sessionsDir)
        let guiReader = ClaudeCodeGUISessionStoreReader(directoryURL: readLayer.dirs.guiStoreDir)
        let evidenceSource = ClaudeEvidenceSource(
            mapping: readLayer.ingress,
            registrySnapshot: { [registryReader] in registryReader.readEntries() },
            guiSnapshot: { [guiReader] in
                let snapshot = guiReader.readSessions()
                return (snapshot.entries, snapshot.available)
            },
            appRunning: StubAppNotRunning(),
            livePIDs: { toggle.isLive ? [6001] : [] },
            processStartTime: { _ in nil })
        let scanner = SessionLivenessScanner(
            evidence: evidenceSource.evidence,
            emit: { batch in await buffer.append(batch) },
            clock: { [probeClock] in Self.now.addingTimeInterval(probeClock.offset) })
        await evidenceSource.activate()
        await scanner.activate()

        return World(
            readLayer: readLayer, toggle: toggle, probeClock: probeClock,
            evidenceSource: evidenceSource, scanner: scanner, buffer: buffer)
    }

    private static func reduce(
        _ observations: [AgentObservation], into registry: inout AgentPresenceIndex
    ) {
        for observation in observations {
            registry = AgentObservationReducer.reduce(observation, in: registry).registry
        }
    }

    private static func writeTranscript(
        dirs: ClaudeReadLayerFixtureDirs, name: String, modifiedAt: Date
    ) throws {
        let humanLine = """
        {"type":"user","promptId":"turn-\(name)","message":{"content":"hello"},\
        "origin":{"kind":"human"},"timestamp":"2026-07-31T08:28:54.487Z","cwd":"/tmp/proj"}
        """
        _ = try ClaudeReadLayerWorld.writeTranscript(
            dirs: dirs, name: name, lines: [humanLine], modifiedAt: modifiedAt)
    }
}
