import Foundation
import Testing
import SlashVibeDomain
import SlashVibeDeviceProtocols
@testable import SlashVibeApplication

@MainActor
@Suite
struct DeviceTutorialCoordinatorTests {
    private static let practiceA = TaskCardInteractionIdentifiers.taskID(for: "onboarding-A")
    private static let otherB = TaskCardInteractionIdentifiers.taskID(for: "onboarding-B")

    @Test func mockBoardWaitsForPackingCompletionIncludingContentUpdates() {
        let subject = DeviceTutorialCoordinator()
        var deliveries: [TaskBoardSnapshot?] = []
        subject.boardChanged = { deliveries.append($0) }
        subject.start()
        defer { subject.stop() }
        subject.continueAfterPermissions(granted: true, deviceReady: true)
        let content = OnboardingPracticeContent(title: "Updated title", prompt: "Request",
            context: "Context", suggestedPrompt: "Suggestion", received: "Received", confirmed: "Confirmed")
        subject.setPracticeContent(content)
        #expect(deliveries.allSatisfy { $0 == nil })
        subject.markPackingScreenClear()
        #expect(deliveries.compactMap { $0 }.count == 1)
        #expect(deliveries.last??.cards[1].title == content.title)
        let count = deliveries.count
        subject.markPackingScreenClear()
        #expect(deliveries.count == count)
    }

    @Test func resumedLaterLessonPublishesMockWithoutReplayingPacking() {
        let subject = DeviceTutorialCoordinator()
        subject.start()
        defer { subject.stop() }
        var saved = subject.snapshot
        saved.step = .voice
        var delivered: TaskBoardSnapshot?
        subject.boardChanged = { delivered = $0 }
        subject.restore(saved)
        #expect(delivered != nil)
        saved.step = .split // Early checkpoints replay packing.
        subject.restore(saved)
        #expect(subject.snapshot.step == .collection)
        #expect(delivered == nil)
    }

    @Test func manualNextTraversesTheTourWithoutClaimingPhysicalControlPractice() {
        let subject = subject(.collection)
        defer { subject.stop() }
        subject.setReady(false)
        subject.boardIsAcknowledged = { false }
        let expected: [DeviceTutorialCoordinator.Step] = [
            .split, .statuses, .select, .detail, .scroll, .openConversation, .voice,
            .request, .request, .request, .result, .scenarios, .complete
        ]
        for step in expected {
            subject.advanceManually()
            #expect(subject.snapshot.step == step)
        }
        #expect(subject.snapshot.scrollCount == 0)
        #expect(!subject.evidence.tapped && !subject.evidence.held && !subject.evidence.entered)
        #expect(!subject.snapshot.confirmedRequest)
        #expect(!subject.canCompleteFormally)
        subject.advanceManually()
        #expect(subject.snapshot.step == .complete)
    }

    @Test func manualNextDoesNotBypassPermissionAdmissionOrStartAnInactiveTutorial() {
        let subject = DeviceTutorialCoordinator()
        subject.advanceManually()
        #expect(subject.snapshot.step == .preparation)
        subject.start()
        defer { subject.stop() }
        subject.setReady(true)
        subject.advanceManually()
        #expect(subject.snapshot.step == .preparation)
    }

    @Test func aJoystickDeflectionCountsOnceAndOnlyAHeldOnePasses() {
        let subject = subject(.scroll)
        defer { subject.stop() }
        practiceDetail(subject)
        // The device reports only on direction changes: a deviation counts once, and how long it was held is known only on return to center.
        subject.joystickDirection(.switchBoardNext, now: 100)
        #expect(subject.snapshot.scrollCount == 1)
        subject.joystickDirection(nil, now: 100.59)
        #expect(subject.snapshot.step == .scroll)
        #expect(subject.snapshot.scrollCount == 1)
        subject.joystickDirection(.switchBoardNext, now: 101)
        subject.joystickDirection(nil, now: 101.7)
        #expect(subject.snapshot.step == .openConversation)
    }

