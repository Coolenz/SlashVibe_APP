import Foundation
import Testing
@testable import SlashVibeApplication
import SlashVibeDomain
import SlashVibeDeviceProtocols

@MainActor
@Suite
struct HostSessionHandoffCoordinatorTests {
    @Test
    func onlyMatchingUnreadyHandoffBlocksNewVoiceCapture() async throws {
        let coordinator = makeCoordinator(HandoffFocusDouble(), HandoffJumpDouble())
        #expect(!coordinator.shouldBlockVoiceStart(taskID: nil, activity: .idle))
        #expect(!coordinator.shouldBlockVoiceStart(taskID: 1, activity: .idle))

        let jump = HandoffJumpDouble()
        let pending = makeCoordinator(HandoffFocusDouble(), jump)
        pending.open(action: action(1), anchor: anchor(1), bindingGeneration: generation)
        #expect(pending.shouldBlockVoiceStart(taskID: 1, activity: .idle))
        #expect(pending.shouldBlockVoiceStart(taskID: 1, activity: .failed))
        #expect(!pending.shouldBlockVoiceStart(taskID: 2, activity: .idle))
        for activity in [DisplayVoiceActivity.preparing, .connecting, .recording, .finalizing] {
            #expect(!pending.shouldBlockVoiceStart(taskID: 1, activity: activity))
        }
        try await wait { jump.opened.count == 1 }
        jump.finish()
        try await wait { pending.voiceInputTarget(for: 1) == .focusedInput }
        #expect(!pending.shouldBlockVoiceStart(taskID: 1, activity: .idle))
    }

    @Test
    func failedHandoffKeepsVoiceStartBlockedUntilItsOwnershipEnds() async throws {
        let jump = HandoffJumpDouble()
        let coordinator = makeCoordinator(HandoffFocusDouble(), jump)
        coordinator.open(action: action(1), anchor: anchor(1), bindingGeneration: generation)
        try await wait { jump.opened.count == 1 }
        jump.finish(failing: true)
        try await wait { jump.completed == 1 }
        #expect(coordinator.shouldBlockVoiceStart(taskID: 1, activity: .idle))
        coordinator.requestReturn(action(1, returning: true))
        #expect(!coordinator.shouldBlockVoiceStart(taskID: 1, activity: .idle))
    }

    @Test
    func hostConversationUsesPasteAfterSuccessfulJumpAndAcrossReplyUpdates() async throws {
        let focus = HandoffFocusDouble()
        let jump = HandoffJumpDouble()
        let coordinator = makeCoordinator(focus, jump)
        let resolver = VoiceTargetResolver(policy: .presentedDetail)
        resolver.record([1: .codexConversation(id: "thread-1")])
        let input = voiceInput(taskID: 1, sequence: 1)
        let localRoute = resolver.resolve(input, handoff: coordinator)
        #expect(localRoute == .codexConversation(id: "thread-1"))

        coordinator.open(action: action(1), anchor: anchor(1), bindingGeneration: generation)
        #expect(resolver.resolve(input, handoff: coordinator) == .unresolvedDetail)
        try await wait { jump.opened.count == 1 }
        jump.finish()
        try await wait { coordinator.voiceInputTarget(for: 1) == .focusedInput }

        // The card's snapshot advances with reply text; the remote conversation is still the same.
        coordinator.observeNavigation(navigation(taskID: 1, sequence: 99))
        #expect(resolver.resolve(voiceInput(taskID: 1, sequence: 99), handoff: coordinator) == .focusedInput)
        #expect(localRoute == .codexConversation(id: "thread-1"))
        #expect(coordinator.voiceInputTarget(for: 2) == nil)
        coordinator.requestReturn(action(1, returning: true))
        #expect(resolver.resolve(input, handoff: coordinator) == .codexConversation(id: "thread-1"))
    }

    @Test
    func returnAndScrollIgnoreSnapshotSequenceDriftAfterHandoff() async throws {
        let focus = HandoffFocusDouble()
        let jump = HandoffJumpDouble()
        let coordinator = makeCoordinator(focus, jump)
        coordinator.open(action: action(1), anchor: anchor(1), bindingGeneration: generation)
        try await wait { jump.opened.count == 1 }
        jump.finish()
        try await wait { coordinator.scrollAnchor(taskID: 1, requireCompleted: true) == anchor(1) }
        coordinator.requestReturn(action(1, sequence: 9_999, returning: true))
        #expect(focus.restored == [100])
    }

