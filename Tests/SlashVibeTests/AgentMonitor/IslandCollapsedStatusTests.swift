import Foundation
import SlashVibeDomain
@testable import SlashVibeApp
import Testing

/// Summary status of the collapsed orb: needs-your-attention first and counted, then failed, working, and the rest are not shown.
@Suite @MainActor struct IslandCollapsedStatusTests {

    @Test(arguments: [
        ([PresenceStatus](), IslandCollapsedStatus.none),
        ([.ready, .completed, .aborted], .none),
        ([.working, .ready], .working),
        ([.working, .failed], .failed),
        ([.needsApproval, .failed, .needsAnswer, .working], .attention(count: 2)),
    ])
    func summarizesHighestPriorityStatus(statuses: [PresenceStatus], expected: IslandCollapsedStatus) {
        let cards = statuses.enumerated().map { makeCard(index: $0.offset, status: $0.element) }
        #expect(IslandCollapsedStatus.summarize(cards) == expected)
    }

    private func makeCard(index: Int, status: PresenceStatus) -> IslandCard {
        let sessionID = SessionID(product: .codex, productSessionID: "collapsed-\(index)")
        return IslandCard(
            id: .session(sessionID),
            sessionID: sessionID,
            product: .codex,
            status: status,
            taskPrompt: nil,
            body: .ready,
            toolCount: 0,
            subagentCount: 0,
            tools: [],
            subagents: [],
            todoList: nil,
            jumpAnchor: nil,
            title: nil,
            workingDirectory: nil,
            workStartedAt: nil,
            turnProgressText: nil
        )
    }
}
