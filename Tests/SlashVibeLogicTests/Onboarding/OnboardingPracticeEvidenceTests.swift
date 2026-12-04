import Foundation
import Testing
import SlashVibeDomain
import SlashVibeDeviceProtocols
@testable import SlashVibeApplication
@testable import SlashVibeInfrastructure

/// Tutorial practice evidence: persistence of detail-task identity, the confirmation gate, joystick and scroll gestures.
@MainActor
@Suite("OnboardingPracticeEvidence")
struct OnboardingPracticeEvidenceTests {
    private let practiceA = TaskCardInteractionIdentifiers.taskID(for: "onboarding-A")
    private let otherB = TaskCardInteractionIdentifiers.taskID(for: "onboarding-B")

    private func make(_ step: DeviceTutorialCoordinator.Step,
                      acknowledged: Bool = true) -> DeviceTutorialCoordinator {
        let subject = DeviceTutorialCoordinator()
        subject.start()
        var saved = subject.snapshot
        saved.step = step
        subject.restore(saved)
        subject.guidanceHold = .zero
        subject.boardIsAcknowledged = { acknowledged }
        subject.setReady(true)
        return subject
    }

    private func practiceSubject() -> DeviceTutorialCoordinator {
        let subject = make(.scroll)
        subject.navigation(detail(practiceA))
        return subject
    }

    private func detail(_ task: UInt64) -> DisplayNavigationState {
        .init(page: .detail, detailTaskID: task, viewedSnapshotNumber: 1)
    }

    private func scroll(_ direction: USBInputReport.HostScroll) -> HostScrollDirective {
        HostScrollDirective(direction: direction,
            target: direction == .none ? nil : USBInputReport.Target(taskID: practiceA, snapshotNumber: 7))
    }

    private func physicalControlEvent(_ kind: PhysicalControlEventKind, _ offset: TimeInterval) -> PhysicalControlEvent {
        .init(source: .screen, kind: kind, occurredAt: Date(timeIntervalSince1970: 1_000 + offset))
    }

    private func diagnosticReport(_ count: UInt32, _ direction: UInt32 = 3) -> ScreenDebugInputDiagnostics {
        .init(ready: true, depth: 0, submitted: count, consumed: count,
              rejectedNotReady: 0, rejectedFull: 0, discardedStale: 0, resets: 0,
              lastSubmitted: direction, lastConsumed: direction)
    }

    @Test(arguments: ["practice", "otherTask", "settings"])
    func detailSeenBeforeConfirmationStartsScrollingOnlyForThePracticeTask(_ page: String) {
        let subject = DeviceTutorialCoordinator()
        subject.start()
        defer { subject.stop() }
        var saved = subject.snapshot
        saved.step = .select
        subject.restore(saved)
        var acknowledged = false
        subject.boardIsAcknowledged = { acknowledged }
        subject.setReady(false)
        switch page {
        case "practice": subject.navigation(detail(practiceA))
        case "otherTask": subject.navigation(detail(otherB))
        default: subject.navigation(.init(page: .settings))
        }
        #expect(subject.snapshot.step == .select)
        subject.setReady(true)
        #expect(subject.snapshot.step == .select)
        acknowledged = true
        subject.acknowledgePracticeBoard()

        #expect(subject.snapshot.step == (page == "practice" ? .scroll : .select))
        #expect(subject.snapshot.scrollCount == 0)
    }

    @Test(arguments: ["LIST", "DETAIL"])
    func returningToPracticeDoesNotCountAHeldDirectionAgain(_ page: String) {
        let subject = practiceSubject()
        defer { subject.stop() }
        subject.joystickDirection(.switchBoardPrevious, now: 100)
        subject.joystickDirection(.switchBoardNext, now: 100.1)
        // The page changes while the joystick is still deflected: the first direction report after returning is not a new one.
        subject.navigation(page == "LIST" ? .init(page: .list) : detail(otherB))
        subject.joystickDirection(nil, now: 101)
        subject.navigation(detail(practiceA))
        subject.joystickDirection(.switchBoardNext, now: 102)
        #expect(subject.snapshot.step == .scroll)
        #expect(subject.snapshot.scrollCount == 2)
        subject.joystickDirection(nil, now: 102.1)
        subject.joystickDirection(.switchBoardNext, now: 102.2)
        #expect(subject.snapshot.step == .openConversation)
        #expect(subject.snapshot.scrollCount == 3)
    }

