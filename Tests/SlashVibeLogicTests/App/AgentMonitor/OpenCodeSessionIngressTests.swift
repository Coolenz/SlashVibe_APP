import Foundation
import SlashVibeDeviceProtocols
import SlashVibeDomain
import Testing
@testable import SlashVibeInfrastructure

/// Discovery gate and anchor host of `OpenCodeSessionIngress` (OpenCode persistent ingress)
///: a live TUI exists (including one parked on the home page) → the manifest shows all
/// unarchived sessions within the window as discovered; no TUI → the manifest builds no card (same gate as design/agents/opencode.md "Discovery"); anchor host =
/// the TUI currently displaying that session first, otherwise the most recently switched TUI.
@Suite struct OpenCodeSessionIngressTests {

    /// Fixed clock injected by refresh; session activity times are taken relative to it (display window Debug 7 days).
    private static let now = Date(timeIntervalSince1970: 1_783_001_000)

    /// Single-consumer collector (the AsyncStream of `ingress.batches` has only one consumer loop),
    /// takes all batches after the quiet period.
    final class BatchCollector: @unchecked Sendable {
        private let lock = NSLock()
        private var _batches: [[AgentObservation]] = []
        private var task: Task<Void, Never>?

        func attach(_ ingress: OpenCodeSessionIngress) {
            lock.lock()
            defer { lock.unlock() }
            guard task == nil else { return }
            let stream = ingress.batches
            task = Task { [weak self] in
                for await batch in stream {
                    self?.append(batch)
                }
            }
        }

        private func append(_ batch: [AgentObservation]) {
            lock.lock()
            _batches.append(batch)
            lock.unlock()
        }

        func takeAll(quietMilliseconds: Int = 150) async -> [[AgentObservation]] {
            var last = -1
            while countSync != last {
                last = countSync
                try? await Task.sleep(for: .milliseconds(quietMilliseconds))
            }
            return takeAllSync()
        }

        private var countSync: Int {
            lock.lock(); defer { lock.unlock() }
            return _batches.count
        }

        private func takeAllSync() -> [[AgentObservation]] {
            lock.lock()
            let taken = _batches
            _batches = []
            lock.unlock()
            return taken
        }
    }

    private struct World {
        let ingress: OpenCodeSessionIngress
        let index: OpenCodeSessionIndexOwner
        let collector: BatchCollector
    }

    /// Assemble the real pipeline: the ingress consumer starts first, the manifest source cold-starts afterwards (entries go into entries).
    private func makeWorld(
        sessions: [(id: String, idleMSAgo: Double?, archived: Bool)],
        viewers: [(pid: Int32, sessionID: String?, updatedAtMSAgo: Double, termProgram: String)]
    ) async throws -> World {
        let dirs = try OpenCodeReadLayerHarness.makeDirs()
        try OpenCodeReadLayerHarness.makeDatabase(dirs: dirs)
        for session in sessions {
            try OpenCodeReadLayerHarness.insertSession(
                dirs: dirs,
                id: session.id,
                title: "Title \(session.id)",
                directory: "/tmp/\(session.id)",
                idleMS: session.idleMSAgo.map { Self.now.timeIntervalSince1970 * 1_000 - $0 },
                archivedMS: session.archived ? Self.now.timeIntervalSince1970 * 1_000 : nil
            )
        }
        for viewer in viewers {
            try OpenCodeReadLayerHarness.writeViewerRecord(
                dirs: dirs,
                pid: viewer.pid,
                sessionID: viewer.sessionID,
                updatedAtMS: Self.now.timeIntervalSince1970 * 1_000 - viewer.updatedAtMSAgo,
                termProgram: viewer.termProgram
            )
        }
        let index = OpenCodeSessionIndexOwner(databaseURL: dirs.databaseURL)
        let viewersRegistry = OpenCodeViewerRegistry(
            directoryURL: dirs.viewersDir,
            launchTime: OpenCodeReadLayerHarness.launchTimeFake()
        )
        let ingress = OpenCodeSessionIngress(index: index, viewers: viewersRegistry)
        let collector = BatchCollector()
        collector.attach(ingress)
        await ingress.activate()
        await index.activate()
        return World(ingress: ingress, index: index, collector: collector)
    }

