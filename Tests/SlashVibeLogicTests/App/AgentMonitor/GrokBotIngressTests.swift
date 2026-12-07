import Foundation
import Testing
import SlashVibeDomain
@testable import SlashVibeInfrastructure

/// `GrokBotIngress` and its liveness evidence: a synthetic cache (Grok Bot 1.2.3 shape) → Agent Monitor observations. The discovery
/// gate is `IngressGateConformanceTests`; this suite is what is specific to Grok Bot: the deep-link claim, the sidebar and window
/// filters, incremental turns, and the cache failure paths.
@Suite struct GrokBotIngressTests {

    private typealias World = GrokBotReadLayerWorld

    // MARK: - Discovery

    @Test
    func discoveryClaimsSessionWithDeepLinkAndReplaysLatestTurn() async throws {
        let world = try World(running: true)
        try world.writeRoster([World.row("b1", name: "daily news")])
        try world.writeTranscript("b1", [
            World.user("r1", seq: 1, text: "Check the news"),
            World.reply("r1", seq: 2, text: "Three today"),
        ])
        await world.ingress.activate()
        await world.tick()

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
            World.row("gone", name: "removed", extra: ["isRemovedFromSidebar": true]),
            World.row("old", name: "old", activityMillis: World.nowMillis - 25 * 3_600_000),
            World.row("b1", name: "kept"),
        ])
        await world.ingress.activate()
        await world.tick()
        #expect(await world.ingress.livenessTargets().map(\.sessionID.productSessionID) == ["b1"])
    }

    // MARK: - Incremental

    @Test
    func unchangedCacheIsNotReparsedAndNewTurnStartsWorking() async throws {
        let world = try World(running: true)
        try world.writeRoster([World.row("b1", name: "daily news")])
        try world.writeTranscript("b1", [World.user("r1", seq: 1), World.reply("r1", seq: 2)])
        await world.ingress.activate()
        await world.tick()
        _ = await world.nextBatch()

        await world.tick() // fingerprint unchanged: no batch produced
        try world.writeTranscript("b1", [
            World.user("r1", seq: 1), World.reply("r1", seq: 2), World.user("r2", seq: 3, text: "Check again"),
        ])
        await world.tick()

        let batch = try #require(await world.nextBatch())
        #expect(batch.map(\.payload) == [
            .turn(turnKey: "r2", parentTurnKey: nil,
                  observation: .started(TurnStartObservation(taskPrompt: "Check again"))),
        ])
    }

    @Test
    func pendingSecretRequestCompletesTurnWithActionText() async throws {
        let world = try World(running: true)
        try world.writeRoster([World.row("b1", name: "bot")])
        try world.writeTranscript("b1", [
            World.user("r1", seq: 1),
            ["kind": "send-message", "requestId": "r1", "seq": 2, "timestampMs": 2_000, "secretProvided": false,
             "message": ["type": "secret-request", "secretRequest": ["label": "API key"]]],
        ])
        await world.ingress.activate()
        await world.tick()

        let batch = try #require(await world.nextBatch())
        #expect(batch.last?.payload == .turn(turnKey: "r1", parentTurnKey: nil,
                                             observation: .completed(TurnCompletionObservation(text: "Secret needed: API key"))))
    }

    @Test
    func renamedBotUpdatesDescriptorAndRemovedBotEnds() async throws {
        let world = try World(running: true)
        try world.writeRoster([World.row("b1", name: "old name"), World.row("b2", name: "other")])
        await world.ingress.activate()
        await world.tick()
        _ = await world.nextBatch()

        try world.writeRoster([World.row("b1", name: "new name")])
        await world.tick()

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
        try world.writeRoster([World.row("b1", name: "bot")])
        await world.ingress.activate()
        await world.tick()
        _ = await world.nextBatch()

        try world.writeBlob("\(World.account).roster.last-roster", version: 5, value: ["rows": []])
        await world.tick()
        #expect(await world.ingress.livenessTargets().count == 1)

        try world.writeRoster([World.row("b1", name: "renamed")])
        await world.tick()
        let batch = try #require(await world.nextBatch())
        #expect(batch.map(\.payload) == [.session(.descriptor(SessionDescriptorObservation(title: "renamed")))])
    }

    @Test
    func missingCacheDirectoryEndsTrackedSessions() async throws {
        let world = try World(running: true)
        try world.writeRoster([World.row("b1", name: "bot")])
        await world.ingress.activate()
        await world.tick()
        _ = await world.nextBatch()

        try FileManager.default.removeItem(at: world.root)
        await world.tick()

        let batch = try #require(await world.nextBatch())
        #expect(batch.map(\.payload) == [.session(.ended)])
    }

    @Test
    func staleBotIsDroppedSilentlyOnlyWhileGrokBotRuns() async throws {
        // Over-age eviction is a resource decision (design/perception.md "Display formula"): the bot leaves tracking while Grok Bot
        // runs, stays while Grok Bot is not running, and nothing reaches the reduction layer either way.
        let world = try World(running: true)
        try world.writeRoster([World.row("b1", name: "bot")])
        await world.ingress.activate()
        await world.tick()
        _ = await world.nextBatch()

        let later = World.now.addingTimeInterval(AgentMonitorConstants.recentSessionWindow + 3_600)
        world.app.running = false
        await world.ingress.evictStaleSessions(now: later)
        #expect(await world.ingress.livenessTargets().count == 1)

        world.app.running = true
        await world.ingress.evictStaleSessions(now: later)
        #expect(await world.ingress.livenessTargets().isEmpty)
        #expect(await world.yieldsNothing())
    }

    // MARK: - Liveness evidence

    @Test
    func evidenceFollowsGrokBotProcess() async throws {
        let world = try World(running: true)
        try world.writeRoster([World.row("b1", name: "bot")])
        await world.ingress.activate()
        await world.tick()
        let evidence = MergingEvidenceSource(
            targets: { [ingress = world.ingress] in await ingress.livenessTargets() },
            probe: DesktopAppChannelProbe(appRunning: world.app),
            logLabel: "grok.liveness.test")
        var iterator = evidence.evidence.makeAsyncIterator()
        await evidence.activate()

        await evidence.probeOnce()
        let running = try #require(await iterator.next())
        #expect(running.map(\.liveness) == [.alive(AgentProcessIdentity(pid: 1000, launchTime: nil, kind: .guiApp), reliability: .authoritative)])

        world.app.running = false
        await evidence.probeOnce()
        let stopped = try #require(await iterator.next())
        #expect(stopped.map(\.liveness) == [.absent(.authoritative)])
    }
}
