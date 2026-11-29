import Foundation
import SlashVibeDomain
@testable import SlashVibeApp
import Testing

/// Collapsed card chat preview summary projection: persistent `you:` row + session card agent row.
@Suite @MainActor struct IslandCompactSummaryTests {

    private let sessionID = SessionID(product: .codex, productSessionID: "summary-session")

    enum SessionCardKind: Sendable {
        case completed(reply: String)
        case working(progress: String)
        case ready
    }

    struct SessionCardRow: CustomTestStringConvertible, Sendable {
        let name: String
        let prompt: String
        let kind: SessionCardKind
        let expectedUserPrompt: String
        let expectedAgentText: String?
        let expectsWorkingAgentRow: Bool

        var testDescription: String { name }
    }

    // MARK: - Session card: persistent you: row + agent row

    @Test(arguments: [
        SessionCardRow(
            name: "completed reply",
            prompt: "do something",
            kind: .completed(reply: "\u{5728}\u{7684}\u{3002}"),
            expectedUserPrompt: "do something",
            expectedAgentText: "\u{5728}\u{7684}\u{3002}",
            expectsWorkingAgentRow: false),
        SessionCardRow(
            name: "working progress",
            prompt: "do something",
            kind: .working(progress: "\u{6B63}\u{5728}\u{6392}\u{67E5}\u{6E32}\u{67D3}\u{538B}\u{529B}"),
            expectedUserPrompt: "do something",
            expectedAgentText: "\u{6B63}\u{5728}\u{6392}\u{67E5}\u{6E32}\u{67D3}\u{538B}\u{529B}",
            expectsWorkingAgentRow: true),
        SessionCardRow(
            name: "codex attachment wrapper stripped from you row",
            prompt: """
            # Files mentioned by the user:

            ## src/a.swift: /repo/src/a.swift

            ## My request for Codex:
            \u{5E2E}\u{6211}\u{770B}\u{770B}\u{8FD9}\u{4E24}\u{4E2A}\u{6587}\u{4EF6}
            """,
            kind: .ready,
            expectedUserPrompt: "\u{5E2E}\u{6211}\u{770B}\u{770B}\u{8FD9}\u{4E24}\u{4E2A}\u{6587}\u{4EF6}",
            expectedAgentText: nil,
            expectsWorkingAgentRow: false),
    ])
    func sessionCardShowsYouRowAndAgentRow(row: SessionCardRow) {
        let body: IslandCardBody
        let progressText: String?
        switch row.kind {
        case .completed(let reply):
            body = .completed(reply: reply)
            progressText = nil
        case .working(let progress):
            body = .working
            progressText = progress
        case .ready:
            body = .ready
            progressText = nil
        }
        let card = makeCard(body: body, prompt: row.prompt, progressText: progressText)

        #expect(
            IslandCompactSummary.userRow(for: card)
                == IslandCompactSummary.Row(
                    text: AppCopy.islandYou(row.expectedUserPrompt), tone: .user))
        let expectedAgentRow: IslandCompactSummary.Row? = row.expectedAgentText.map {
            IslandCompactSummary.Row(text: $0, tone: .agent)
        }
        #expect(IslandCompactSummary.sessionAgentRow(for: card) == expectedAgentRow)
        #expect(
            IslandCompactSummary.hasWorkingAgentRow(for: card) == row.expectsWorkingAgentRow)
    }

    // MARK: - approval / answer card collapsed state has only the you: row

    @Test
    func approvalCardShowsOnlyYouPromptInCompact() {
        let id = UserInputID(
            turnID: TurnID(sessionID: sessionID, turnKey: "turn-a"),
            kind: .approval,
            requestKey: "call_approve"
        )
        let request = ApprovalRequest(
            id: id,
            requestedAt: Date(timeIntervalSince1970: 1_783_000_000),
            toolActivityKey: "call_approve",
            responseCapability: .writeBack,
            prompt: ApprovalPrompt(
                operation: .shell(command: "git push origin main"),
                reason: nil
            )
        )
        let card = makeCard(body: .approval(
            IslandApprovalBody(
                items: [
                    IslandApprovalItem(
                        request: request,
                        canWriteBack: true
                    )
                ],
                approveAllCount: 1
            )
        ))
        #expect(IslandCompactSummary.userRow(for: card) == .init(text: AppCopy.islandYou("do something"), tone: .user))
        #expect(IslandCompactSummary.sessionAgentRow(for: card) == nil)
    }

    // MARK: - Helpers

    private func makeCard(
        body: IslandCardBody,
        prompt: String? = "do something",
        progressText: String? = nil
    ) -> IslandCard {
        IslandCard(
            id: .session(sessionID),
            sessionID: sessionID,
            product: .codex,
            status: .ready,
            taskPrompt: prompt,
            body: body,
            toolCount: 0,
            subagentCount: 0,
            tools: [],
            subagents: [],
            todoList: nil,
            jumpAnchor: nil,
            title: nil,
            workingDirectory: nil,
            workStartedAt: nil,
            turnProgressText: progressText
        )
    }
}