    @Test(arguments: [DeviceTutorialCoordinator.Step.detail, .scroll])
    func readyAfterDeferredDetailSynchronizesStepWithoutInventingScroll(_ step: DeviceTutorialCoordinator.Step) {
        let subject = subject(step)
        defer { subject.stop() }
        subject.setReady(false)
        var ack = false
        subject.boardIsAcknowledged = { ack }
        practiceDetail(subject)
        #expect(subject.snapshot.step == step)
        ack = true
        subject.setReady(true)
        #expect(subject.snapshot.step == .scroll)
        #expect(subject.snapshot.scrollCount == 0)
        subject.joystickDirection(.switchBoardNext, now: 100)
        #expect(subject.snapshot.scrollCount == 1)
    }

    private func event(_ kind: PhysicalControlEventKind, at date: Date = Date(), source: PhysicalControlSourceKind = .screen) -> PhysicalControlEvent {
        .init(source: source, kind: kind, occurredAt: date)
    }
    private func subject(_ step: DeviceTutorialCoordinator.Step) -> DeviceTutorialCoordinator {
        let subject = DeviceTutorialCoordinator()
        subject.start()
        var saved = subject.snapshot; saved.step = step
        subject.restore(saved)
        subject.practiceTargetIsFocused = { true }
        subject.voiceIsRecording = { true }
        subject.boardIsAcknowledged = { true }
        subject.setReady(true)
        return subject
    }
    private func detail(_ task: UInt64) -> DisplayNavigationState {
        .init(page: .detail, detailTaskID: task, viewedSnapshotNumber: 1)
    }
    private func record(_ subject: DeviceTutorialCoordinator, hold: Bool, text: String = "My actual words.") {
        let start = Date()
        _ = subject.consume(event(.pushToTalkPressed, at: start))
        _ = subject.consume(event(.pushToTalkReleased, at: start.addingTimeInterval(hold ? 1 : 0.1)))
        if !hold { _ = subject.consume(event(.pushToTalkPressed, at: start.addingTimeInterval(1))) }
        subject.receive(.init(kind: .delivered(result: .init(original: "my actual words", polished: text), outcome: .pasted), startedAt: start, sessionDuration: 1, audio: nil))
        subject.presentedDraft(text)
    }
    private func cancelRecording(_ subject: DeviceTutorialCoordinator) {
        let start = Date()
        _ = subject.consume(event(.pushToTalkPressed, at: start))
        _ = subject.consume(event(.dismissSelected))
        subject.receive(.init(kind: .cancelled, startedAt: start, sessionDuration: 1, audio: nil))
    }
    @Test func setupRequiresBothPermissionsAndVerifiedDeviceCommunication() {
        let subject = DeviceTutorialCoordinator(); subject.start()
        defer { subject.stop() }
        subject.continueAfterPermissions(granted: false, deviceReady: true)
        #expect(subject.snapshot.step == .preparation)
        subject.continueAfterPermissions(granted: true, deviceReady: false)
        #expect(subject.snapshot.step == .preparation)
        subject.advanceManually()
        #expect(subject.snapshot.step == .preparation)
        subject.continueAfterPermissions(granted: true, deviceReady: true)
        #expect(subject.snapshot.step == .collection)
        #expect(!subject.snapshot.ready)
        subject.markIntroVisible()
        _ = subject.consume(event(.pressSecondary))
        #expect(subject.snapshot.step == .collection)
    }
    @Test func onlyButtonTwoAfterVisibleLegendCanStartSplit() {
        let subject = subject(.collection)
        subject.markPackingScreenClear()
        _ = subject.consume(event(.pressSecondary))
        #expect(subject.snapshot.step == .collection)
        subject.markIntroVisible()
        for kind in [PhysicalControlEventKind.pressPrimary, .pushToTalkPressed, .switchBoardNext, .dismissSelected] {
            _ = subject.consume(event(kind))
            #expect(subject.snapshot.step == .collection)
        }
        _ = subject.consume(event(.pressSecondary, source: .keyboardRotaryTest))
        #expect(subject.snapshot.step == .collection)
        _ = subject.consume(event(.pressSecondary, source: .screen))
        #expect(subject.snapshot.step == .split)
        _ = subject.consume(event(.pressSecondary))
        #expect(subject.snapshot.step == .split)
        subject.markSplitVisible()
        _ = subject.consume(event(.pressSecondary))
        #expect(subject.snapshot.step == .statuses)
    }
    private func moveVertically(_ subject: DeviceTutorialCoordinator, count: Int = 3,
                                source: PhysicalControlSourceKind = .screen, at: Date = Date()) {
        for index in 0..<count {
            _ = subject.consume(event(index % 2 == 0 ? .switchBoardPrevious : .switchBoardNext,
                at: at.addingTimeInterval(Double(index) * 0.2), source: source))
        }
    }
    @Test func pageChangesNeverPassVerticalPractice() {
        let subject = subject(.scroll)
        defer { subject.stop() }
        subject.navigation(.init(page: .list))
        subject.navigation(detail(Self.practiceA))
        // Repeated reports for the same task, or a switch to another page or another session, are not scrolls.
        subject.navigation(.init(page: .detail, detailTaskID: Self.practiceA, viewedSnapshotNumber: 2))
        subject.navigation(.init(page: .settings))
        subject.navigation(detail(Self.otherB))
        subject.navigation(.init(page: .list))
        #expect(subject.snapshot.step == .scroll)
        #expect(subject.snapshot.scrollCount == 0)
    }
    @Test func otherSessionDetailDoesNotAcceptScrollInput() {
        let subject = subject(.scroll)
        defer { subject.stop() }
        subject.navigation(detail(Self.otherB))
        subject.joystickDirection(.switchBoardNext, now: 100)
        _ = subject.consume(event(.switchBoardNext))
        #expect(subject.snapshot.scrollCount == 0)
    }
    @Test
    func threeVerticalInputsPassWithoutOpeningTheConversation() {
        let subject = subject(.scroll)
        defer { subject.stop() }
        practiceDetail(subject)
        moveVertically(subject, count: 2)
        #expect(subject.snapshot.step == .scroll)
        #expect(subject.snapshot.scrollCount == 2)
        _ = subject.consume(event(.switchBoardNext, at: Date().addingTimeInterval(1)))
        #expect(subject.snapshot.step == .openConversation)
        #expect(subject.snapshot.scrollCount == 3)
        #expect(subject.snapshot.hostConversationOpened == nil)
    }
    @Test func duplicateAndOutOfOrderPhysicalInputsDoNotCountAgain() {
        let subject = subject(.scroll)
        defer { subject.stop() }
        practiceDetail(subject)
        let at = Date()
        _ = subject.consume(event(.switchBoardNext, at: at))
        for offset in [0.0, -1, 0.01, 0.05] {
            _ = subject.consume(event(.switchBoardNext, at: at.addingTimeInterval(offset)))
        }
        #expect(subject.snapshot.scrollCount == 1)
        #expect(subject.snapshot.step == .scroll)
    }
    private func inputReport(_ count: UInt32, direction: UInt32 = 3, resets: UInt32 = 0,
                             ready: Bool = true) -> ScreenDebugInputDiagnostics {
        .init(ready: ready, depth: 0, submitted: count, consumed: count,
              rejectedNotReady: 0, rejectedFull: 0, discardedStale: 0, resets: resets,
              lastSubmitted: direction, lastConsumed: direction)
    }
    @Test func practiceSessionIsReadyAndCarriesIsolatedMockQuotaAndUsage() {
        let subject = subject(.scroll)
        defer { subject.stop() }
        #expect(subject.board.cards[1].boardState == .check)
        #expect(subject.board.cards[1].progressText == "READY")
        let metrics = subject.board.tokenMetrics
        #expect(metrics?.providers.count == 2)
        #expect(metrics?.providers[0].expandedPrimaryValue == 72)
        #expect(metrics?.providers[0].expandedSecondaryValue == 85)
        #expect(metrics?.providers[1].unit == "tokens")
        #expect(metrics?.providers.allSatisfy { $0.dataSource == "Onboarding mock" } == true)
    }
    @Test func directionAloneDoesNotMountHostConversation() {
        let subject = subject(.openConversation)
        defer { subject.stop() }
        _ = subject.consume(event(.switchBoardNext))
        #expect(subject.snapshot.hostConversationOpened != true)
        #expect(subject.snapshot.step == .openConversation)
    }
    private func practiceDetail(_ subject: DeviceTutorialCoordinator, task: UInt64 = DeviceTutorialCoordinatorTests.practiceA) {
        subject.navigation(detail(task))
    }
    @Test func rightInputOpensOnlyTheSelectedPracticeDetailAndWaitsForNativeFocus() {
        let subject = subject(.openConversation)
        defer { subject.stop() }
        var focusRequests = 0
        subject.focusPractice = { focusRequests += 1 }
        subject.practiceTargetIsFocused = { false }
        // Directions of the device input queue: LEFT=1, RIGHT=2, UP=3, DOWN=4, STOP=6. The first report only establishes the baseline.
        var submitted: UInt32 = 10
        func report(_ direction: UInt32) {
            subject.inputDiagnostics(inputReport(submitted, direction: direction), now: 100 + Double(submitted))
            submitted += 1
        }
        report(6)
        report(2)
        #expect(subject.snapshot.hostConversationOpened != true)
        practiceDetail(subject, task: 99)
        report(2)
        #expect(subject.snapshot.hostConversationOpened != true)
        practiceDetail(subject)
        for direction: UInt32 in [1, 3, 4] {
            report(direction)
            #expect(subject.snapshot.hostConversationOpened != true)
        }
        _ = subject.consume(event(.switchBoardNext))
        #expect(subject.snapshot.hostConversationOpened != true)
        report(2)
        #expect(subject.snapshot.hostConversationOpened == true)
        #expect(subject.snapshot.step == .openConversation)
        #expect(focusRequests == 1)
        subject.semantic(.init(kind: .openHostSession,
            taskID: Self.practiceA, snapshotSequence: 1))
        #expect(focusRequests == 1)
        subject.practiceFocused()
        #expect(subject.snapshot.step == .openConversation)
        subject.practiceTargetIsFocused = { true }
        subject.practiceFocused()
        #expect(subject.snapshot.step == .voice)
    }

