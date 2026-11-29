import Testing
import SlashVibeDomain
import SlashVibeDeviceProtocols
@testable import SlashVibeApplication

@MainActor
@Suite
struct OnboardingInteractionBindingTests {
    private let question = TaskCardInteractionSnapshot(kind: .waiting, waitingID: 500,
        question: "Which test?", options: [.init(id: 9001, label: "Empty result", kind: .normal)])

    @Test func validWaitingAnswerPassesTheRenderedQuestionBinding() {
        let action = ScreenSemanticInteractionAction(kind: .submitWaitingOption,
            taskID: 1, snapshotSequence: 1, waitingID: 500, optionID: 9001)
        #expect(DisplayCoordinator.tutorialInteractionMatches(action, rendered: question))
    }
    @Test(arguments: [(UInt64(501), UInt64(9001)), (UInt64(500), UInt64(9002))])
    func staleQuestionOrUnknownOptionCannotReachTutorial(waitingID: UInt64, optionID: UInt64) {
        let action = ScreenSemanticInteractionAction(kind: .submitWaitingOption,
            taskID: 1, snapshotSequence: 1, waitingID: waitingID, optionID: optionID)
        #expect(!DisplayCoordinator.tutorialInteractionMatches(action, rendered: question))
    }
    @Test func hostOpenCannotMasqueradeAsAQuestionAnswer() {
        let action = ScreenSemanticInteractionAction(kind: .openHostSession, taskID: 1, snapshotSequence: 1)
        #expect(!DisplayCoordinator.tutorialInteractionMatches(action, rendered: question))
        let handoff = TaskCardInteractionSnapshot(kind: .hostHandoff, waitingID: 0, question: "", options: [])
        #expect(DisplayCoordinator.tutorialInteractionMatches(action, rendered: handoff))
    }
}