    @Test(arguments: [0, 1])
    func leavingDetailForAnotherPageOrTaskRevokesHostInputButKeepsReturnAnchor(_ change: Int) async throws {
        let focus = HandoffFocusDouble()
        let jump = HandoffJumpDouble()
        let coordinator = makeCoordinator(focus, jump)
        coordinator.open(action: action(1), anchor: anchor(1), bindingGeneration: generation)
        try await wait { jump.opened.count == 1 }
        jump.finish()
        try await wait { coordinator.voiceInputTarget(for: 1) == .focusedInput }
        let state = change == 0
            ? DisplayNavigationState(page: .list)
            : navigation(taskID: 2, sequence: 100)
        #expect(coordinator.scrollAnchor(taskID: 1, requireCompleted: true) == anchor(1))
        #expect(coordinator.observeNavigation(state))
        #expect(coordinator.voiceInputTarget(for: 1) == nil)
        #expect(coordinator.scrollAnchor(taskID: 1, requireCompleted: false) == nil)
        coordinator.observeNavigation(navigation(taskID: 1, sequence: 101))
        #expect(coordinator.voiceInputTarget(for: 1) == nil)
        #expect(coordinator.scrollAnchor(taskID: 1, requireCompleted: true) == nil)
        coordinator.requestReturn(action(1, returning: true))
        #expect(focus.restored == [100])
    }
    @Test
    func failedHostJumpDoesNotTurnIntoAnAutomaticPrompt() async throws {
        let focus = HandoffFocusDouble()
        let jump = HandoffJumpDouble()
        let coordinator = makeCoordinator(focus, jump)
        coordinator.open(action: action(1), anchor: anchor(1), bindingGeneration: generation)
        try await wait { jump.opened.count == 1 }
        jump.finish(failing: true)
        try await wait { jump.completed == 1 }
        #expect(coordinator.voiceInputTarget(for: 1) == .unresolvedDetail)
        #expect(coordinator.scrollAnchor(taskID: 1, requireCompleted: false) == nil)
        coordinator.requestReturn(action(1, returning: true))
        #expect(coordinator.voiceInputTarget(for: 1) == nil)
        #expect(focus.restored.isEmpty)
        coordinator.reset()
        #expect(coordinator.voiceInputTarget(for: 1) == nil)
    }
    @Test
    func failedJumpAndResetDoNotRestoreAnUnrelatedApp() async throws {
        let focus = HandoffFocusDouble()
        let jump = HandoffJumpDouble()
        let coordinator = makeCoordinator(focus, jump)
        coordinator.open(action: action(1), anchor: anchor(1), bindingGeneration: generation)
        try await wait { jump.opened.count == 1 }
        coordinator.requestReturn(action(1, returning: true))
        jump.finish(failing: true)
        try await wait { jump.completed == 1 }
        #expect(focus.restored.isEmpty)
        coordinator.open(action: action(2), anchor: anchor(2), bindingGeneration: generation)
        try await wait { jump.opened.count == 2 }
        coordinator.reset()
        jump.finish()
        try await wait { jump.completed == 2 }
        coordinator.requestReturn(action(2, returning: true))
        #expect(focus.restored.isEmpty)
    }

    @Test
    func queuedJumpsCannotRunAfterReturn() async throws {
        let focus = HandoffFocusDouble()
        let jump = HandoffJumpDouble()
        let coordinator = makeCoordinator(focus, jump)
        coordinator.open(action: action(1), anchor: anchor(1), bindingGeneration: generation)
        try await wait { jump.opened.count == 1 }
        coordinator.open(action: action(2), anchor: anchor(2), bindingGeneration: generation)
        coordinator.open(action: action(3), anchor: anchor(3), bindingGeneration: generation)
        coordinator.requestReturn(action(3, returning: true))
        #expect(jump.opened == [anchor(1)])
        jump.finish()
        try await wait { jump.opened.count == 2 }
        #expect(jump.opened == [anchor(1), anchor(3)])
        #expect(focus.restored.isEmpty)
        jump.finish()
        try await wait { focus.restored == [100] }
        #expect(jump.completed == 2)
    }