    @Test func clarificationDemonstratesSelectionBeforeConfirmationAndRecoversWrongCard() {
        let subject = subject(.request)
        defer { subject.stop() }
        subject.guidanceHold = .zero
        subject.advanceManually() // Priority explanation.
        subject.advanceManually() // Device question.
        subject.navigation(detail(Self.otherB))
        #expect(subject.teachingMotion == "scroll")
        subject.selectClarificationOption(9001)
        #expect(subject.teachingMotion == "button2")
        practiceDetail(subject) // Voice card is not the clarification card.
        #expect(subject.teachingMotion == "left")
        #expect(!subject.snapshot.confirmedRequest)
    }

    @Test func disconnectPausesCurrentLessonAndResumesInPlace() {
        let subject = subject(.request)
        defer { subject.stop() }
        subject.setReady(false)
        #expect(subject.snapshot.step == .request)
        #expect(!subject.snapshot.ready)
        subject.setReady(true)
        #expect(subject.snapshot.step == .request)
        let voice = self.subject(.voice)
        defer { voice.stop() }
        voice.setReady(false)
        #expect(voice.snapshot.step == .voice)
    }
    @Test func checkpointWithRemovedScrollFractionStillDecodes() throws {
        let subject = subject(.scroll)
        defer { subject.stop() }
        let encoded = try JSONEncoder().encode(subject.snapshot)
        var legacy = try #require(JSONSerialization.jsonObject(with: encoded) as? [String: Any])
        legacy["practiceScrollFraction"] = 0.5
        let decoded = try JSONDecoder().decode(DeviceTutorialCoordinator.Snapshot.self,
            from: JSONSerialization.data(withJSONObject: legacy))
        #expect(decoded.step == .scroll)
    }
    @Test func legacyCheckpointWithoutHostPresentationFlagStillDecodes() throws {
        let subject = subject(.openConversation)
        defer { subject.stop() }
        let encoded = try JSONEncoder().encode(subject.snapshot)
        var legacy = try #require(JSONSerialization.jsonObject(with: encoded) as? [String: Any])
        legacy.removeValue(forKey: "hostConversationOpened")
        let decoded = try JSONDecoder().decode(DeviceTutorialCoordinator.Snapshot.self,
            from: JSONSerialization.data(withJSONObject: legacy))
        #expect(decoded.step == .openConversation)
        #expect(decoded.hostConversationOpened == nil)
    }
    @Test func asrMustReachFocusedEditorBeforeTapIsAccepted() {
        let subject = subject(.voice)
        let start = Date()
        _ = subject.consume(event(.pushToTalkPressed, at: start))
        _ = subject.consume(event(.pushToTalkReleased, at: start.addingTimeInterval(0.1)))
        _ = subject.consume(event(.pushToTalkPressed, at: start.addingTimeInterval(1)))
        subject.receive(.init(kind: .delivered(result: .init(original: "real", polished: "Real."), outcome: .pasted), startedAt: start, sessionDuration: 1, audio: nil))
        #expect(!subject.evidence.tapped)
        subject.presentedDraft("Different text")
        #expect(!subject.evidence.tapped)
        subject.practiceTargetIsFocused = { false }; subject.presentedDraft("Real.")
        #expect(!subject.evidence.tapped)
        subject.practiceTargetIsFocused = { true }; subject.presentedDraft("Real.")
        #expect(subject.evidence.tapped)
    }
    @Test func practiceContentIsSharedByBothBoardContextRepresentations() {
        let subject = subject(.voice)
        defer { subject.stop() }
        let content = OnboardingPracticeContent(title: "Same session", prompt: "Same request",
            context: "Same context", suggestedPrompt: "Suggested prompt", received: "Received", confirmed: "Confirmed")
        var delivered: TaskBoardSnapshot?
        subject.boardChanged = { delivered = $0 }
        subject.setPracticeContent(content)
        #expect(subject.practiceContent == content)
        #expect(delivered?.cards[1].title == content.title)
        #expect(delivered?.cards[1].promptText == content.prompt)
        #expect(delivered?.cards[1].replyText == content.context)
    }
    @Test func formalCompletionAcceptsEitherVoiceModeWithoutCancellationOrEveryExample() {
        let subject = subject(.complete)
        defer { subject.stop() }
        var saved = subject.snapshot
        saved.scrollCount = 3
        saved.confirmedRequest = true
        saved.seenScenarioMask = 1
        var proof = DeviceTutorialCoordinator.PracticeEvidence()
        proof.tapped = true; proof.entered = true
        saved.practice = proof
        subject.restore(saved)
        #expect(subject.canCompleteFormally)
        proof.tapped = false; proof.held = true; saved.practice = proof
        subject.restore(saved)
        #expect(subject.canCompleteFormally)
        proof.entered = false; saved.practice = proof
        subject.restore(saved)
        #expect(!subject.canCompleteFormally)
    }
    @Test func finishRequiresPhysicalButtonTwoAndReadyAcknowledgedDevice() {
        let subject = subject(.complete)
        defer { subject.stop() }
        var finishRequests = 0
        subject.finishRequested = { finishRequests += 1 }
        _ = subject.consume(event(.pressSecondary, source: .globalShortcut))
        _ = subject.consume(event(.pressPrimary))
        _ = subject.consume(event(.switchBoardNext))
        #expect(finishRequests == 0)
        subject.setReady(false)
        _ = subject.consume(event(.pressSecondary))
        subject.setReady(true)
        subject.boardIsAcknowledged = { false }
        _ = subject.consume(event(.pressSecondary))
        #expect(finishRequests == 0)
        subject.boardIsAcknowledged = { true }
        _ = subject.consume(event(.pressSecondary, source: .screen))
        #expect(finishRequests == 1)
        subject.stop()
        #expect(subject.finishRequested == nil)
        _ = subject.consume(event(.pressSecondary))
        #expect(finishRequests == 1)
    }
    @Test func cancellationMustBeObservedNotJustRequested() {
        let subject = subject(.voice)
        let start = Date()
        _ = subject.consume(event(.pushToTalkPressed, at: start))
        _ = subject.consume(event(.dismissSelected))
        #expect(!subject.evidence.cancelled)
        subject.receive(.init(kind: .delivered(result: .init(original: "late", polished: "Late."), outcome: .pasted), startedAt: start, sessionDuration: 1, audio: nil))
        #expect(!subject.evidence.cancelled)
        #expect(subject.snapshot.draft.isEmpty)
        #expect(subject.snapshot.failure)
    }
    @Test func restartDuringResponseReturnsToRetryableVoice() {
        let subject = subject(.voice)
        var saved = subject.snapshot; saved.submitted = "Waiting"; saved.draft = "Waiting"; saved.requestID = UUID()
        subject.restore(saved)
        #expect(!subject.isHoldingResponse)
        #expect(subject.snapshot.requestID == nil)
        #expect(subject.snapshot.draft == "Waiting")
    }
    @Test func legacyCheckpointCanDecodeWithoutNewEvidence() throws {
        let subject = subject(.voice)
        let data = try JSONEncoder().encode(subject.snapshot)
        let restored = try JSONDecoder().decode(DeviceTutorialCoordinator.Snapshot.self, from: data)
        #expect(restored.practice == nil)
    }
    @Test func scenarioScreenInputMovesRightLeftAndWrapsWithoutLeavingPage() {
        let subject = subject(.scenarios)
        defer { subject.stop() }
        subject.inputDiagnostics(inputReport(10, direction: 2), now: 100)
        #expect(subject.snapshot.scenarioIndex == 0)
        for (count, expected) in [(UInt32(11), 1), (13, 2), (15, 0)] {
            subject.inputDiagnostics(inputReport(count, direction: 2), now: Double(count) + 100)
            #expect(subject.snapshot.scenarioIndex == expected)
            subject.inputDiagnostics(inputReport(count + 1, direction: 6), now: Double(count) + 100.1)
        }
        subject.inputDiagnostics(inputReport(17, direction: 1), now: 120)
        #expect(subject.snapshot.scenarioIndex == 2)
        #expect(subject.snapshot.seenScenarioMask == 7)
        #expect(subject.snapshot.step == .scenarios)
    }

