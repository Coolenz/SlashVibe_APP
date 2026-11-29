import Foundation
import SlashVibeDeviceProtocols
import SlashVibeApplication
import SlashVibeDomain
@testable import SlashVibeInfrastructure
import Testing

/// GUI Code list admission regression (discovery goes through the GUI store manifest stream,
/// the liveness side is unchanged):
/// An inactive GUI session (no registry entry) while the desktop app is running stays `.alive`
/// by Code list membership — the candidate is not evicted for absence (absence only records the binding), and when it becomes present the completed turn is already there
/// → DONE, rather than the READY frozen by an empty hook session.
///
/// Invariants:
/// 1. Desktop app running ∧ list member ∧ not archived → candidate admitted (paired deep-link anchor), main turn
///    completed (DONE);
/// 2. Desktop app quits → admitted session ends by authoritative absence (guiApp holding window, two ticks),
///    cleared residency ends (including the anchor), and reopening revives it exactly as before;
/// 3. Desktop app reopens → list sessions revive (session-granularity evidence, no collective-revival risk);
/// 4. Session-level discovery domain: app not running (GUI list file left over) or not in the list,
///   no held transcript → no candidate. "Discovered ⇒ actionable" is guaranteed by the ingress discovery predicate,
///   liveness only judges survival of already-discovered sessions and does not make cleanup decisions for ingress.
@Suite struct ClaudeGUIListAdmissionTests {

    private static let now = Date(timeIntervalSince1970: 1_783_000_000)
    private static let sessionName = "eeeeeeee-0000-0000-0000-000000000001"

    @Test
    func guiListSessionAdmitsAndShowsCompletedTurn() async throws {
        // READY race root-cause fix: no registry entry (GUI not activated) does not matter either — list member + desktop
        // app running → alive on the first tick and becomes present; completed turn already there → DONE.
        let world = try await Self.makeWorld(desktopRunning: true)
        defer { Task { await world.teardown() } }
        var registry = AgentPresenceIndex()

        Self.reduce(await world.discoverBatches(), into: &registry)
        #expect(registry.candidatePresences.count == 1)
        #expect(registry.presentPresences.isEmpty)

        registry = await world.scanTick(registry)
        let presence = registry.presentPresences.values.first
        #expect(presence != nil)
        #expect(presence?.status == .completed)

        // Continuously alive, the card is not lost.
        for _ in 0..<2 {
            registry = await world.scanTick(registry)
        }
        #expect(registry.presentPresences.count == 1)
    }

    @Test
    func desktopQuitClearsListSessionThenReopenRevivesIt() async throws {
        let world = try await Self.makeWorld(desktopRunning: true)
        defer { Task { await world.teardown() } }
        var registry = AgentPresenceIndex()
        Self.reduce(await world.discoverBatches(), into: &registry)
        registry = await world.scanTick(registry)
        #expect(registry.presentPresences.count == 1)

        // guiApp is a reliable signal (NSRunningApplication): authoritative holding window
        // TTL = (1+1)×3s, cleared after two absent ticks (external probing needs three).
        world.setDesktopRunning(false)
        registry = await world.scanTick(registry)
        registry = await world.scanTick(registry)
        #expect(registry.presentPresences.isEmpty)

        // Desktop app reopens → list session is reachable again → revives (does not depend on hook SessionStart).
        world.setDesktopRunning(true)
        registry = await world.scanTick(registry)
        let presence = registry.presentPresences.values.first
        #expect(presence != nil)
        #expect(presence?.status == .completed)
    }

    @Test
    func nonListStaleTranscriptIsNotDiscovered() async throws {
        // Session-level discovery domain: a stale transcript not in the GUI list and not held by the registry builds no candidate
        // ("discovered ⇒ actionable" — a session with no anchor and no holder should not appear).
        // Cleaned up as a fallback by ingress over-age eviction.
        let world = try await Self.makeWorld(desktopRunning: true, inList: false)
        defer { Task { await world.teardown() } }
        var registry = AgentPresenceIndex()
        Self.reduce(await world.discoverBatches(), into: &registry)
        #expect(registry.candidatePresences.isEmpty)

        for _ in 0..<2 {
            registry = await world.scanTick(registry)
        }
        #expect(registry.candidatePresences.isEmpty)
        #expect(registry.presentPresences.isEmpty)
    }

    private static func reduce(
        _ observations: [AgentObservation], into registry: inout AgentPresenceIndex
    ) {
        for observation in observations {
            registry = AgentObservationReducer.reduce(observation, in: registry).registry
        }
    }

    // MARK: - World

    final class DesktopToggle: @unchecked Sendable {
        var running: Bool
        init(running: Bool) { self.running = running }
    }

    /// Probe clock that advances every tick: the holding window decays with time advancing; under a constant clock, absence never
    /// ages past the validity period. Each tick advances one probe beat (3s).
    final class ProbeClock: @unchecked Sendable {
        var offset: TimeInterval = 0
    }

