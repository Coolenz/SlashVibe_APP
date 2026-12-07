import Foundation
import SlashVibeDeviceProtocols
import SlashVibeDomain
@testable import SlashVibeInfrastructure

/// Shared assembly of the Claude read-layer test world (design/read-layer.md "Unified read layer").
///
/// Isomorphic to the production path: a real GUI store source + registry source (temp directory, FSEvents active) + real
/// tail pool + real ingress (consuming the manifest stream). Driving is done directly by tests, corresponding to the production engine cadence:
/// - `drainBatches()` = waits for the pipeline to drain, then takes all observation batches (including cold-start discovery);
/// - `reconcileSources()` = the engine's 10s TTL reconciliation (GUI-opened-later discovery, carrier for gate re-evaluation);
/// - `tickTails()` = the engine's 3s tail read;
/// - `evictStale(now:)` = the engine's 10s over-age eviction.
///
/// fixture directory conventions (consistent with real path shapes; the source derives the transcript from cwd munge):
/// - `projectsRoot`: transcript root; fixtures write `<root>/-tmp-proj/<sid>.jsonl`
///   (corresponding to in-line `cwd:"/tmp/proj"`).
/// - `guiStoreDir`: GUI store `<account>/<org>/local_*.json`.
/// - `sessionsDir`: registry `<pid>.json` (entries need `cwd:"/tmp/proj"` to derive
///   the transcript path).

/// Batch collector: the async pipeline (source → ingress → tail pool → batches) arrives within milliseconds,
/// `settle` converges by a quiet period, `waitFor` waits until a predicate is satisfied.
actor ClaudeIngressBatchRecorder {
    private(set) var batches: [[AgentObservation]] = []

    func record(_ batch: [AgentObservation]) {
        batches.append(batch)
    }

    func takeAll() -> [[AgentObservation]] {
        let taken = batches
        batches = []
        return taken
    }

    func all() -> [[AgentObservation]] {
        batches
    }

    func waitFor(
        _ predicate: @escaping ([[AgentObservation]]) -> Bool,
        timeout: TimeInterval = 3
    ) async -> Bool {
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            if predicate(batches) { return true }
            try? await Task.sleep(for: .milliseconds(10))
        }
        return predicate(batches)
    }

    /// Considered drained once `quietMilliseconds` pass with no new batch (only covers scheduling jitter, no large waits).
    func settle(quietMilliseconds: Int = 150) async {
        var last = -1
        while batches.count != last {
            last = batches.count
            try? await Task.sleep(for: .milliseconds(quietMilliseconds))
        }
    }
}

struct ClaudeReadLayerFixtureDirs: Sendable {
    let projectsRoot: URL
    let guiStoreDir: URL
    let sessionsDir: URL
}

final class ClaudeReadLayerWorld: @unchecked Sendable {

    let dirs: ClaudeReadLayerFixtureDirs
    let guiSource: ClaudeGUISessionStoreOwner
    let registrySource: ClaudeSessionRegistryOwner
    let tailPool: FileTailPool
    let ingress: ClaudeTranscriptIngress
    /// Claude's reachability probe, built on `livePIDs` and `appRunning` (design/mechanisms.md "Process probes"). An evidence
    /// source a test builds itself reads the same one: `MergingEvidenceSource(targets:probe:logLabel:)` with this probe.
    let reachability: ClaudeReachabilityDetector
    /// The reachability probe's clock. A test that changes a process fact moves it past the memo (`nextProbeRound()`).
    let probeClock: ClockBox
    let recorder: ClaudeIngressBatchRecorder
    private let pump: Task<Void, Never>