    @Test func backFromInputRequiresANewJoystickGesture() {
        let subject = subject(.openConversation)
        defer { subject.stop() }
        subject.back()
        #expect(subject.snapshot.step == .scroll)
        #expect(subject.snapshot.scrollCount == 0)
        #expect(subject.board.cards[1].progressText == "READY")
    }
    @Test func realClarificationHasTestCoverageOptionsRatherThanStylePreferences() {
        let subject = subject(.request)
        defer { subject.stop() }
        var saved = subject.snapshot
        saved.selectedOptionID = 9003 // An old style ID is never accepted as selection evidence.
        subject.restore(saved); subject.setReady(true)
        #expect(subject.clarificationPhase == .returnToList)
        #expect(subject.board.cards[0].progressText == "WORKING")
        #expect(subject.board.cards[0].interaction?.options.isEmpty == true)
        subject.navigation(.init(page: .list))
        #expect(subject.clarificationPhase == .priority)
        let card = subject.board.cards[0]
        #expect(card.progressText == "WAITING")
        #expect(card.interaction?.kind == .waiting)
        #expect(card.interaction?.options.map(\.label) == ["Empty result", "Failed request", "Cover both"])
        #expect(subject.snapshot.clarificationSelectionMade != true)
        subject.navigation(detail(Self.otherB))
        #expect(subject.clarificationPhase == .answer)
        #expect(!subject.consume(event(.pressSecondary))) // Native receipt alone is not a chosen answer.
        subject.receivePracticeReturn()
        #expect(!subject.snapshot.confirmedRequest)
        _ = subject.consume(event(.switchBoardNext))
        #expect(subject.snapshot.selectedOptionID == 9001)
        #expect(!subject.consume(event(.pressSecondary)))
        subject.receivePracticeReturn()
        #expect(subject.snapshot.confirmedRequest)
        #expect(subject.board.cards[0].interaction?.options.isEmpty == true)
        #expect(!subject.board.cards[1].replyText.contains("polish"))
    }
    @Test func validDeviceOptionNotificationDoesNotReplaceFocusedNativeConfirmation() {
        let subject = subject(.request)
        defer { subject.stop() }
        subject.navigation(.init(page: .list))
        subject.navigation(detail(Self.otherB))
        let question = subject.board.cards[0].interaction!
        subject.semantic(.init(kind: .submitWaitingOption,
            taskID: Self.otherB, snapshotSequence: 99,
            waitingID: question.waitingID, optionID: 9003))
        #expect(subject.snapshot.selectedOptionID == 9003)
        #expect(!subject.snapshot.confirmedRequest)
        #expect(!subject.consume(event(.pressSecondary)))
        subject.practiceTargetIsFocused = { false }
        subject.receivePracticeReturn()
        #expect(!subject.snapshot.confirmedRequest)
        subject.practiceTargetIsFocused = { true }
        #expect(!subject.consume(event(.pressSecondary)))
        subject.receivePracticeReturn()
        #expect(subject.snapshot.confirmedRequest)
    }
    @Test func nativeReturnAndBoundDeviceAnswerWorkInEitherArrivalOrder() {
        for nativeFirst in [true, false] {
            let subject = subject(.request)
            subject.navigation(.init(page: .list))
            subject.navigation(detail(Self.otherB))
            let waitingID = subject.board.cards[0].interaction!.waitingID
            let answer = ScreenSemanticInteractionAction(kind: .submitWaitingOption,
                taskID: Self.otherB,
                snapshotSequence: 99, waitingID: waitingID, optionID: 9002)
            if !nativeFirst { subject.semantic(answer) }
            #expect(!subject.snapshot.confirmedRequest)
            #expect(!subject.consume(event(.pressSecondary)))
            subject.receivePracticeReturn()
            if nativeFirst {
                #expect(!subject.snapshot.confirmedRequest)
                subject.semantic(answer)
            }
            #expect(subject.snapshot.confirmedRequest)
            #expect(subject.snapshot.selectedOptionID == 9002)
            #expect(subject.board.selectedCardID == "onboarding-B")
            #expect(subject.board.cards[0].progressText == "WORKING")
            #expect(subject.board.cards[1].replyText == OnboardingPracticeContent.english.context)
            subject.stop()
        }
    }
    #if DEBUG
    @Test func visualPreviewSuppliesGuidanceWithoutStartingTheTutorial() {
        let subject = DeviceTutorialCoordinator()
        var boardPublishes = 0
        subject.boardChanged = { _ in boardPublishes += 1 }
        for (step, motion) in [(DeviceTutorialCoordinator.Step.detail, "right"), (.scroll, "scroll"), (.voice, "button1")] {
            subject.prepareVisualPreview(step: step)
            #expect(subject.snapshot.step == step)
            #expect(subject.guidanceMotion() == motion)
            #expect(subject.teachingMotion == motion)
            #expect(subject.evidence.debugBypass)
            #expect(!subject.snapshot.ready)
            #expect(!subject.canCompleteFormally)
            #expect(!subject.consume(event(.pressSecondary)))
            #expect(subject.snapshot.step == step)
        }
        #expect(boardPublishes == 0)
    }
    #endif
}

