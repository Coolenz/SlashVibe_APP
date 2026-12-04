import Foundation
import Testing
import SlashVibeDomain
import SlashVibeApplication

/// Reducer tests for task-list snapshots.
///
/// Corresponds to the to-do list rules in design/reduction.md "Turn":
/// - Snapshot replacement: within the same turn, a snapshot with a newer occurredAt replaces the whole list; an older one is ignored
/// - Empty items clear the list
/// - No implicit Turn is created when there is no current Turn
/// - A terminal Turn only accepts late snapshots within `startedAt...endedAt`
/// - A new main turn does not inherit the previous turn's list
@Suite struct TurnTodoListReducerTests {

    private let sessionID = SessionID(product: .codex, productSessionID: "todo-test-session")
    private let turnKey = "todo-test-turn"
    private let baseTime = Date(timeIntervalSince1970: 1_783_000_000)

    private func observation(
        occurredAt: Date,
        evidence: AgentObservationEvidence = .persistedRecord,
        items: [TodoItemObservation],
        summary: String? = nil
    ) -> AgentObservation {
        AgentObservation(
            sessionID: sessionID,
            occurredAt: occurredAt,
            observedAt: occurredAt,
            evidence: evidence,
            payload: .turn(
                turnKey: turnKey,
                parentTurnKey: nil,
                observation: .todoList(TodoListObservation(summary: summary, items: items))
            )
        )
    }

    private func item(_ content: String, _ status: TodoItemStatus) -> TodoItemObservation {
        TodoItemObservation(content: content, status: status)
    }

    private func makeWorkingTurn(in registry: AgentPresenceIndex) -> AgentPresenceIndex {
        let start = AgentObservation(
            sessionID: sessionID,
            occurredAt: baseTime,
            observedAt: baseTime,
            evidence: .directEvent,
            payload: .turn(
                turnKey: turnKey,
                parentTurnKey: nil,
                observation: .started(TurnStartObservation(taskPrompt: "run task"))
            )
        )
        var result = AgentObservationReducer.reduce(start, in: registry).registry
        // A direct turn builds a candidate; probe .alive turns it present.
        result = LivenessReducer.reduce(
            SessionLivenessEvent(
                sessionID: sessionID,
                liveness: .alive(
                    AgentProcessIdentity(
                        pid: 8001, launchTime: baseTime.addingTimeInterval(-100), kind: .guiApp),
                    reliability: .authoritative),
                checkedAt: baseTime.addingTimeInterval(1)
            ),
            in: result).registry
        return result
    }

    /// Asserts that the disposition is a given ignore reason.
    private func expectIgnored(
        _ disposition: AgentObservationDisposition,
        reason: AgentObservationIgnoreReason,
        sourceLocation: SourceLocation = #_sourceLocation
    ) {
        guard case .ignored(let actual) = disposition else {
            Issue.record("expected ignored(\(reason)), got \(disposition)", sourceLocation: sourceLocation)
            return
        }
        #expect(actual == reason, sourceLocation: sourceLocation)
    }

    // MARK: - Snapshot semantics

