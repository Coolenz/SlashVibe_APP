import AppKit
import Testing
import SlashVibeApplication
import SlashVibeDeviceProtocols
import SlashVibeDomain
@testable import SlashVibeApp

/// Exercises AppKit responder callbacks in an isolated, hidden window. Physical-control
/// events below are fixtures, not evidence of a physical device or CGEvent route.
@Suite(.serialized)
@MainActor
struct OnboardingPracticeInputTests {
    private func coordinator(step: DeviceTutorialCoordinator.Step = .request) -> DeviceTutorialCoordinator {
        let coordinator = DeviceTutorialCoordinator()
        coordinator.start()
        var saved = coordinator.snapshot
        saved.step = step
        coordinator.restore(saved)
        coordinator.boardIsAcknowledged = { true }
        coordinator.setReady(true)
        if step == .request {
            coordinator.navigation(.init(page: .list))
            coordinator.navigation(.init(
                page: .detail,
                detailTaskID: TaskCardInteractionIdentifiers.taskID(for: "onboarding-B"),
                viewedSnapshotNumber: 1))
            coordinator.selectClarificationOption(9001)
        }
        return coordinator
    }

    private func window(with editor: OnboardingPracticeInput.PracticeTextView) -> NSWindow {
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 320, height: 160),
                              styleMask: [.titled], backing: .buffered, defer: true)
        window.contentView = editor
        return window
    }

    private func returnEvent(keyCode: UInt16) throws -> NSEvent {
        try #require(NSEvent.keyEvent(with: .keyDown, location: .zero,
            modifierFlags: [], timestamp: 0, windowNumber: 0, context: nil,
            characters: "\r", charactersIgnoringModifiers: "\r", isARepeat: false, keyCode: keyCode))
    }

    @Test func hiddenFirstResponderDoesNotClaimForegroundPracticeFocus() {
        let editor = OnboardingPracticeInput.PracticeTextView()
        let window = window(with: editor)
        #expect(window.makeFirstResponder(editor))
        #expect(window.firstResponder === editor)
        #expect(!window.isVisible)
        #expect(!editor.isPracticeFocused)
        window.makeFirstResponder(nil)
    }

    @Test(arguments: [UInt16(36), UInt16(76)])
    func unarmedReturnNeverConfirmsQuestionOrAddsNewline(keyCode: UInt16) throws {
        let coordinator = coordinator()
        defer { coordinator.stop() }
        let editor = OnboardingPracticeInput.PracticeTextView()
        editor.coordinator = coordinator
        editor.string = "Practice answer"
        coordinator.practiceTargetIsFocused = { true }
        editor.keyDown(with: try returnEvent(keyCode: keyCode))
        #expect(!coordinator.snapshot.confirmedRequest)
        #expect(editor.string == "Practice answer")
    }

    @Test func armedNativeReturnConfirmsButWaitsForBoardAcknowledgement() throws {
        let coordinator = coordinator()
        defer { coordinator.stop() }
        let editor = OnboardingPracticeInput.PracticeTextView()
        editor.coordinator = coordinator
        let window = window(with: editor)
        #expect(window.makeFirstResponder(editor))
        // Replace only the OS foreground prerequisite; test the native receipt,
        // not global event delivery or actual window activation.
        coordinator.practiceTargetIsFocused = { window.firstResponder === editor }
        #expect(!coordinator.consume(.init(source: .screen, kind: .pressSecondary, occurredAt: Date())))
        #expect(!coordinator.snapshot.confirmedRequest)
        editor.keyDown(with: try returnEvent(keyCode: 36))
        #expect(coordinator.snapshot.confirmedRequest)
        #expect(coordinator.snapshot.step == .request)
        window.makeFirstResponder(nil)
    }

    @Test func nativeTextChangeUpdatesDraftWithoutCreatingVoiceEvidence() {
        let coordinator = coordinator(step: .voice)
        defer { coordinator.stop() }
        let editor = OnboardingPracticeInput.PracticeTextView()
        editor.coordinator = coordinator
        editor.string = "A user correction"
        editor.didChangeText()
        #expect(coordinator.snapshot.draft == "A user correction")
        #expect(!coordinator.evidence.tapped)
        #expect(!coordinator.evidence.held)
        #expect(!coordinator.evidence.entered)
    }
}