/// Source-of-truth anchor for step → device polling request combinations; the composition root mechanically translates it into transport calls.
@MainActor
@Suite
struct DeviceTutorialPollPlanTests {
    @Test(arguments: DeviceTutorialCoordinator.Step.allCases)
    func onlyStepsThatReadInputEvidencePollTheInputQueue(_ step: DeviceTutorialCoordinator.Step) {
        let subject = DeviceTutorialCoordinator()
        subject.start()
        defer { subject.stop() }
        var saved = subject.snapshot
        saved.step = step
        subject.restore(saved)

        let polling: Set<DeviceTutorialCoordinator.Step> = [.openConversation, .scroll, .scenarios]
        #expect(subject.devicePollPlan == (polling.contains(step) ? .diagnostics : .idle))
    }

    @Test
    func deviceBitmapSelectionNormalizesToThePublishedOption() {
        let rendered = TaskCardInteractionSnapshot(
            kind: .waiting, waitingID: 7, question: "Which?",
            options: [
                TaskCardInteractionOptionSnapshot(id: 9001, label: "A", kind: .normal),
                TaskCardInteractionOptionSnapshot(id: 9002, label: "B", kind: .normal),
            ],
            waiting: TaskCardWaitingPresentation(
                questionType: .singleChoice, rightAction: .submitGroup))
        func action(_ choices: UInt8) -> ScreenSemanticInteractionAction {
            ScreenSemanticInteractionAction(
                kind: .submitWaitingOption, taskID: 1, snapshotSequence: 2, waitingID: 7,
                choices: choices, operationNumber: 3)
        }

        let normalized = DisplayCoordinator.tutorialSelectionAction(action(0x02), rendered: rendered)
        #expect(normalized?.optionID == 9002)
        #expect(normalized?.choices == nil)
        // The tutorial question is single-choice: two or more do not belong to it.
        #expect(DisplayCoordinator.tutorialSelectionAction(action(0x03), rendered: rendered) == nil)
        #expect(DisplayCoordinator.tutorialSelectionAction(action(0), rendered: rendered) == nil)
    }
}