    private func sessionStartedIDs(_ batches: [[AgentObservation]]) -> Set<String> {
        var ids = Set<String>()
        for observation in batches.flatMap({ $0 }) {
            if case .session(.started) = observation.payload {
                ids.insert(observation.sessionID.productSessionID)
            }
        }
        return ids
    }

    /// The host of the most recent anchor observation of a session (for duplicate anchors in the same beat, take any one).
    private func anchorHost(_ batches: [[AgentObservation]], sessionID: String) -> TerminalHost? {
        for observation in batches.flatMap({ $0 }).reversed() {
            if observation.sessionID.productSessionID == sessionID,
               case .session(.jumpAnchor(.terminal(.openCodeSession(let host, _)))) = observation.payload {
                return host
            }
        }
        return nil
    }

    @Test
    func tuiPresenceDiscoversManifestWindowSessions() async throws {
        // A TUI parked on the home page (sessionID nil) also counts as "present": all unarchived sessions within the display window pass the gate.
        let world = try await makeWorld(
            sessions: [
                (id: "ses-a", idleMSAgo: 10_000, archived: false),
                (id: "ses-b", idleMSAgo: 50_000, archived: false),
                (id: "ses-arch", idleMSAgo: 10_000, archived: true),
            ],
            viewers: [(pid: 101, sessionID: nil, updatedAtMSAgo: 1_000, termProgram: "iTerm.app")]
        )
        _ = await world.collector.takeAll()  // drain the cold-start pipeline quiet period

        await world.ingress.refresh(now: Self.now)
        let batches = await world.collector.takeAll()
        let observations = batches.flatMap { $0 }
        #expect(sessionStartedIDs(batches) == ["ses-a", "ses-b"])  // archived rows are not discovered
        #expect(anchorHost(batches, sessionID: "ses-a") == .iTerm)
        // Discovered ⇒ actionable: besides started, a descriptor (title + working directory) is carried.
        let hasDescriptor = observations.contains {
            if case .session(.descriptor(let descriptor)) = $0.payload,
               $0.sessionID.productSessionID == "ses-a" {
                return descriptor.title == "Title ses-a" && descriptor.workingDirectory == "/tmp/ses-a"
            }
            return false
        }
        #expect(hasDescriptor)
        await world.ingress.shutdown()
        await world.index.shutdown()
    }

    @Test
    func noTuiDiscoversNothingFromManifest() async throws {
        // No TUI: the manifest builds no card (design/agents/opencode.md "Discovery" — otherwise SlashVibe would push history sessions onto the island at launch).
        let world = try await makeWorld(
            sessions: [
                (id: "ses-a", idleMSAgo: 10_000, archived: false),
                (id: "ses-b", idleMSAgo: 20_000, archived: false),
            ],
            viewers: []
        )
        _ = await world.collector.takeAll()

        await world.ingress.refresh(now: Self.now)
        let batches = await world.collector.takeAll()
        #expect(batches.flatMap { $0 }.isEmpty)
        await world.ingress.shutdown()
        await world.index.shutdown()
    }

    @Test
    func anchorHostPrefersViewingTuiThenMostRecent() async throws {
        // The TUI currently displaying that session (iTerm) first; a session not being displayed takes the most recently switched TUI
        // (ghostty, newer updatedAt) — same rule as jumpTarget(sessionID:).
        let world = try await makeWorld(
            sessions: [
                (id: "ses-a", idleMSAgo: 10_000, archived: false),
                (id: "ses-b", idleMSAgo: 20_000, archived: false),
            ],
            viewers: [
                (pid: 201, sessionID: nil, updatedAtMSAgo: 1_000, termProgram: "ghostty"),
                (pid: 202, sessionID: "ses-a", updatedAtMSAgo: 60_000, termProgram: "iTerm.app"),
            ]
        )
        _ = await world.collector.takeAll()

        await world.ingress.refresh(now: Self.now)
        let batches = await world.collector.takeAll()
        #expect(anchorHost(batches, sessionID: "ses-a") == .iTerm)  // the TUI currently displaying it
        #expect(anchorHost(batches, sessionID: "ses-b") == .ghostty)  // the most recently switched TUI
        await world.ingress.shutdown()
        await world.index.shutdown()
    }
}