    private struct DesktopAppRunning: AgentAppRunStateSource {
        let toggle: DesktopToggle
        func isRunning() async -> Bool { toggle.running }
        func runningHostProcess() async -> AgentHostProcess? {
            toggle.running
                ? AgentHostProcess(pid: 7001, launchTime: ClaudeGUIListAdmissionTests.now.addingTimeInterval(-120))
                : nil
        }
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

        /// probeOnce → stream delivery → scanner mapping is an async continuation chain: after delivery goes quiet, take the value
        /// (an empty-batch round returns once emptyCapMs is reached).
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
        let toggle: DesktopToggle
        let probeClock: ProbeClock
        let evidenceSource: ClaudeEvidenceSource
        let scanner: SessionLivenessScanner
        let buffer: UpdateBuffer

        func setDesktopRunning(_ running: Bool) { toggle.running = running }

        /// Discovery observations after cold start / reconciliation (all observations after claim and row replay).
        func discoverBatches() async -> [AgentObservation] {
            readLayer.tickTails()
            return await readLayer.flatBatches()
        }

        func teardown() async {
            await readLayer.teardown()
        }

        init(
            readLayer: ClaudeReadLayerWorld,
            toggle: DesktopToggle,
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

        /// Same order as production: ingress delivers replay/incremental observations first (engine 3s tick), liveness then
        /// decides reachability (scanner tick).
        func scanTick(_ registry: AgentPresenceIndex) async -> AgentPresenceIndex {
            var next = registry
            readLayer.tickTails()
            for observation in await readLayer.flatBatches() {
                next = AgentObservationReducer.reduce(observation, in: next).registry
            }
            probeClock.offset += AgentMonitorConstants.probeInterval
            await evidenceSource.probeOnce()
            for update in await buffer.takeAllWhenSettled() {
                next = LivenessReducer.reduce(update, in: next).registry
            }
            return next
        }
    }

    /// Builds a world of "registry has no entry for the session + transcript exists (including a completed turn) + GUI list contains the
    /// session" — the prototype of the README race: the GUI session has ended, is not activated (no registry entry),
    /// the desktop app is running, and the Code list still lists it.
    private static func makeWorld(desktopRunning: Bool, inList: Bool = true) async throws -> World {
        let toggle = DesktopToggle(running: desktopRunning)
        let probeClock = ProbeClock()
        let readLayer = try await ClaudeReadLayerWorld.make(
            isToolReachable: { toggle.running },
            isGuiRunning: { toggle.running },
            clock: { Self.now }
        ) { dirs in
            try writeTranscript(dirs: dirs, name: sessionName)
            // Registry: the directory exists but has zero entries (there is indeed no claude session right now — an inactive GUI
            // session does not write the registry). available == true.
            if inList {
                try ClaudeReadLayerWorld.writeGuiEntry(
                    dirs: dirs, cliSessionID: sessionName, title: "GUI session")
            }
        }

        let buffer = UpdateBuffer()
        // Registry / GUI store reads go through snapshot closures (production = manifest-source snapshot port).
        let registryReader = ClaudeSessionRegistryReader(directoryURL: readLayer.dirs.sessionsDir)
        let guiReader = ClaudeCodeGUISessionStoreReader(directoryURL: readLayer.dirs.guiStoreDir)
        let evidenceSource = ClaudeEvidenceSource(
            mapping: readLayer.ingress,
            registrySnapshot: { [registryReader] in registryReader.readEntries() },
            guiSnapshot: { [guiReader] in
                let snapshot = guiReader.readSessions()
                return (snapshot.entries, snapshot.available)
            },
            appRunning: DesktopAppRunning(toggle: toggle),
            livePIDs: { [] },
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

    /// A transcript with one completed turn + a title line (real line shapes: ai-title / user /
    /// assistant end_turn, see the fields consumed by ClaudeTranscriptParser).
    private static func writeTranscript(
        dirs: ClaudeReadLayerFixtureDirs, name: String
    ) throws {
        let lines = [
            #"{"type":"ai-title","aiTitle":"GUI session","sessionId":"\#(name)"}"#,
            #"{"type":"user","promptId":"turn-\#(name)","message":{"content":"hello"},"origin":{"kind":"human"},"timestamp":"2026-07-31T08:28:54.487Z","cwd":"/tmp/proj"}"#,
            #"{"type":"assistant","message":{"role":"assistant","content":[{"type":"text","text":"final reply"}],"stop_reason":"end_turn"},"timestamp":"2026-07-31T08:28:55.000Z"}"#,
        ]
        _ = try ClaudeReadLayerWorld.writeTranscript(
            dirs: dirs, name: name, lines: lines, modifiedAt: now)
    }
}
