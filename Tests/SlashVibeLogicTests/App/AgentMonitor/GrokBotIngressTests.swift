import Foundation
import Testing
import SlashVibeDomain
@testable import SlashVibeInfrastructure

/// `GrokBotIngress` / `GrokBotEvidenceSource`: synthetic cache (Grok Bot 1.2.3 shape) -> Agent Monitor observations.
@Suite struct GrokBotIngressTests {

    private static let account = "sand.client.slice.account.test-user"
    private static let now = Date(timeIntervalSince1970: 1_795_000_000)
    private static let nowMillis = 1_795_000_000_000

    // MARK: - Discovery

    @Test
    func discoveryClaimsSessionWithDeepLinkAndReplaysLatestTurn() async throws {
        let world = try World(running: true)
        try world.writeRoster([Self.row("b1", name: "daily news")])
        try world.writeTranscript("b1", [
            Self.user("r1", seq: 1, text: "Check the news"),
            Self.reply("r1", seq: 2, text: "Three today"),
        ])
        await world.ingress.activate()
        await world.ingress.tick()

        let batch = try #require(await world.nextBatch())
        let sid = SessionID(product: .grokBot, productSessionID: "b1")
        #expect(batch.allSatisfy { $0.sessionID == sid && $0.evidence == .persistedRecord })
        #expect(batch.map(\.payload) == [
            .session(.started),
            .session(.descriptor(SessionDescriptorObservation(title: "daily news"))),
            .session(.jumpAnchor(.application(.grokBot(id: "b1")))),
            .session(.surface(.gui)),
            .turn(turnKey: "r1", parentTurnKey: nil,
                  observation: .started(TurnStartObservation(taskPrompt: "Check the news"))),
            .turn(turnKey: "r1", parentTurnKey: nil,
                  observation: .completed(TurnCompletionObservation(text: "Three today"))),
        ])
    }

    @Test
    func offSidebarAndOutOfWindowBotsAreSkipped() async throws {
        let world = try World(running: true)
        try world.writeRoster([
            Self.row("gone", name: "removed", extra: ["isRemovedFromSidebar": true]),
            Self.row("old", name: "old", activityMillis: Self.nowMillis - 25 * 3_600_000),
            Self.row("b1", name: "kept"),
        ])
        await world.ingress.activate()
        await world.ingress.tick()
        #expect(await world.ingress.livenessTargets().map(\.sessionID.productSessionID) == ["b1"])
    }

    // MARK: - Incremental

    @Test
    func unchangedCacheIsNotReparsedAndNewTurnStartsWorking() async throws {
        let world = try World(running: true)
        try world.writeRoster([Self.row("b1", name: "daily news")])
        try world.writeTranscript("b1", [Self.user("r1", seq: 1), Self.reply("r1", seq: 2)])
        await world.ingress.activate()
        await world.ingress.tick()
        _ = await world.nextBatch()

        await world.ingress.tick() // fingerprint unchanged: no batch produced
        try world.writeTranscript("b1", [
            Self.user("r1", seq: 1), Self.reply("r1", seq: 2), Self.user("r2", seq: 3, text: "Check again"),
        ])
        await world.ingress.tick()

        let batch = try #require(await world.nextBatch())
        #expect(batch.map(\.payload) == [
            .turn(turnKey: "r2", parentTurnKey: nil,
                  observation: .started(TurnStartObservation(taskPrompt: "Check again"))),
        ])
    }

    @Test
    func pendingSecretRequestCompletesTurnWithActionText() async throws {
        let world = try World(running: true)
        try world.writeRoster([Self.row("b1", name: "bot")])
        try world.writeTranscript("b1", [
            Self.user("r1", seq: 1),
            ["kind": "send-message", "requestId": "r1", "seq": 2, "timestampMs": 2_000, "secretProvided": false,
             "message": ["type": "secret-request", "secretRequest": ["label": "API key"]]],
        ])
        await world.ingress.activate()
        await world.ingress.tick()

        let batch = try #require(await world.nextBatch())
        #expect(batch.last?.payload == .turn(turnKey: "r1", parentTurnKey: nil,
                                             observation: .completed(TurnCompletionObservation(text: "Secret needed: API key"))))
    }

    @Test
    func renamedBotUpdatesDescriptorAndRemovedBotEnds() async throws {
        let world = try World(running: true)
        try world.writeRoster([Self.row("b1", name: "old name"), Self.row("b2", name: "other")])
        await world.ingress.activate()
        await world.ingress.tick()
        _ = await world.nextBatch()

        try world.writeRoster([Self.row("b1", name: "new name")])
        await world.ingress.tick()

        let batch = try #require(await world.nextBatch())
        #expect(batch.map(\.payload) == [
            .session(.descriptor(SessionDescriptorObservation(title: "new name"))),
            .session(.ended),
        ])
        #expect(batch.last?.sessionID.productSessionID == "b2")
    }

    // MARK: - Failure and absence

    @Test
    func formatMismatchKeepsSessionsAndYieldsNothing() async throws {
        let world = try World(running: true)
        try world.writeRoster([Self.row("b1", name: "bot")])
        await world.ingress.activate()
        await world.ingress.tick()
        _ = await world.nextBatch()

        try world.writeBlob("\(Self.account).roster.last-roster", version: 5, value: ["rows": []])
        await world.ingress.tick()
        #expect(await world.ingress.livenessTargets().count == 1)

        try world.writeRoster([Self.row("b1", name: "renamed")])
        await world.ingress.tick()
        let batch = try #require(await world.nextBatch())
        #expect(batch.map(\.payload) == [.session(.descriptor(SessionDescriptorObservation(title: "renamed")))])
    }

    @Test
    func missingCacheDirectoryEndsTrackedSessions() async throws {
        let world = try World(running: true)
        try world.writeRoster([Self.row("b1", name: "bot")])
        await world.ingress.activate()
        await world.ingress.tick()
        _ = await world.nextBatch()

        try FileManager.default.removeItem(at: world.root)
        await world.ingress.tick()

        let batch = try #require(await world.nextBatch())
        #expect(batch.map(\.payload) == [.session(.ended)])
    }

    @Test
    func staleEvictionNeedsGrokBotRunning() async throws {
        let world = try World(running: true)
        try world.writeRoster([Self.row("b1", name: "bot")])
        await world.ingress.activate()
        await world.ingress.tick()
        _ = await world.nextBatch()

        let later = Self.now.addingTimeInterval(25 * 3_600)
        await world.app.set(running: false)
        await world.ingress.evictStaleSessions(now: later)
        #expect(await world.ingress.livenessTargets().count == 1)

        await world.app.set(running: true)
        await world.ingress.evictStaleSessions(now: later)
        let batch = try #require(await world.nextBatch())
        #expect(batch.map(\.payload) == [.session(.ended)])
    }

    // MARK: - Liveness evidence

    @Test
    func evidenceFollowsGrokBotProcess() async throws {
        let world = try World(running: true)
        try world.writeRoster([Self.row("b1", name: "bot")])
        await world.ingress.activate()
        await world.ingress.tick()
        let evidence = GrokBotEvidenceSource(ingress: world.ingress, appRunning: world.app)
        var iterator = evidence.evidence.makeAsyncIterator()
        await evidence.activate()

        await evidence.probeOnce()
        let running = try #require(await iterator.next())
        #expect(running.map(\.liveness) == [.alive(AgentProcessIdentity(pid: 42, launchTime: nil, kind: .guiApp), reliability: .authoritative)])

        await world.app.set(running: false)
        await evidence.probeOnce()
        let stopped = try #require(await iterator.next())
        #expect(stopped.map(\.liveness) == [.absent(.authoritative)])
    }

    // MARK: - Helpers

    actor FakeApp: AgentAppRunStateSource {
        var running: Bool
        init(running: Bool) { self.running = running }
        func set(running: Bool) { self.running = running }
        func isRunning() async -> Bool { running }
        func runningHostProcess() async -> AgentHostProcess? {
            running ? AgentHostProcess(pid: 42, launchTime: nil) : nil
        }
    }

    private final class World: @unchecked Sendable {
        let root: URL
        let app: FakeApp
        let ingress: GrokBotIngress
        private var iterator: AsyncStream<[AgentObservation]>.AsyncIterator
        private var writes = 0

        init(running: Bool) throws {
            root = FileManager.default.temporaryDirectory.appendingPathComponent("grok-ingress-\(UUID().uuidString)")
            try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
            app = FakeApp(running: running)
            // Explicit 24h window: the default admission window in Debug builds is 7 days.
            ingress = GrokBotIngress(reader: GrokBotCacheReader(root: root), appRunning: app,
                                     admission: SessionFreshnessPolicy(recentWindow: 24 * 3_600),
                                     clock: { GrokBotIngressTests.now })
            iterator = ingress.batches.makeAsyncIterator()
        }

        func nextBatch() async -> [AgentObservation]? { await iterator.next() }

        func writeRoster(_ rows: [[String: Any]]) throws {
            try writeBlob("\(GrokBotIngressTests.account).roster.last-roster", version: 4, value: ["rows": rows])
        }

        func writeTranscript(_ botID: String, _ entries: [[String: Any]]) throws {
            try writeBlob("\(GrokBotIngressTests.account).transcript.replicas.\(botID)", version: 1,
                          value: ["entries": entries])
        }

        /// Each write appends an incrementing padding field so the file size changes (mtime may stay the same within one second).
        func writeBlob(_ key: String, version: Int, value: [String: Any]) throws {
            writes += 1
            let object: [String: Any] = ["schemaVersion": version, "value": value,
                                         "pad": String(repeating: "x", count: writes)]
            try JSONSerialization.data(withJSONObject: object)
                .write(to: root.appendingPathComponent(GrokBotIngressTests.blobName(key)))
        }
    }

    private static func row(_ id: String, name: String, activityMillis: Int = nowMillis - 60_000,
                            extra: [String: Any] = [:]) -> [String: Any] {
        var row: [String: Any] = ["id": id, "name": name, "lastActivityAt": activityMillis]
        row.merge(extra) { $1 }
        return row
    }

    private static func user(_ request: String, seq: Int, text: String = "hi") -> [String: Any] {
        ["kind": "message", "role": "user", "content": text, "requestId": request, "seq": seq, "timestampMs": seq * 1000]
    }

    private static func reply(_ request: String, seq: Int, text: String = "ok") -> [String: Any] {
        ["kind": "send-message", "requestId": request, "seq": seq, "timestampMs": seq * 1000,
         "message": ["type": "text", "content": text]]
    }

    static func blobName(_ key: String) -> String {
        let alphabet = Array("abcdefghijklmnopqrstuvwxyz234567")
        var bits = 0, buffer = 0, out = ""
        for byte in Array(key.utf8) {
            buffer = (buffer << 8) | Int(byte)
            bits += 8
            while bits >= 5 {
                bits -= 5
                out.append(alphabet[(buffer >> bits) & 31])
            }
        }
        if bits > 0 { out.append(alphabet[(buffer << (5 - bits)) & 31]) }
        return out + ".blob"
    }
}

extension GrokBotIngressTests {
    @Test
    func grokBotStartingLaterDiscoversUnchangedCache() async throws {
        let world = try World(running: false)
        try world.writeRoster([Self.row("b1", name: "bot")])
        await world.ingress.activate()
        await world.ingress.tick()
        #expect(await world.ingress.livenessTargets().isEmpty)

        await world.app.set(running: true)
        await world.ingress.tick()
        #expect(await world.ingress.livenessTargets().count == 1)
    }
}