    /// Assembly order matches the production Runtime (assembly-order invariant, design/mechanisms.md "Startup, pause and exit"): the ingress consumer starts first, the two sources then
    /// start (cold-start batches enter the buffer without loss).
    /// - `livePIDs`: the live `claude` processes the reachability probe finds. The default keeps an agent program running.
    /// - `appRunning`: the Claude desktop app as the probe finds it; a test that opens or closes it between phases keeps its own
    ///   reference to the source it passes.
    /// - `registryLivePIDs`: the live processes the registry owner judges its entries with; the default holds no entry.
    static func make(
        livePIDs: @escaping @Sendable () -> [Int32] = { [6001] },
        appRunning: any AgentAppRunStateSource = MutableAppRunning(false),
        anchorResolver: @escaping @Sendable (SessionID) async -> JumpAnchor? = { _ in nil },
        registryLivePIDs: @escaping @Sendable () -> [Int32] = { [] },
        registryProcessStartTime: @escaping @Sendable (pid_t) -> Date? = { _ in nil },
        clock: @escaping @Sendable () -> Date = { Date() },
        prepare: (ClaudeReadLayerFixtureDirs) throws -> Void = { _ in }
    ) async throws -> ClaudeReadLayerWorld {
        let unique = UUID().uuidString.prefix(6)
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("sv-readlayer-\(unique)", isDirectory: true)
            .resolvingSymlinksInPath()
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let dirs = ClaudeReadLayerFixtureDirs(
            projectsRoot: root.appendingPathComponent("projects", isDirectory: true),
            guiStoreDir: root.appendingPathComponent("gui-store", isDirectory: true),
            sessionsDir: root.appendingPathComponent("sessions", isDirectory: true)
        )
        // The registry / GUI store directories are created empty by default: a registry that is "directory present with zero entries" = available
        // (there really are no claude sessions), which differs from "directory missing = unavailable → the whole round is silent" semantics --
        // liveness miss depends on the former.
        for dir in [dirs.projectsRoot, dirs.guiStoreDir, dirs.sessionsDir] {
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        }
        try prepare(dirs)

        let tailPool = FileTailPool()
        let guiSource = ClaudeGUISessionStoreOwner(
            directoryURL: dirs.guiStoreDir,
            projectsRootURL: dirs.projectsRoot
        )
        let registrySource = ClaudeSessionRegistryOwner(
            directoryURL: dirs.sessionsDir,
            projectsRootURL: dirs.projectsRoot,
            livePIDs: registryLivePIDs,
            processStartTime: registryProcessStartTime
        )
        // The probe reads the registry and the GUI store through the owners' snapshot ports, as in production.
        let probeClock = ClockBox()
        let reachability = ClaudeReachabilityDetector(
            processDetector: ClaudeProcessDetector(runExecutable: { _, _ in
                livePIDs().map(String.init).joined(separator: "\n")
            }),
            appRunning: appRunning,
            registrySnapshot: { [registrySource] in await registrySource.rawSnapshot() },
            guiSnapshot: { [guiSource] in await guiSource.guiSnapshot() },
            processStartTime: registryProcessStartTime,
            clock: { [probeClock] in probeClock.now }
        )
        let ingress = ClaudeTranscriptIngress(
            guiManifests: [guiSource],
            registryManifest: registrySource,
            tailPool: tailPool,
            reachability: reachability,
            anchorResolver: anchorResolver,
            clock: clock
        )
        await ingress.activate()
        await guiSource.activate()
        await registrySource.activate()

        let recorder = ClaudeIngressBatchRecorder()
        let pump = Task {
            let stream = await ingress.batches
            for await batch in stream {
                await recorder.record(batch)
            }
        }
        return ClaudeReadLayerWorld(
            dirs: dirs,
            guiSource: guiSource,
            registrySource: registrySource,
            tailPool: tailPool,
            ingress: ingress,
            reachability: reachability,
            probeClock: probeClock,
            recorder: recorder,
            pump: pump
        )
    }

    private init(
        dirs: ClaudeReadLayerFixtureDirs,
        guiSource: ClaudeGUISessionStoreOwner,
        registrySource: ClaudeSessionRegistryOwner,
        tailPool: FileTailPool,
        ingress: ClaudeTranscriptIngress,
        reachability: ClaudeReachabilityDetector,
        probeClock: ClockBox,
        recorder: ClaudeIngressBatchRecorder,
        pump: Task<Void, Never>
    ) {
        self.dirs = dirs
        self.guiSource = guiSource
        self.registrySource = registrySource
        self.tailPool = tailPool
        self.ingress = ingress
        self.reachability = reachability
        self.probeClock = probeClock
        self.recorder = recorder
        self.pump = pump
    }

    // MARK: - Driving surface (corresponds to production engine cadence)

    /// Starts a new probe round: the reachability memo serves a fact for one second, so a test that has changed a process fact
    /// calls this before the round that must read it.
    func nextProbeRound() {
        probeClock.now = probeClock.now.addingTimeInterval(5)
    }

    /// Directly drives TTL reconciliation of the two sources: carrier for GUI-opened-later discovery and gate re-evaluation.
    func reconcileSources() async {
        await guiSource.reconcile()
        await registrySource.reconcile()
    }

    /// Directly drives one tail pool read round (engine 3s).
    func tickTails() {
        tailPool.tick()
    }

