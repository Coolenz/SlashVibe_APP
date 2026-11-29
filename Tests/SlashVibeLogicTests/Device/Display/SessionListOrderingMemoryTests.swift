import Foundation
@testable import SlashVibeApplication
import SlashVibeDomain
import Testing
@testable import SlashVibeDeviceProtocols

/// Rules of the three ordering strategies of the device session list.
@Suite
struct SessionListOrderingMemoryTests {
    private let launch = Date(timeIntervalSince1970: 1_800_000_000)

    // MARK: Freshness first

    /// Entering the fresh group and the order within it: sessions that already exist at startup stay in the regular group; new sessions enter; a regular-group session re-enters when it receives a new instruction.
    enum FreshGroupEntry: Sendable {
        case launchBaseline
        case newSession
        case resumedInstruction
    }

    @Test(arguments: [FreshGroupEntry.launchBaseline, .newSession, .resumedInstruction])
    func freshGroupEntriesAndOrder(_ entry: FreshGroupEntry) {
        switch entry {
        case .launchBaseline:
            // Sessions that exist at startup are all in the regular group, in descending order of latest valid activity.
            var memory = SessionListOrderingMemory(startedAt: launch)
            let a = presence("a", startedAt: launch.addingTimeInterval(-600))
            let b = presence("b", startedAt: launch.addingTimeInterval(-300))
            memory.observe([a, b], now: launch)
            #expect(titles(.freshness, memory, [a, b], now: launch) == ["b", "a"])
            #expect(memory.freshTrigger(cardID: card(a)) == nil)
        case .newSession:
            // A new session enters the fresh group, ordered inside it by trigger time descending, fixed for the period.
            var memory = SessionListOrderingMemory(startedAt: launch)
            let old = presence("old", startedAt: launch.addingTimeInterval(-60))
            let first = presence("first", startedAt: launch.addingTimeInterval(10))
            let second = presence("second", startedAt: launch.addingTimeInterval(20))
            memory.observe([old, first, second], now: launch.addingTimeInterval(30))
            #expect(titles(.freshness, memory, [old, first, second], now: launch.addingTimeInterval(30)) == ["second", "first", "old"])

            // After first there is later activity (completion); the position within the fresh group still follows trigger time and does not move.
            let firstDone = presence("first", startedAt: launch.addingTimeInterval(10),
                                     state: .completed(TurnCompletion(endedAt: launch.addingTimeInterval(100))))
            memory.observe([old, firstDone, second], now: launch.addingTimeInterval(100))
            #expect(titles(.freshness, memory, [old, firstDone, second], now: launch.addingTimeInterval(100)) == ["second", "first", "old"])
        case .resumedInstruction:
            // A regular-group session receives a new round of instructions: it re-enters the fresh group and takes a new trigger time.
            var memory = SessionListOrderingMemory(startedAt: launch)
            let old = presence("old", startedAt: launch.addingTimeInterval(-600))
            let fresh = presence("fresh", startedAt: launch.addingTimeInterval(10))
            memory.observe([old, fresh], now: launch.addingTimeInterval(10))
            #expect(titles(.freshness, memory, [old, fresh], now: launch.addingTimeInterval(10)) == ["fresh", "old"])

            let resumed = presence("old", startedAt: launch.addingTimeInterval(50), turnKey: "t2")
            memory.observe([resumed, fresh], now: launch.addingTimeInterval(50))
            #expect(memory.freshTrigger(cardID: card(resumed)) == launch.addingTimeInterval(50))
            #expect(titles(.freshness, memory, [resumed, fresh], now: launch.addingTimeInterval(50)) == ["old", "fresh"])
        }
    }

    @Test
    func freshnessExpiresTwelveHoursAfterTheLastActivity() {
        var memory = SessionListOrderingMemory(startedAt: launch)
        let session = presence("s", startedAt: launch.addingTimeInterval(10),
                               state: .completed(TurnCompletion(endedAt: launch.addingTimeInterval(20))))
        memory.observe([session], now: launch.addingTimeInterval(20))
        #expect(memory.freshTrigger(cardID: card(session)) != nil)
        memory.observe([session], now: launch.addingTimeInterval(20 + SessionListOrderingMemory.freshLifetime - 1))
        #expect(memory.freshTrigger(cardID: card(session)) != nil)
        memory.observe([session], now: launch.addingTimeInterval(20 + SessionListOrderingMemory.freshLifetime))
        #expect(memory.freshTrigger(cardID: card(session)) == nil)
    }