    @Test
    func calibrationRunsOnlyAfterSuccessfulCurrentJump() async throws {
        let focus = HandoffFocusDouble()
        let jump = HandoffJumpDouble()
        var calibrated: [JumpAnchor] = []
        let coordinator = HostSessionHandoffCoordinator(
            externalAppFocus: focus, jumpPort: jump, log: { _, _ in },
            onJumpCompleted: { calibrated.append($0) }
        )
        coordinator.open(action: action(1), anchor: anchor(1), bindingGeneration: generation)
        try await wait { jump.opened.count == 1 }
        #expect(calibrated.isEmpty)
        jump.finish()
        try await wait { calibrated == [anchor(1)] }
        coordinator.open(action: action(2), anchor: anchor(2), bindingGeneration: generation)
        try await wait { jump.opened.count == 2 }
        coordinator.requestReturn(action(2, returning: true))
        jump.finish()
        try await wait { jump.completed == 2 }
        #expect(calibrated == [anchor(1)])
        coordinator.open(action: action(3), anchor: anchor(3), bindingGeneration: generation)
        try await wait { jump.opened.count == 3 }
        jump.finish(failing: true)
        try await wait { jump.completed == 3 }
        #expect(calibrated == [anchor(1)])
    }

    @Test
    func connectionResetRevokesQueuedJumpAndLateCompletionOwnership() async throws {
        let focus = HandoffFocusDouble()
        let jump = HandoffJumpDouble()
        var calibrated: [JumpAnchor] = []
        let coordinator = HostSessionHandoffCoordinator(
            externalAppFocus: focus, jumpPort: jump, log: { _, _ in },
            onJumpCompleted: { calibrated.append($0) }
        )
        coordinator.open(action: action(1), anchor: anchor(1), bindingGeneration: generation)
        try await wait { jump.opened.count == 1 }
        coordinator.open(action: action(2), anchor: anchor(2), bindingGeneration: generation)
        coordinator.reset()
        jump.finish()
        try await wait { jump.completed == 1 }
        try await Task.sleep(for: .milliseconds(20))
        #expect(jump.opened == [anchor(1)])
        #expect(calibrated.isEmpty)
        #expect(coordinator.voiceInputTarget(for: 1) == nil)
        #expect(coordinator.voiceInputTarget(for: 2) == nil)
        #expect(!coordinator.requestReturn(action(1, returning: true)))
        #expect(focus.restored.isEmpty)
        coordinator.open(action: action(3), anchor: anchor(3), bindingGeneration: generation)
        try await wait { jump.opened.count == 2 }
        #expect(coordinator.voiceInputTarget(for: 3) == .unresolvedDetail)
        jump.finish()
        try await wait { calibrated == [anchor(3)] }
        #expect(coordinator.voiceInputTarget(for: 3) == .focusedInput)
    }

    private func makeCoordinator(_ focus: HandoffFocusDouble, _ jump: HandoffJumpDouble) -> HostSessionHandoffCoordinator {
        HostSessionHandoffCoordinator(externalAppFocus: focus, jumpPort: jump, log: { _, _ in })
    }

    private let generation = EndpointBindingGeneration(rawValue: 5)

    @Test
    func aDeviceOpenReportsItsOutcomeWhenTheJumpSettles() async throws {
        let focus = HandoffFocusDouble()
        let jump = HandoffJumpDouble()
        var outcomes: [(operation: UInt32, task: UInt64, generation: EndpointBindingGeneration, taken: Bool)] = []
        let coordinator = HostSessionHandoffCoordinator(
            externalAppFocus: focus, jumpPort: jump, log: { _, _ in },
            onOpenSettled: { action, generation, taken in
                outcomes.append((action.operationNumber, action.taskID, generation, taken))
            })

        // The jump has not finished: the device still keeps local navigation at this point.
        coordinator.open(action: action(1, operation: 7), anchor: anchor(1), bindingGeneration: generation)
        try await wait { jump.opened.count == 1 }
        #expect(outcomes.isEmpty)
        jump.finish()
        try await wait { outcomes.count == 1 }
        #expect(outcomes.first?.taken == true && outcomes.first?.operation == 7)
        #expect(outcomes.first?.task == 1 && outcomes.first?.generation == generation)
        coordinator.requestReturn(action(1, operation: 7))

        // A failed jump replies with failure; actions emitted by the simulated screen have no operation number, so no reply.
        coordinator.open(action: action(2, operation: 8), anchor: anchor(2), bindingGeneration: generation)
        try await wait { jump.opened.count == 2 }
        jump.finish(failing: true)
        try await wait { outcomes.count == 2 }
        #expect(outcomes.last?.taken == false && outcomes.last?.operation == 8)
        coordinator.requestReturn(action(2, operation: 8))

        coordinator.open(action: action(3), anchor: anchor(3), bindingGeneration: generation)
        try await wait { jump.opened.count == 3 }
        jump.finish()
        try await wait { coordinator.voiceInputTarget(for: 3) == .focusedInput }
        #expect(outcomes.count == 2)
    }

