import Foundation
import SlashVibeDeviceProtocols
import SlashVibeDomain
@testable import SlashVibeInfrastructure

/// Shared assembly of the OpenCode read-layer test world (design/read-layer.md "Unified read layer"): a `session_v2` temp database
/// and TUI holder records, through the real index owner, viewer registry and ingress. Driving: `refresh()` is the engine's 3s
/// `opencode.viewers` tick; `drainBatches()` takes every batch that arrived.
final class OpenCodeReadLayerWorld: @unchecked Sendable {

    typealias SessionFixture = (id: String, idleMSAgo: Double?, archived: Bool)
    typealias ViewerFixture = (pid: Int32, sessionID: String?, updatedAtMSAgo: Double, termProgram: String)

    /// Fixed clock of the world; session activity times are relative to it.
    let now: Date
    let dirs: OpenCodeReadLayerHarness.FixtureDirs
    let index: OpenCodeSessionIndexOwner
    let viewers: OpenCodeViewerRegistry
    /// OpenCode's reachability probe: the viewer records and the service of one round (design/mechanisms.md "Process probes").
    let reachability: OpenCodeReachabilityDetector
    let ingress: OpenCodeSessionIngress
    /// The reachability probe's clock. `setViewer` moves it past the memo, so the next round reads the new record.
    let probeClock: ClockBox
    private let recorder: ClaudeIngressBatchRecorder
    private let pump: Task<Void, Never>

    static func make(
        now: Date = IngressWorlds.now,
        sessions: [SessionFixture] = [],
        viewers: [ViewerFixture] = []
    ) async throws -> OpenCodeReadLayerWorld {
        let dirs = try OpenCodeReadLayerHarness.makeDirs()
        try OpenCodeReadLayerHarness.makeDatabase(dirs: dirs)
        for session in sessions {
            try insert(session, dirs: dirs, now: now)
        }
        for viewer in viewers {
            try write(viewer, dirs: dirs, now: now)
        }
        let index = OpenCodeSessionIndexOwner(databaseURL: dirs.databaseURL)
        let viewerRegistry = OpenCodeViewerRegistry(
            directoryURL: dirs.viewersDir,
            launchTime: OpenCodeReadLayerHarness.launchTimeFake()
        )
        let probeClock = ClockBox()
        let reachability = OpenCodeReachabilityDetector(
            viewers: viewerRegistry,
            clock: { [probeClock] in probeClock.now }
        )
        let ingress = OpenCodeSessionIngress(index: index, reachability: reachability)
        // The batch consumer starts first; the manifest source cold-starts afterwards.
        let recorder = ClaudeIngressBatchRecorder()
        let stream = ingress.batches
        let pump = Task {
            for await batch in stream {
                await recorder.record(batch)
            }
        }
        await ingress.activate()
        await index.activate()
        return OpenCodeReadLayerWorld(
            now: now,
            dirs: dirs,
            index: index,
            viewers: viewerRegistry,
            reachability: reachability,
            ingress: ingress,
            probeClock: probeClock,
            recorder: recorder,
            pump: pump
        )
    }

    private init(
        now: Date,
        dirs: OpenCodeReadLayerHarness.FixtureDirs,
        index: OpenCodeSessionIndexOwner,
        viewers: OpenCodeViewerRegistry,
        reachability: OpenCodeReachabilityDetector,
        ingress: OpenCodeSessionIngress,
        probeClock: ClockBox,
        recorder: ClaudeIngressBatchRecorder,
        pump: Task<Void, Never>
    ) {
        self.now = now
        self.dirs = dirs
        self.index = index
        self.viewers = viewers
        self.reachability = reachability
        self.ingress = ingress
        self.probeClock = probeClock
        self.recorder = recorder
        self.pump = pump
    }

    // MARK: - Driving surface

    /// The engine's 3s `opencode.viewers` tick: discovery from the manifest and anchor re-issue.
    func refresh() async {
        await ingress.refresh(now: now)
    }

    /// The engine's 10s over-age eviction.
    func evictStale(at now: Date) async {
        await ingress.evictStaleSessions(now: now)
    }

    /// Waits for the pipeline to settle, then takes all observation batches.
    func drainBatches() async -> [[AgentObservation]] {
        await recorder.settle()
        return await recorder.takeAll()
    }

    func teardown() async {
        pump.cancel()
        await ingress.shutdown()
        await index.shutdown()
    }

    // MARK: - Fixtures

    /// Adds a session row whose activity is `idleMSAgo` before the world clock.
    func insertSession(_ session: SessionFixture) throws {
        try Self.insert(session, dirs: dirs, now: now)
    }

    /// Writes the TUI holder record; nil removes every record, so no TUI is live. The next round reads the new record.
    func setViewer(_ viewer: ViewerFixture?) throws {
        try Self.write(viewer, dirs: dirs, now: now)
        probeClock.now = probeClock.now.addingTimeInterval(5)
    }

    private static func insert(_ session: SessionFixture, dirs: OpenCodeReadLayerHarness.FixtureDirs, now: Date) throws {
        try OpenCodeReadLayerHarness.insertSession(
            dirs: dirs,
            id: session.id,
            title: "Title \(session.id)",
            directory: "/tmp/\(session.id)",
            idleMS: session.idleMSAgo.map { now.timeIntervalSince1970 * 1_000 - $0 },
            archivedMS: session.archived ? now.timeIntervalSince1970 * 1_000 : nil
        )
    }

    private static func write(_ viewer: ViewerFixture?, dirs: OpenCodeReadLayerHarness.FixtureDirs, now: Date) throws {
        guard let viewer else {
            let names = (try? FileManager.default.contentsOfDirectory(atPath: dirs.viewersDir.path)) ?? []
            for name in names where name.hasSuffix(".json") && !name.hasSuffix(".cmd.json") {
                try? FileManager.default.removeItem(at: dirs.viewersDir.appendingPathComponent(name))
            }
            return
        }
        try OpenCodeReadLayerHarness.writeViewerRecord(
            dirs: dirs,
            pid: viewer.pid,
            sessionID: viewer.sessionID,
            updatedAtMS: now.timeIntervalSince1970 * 1_000 - viewer.updatedAtMSAgo,
            termProgram: viewer.termProgram
        )
    }
}

extension OpenCodeReadLayerWorld: IngressWorld {

    private static let viewer: ViewerFixture = (pid: 101, sessionID: nil, updatedAtMSAgo: 1_000, termProgram: "iTerm.app")

    /// A live TUI, including one parked on the home page, is the agent program (design/agents/opencode.md "Discovery").
    func setAgentProgramRunning(_ running: Bool) async {
        try? setViewer(running ? Self.viewer : nil)
    }

    func addSecondSession() async throws {
        try insertSession((id: IngressWorlds.secondSessionID, idleMSAgo: 10_000, archived: false))
    }

    func reconcile() async {
        // The index delivers its entries to the ingress over a stream, and the discovery tick reads what landed, so let it land.
        await index.reconcile()
        try? await Task.sleep(for: .milliseconds(100))
        await refresh()
    }

    func trackedSessionIDs() async -> Set<String> {
        await ingress.trackedSessionIDs()
    }
}