    @Test func reconnectDoesNotReuseThePreviousGestureCount() {
        let subject = practiceSubject()
        defer { subject.stop() }
        subject.joystickDirection(.switchBoardNext, now: 100)
        #expect(subject.snapshot.scrollCount == 1)
        subject.setReady(false)
        subject.setReady(true)
        subject.navigation(detail(practiceA))
        subject.joystickDirection(.switchBoardNext, now: 101)
        #expect(subject.snapshot.step == .scroll)
        #expect(subject.snapshot.scrollCount == 1)
    }

    @Test func joystickCenterTakesOverWithoutCountingAnInput() {
        let subject = practiceSubject()
        defer { subject.stop() }
        subject.inputDiagnostics(diagnosticReport(10), now: 100)
        subject.inputDiagnostics(diagnosticReport(11), now: 100.1)
        subject.joystickDirection(nil, now: 100.2)
        #expect(subject.snapshot.scrollCount == 0)
        subject.inputDiagnostics(diagnosticReport(12, 4), now: 100.3)
        #expect(subject.snapshot.scrollCount == 0)
        subject.joystickDirection(.switchBoardNext, now: 100.4)
        #expect(subject.snapshot.scrollCount == 1)
    }

    @Test(arguments: ["physicalControl", "joystick", "diagnostics", "hostScroll"])
    func eachRealInputPathFinishesTheScrollExercise(_ path: String) {
        let subject = make(.scroll)
        defer { subject.stop() }
        subject.navigation(detail(practiceA))
        switch path {
        case "physicalControl":
            for index in 0..<3 { _ = subject.consume(physicalControlEvent(.switchBoardNext, Double(index) * 0.2)) }
        case "joystick":
            for index in 0..<3 {
                subject.joystickDirection(index % 2 == 0 ? .switchBoardNext : .switchBoardPrevious,
                    now: 100 + Double(index) * 0.2)
            }
        case "diagnostics":
            subject.inputDiagnostics(diagnosticReport(10), now: 100)
            for index: UInt32 in 11...13 {
                subject.inputDiagnostics(diagnosticReport(index, index == 12 ? 4 : 3), now: 100 + Double(index - 10) * 0.2)
            }
        default:
            // A scroll ends only when it returns to center: three short scrolls are three gestures.
            for index in 1...3 {
                subject.hostScroll(scroll(.down), now: 100 + Double(index) * 0.2)
                subject.hostScroll(scroll(.none), now: 100.05 + Double(index) * 0.2)
            }
        }
        #expect(subject.snapshot.step == .openConversation)
    }

    @Test(arguments: ["LIST", "SETTINGS", "OTHER_DETAIL"])
    func aPageThatIsNotThePracticeDetailRejectsAllFourInputPaths(_ page: String) {
        let subject = make(.scroll)
        defer { subject.stop() }
        switch page {
        case "OTHER_DETAIL": subject.navigation(detail(99))
        case "LIST": subject.navigation(.init(page: .list))
        default: subject.navigation(.init(page: .settings))
        }
        subject.inputDiagnostics(diagnosticReport(10), now: 100)
        for index: UInt32 in 1...3 {
            _ = subject.consume(physicalControlEvent(.switchBoardNext, Double(index) * 0.2))
            subject.joystickDirection(.switchBoardNext, now: 100 + Double(index) * 0.2)
            subject.inputDiagnostics(diagnosticReport(10 + index), now: 100 + Double(index) * 0.2)
            subject.hostScroll(scroll(.down), now: 100 + Double(index) * 0.2)
            subject.hostScroll(scroll(.none), now: 100.05 + Double(index) * 0.2)
        }
        #expect(subject.snapshot.scrollCount == 0)
        #expect(subject.snapshot.step == .scroll)
    }
}