    @Test
    func aReturnOnlyEndsTheOpenItNames() async throws {
        let focus = HandoffFocusDouble()
        let jump = HandoffJumpDouble()
        let coordinator = makeCoordinator(focus, jump)
        coordinator.open(action: action(1, operation: 7), anchor: anchor(1), bindingGeneration: generation)
        try await wait { jump.opened.count == 1 }
        jump.finish()
        try await wait { coordinator.voiceInputTarget(for: 1) == .focusedInput }

        // Operation number of another open, or another task: neither is the return of this takeover.
        #expect(!coordinator.requestReturn(action(1, operation: 8)))
        #expect(!coordinator.requestReturn(action(2, operation: 7)))
        #expect(coordinator.scrollAnchor(taskID: 1, requireCompleted: true) == anchor(1))

        #expect(coordinator.requestReturn(action(1, operation: 7)))
        #expect(coordinator.voiceInputTarget(for: 1) == nil)
        #expect(focus.restored == [100])
    }

    private func voiceInput(taskID: UInt64, sequence: UInt64) -> ScreenInputEvent {
        ScreenInputEvent(kind: .key3Down, sequence: 1, sampleMilliseconds: 100,
            target: USBInputReport.Target(taskID: taskID, snapshotNumber: sequence))
    }

    private func navigation(taskID: UInt64, sequence: UInt64) -> DisplayNavigationState {
        DisplayNavigationState(page: .detail, detailTaskID: taskID, viewedSnapshotNumber: sequence)
    }

    private func action(
        _ id: UInt64, sequence: UInt64? = nil, returning: Bool = false, operation: UInt32 = 0
    ) -> ScreenSemanticInteractionAction {
        ScreenSemanticInteractionAction(
            kind: returning ? .returnHostSession : .openHostSession, taskID: id,
            snapshotSequence: sequence ?? id, operationNumber: operation)
    }

    private func anchor(_ id: Int) -> JumpAnchor {
        .application(.codexThread(id: "thread-\(id)"))
    }

    private func wait(_ condition: () -> Bool) async throws {
        let deadline = ContinuousClock.now.advanced(by: .seconds(2))
        while !condition(), ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(1))
        }
        try #require(condition())
    }
}

@MainActor
private final class HandoffFocusDouble: HostApplicationFocusPort {
    var currentPID: pid_t = 100
    var captureCount = 0
    var restored: [pid_t] = []
    func captureExternalProcessIdentifier(beforeOpening anchor: JumpAnchor) throws(HostApplicationFocusError) -> pid_t {
        captureCount += 1
        return currentPID
    }
    func activate(processIdentifier: pid_t) throws(HostApplicationFocusError) {
        restored.append(processIdentifier)
    }
}

@MainActor
private final class HandoffJumpDouble: JumpAnchorExecutionPort {
    var opened: [JumpAnchor] = []
    var completed = 0
    private var continuation: CheckedContinuation<Bool, Never>?

    func open(_ anchor: JumpAnchor) async throws(JumpAnchorExecutionError) {
        opened.append(anchor)
        let success = await withCheckedContinuation { continuation = $0 }
        completed += 1
        if !success { throw .executionFailed }
    }

    func finish(failing: Bool = false) {
        let pending = continuation
        continuation = nil
        pending?.resume(returning: !failing)
    }
}
