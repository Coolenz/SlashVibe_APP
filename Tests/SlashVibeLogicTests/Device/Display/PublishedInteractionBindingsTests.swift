import Testing
import SlashVibeDomain
import SlashVibeDeviceProtocols
@testable import SlashVibeApplication

@Suite
struct PublishedInteractionBindingsTests {
    private func interaction(kind: TaskCardInteractionKind = .hostHandoff) -> TaskCardInteractionSnapshot {
        TaskCardInteractionSnapshot(kind: kind, waitingID: 1, question: "q", options: [])
    }

    private func card(_ id: String, interaction: TaskCardInteractionSnapshot?) -> TaskCardSnapshot {
        TaskCardSnapshot(id: id, providerCode: .codexApp, title: id, boardState: .run,
                         progressText: "…", interaction: interaction)
    }

    private func taskID(_ cardID: String) -> UInt64 {
        TaskCardInteractionIdentifiers.taskID(for: cardID)
    }

    @Test
    func latestAppliedBoardWinsAndVanishedCardDropsOut() {
        var bindings = PublishedInteractionBindings()
        bindings.record(TaskBoardSnapshot(cards: [card("codex:a", interaction: interaction())]))
        #expect(bindings.binding(forTaskID: taskID("codex:a")) == interaction())
        #expect(bindings.binding(forTaskID: taskID("codex:b")) == nil)

        bindings.record(TaskBoardSnapshot(cards: [card("codex:b", interaction: interaction())]))
        #expect(bindings.binding(forTaskID: taskID("codex:a")) == nil)
        #expect(bindings.binding(forTaskID: taskID("codex:b")) == interaction())

        bindings.record(nil)
        #expect(bindings.binding(forTaskID: taskID("codex:b")) == nil)
    }

    @Test
    func duplicateTaskIDAcrossCardsIsNeverBound() {
        var bindings = PublishedInteractionBindings()
        bindings.record(TaskBoardSnapshot(cards: [
            card("codex:a", interaction: interaction()),
            card("codex:a", interaction: interaction(kind: .waiting)),
        ]))
        #expect(bindings.binding(forTaskID: taskID("codex:a")) == nil)
    }

    @Test
    func cardWithoutInteractionIsNotBound() {
        var bindings = PublishedInteractionBindings()
        bindings.record(TaskBoardSnapshot(cards: [card("codex:a", interaction: nil)]))
        #expect(bindings.binding(forTaskID: taskID("codex:a")) == nil)
    }

    @Test
    func selectableWaitingBlocksOnlyItsOwnTaskUntilAppliedQuestionEnds() {
        var bindings = PublishedInteractionBindings()
        let waiting = TaskCardInteractionSnapshot(
            kind: .waiting, waitingID: 1, question: "Continue?",
            options: [TaskCardInteractionOptionSnapshot(id: 2, label: "Yes", kind: .normal)]
        )
        bindings.record(TaskBoardSnapshot(cards: [
            card("codex:a", interaction: waiting),
            card("codex:b", interaction: interaction()),
        ]))
        #expect(bindings.hasSelectableWaitingOptions(forTaskID: taskID("codex:a")))
        #expect(!bindings.hasSelectableWaitingOptions(forTaskID: taskID("codex:b")))

        bindings.record(TaskBoardSnapshot(cards: [card("codex:a", interaction: interaction())]))
        #expect(!bindings.hasSelectableWaitingOptions(forTaskID: taskID("codex:a")))

        bindings.record(nil)
        #expect(!bindings.hasSelectableWaitingOptions(forTaskID: taskID("codex:a")))
    }

    @Test
    func waitingWithoutOptionsDoesNotClaimVerticalSelection() {
        var bindings = PublishedInteractionBindings()
        bindings.record(TaskBoardSnapshot(cards: [
            card("codex:a", interaction: interaction(kind: .waiting)),
        ]))
        #expect(!bindings.hasSelectableWaitingOptions(forTaskID: taskID("codex:a")))
    }
}