    /// Directly drives over-age eviction (engine 10s).
    func evictStale(now: Date) async {
        await ingress.evictStaleSessions(now: now)
    }

    /// Waits for the pipeline to drain, then takes all observation batches.
    func drainBatches() async -> [[AgentObservation]] {
        await recorder.settle()
        return await recorder.takeAll()
    }

    /// After draining, takes the flat observation list.
    func flatBatches() async -> [AgentObservation] {
        await drainBatches().flatMap { $0 }
    }

    /// Test teardown: terminates streams and FSEvents (fire-and-forget, used in defer).
    func teardown() async {
        pump.cancel()
        await ingress.shutdown()
        await guiSource.shutdown()
        await registrySource.shutdown()
    }

    // MARK: - fixture conveniences

    /// Writes a transcript: `<projectsRoot>/-tmp-proj/<sid>.jsonl` (in-line cwd=/tmp/proj,
    /// the source hits it via munge derivation).
    static func transcriptURL(dirs: ClaudeReadLayerFixtureDirs, name: String) -> URL {
        dirs.projectsRoot.appendingPathComponent("-tmp-proj", isDirectory: true)
            .appendingPathComponent("\(name).jsonl")
    }

    static func writeTranscript(
        dirs: ClaudeReadLayerFixtureDirs,
        name: String,
        lines: [String],
        modifiedAt: Date
    ) throws -> URL {
        let dir = dirs.projectsRoot.appendingPathComponent("-tmp-proj", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let url = dir.appendingPathComponent("\(name).jsonl")
        try Data((lines.joined(separator: "\n") + "\n").utf8).write(to: url)
        try FileManager.default.setAttributes(
            [.modificationDate: modifiedAt], ofItemAtPath: url.path)
        return url
    }

    /// Writes a registry entry: `<sessionsDir>/<pid>.json`.
    static func writeRegistryEntry(
        dirs: ClaudeReadLayerFixtureDirs,
        pid: Int32,
        sessionID: String,
        entrypoint: String = "cli",
        startedAt: Date,
        updatedAt: Date? = nil,
        cwd: String = "/tmp/proj",
        kind: String? = nil,
        version: String? = nil
    ) throws {
        try FileManager.default.createDirectory(
            at: dirs.sessionsDir, withIntermediateDirectories: true)
        var entry: [String: Any] = [
            "pid": Int(pid),
            "sessionId": sessionID,
            "entrypoint": entrypoint,
            "startedAt": startedAt.timeIntervalSince1970 * 1_000,
            "cwd": cwd,
        ]
        if let updatedAt {
            entry["updatedAt"] = updatedAt.timeIntervalSince1970 * 1_000
        }
        if let kind {
            entry["kind"] = kind
        }
        if let version {
            entry["version"] = version
        }
        try Data(try JSONSerialization.data(withJSONObject: entry))
            .write(to: dirs.sessionsDir.appendingPathComponent("\(pid).json"))
    }

    /// Writes a GUI store entry: `<guiStoreDir>/<account>/<org>/local_<sid>.json`.
    @discardableResult
    static func writeGuiEntry(
        dirs: ClaudeReadLayerFixtureDirs,
        cliSessionID: String,
        title: String? = "GUI session",
        cwd: String = "/tmp/proj",
        lastFocusedAt: Date? = nil,
        lastActivityAt: Date? = nil,
        createdAt: Date? = nil,
        isArchived: Bool = false
    ) throws -> URL {
        let orgDir = dirs.guiStoreDir
            .appendingPathComponent("account-uuid", isDirectory: true)
            .appendingPathComponent("org-uuid", isDirectory: true)
        try FileManager.default.createDirectory(at: orgDir, withIntermediateDirectories: true)
        var entry: [String: Any] = [
            "sessionId": "local_\(cliSessionID)",
            "cliSessionId": cliSessionID,
            "cwd": cwd,
            "isArchived": isArchived,
        ]
        if let title { entry["title"] = title }
        if let lastFocusedAt {
            entry["lastFocusedAt"] = lastFocusedAt.timeIntervalSince1970 * 1_000
        }
        if let lastActivityAt {
            entry["lastActivityAt"] = lastActivityAt.timeIntervalSince1970 * 1_000
        }
        if let createdAt {
            entry["createdAt"] = createdAt.timeIntervalSince1970 * 1_000
        }
        let url = orgDir.appendingPathComponent("local_\(cliSessionID).json")
        try Data(try JSONSerialization.data(withJSONObject: entry)).write(to: url)
        return url
    }
}
