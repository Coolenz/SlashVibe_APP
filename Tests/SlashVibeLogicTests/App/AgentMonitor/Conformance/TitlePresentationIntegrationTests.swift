import Foundation
import SlashVibeDeviceProtocols
import SlashVibeApplication
import SlashVibeDomain
import Testing
@testable import SlashVibeInfrastructure

/// Integration anchor for the title presentation chain: a session title carried by the manifest/claim must reach the coordinator's presentation
/// snapshot (design/read-layer.md "Title Rules"). Covers two arrival orders: a persisted claim builds the card first (real
/// read-layer world: registry discovery → scanMeta reads the transcript custom-title line),
/// and a direct SessionStart builds the card first (hook track, cwd-only) with the claim supplying the title later.
@Suite struct TitlePresentationIntegrationTests {

    private static let now = Date(timeIntervalSince1970: 1_783_000_000)
    private static let sessionKey = "aaaaaaaa-0000-0000-0000-000000000001"
    private static var sessionID: SessionID {
        SessionID(product: .claudeCode, productSessionID: sessionKey)
    }

    private func waitUntil(
        timeout: TimeInterval = 3,
        _ predicate: @Sendable () async -> Bool
    ) async -> Bool {
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            if await predicate() { return true }
            try? await Task.sleep(for: .milliseconds(10))
        }
        return await predicate()
    }

    /// Real read-layer world: registry discovery → reverse transcript scan for custom-title → the claim carries the
    /// title → the coordinator presentation snapshot must contain the title.
    @Test
    func persistedClaimTitleReachesPresentationSnapshot() async throws {
        let unique = UUID().uuidString.prefix(6)
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("sv-title-presentation-\(unique)", isDirectory: true)
            .resolvingSymlinksInPath()
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let dirs = ClaudeReadLayerFixtureDirs(
            projectsRoot: root.appendingPathComponent("projects", isDirectory: true),
            guiStoreDir: root.appendingPathComponent("gui-store", isDirectory: true),
            sessionsDir: root.appendingPathComponent("sessions", isDirectory: true)
        )
        for dir in [dirs.projectsRoot, dirs.guiStoreDir, dirs.sessionsDir] {
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        }
        try ClaudeReadLayerWorld.writeTranscript(
            dirs: dirs, name: Self.sessionKey,
            lines: ["{\"type\":\"custom-title\",\"customTitle\":\"Session 4\",\"sessionId\":\"\(Self.sessionKey)\"}"],
            modifiedAt: Self.now.addingTimeInterval(-60))
        try ClaudeReadLayerWorld.writeRegistryEntry(
            dirs: dirs, pid: 42, sessionID: Self.sessionKey,
            startedAt: Self.now.addingTimeInterval(-120),
            updatedAt: Self.now.addingTimeInterval(-60))

        let tailPool = FileTailPool()
        let guiSource = ClaudeGUISessionStoreOwner(
            directoryURL: dirs.guiStoreDir, projectsRootURL: dirs.projectsRoot)
        let registrySource = ClaudeSessionRegistryOwner(
            directoryURL: dirs.sessionsDir, projectsRootURL: dirs.projectsRoot,
            livePIDs: { [42] }, processStartTime: { _ in nil })
        let ingress = ClaudeTranscriptIngress(
            guiManifests: [guiSource],
            registryManifest: registrySource,
            tailPool: tailPool,
            reachability: ReachabilityDetectorStubs.claude(livePIDs: [42], guiRunning: false),
            anchorResolver: { _ in nil },
            clock: { Self.now })
        await ingress.activate()
        await guiSource.activate()
        await registrySource.activate()

        let coordinator = makeAgentMonitorCoordinatorForTest()
        await coordinator.attach(ingress)
        defer { Task {
            await coordinator.shutdown()
            await ingress.shutdown()
            await guiSource.shutdown()
            await registrySource.shutdown()
        } }

        // The claim builds a candidate (not in the presentation snapshot); probe .alive moves it to present,
        // after which the title must be in the snapshot (the production visible card takes this path). alive leaves no trace for
        // unknown sessions and is idempotent for present ones, and the delivery moment of the read layer's claim is unobservable — each round
        // polling re-emits one alive beat (production = the scanner beat), and the next beat after the claim lands
        // promotes it, independent of delivery order.
        let delivered = await waitUntil {
            await coordinator.ingest([SessionLivenessEvent(
                sessionID: Self.sessionID,
                liveness: .alive(AgentProcessIdentity(pid: 7001, launchTime: nil, kind: .guiApp), reliability: .authoritative),
                checkedAt: Self.now)])
            return await coordinator.latestSnapshot()?.presences[Self.sessionID]?.session.title
                == "Session 4"
        }
        #expect(delivered)
    }

    /// A direct SessionStart (hook track, no title) builds the card first, and the persisted claim's title arrives later:
    /// mergeDescriptor must fill in the title.
    @Test
    func claimTitleAppliesAfterDirectSessionStart() async throws {
        let coordinator = makeAgentMonitorCoordinatorForTest()
        let source = BufferedTitleSource()
        await coordinator.attach(source)
        defer { Task { await coordinator.shutdown() } }

        let directStart = AgentObservation(
            sessionID: Self.sessionID,
            occurredAt: Self.now, observedAt: Self.now,
            evidence: .directEvent,
            payload: .session(.started))
        let directCwd = AgentObservation(
            sessionID: Self.sessionID,
            occurredAt: Self.now, observedAt: Self.now,
            evidence: .directEvent,
            payload: .session(.descriptor(
                SessionDescriptorObservation(title: nil, workingDirectory: "/Users/user/proj"))))
        let claim = AgentPresenceClaim(
            sessionID: Self.sessionID,
            operability: .heldWithoutAnchor,
            descriptor: SessionDescriptorObservation(title: "Late-arriving title"),
            occurredAt: Self.now.addingTimeInterval(-60)
        ).persistedObservations(observedAt: Self.now)

        source.emit([directStart, directCwd])
        source.emit(claim)

        // Both the direct event and the claim are delivered through the stream, and their moments are unobservable; alive is idempotent and leaves no trace
        // for sessions without a candidate — re-emit by polling until the candidate is promoted and the title filled in, independent of delivery order.
        let titled = await waitUntil {
            await coordinator.ingest([SessionLivenessEvent(
                sessionID: Self.sessionID,
                liveness: .alive(AgentProcessIdentity(pid: 7001, launchTime: nil, kind: .guiApp), reliability: .authoritative),
                checkedAt: Self.now)])
            return await coordinator.latestSnapshot()?.presences[Self.sessionID]?.session.title
                == "Late-arriving title"
        }
        #expect(titled)
        source.finish()
    }
}

/// Single-consumer batch stream source (drives the coordinator directly).
private final class BufferedTitleSource: AgentObservationSource, @unchecked Sendable {
    var batches: AsyncStream<[AgentObservation]>
    private var continuation: AsyncStream<[AgentObservation]>.Continuation

    init() {
        let (stream, continuation) = AsyncStream.makeStream(of: [AgentObservation].self)
        self.batches = stream
        self.continuation = continuation
    }

    func emit(_ batch: [AgentObservation]) {
        continuation.yield(batch)
    }

    func finish() {
        continuation.finish()
    }
}