    @Test
    func newerSnapshotReplacesOlderOne() {
        var registry = makeWorkingTurn(in: AgentPresenceIndex())

        registry = AgentObservationReducer.reduce(
            observation(
                occurredAt: baseTime.addingTimeInterval(30),
                items: [item("Step one", .inProgress), item("Step two", .pending)]
            ),
            in: registry
        ).registry

        let newerAt = baseTime.addingTimeInterval(90)
        let reduction = AgentObservationReducer.reduce(
            observation(
                occurredAt: newerAt,
                items: [item("Step one", .completed), item("Step two", .completed), item("Step three", .inProgress)]
            ),
            in: registry
        )

        let presence = try! #require(reduction.registry.presentPresences[sessionID])
        let turn = try! #require(presence.currentMainTurn)
        #expect(turn.todoList?.items == [
            TodoItem(content: "Step one", status: .completed),
            TodoItem(content: "Step two", status: .completed),
            TodoItem(content: "Step three", status: .inProgress),
        ])
        #expect(turn.todoList?.occurredAt == newerAt)
        #expect(reduction.disposition == .applied)
    }

    @Test
    func olderSnapshotIsIgnoredAsStale() {
        var registry = makeWorkingTurn(in: AgentPresenceIndex())

        let acceptedAt = baseTime.addingTimeInterval(60)
        registry = AgentObservationReducer.reduce(
            observation(
                occurredAt: acceptedAt,
                items: [item("Accepted item", .inProgress)]
            ),
            in: registry
        ).registry

        let reduction = AgentObservationReducer.reduce(
            observation(
                occurredAt: baseTime.addingTimeInterval(30),
                items: [item("Late item", .completed)]
            ),
            in: registry
        )

        let presence = try! #require(reduction.registry.presentPresences[sessionID])
        let turn = try! #require(presence.currentMainTurn)
        #expect(turn.todoList?.items == [TodoItem(content: "Accepted item", status: .inProgress)])
        expectIgnored(reduction.disposition, reason: .stale)
    }

    @Test
    func emptyItemsClearsExistingList() {
        var registry = makeWorkingTurn(in: AgentPresenceIndex())

        registry = AgentObservationReducer.reduce(
            observation(
                occurredAt: baseTime.addingTimeInterval(30),
                items: [item("Old item", .completed)]
            ),
            in: registry
        ).registry

        let reduction = AgentObservationReducer.reduce(
            observation(occurredAt: baseTime.addingTimeInterval(90), items: []),
            in: registry
        )

        let presence = try! #require(reduction.registry.presentPresences[sessionID])
        let turn = try! #require(presence.currentMainTurn)
        #expect(turn.todoList == nil)
        #expect(reduction.disposition == .applied)
    }

    /// After clearing, the timing constraint still applies: a snapshot older than the clearing snapshot must be ignored as stale,
    /// must not revive the list, and must not write back priority to let a mid-time snapshot slip in.
    @Test
    func conflictingSnapshotWithSamePriorityIsRejected() {
        var registry = makeWorkingTurn(in: AgentPresenceIndex())
        let occurredAt = baseTime.addingTimeInterval(60)

        registry = AgentObservationReducer.reduce(
            observation(
                occurredAt: occurredAt,
                items: [item("Old text", .inProgress)]
            ),
            in: registry
        ).registry

        let reduction = AgentObservationReducer.reduce(
            observation(
                occurredAt: occurredAt,
                items: [item("Conflicting text", .inProgress)]
            ),
            in: registry
        )

        guard case .rejected = reduction.disposition else {
            Issue.record("expected rejected disposition, got \(reduction.disposition)")
            return
        }
        let presence = try! #require(reduction.registry.presentPresences[sessionID])
        #expect(presence.currentMainTurn?.todoList?.items == [TodoItem(content: "Old text", status: .inProgress)])
    }

    // MARK: - Turn lifecycle

    @Test
    func todoListWithoutCurrentTurnIsIgnoredAndDoesNotCreateTurn() {
        let reduction = AgentObservationReducer.reduce(
            observation(
                occurredAt: baseTime,
                items: [item("List without a turn", .pending)]
            ),
            in: AgentPresenceIndex()
        )

        // A persisted observation of an unknown session can open a content row (candidate), but structurally cannot reach the present table;
        // a task list is not an activity signal, and no implicit Turn is created without a turn.
        expectIgnored(reduction.disposition, reason: .turnNotCurrent)
        #expect(reduction.registry.candidatePresences[sessionID] != nil)
        #expect(reduction.registry.presentPresences[sessionID] == nil)
    }

    @Test
    func terminalTurnAcceptsSnapshotWithinWindow() {
        var registry = makeWorkingTurn(in: AgentPresenceIndex())

        let endedAt = baseTime.addingTimeInterval(60)
        let completed = AgentObservation(
            sessionID: sessionID,
            occurredAt: endedAt,
            observedAt: endedAt,
            evidence: .directEvent,
            payload: .turn(
                turnKey: turnKey,
                parentTurnKey: nil,
                observation: .completed(TurnCompletionObservation(text: "done"))
            )
        )
        registry = AgentObservationReducer.reduce(completed, in: registry).registry

        let lateAt = baseTime.addingTimeInterval(30)
        let reduction = AgentObservationReducer.reduce(
            observation(
                occurredAt: lateAt,
                items: [item("Late snapshot inside window", .completed)]
            ),
            in: registry
        )

        let presence = try! #require(reduction.registry.presentPresences[sessionID])
        let turn = try! #require(presence.currentMainTurn)
        #expect(turn.todoList?.items == [TodoItem(content: "Late snapshot inside window", status: .completed)])
        guard case .completed = turn.state else {
            Issue.record("expected turn to stay completed")
            return
        }
        #expect(reduction.disposition == .applied)
    }

    @Test
    func terminalTurnIgnoresSnapshotAfterEndedAt() {
        var registry = makeWorkingTurn(in: AgentPresenceIndex())

        let endedAt = baseTime.addingTimeInterval(60)
        let completed = AgentObservation(
            sessionID: sessionID,
            occurredAt: endedAt,
            observedAt: endedAt,
            evidence: .directEvent,
            payload: .turn(
                turnKey: turnKey,
                parentTurnKey: nil,
                observation: .completed(TurnCompletionObservation(text: "done"))
            )
        )
        registry = AgentObservationReducer.reduce(completed, in: registry).registry

        let reduction = AgentObservationReducer.reduce(
            observation(
                occurredAt: baseTime.addingTimeInterval(61),
                items: [item("Snapshot outside window", .completed)]
            ),
            in: registry
        )

        expectIgnored(reduction.disposition, reason: .stale)
        let presence = try! #require(reduction.registry.presentPresences[sessionID])
        #expect(presence.currentMainTurn?.todoList == nil)
    }

    @Test
    func newMainTurnStartsWithEmptyTodoList() {
        var registry = makeWorkingTurn(in: AgentPresenceIndex())

        registry = AgentObservationReducer.reduce(
            observation(
                occurredAt: baseTime.addingTimeInterval(30),
                items: [item("Previous turn list", .completed)]
            ),
            in: registry
        ).registry

        let nextTurnKey = "next-main-turn"
        let nextStart = AgentObservation(
            sessionID: sessionID,
            occurredAt: baseTime.addingTimeInterval(60),
            observedAt: baseTime.addingTimeInterval(60),
            evidence: .directEvent,
            payload: .turn(
                turnKey: nextTurnKey,
                parentTurnKey: nil,
                observation: .started(TurnStartObservation(taskPrompt: "next task"))
            )
        )
        let reduction = AgentObservationReducer.reduce(nextStart, in: registry)

        let presence = try! #require(reduction.registry.presentPresences[sessionID])
        let nextTurn = try! #require(presence.currentMainTurn)
        #expect(nextTurn.id.turnKey == nextTurnKey)
        #expect(nextTurn.todoList == nil)
    }
}