    @Test
    func theFreshGroupHoldsEightAndDropsTheEarliestTrigger() {
        var memory = SessionListOrderingMemory(startedAt: launch)
        let sessions = (0..<9).map { presence("s\($0)", startedAt: launch.addingTimeInterval(Double($0 + 1))) }
        memory.observe(sessions, now: launch.addingTimeInterval(10))
        #expect(memory.freshTrigger(cardID: card(sessions[0])) == nil)
        #expect(sessions.dropFirst().allSatisfy { memory.freshTrigger(cardID: card($0)) != nil })
    }

    // MARK: Needs-attention first

    @Test
    func needsYouFirstUsesFixedTiersAndLatestActivityWithin() {
        let now = launch.addingTimeInterval(500)
        let sessions = [
            presence("stopped", startedAt: launch, state: .aborted(TurnCompletion(endedAt: launch.addingTimeInterval(400)))),
            presence("working", startedAt: launch.addingTimeInterval(300)),
            presence("ready-old", startedAt: launch, state: .completed(TurnCompletion(endedAt: launch.addingTimeInterval(100)))),
            presence("ready-new", startedAt: launch, state: .completed(TurnCompletion(endedAt: launch.addingTimeInterval(200)))),
            presence("waiting", startedAt: launch, waitingAt: launch.addingTimeInterval(50)),
            presence("error", startedAt: launch, state: .failed(TurnCompletion(endedAt: launch.addingTimeInterval(10)))),
        ]
        var memory = SessionListOrderingMemory(startedAt: launch)
        memory.observe(sessions, now: now)
        #expect(titles(.needsYouFirst, memory, sessions, now: now)
            == ["error", "waiting", "ready-new", "ready-old", "working", "stopped"])
    }

    @Test
    func aResultViewedOnTheDeviceStaysForFiveSecondsThenBecomesIdle() {
        let done = presence("done", startedAt: launch, state: .completed(TurnCompletion(endedAt: launch.addingTimeInterval(10))))
        let working = presence("working", startedAt: launch.addingTimeInterval(20))
        var memory = SessionListOrderingMemory(startedAt: launch)
        memory.observe([done, working], now: launch.addingTimeInterval(30))
        memory.markViewedOnDevice(cardID: card(done), at: launch.addingTimeInterval(30))

        #expect(titles(.needsYouFirst, memory, [done, working], now: launch.addingTimeInterval(34)) == ["done", "working"])
        #expect(titles(.needsYouFirst, memory, [done, working], now: launch.addingTimeInterval(35)) == ["working", "done"])
        #expect(memory.nextChange(after: launch.addingTimeInterval(31)) == launch.addingTimeInterval(35))

        // A view before this completion does not count: the new round's completion has its own clock.
        var stale = SessionListOrderingMemory(startedAt: launch)
        let late = presence("done", startedAt: launch, turnKey: "t2",
                            state: .completed(TurnCompletion(endedAt: launch.addingTimeInterval(100))))
        stale.markViewedOnDevice(cardID: card(late), at: launch.addingTimeInterval(50))
        stale.observe([late], now: launch.addingTimeInterval(200))
        #expect(!stale.isViewedOnDevice(late, completedAt: launch.addingTimeInterval(100), now: launch.addingTimeInterval(200)))
    }

    // MARK: By recent activity

    @Test
    func recentActivityMovesASessionAtMostOncePerTenSeconds() {
        var memory = SessionListOrderingMemory(startedAt: launch)
        let a = presence("a", startedAt: launch.addingTimeInterval(10))
        let b = presence("b", startedAt: launch.addingTimeInterval(20))
        memory.observe([a, b], now: launch.addingTimeInterval(20))
        #expect(titles(.newestResponse, memory, [a, b], now: launch.addingTimeInterval(20)) == ["b", "a"])

        // a completes after 3 seconds: still within the debounce period, so it does not move forward yet; it moves to the top only after 10 seconds.
        let aDone = presence("a", startedAt: launch.addingTimeInterval(10),
                             state: .completed(TurnCompletion(endedAt: launch.addingTimeInterval(23))))
        memory.observe([aDone, b], now: launch.addingTimeInterval(23))
        #expect(titles(.newestResponse, memory, [aDone, b], now: launch.addingTimeInterval(23)) == ["b", "a"])
        #expect(memory.nextChange(after: launch.addingTimeInterval(23)) == launch.addingTimeInterval(30))
        memory.observe([aDone, b], now: launch.addingTimeInterval(30))
        #expect(titles(.newestResponse, memory, [aDone, b], now: launch.addingTimeInterval(30)) == ["a", "b"])
    }

    @Test
    func streamingOutputIsNotActivity() {
        var memory = SessionListOrderingMemory(startedAt: launch)
        let quiet = presence("quiet", startedAt: launch.addingTimeInterval(50))
        let busy = presence("busy", startedAt: launch.addingTimeInterval(10), lastWorkingAt: launch.addingTimeInterval(400))
        memory.observe([quiet, busy], now: launch.addingTimeInterval(400))
        #expect(titles(.newestResponse, memory, [quiet, busy], now: launch.addingTimeInterval(400)) == ["quiet", "busy"])
    }

    // MARK: Safe refresh points

    @Test
    func whileBrowsingExistingRowsHoldTheirPlacesAndNewSessionsStillAppear() {
        var memory = SessionListOrderingMemory(startedAt: launch)
        let first = presence("first", startedAt: launch.addingTimeInterval(-40))
        let second = presence("second", startedAt: launch.addingTimeInterval(-50))
        memory.observe([first, second], now: launch)
        let initial = board(.needsYouFirst, memory, [first, second], now: launch)
        #expect(initial.cards.map(\.title) == ["first", "second"])

        let failed = presence("second", startedAt: launch.addingTimeInterval(-50),
                              state: .failed(TurnCompletion(endedAt: launch.addingTimeInterval(5))))
        let newcomer = presence("new", startedAt: launch.addingTimeInterval(6))
        memory.observe([first, failed, newcomer], now: launch.addingTimeInterval(6))
        let browsing = board(.needsYouFirst, memory, [first, failed, newcomer], now: launch.addingTimeInterval(6),
                             previous: initial.cards.map(\.id), frozen: true)
        // While browsing: the existing first and second keep their original order (second does not move forward even on error); a new session is inserted at its position in the new order.
        #expect(browsing.cards.map(\.title) == ["first", "new", "second"])
        let settled = board(.needsYouFirst, memory, [first, failed, newcomer], now: launch.addingTimeInterval(12),
                            previous: browsing.cards.map(\.id))
        #expect(settled.cards.map(\.title) == ["second", "new", "first"])
    }

    // MARK: Helpers

    private func titles(_ ordering: AgentSessionOrdering, _ memory: SessionListOrderingMemory,
                        _ presences: [AgentPresence], now: Date) -> [String] {
        board(ordering, memory, presences, now: now).cards.map(\.title)
    }

    private func board(_ ordering: AgentSessionOrdering, _ memory: SessionListOrderingMemory,
                       _ presences: [AgentPresence], now: Date, previous: [String] = [], frozen: Bool = false) -> TaskBoardSnapshot {
        AgentMonitorDisplayProjection(readyCompletionAfter: .distantPast, ordering: ordering, memory: memory, frozen: frozen)
            .makeTaskBoard(from: AgentMonitorSnapshot(presences: Dictionary(uniqueKeysWithValues: presences.map { ($0.id, $0) })),
                           previousOrder: previous, generatedAt: now)
    }

    private func card(_ presence: AgentPresence) -> String { AgentMonitorDisplayProjection.cardID(for: presence.id) }

    private func presence(_ key: String, startedAt: Date, turnKey: String = "t1", state: TurnState? = nil,
                          waitingAt: Date? = nil, lastWorkingAt: Date? = nil) -> AgentPresence {
        let sessionID = SessionID(product: .codex, productSessionID: key)
        let turnID = TurnID(sessionID: sessionID, turnKey: turnKey)
        var activities: [TurnActivity] = []
        if let waitingAt {
            let request = ApprovalRequest(
                id: UserInputID(turnID: turnID, kind: .approval, requestKey: "approval-\(key)"),
                requestedAt: waitingAt, toolActivityKey: "approval-\(key)", responseCapability: .sourceOnly,
                prompt: ApprovalPrompt(operation: .shell(command: "true")))
            activities = [.userInput(UserInputActivity(request: .approval(request)))]
        }
        return AgentPresence(
            session: SessionDescriptor(id: sessionID, title: key),
            turns: [turnID: Turn(id: turnID, startedAt: startedAt, taskPrompt: key,
                                 activityLog: TurnActivityLog(turnID: turnID, activities: activities),
                                 state: state ?? .working(lastActivityAt: lastWorkingAt ?? startedAt))])
    }
}
