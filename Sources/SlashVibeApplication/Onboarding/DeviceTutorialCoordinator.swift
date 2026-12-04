import Combine
import Foundation
import SlashVibeDomain
import SlashVibeDeviceProtocols

/// An isolated practice board. Nothing is inserted into the real Agent registry.
@MainActor
public final class DeviceTutorialCoordinator: ObservableObject {
    /// `.statuses` is the one page that names the three keys and their roles.
    public enum Step: Int, CaseIterable, Sendable, Codable {
        case preparation, collection, split, statuses, select, detail, scroll, openConversation, voice, request, result, scenarios, complete
    }
    public enum ClarificationPhase: String, Codable { case returnToList, priority, answer }
    public struct Snapshot: Equatable, Codable {
        public var step: Step = .preparation
        public var ready = false
        public var selectedIndex = 0
        public var original = ""
        public var draft = ""
        public var submitted = ""
        public var requestID: UUID?
        public var failure = false
        public var scrollCount = 0
        // These IDs now refer to test coverage, never a dictation style preference.
        public var selectedOptionID: UInt64 = 9002
        public var confirmedRequest = false
        public var clarificationPhase: ClarificationPhase?
        public var clarificationSelectionMade: Bool?
        public var scenarioIndex = 0
        public var seenScenarioMask = 1
        public var practice: PracticeEvidence?
        public var practiceTaskState: PracticeTaskState?
        // Optional so checkpoints from before this presentation gate still decode.
        public var hostConversationOpened: Bool?
    }
    public struct PracticeEvidence: Equatable, Codable {
        public var interrupted = false
        public var tapped = false
        public var held = false
        public var cancelled = false
        public var entered = false
        public var debugBypass = false
        public init() {}
    }
    public enum PracticeTaskState: String, Codable { case running, stopped, restarted }
    public enum VoiceExercise { case tap, hold, cancel, submit }
    public var evidence: PracticeEvidence { snapshot.practice ?? PracticeEvidence() }
    public var voiceExercise: VoiceExercise {
        (evidence.tapped || evidence.held) ? .submit : .tap
    }
    public var canCompleteFormally: Bool {
        snapshot.step == .complete && snapshot.scrollCount >= 1 && (evidence.tapped || evidence.held)
            && evidence.entered && !evidence.debugBypass && snapshot.confirmedRequest
    }

    /// Source-of-truth mapping from tutorial step → device polling request. The composition root calls transport according to this description;
    /// the correspondence between step semantics and request composition is maintained only in this type.
    public enum DevicePollPlan: Equatable, Sendable {
        case diagnostics
        case idle
    }

    public var devicePollPlan: DevicePollPlan {
        switch snapshot.step {
        case .openConversation, .scroll, .scenarios: .diagnostics
        default: .idle
        }
    }
    public var clarificationPhase: ClarificationPhase { snapshot.clarificationPhase ?? .returnToList }
    public var clarificationOptions: [TaskCardInteractionOptionSnapshot] {
        practiceContent.clarificationOptions.enumerated().map { index, label in
            .init(id: UInt64(9001 + index), label: label, kind: .normal)
        }
    }
    public func selectClarificationOption(_ id: UInt64) {
        guard active, snapshot.ready, snapshot.step == .request, clarificationPhase == .answer,
              !snapshot.confirmedRequest, clarificationOptions.contains(where: { $0.id == id }) else { return }
        guard snapshot.selectedOptionID != id || snapshot.clarificationSelectionMade != true else { return }
        var next = snapshot
        next.selectedOptionID = id; next.clarificationSelectionMade = true
        snapshot = next
        publishPracticeBoard()
    }
    public var practiceTargetIsFocused: () -> Bool = { false }
    public var focusPractice: (() -> Void)?
    public var finishRequested: (() -> Void)?
    public var voiceIsRecording: () -> Bool = { false }
    public var boardIsAcknowledged: () -> Bool = { false }
    private var physicalPressAt: Date?
    private var captureSource: PhysicalControlSourceKind?
    private var captureMode: VoiceExercise?
    private var pendingDraftMode: VoiceExercise?
    private var cancelRequested = false
    private var returnArmedAt: Date?
    private var questionReturnReceivedAt: Date?
    private var openRequested = false
    private var introVisible = false
    private var splitVisible = false
    private static let requiredVerticalInputs = 3
    private var lastVerticalPhysicalControl: PhysicalControlEvent?
    private struct ScrollGesture {
        let direction: USBInputReport.HostScroll
        let beganAt: TimeInterval
    }
    private var scrollGesture: ScrollGesture?
    private var previousInputDiagnostics: ScreenDebugInputDiagnostics?
    private var rawInputHold: (direction: UInt32, beganAt: TimeInterval, lastAlive: TimeInterval)?
    private var lastDiagnosticDirection: UInt32?
    private var lastDiagnosticSampleAt: TimeInterval?
    private var joystickHold: (direction: PhysicalControlEventKind, beganAt: TimeInterval, lastAlive: TimeInterval)?
    // Leaving the practice page does not mean the joystick has re-centered; direction evidence must be kept separate from the long-press timing.
    private var lastJoystickDirection: PhysicalControlEventKind?
    private var lastJoystickSampleAt: TimeInterval?
    private enum VerticalInputPath { case physicalControl, hostScroll, diagnostics, joystick }
    private var verticalInputPath: VerticalInputPath?
    private var scenarioInputHold: (direction: UInt32, lastAlive: TimeInterval)?



    private static func isPhysical(_ source: PhysicalControlSourceKind) -> Bool {
        source == .screen
    }
    public func markIntroVisible() { introVisible = true }
    public func markSplitVisible() { splitVisible = true }

    public func practiceFocused() {
        guard active, snapshot.ready, snapshot.step == .openConversation,
              openRequested, practiceTargetIsFocused() else { return }
        openRequested = false
        move(.voice)
    }

    public func practiceFocusLost() {
        returnArmedAt = nil
        questionReturnReceivedAt = nil
        if captureStartedAt != nil {
            clearTransientInput()
            cancelVoice?()
        }
    }

    /// Native focused control received Return, after a real button-2 event.
    public func receivePracticeReturn() {
        guard active, snapshot.ready, practiceTargetIsFocused(),
              let armed = returnArmedAt, Date().timeIntervalSince(armed) < 1 else { return }
        returnArmedAt = nil
        if snapshot.step == .request, clarificationPhase == .answer, !snapshot.confirmedRequest {
            questionReturnReceivedAt = Date()
            if snapshot.clarificationSelectionMade == true { confirmRequest() }
        } else if snapshot.step == .voice, voiceExercise == .submit, snapshot.requestID != nil,
                  captureStartedAt == nil, !snapshot.draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            var next = snapshot
            next.submitted = next.draft
            var proof = evidence; proof.entered = true; next.practice = proof
            snapshot = next
            publishPracticeBoard()
            holdThenEnterRequest()
        }
    }

    /// The native practice editor has displayed this exact ASR result with focus intact.
    public func presentedDraft(_ text: String) {
        guard active, snapshot.ready, snapshot.step == .voice, practiceTargetIsFocused(),
              text == snapshot.draft, !text.isEmpty, let mode = pendingDraftMode else { return }
        pendingDraftMode = nil
        var next = snapshot
        var proof = evidence
        if mode == .tap { proof.tapped = true }
        if mode == .hold { proof.held = true }
        next.practice = proof
        snapshot = next
    }

    private func finishScrollIfReady() {
        guard snapshot.step == .scroll, snapshot.scrollCount >= Self.requiredVerticalInputs else { return }
        move(.openConversation)
    }
    private func clearTransientInput() {
        captureStartedAt = nil; physicalPressAt = nil; captureMode = nil; captureSource = nil
        pendingDraftMode = nil; cancelRequested = false; returnArmedAt = nil; questionReturnReceivedAt = nil
        openRequested = false
        lastVerticalPhysicalControl = nil
        scrollGesture = nil
        previousInputDiagnostics = nil
        rawInputHold = nil
        lastDiagnosticDirection = nil
        lastDiagnosticSampleAt = nil
        joystickHold = nil
        lastJoystickDirection = nil
        lastJoystickSampleAt = nil
        verticalInputPath = nil
        scenarioInputHold = nil
    }
    @Published public private(set) var snapshot = Snapshot()
    @Published public private(set) var replayToken = 0
    /// Packing screen is clear: six-state annotations belong on the right.
    @Published public private(set) var packingFinished = false
    /// User skipped packing; hold the last frame that shows the device screen.
    @Published public private(set) var holdsPackingEnd = false
    @Published public private(set) var devicePage = ""
    @Published public private(set) var deviceFocus = 0
    @Published public private(set) var lastListFocus = 0
    @Published public private(set) var displayedMotion: String?
    @Published public private(set) var isRecoveringPath = false
    public var guidanceHold: Duration = .milliseconds(600)
    public var boardChanged: (@MainActor (TaskBoardSnapshot?) -> Void)?
    public var cancelVoice: (@MainActor () -> Void)?
    public var returnToList: (@MainActor () -> Void)?
    public var responseHold: Duration = .milliseconds(400)
    public var isHoldingResponse: Bool {
        snapshot.step == .voice && !snapshot.submitted.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }
    /// Button 2 / Return was accepted and the lesson now waits for the reply
    /// (held response or device acknowledgement); the UI says so immediately.
    public var awaitsConfirmationReply: Bool {
        isHoldingResponse || (snapshot.step == .request && snapshot.confirmedRequest)
    }
    private var previousNavigation: DisplayNavigationState?
    private var observedNavigation: DisplayNavigationState?
    private var navigationNeedsSynchronization = false
    private var generatingTask: Task<Void, Never>?
    private var guidanceTask: Task<Void, Never>?
    private struct Guidance: Equatable {
        let step: Step
        let motion: String?
        let recovering: Bool
    }
    private var pendingGuidance: Guidance?
    private var lastGuidanceStep: Step?
    private var active = false
    private var captureStartedAt: Date?
    private var ignorePhysicalControlUntil: Date?
    private var ignoredStartKind: PhysicalControlEventKind?
    @Published public private(set) var practiceContent = OnboardingPracticeContent.english
    public func setPracticeContent(_ content: OnboardingPracticeContent) {
        guard content != practiceContent else { return }
        practiceContent = content
        if active { publishPracticeBoard() }
    }
    public init() {}

    public func start() {
        active = true
        clearTransientInput()
        generatingTask?.cancel()
        guidanceTask?.cancel()
        pendingGuidance = nil
        snapshot = Snapshot()
        previousNavigation = nil
        observedNavigation = nil
        navigationNeedsSynchronization = false
        replayToken = 0
        devicePage = ""
        deviceFocus = 0
        lastListFocus = 0
        displayedMotion = nil
        isRecoveringPath = false
        lastGuidanceStep = nil
        resetPackingIntro()
        publishPracticeBoard()
    }
    public func restore(_ saved: Snapshot) {
        generatingTask?.cancel()
        guidanceTask?.cancel()
        pendingGuidance = nil
        clearTransientInput()
        var next = saved
        next.ready = false
        if next.step == .scroll { next.scrollCount = 0 }
        if next.step == .openConversation { next.hostConversationOpened = nil }
        if next.step == .voice { next.submitted = ""; next.requestID = nil }
        if next.step == .request, next.clarificationPhase == nil {
            // Old checkpoints did not include a real clarification question.
            next.clarificationPhase = .returnToList
            next.clarificationSelectionMade = false
            next.confirmedRequest = false
            next.selectedIndex = 1
        }
        // Earlier checkpoints selected the voice conversation after confirming another card.
        if next.confirmedRequest, [.request, .result].contains(next.step) {
            next.selectedIndex = 0
        }
        // Permission / screen-recording relaunch must start at packing, not split.
        if next.step == .statuses || next.step == .split { next.step = .collection }
        snapshot = next
        replayToken += 1
        previousNavigation = nil
        observedNavigation = nil
        navigationNeedsSynchronization = false
        devicePage = ""
        deviceFocus = 0
        lastListFocus = 0
        displayedMotion = nil
        isRecoveringPath = false
        lastGuidanceStep = nil
        resetPackingIntro()
        publishPracticeBoard()
    }
    public func stop() {
        active = false
        finishRequested = nil
        clearTransientInput()
        generatingTask?.cancel()
        guidanceTask?.cancel()
        pendingGuidance = nil
        captureStartedAt = nil
        snapshot = Snapshot()
        resetPackingIntro()
        boardChanged?(nil)
    }
    public func setReady(_ ready: Bool) {
        guard snapshot.ready != ready else { return }
        if !ready {
            clearTransientInput()
            // A new connection's initial position is a baseline, not a scroll
            // gesture relative to the disconnected device's last position.
            previousNavigation = nil
            observedNavigation = nil
            navigationNeedsSynchronization = false
            lastListFocus = -1
            cancelVoice?()
        }
        var next = snapshot
        next.ready = ready
        if !ready && next.step == .scroll { next.scrollCount = 0 }
        if !ready && next.step == .openConversation { next.hostConversationOpened = nil }
        if !ready && isHoldingResponse {
            generatingTask?.cancel()
            next.submitted = ""
            next.requestID = nil
        }
        if ready, boardIsAcknowledged(), let state = observedNavigation {
            if shouldStartScroll(state, snapshot: next) {
                next.step = .scroll
                next.selectedIndex = 1
                next.hostConversationOpened = nil
            }
            previousNavigation = state
            navigationNeedsSynchronization = false
        }
        snapshot = next
        if ready, observedNavigation != nil { commitGuidance(immediate: true) }
        if ready && snapshot.step == .scroll {
            finishScrollIfReady()
        }
    }

    public func invalidateDeviceNavigation() {
        previousNavigation = nil
        observedNavigation = nil
        navigationNeedsSynchronization = false
        lastListFocus = -1
        lastVerticalPhysicalControl = nil
        scrollGesture = nil
        previousInputDiagnostics = nil
        rawInputHold = nil
        lastDiagnosticDirection = nil
        lastDiagnosticSampleAt = nil
        joystickHold = nil
        lastJoystickDirection = nil
        lastJoystickSampleAt = nil
        verticalInputPath = nil
    }
    /// Setup starts only after permission admission and verified device communication.
    public func continueAfterPermissions(granted: Bool, deviceReady: Bool) {
        guard granted, deviceReady, snapshot.step == .preparation else { return }
        var next = snapshot
        next.step = .collection
        next.ready = false
        snapshot = next
        resetPackingIntro()
    }
    /// Explicit Next on the permission page. Missing permissions or an absent
    /// device stay real: `ready` remains false until the device reports in.
    public func continueFromPreparation() {
        guard snapshot.step == .preparation else { return }
        var next = snapshot
        next.step = .collection
        next.ready = false
        snapshot = next
        resetPackingIntro()
    }

    public func markPackingScreenClear() {
        guard active, snapshot.step == .collection, !packingFinished else { return }
        packingFinished = true
        publishPracticeBoard()
    }

    public func skipPackingToLegend() {
        guard active, snapshot.step == .collection else { return }
        holdsPackingEnd = true
        markPackingScreenClear()
    }
    #if DEBUG
    /// Sets a rendering-only page without entering the real tutorial runtime.
    public func prepareVisualPreview(step: Step) {
        precondition(!active, "Visual preview cannot replace an active tutorial")
        var next = Snapshot()
        next.step = step
        var proof = PracticeEvidence(); proof.debugBypass = true
        next.practice = proof
        next.selectedIndex = [.select, .request].contains(step) ? 0 : 1
        snapshot = next
        previousNavigation = nil
        observedNavigation = nil
        navigationNeedsSynchronization = false
        replayToken += 1
        resetPackingIntro()
        switch step {
        case .select:
            devicePage = "LIST"; deviceFocus = 0; lastListFocus = 0
        case .detail, .result, .scenarios:
            devicePage = "LIST"; deviceFocus = 1; lastListFocus = 1
        case .scroll, .openConversation, .voice:
            devicePage = "DETAIL"; deviceFocus = 0; lastListFocus = 1
        case .request:
            devicePage = "DETAIL"; deviceFocus = 0; lastListFocus = 0
        default:
            devicePage = ""; deviceFocus = 0; lastListFocus = 0
        }
        commitGuidance(immediate: true)
    }

    /// Visual-only navigation supplies each page's intended device context.
    public func advanceVisualPreview() {
        precondition(!active, "Visual preview cannot advance an active tutorial")
        guard let next = Step(rawValue: snapshot.step.rawValue + 1) else { return }
        prepareVisualPreview(step: next)
    }
    #endif

    public func advancePresentation() {
        guard snapshot.ready else { return }
        switch snapshot.step {
        case .preparation: move(.collection)
        case .collection, .split, .statuses: break // Learning confirmation requires physical Button 2.
        case .scenarios: move(.complete)
        case .result where snapshot.confirmedRequest: move(.scenarios)
        default: break
        }
    }

    /// Explicit Next navigation is not evidence of a physical practice action.
    /// Permission admission stays with continueAfterPermissions; manual browsing
    /// also works when the device is disconnected or has not acknowledged a board.
    public func advanceManually() {
        guard active, snapshot.step != .preparation, snapshot.step != .complete else { return }
        generatingTask?.cancel()
        clearTransientInput()
        captureStartedAt = nil
        cancelVoice?()
        previousNavigation = nil
        observedNavigation = nil
        navigationNeedsSynchronization = false
        if snapshot.step == .request, clarificationPhase != .answer {
            var next = snapshot
            next.clarificationPhase = clarificationPhase == .returnToList ? .priority : .answer
            next.selectedIndex = 0
            snapshot = next
            publishPracticeBoard()
            commitGuidance(immediate: true)
        } else if snapshot.step == .voice {
            enterRequest()
        } else if let next = Step(rawValue: snapshot.step.rawValue + 1) {
            move(next)
            publishPracticeBoard()
        }
    }
    public var canGoBack: Bool { snapshot.step.rawValue > Step.collection.rawValue }

    public func back() {
        generatingTask?.cancel()
        guidanceTask?.cancel()
        pendingGuidance = nil
        clearTransientInput()
        cancelVoice?()
        previousNavigation = nil
        observedNavigation = nil
        navigationNeedsSynchronization = false
        replayToken += 1
        guard let previous = Step(rawValue: snapshot.step.rawValue - 1),
              previous.rawValue >= Step.collection.rawValue else { return }
        var next = snapshot
        next.step = previous
        if previous.rawValue <= Step.openConversation.rawValue { next.hostConversationOpened = nil }
        if previous.rawValue <= Step.scroll.rawValue { next.scrollCount = 0 }
        next.failure = false
        var proof = evidence
        if previous.rawValue <= Step.scroll.rawValue { proof.interrupted = false }
        if previous.rawValue <= Step.voice.rawValue {
            proof.tapped = false; proof.held = false; proof.cancelled = false; proof.entered = false
        }
        next.practice = proof
        if previous.rawValue <= Step.request.rawValue {
            next.confirmedRequest = false; next.clarificationPhase = .returnToList
            next.clarificationSelectionMade = false
        }
        if previous.rawValue <= Step.scenarios.rawValue { next.seenScenarioMask = 1; next.scenarioIndex = 0 }
        if previous.rawValue < Step.voice.rawValue {
            next.original = ""
            next.draft = ""
            next.submitted = ""
            next.requestID = nil
        } else if previous == .voice {
            next.submitted = ""
        }
        snapshot = next
        if previous == .collection { resetPackingIntro() }
        publishPracticeBoard()
        commitGuidance(immediate: true)
    }
    public func editDraft(_ text: String) {
        var next = snapshot; next.draft = text; snapshot = next
    }
    public func undoCurrentInput() {
        guard active, snapshot.ready, snapshot.step == .voice,
              captureStartedAt == nil, !isHoldingResponse, !snapshot.draft.isEmpty else { return }
        var next = snapshot
        next.original = ""; next.draft = ""; next.requestID = nil; next.failure = false
        var proof = evidence
        proof.tapped = false; proof.held = false; proof.entered = false
        next.practice = proof
        pendingDraftMode = nil; returnArmedAt = nil
        snapshot = next
    }

    /// Returns true for all non-voice inputs while the tutorial owns the runtime.
    /// Navigation still goes to the device; vertical practice counts actual input.
    public func consume(_ event: PhysicalControlEvent) -> Bool {
        guard active else { return false }
        guard snapshot.ready else { return true }
        if event.kind != .dismissSelected && event.kind != .pushToTalkReleased && !boardIsAcknowledged() { return true }
        if let ignorePhysicalControlUntil, Date() < ignorePhysicalControlUntil,
           event.kind == ignoredStartKind || event.kind == .pushToTalkReleased {
            return true
        }
        guard Self.isPhysical(event.source) else { return true }
        if snapshot.step == .collection {
            if event.kind == .pressSecondary && introVisible { move(.split) }
            return true
        }
        if snapshot.step == .split {
            if event.kind == .pressSecondary && splitVisible { move(.statuses) }
            return true
        }
        switch event.kind {
        case .pressSecondary:
            if snapshot.step == .complete {
                finishRequested?()
                return true
            }
            if snapshot.step == .scenarios {
                move(.complete)
                return true
            }
            if snapshot.step == .statuses { move(.select); return true }
            if snapshot.step == .result { move(.scenarios); return true }
            guard [.voice, .request].contains(snapshot.step), practiceTargetIsFocused(),
                  captureStartedAt == nil, !isHoldingResponse else { return true }
            if snapshot.step == .voice && (voiceExercise != .submit || snapshot.requestID == nil) { return true }
            if snapshot.step == .request && clarificationPhase != .answer { return true }
            questionReturnReceivedAt = nil
            returnArmedAt = Date()
            return false // Existing global Return path; only the focused control can confirm receipt.
        case .dismissSelected:
            if snapshot.step == .voice, captureStartedAt != nil {
                // Always stop preparing/connecting capture. Only observed active
                // recording qualifies for the cancellation exercise.
                cancelRequested = voiceIsRecording()
                cancelVoice?()
            }
            return true
        case .pushToTalkPressed:
            guard snapshot.step == .voice, practiceTargetIsFocused(), !isHoldingResponse else { return true }
            if captureStartedAt == nil {
                captureStartedAt = event.occurredAt
                physicalPressAt = event.occurredAt
                captureSource = event.source
                captureMode = nil; pendingDraftMode = nil; cancelRequested = false
                var next = snapshot; next.failure = false; next.requestID = nil; snapshot = next
            } else if captureSource == event.source && physicalPressAt == nil {
                captureMode = .tap
            }
            return false
        case .pushToTalkReleased:
            guard snapshot.step == .voice, captureSource == event.source else { return true }
            if let pressed = physicalPressAt, event.occurredAt.timeIntervalSince(pressed) >= 0.4 { captureMode = .hold }
            physicalPressAt = nil
            return false
        case .pressPrimary:
            // A joystick click opens the selected device card/action. Progress
            // still requires the resulting navigation or semantic report.
            return ![Step.select, .detail, .scroll, .openConversation, .request, .result].contains(snapshot.step)
        case .switchBoardNext, .switchBoardPrevious:
            // The Screen's joystick left/right is handled locally on the device and produces no physical-control events; evidence for opening a session and switching examples comes from `inputDiagnostics`.
            if snapshot.step == .openConversation { return false }
            if snapshot.step == .scroll {
                if let previous = lastVerticalPhysicalControl,
                   event.occurredAt.timeIntervalSince(previous.occurredAt) < 0.08 { return false }
                lastVerticalPhysicalControl = event
                recordVerticalInput(path: .physicalControl)
                return false
            }
            if snapshot.step == .request, clarificationPhase == .answer {
                let options = clarificationOptions
                let current = snapshot.clarificationSelectionMade == true
                    ? options.firstIndex(where: { $0.id == snapshot.selectedOptionID }) : nil
                let delta = event.kind == .switchBoardNext ? 1 : -1
                let index = current.map { ($0 + delta + options.count) % options.count }
                    ?? (delta > 0 ? 0 : options.count - 1)
                selectClarificationOption(options[index].id)
                return false // Keep the device question selection in sync with the same gesture.
            }
            if snapshot.step == .scenarios { return true }
            return false
        default: return false
        }
    }
    public func receive(_ completion: VoiceSessionCompletion) {
        guard active, snapshot.step == .voice, let start = captureStartedAt,
              completion.startedAt >= start.addingTimeInterval(-0.1) else { return }
        captureStartedAt = nil
        var next = snapshot
        if cancelRequested {
            cancelRequested = false
            if completion.kind == .cancelled {
                var proof = evidence; proof.cancelled = true; next.practice = proof
                next.failure = false
            } else { next.failure = true }
        } else if let result = completion.result,
                  (completion.recordingDuration ?? completion.sessionDuration) >= 0.5,
                  !result.original.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                  !result.polished.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                  practiceTargetIsFocused(), snapshot.ready, captureMode != nil {
            next.original = result.original
            next.draft = result.polished
            next.requestID = UUID()
            next.failure = false
            pendingDraftMode = captureMode
        } else if completion.kind != .cancelled { next.failure = true }
        captureSource = nil; captureMode = nil; physicalPressAt = nil
        snapshot = next
    }
    /// The device raises or ends one host session scroll. Three distinct scrolls, or one scroll lasting 600 ms, pass the practice.
    /// The device does not report while held, so the duration of a scroll is only known when it re-centers.
    public func hostScroll(_ directive: HostScrollDirective,
                           now: TimeInterval = ProcessInfo.processInfo.systemUptime) {
        guard active, snapshot.ready, boardIsAcknowledged(), snapshot.step == .scroll,
              isPracticeDetailVisible else {
            scrollGesture = nil
            return
        }
        switch directive.direction {
        case .up, .down:
            guard let target = directive.target,
                  target.taskID == TaskCardInteractionIdentifiers.taskID(for: "onboarding-A") else {
                scrollGesture = nil
                return
            }
            if scrollGesture == nil { recordVerticalInput(path: .hostScroll) }
            scrollGesture = ScrollGesture(direction: directive.direction, beganAt: now)
        case .none:
            guard let gesture = scrollGesture else { return }
            scrollGesture = nil
            if now >= gesture.beganAt, now - gesture.beganAt >= 0.6 {
                recordVerticalInput(path: .hostScroll, completedHold: true)
            }
        }
    }
    /// The raw direction is used only as practice evidence and does not execute device navigation or computer scrolling again.
    @discardableResult
    public func joystickDirection(
        _ direction: PhysicalControlEventKind?,
        navigation: DisplayNavigationState? = nil,
        sourceChanged: Bool = false,
        now: TimeInterval = ProcessInfo.processInfo.systemUptime
    ) -> Bool {
        let context = navigation ?? previousNavigation
        guard active, snapshot.ready, boardIsAcknowledged(), snapshot.step == .scroll,
              let context, isPracticeDetail(context) else {
            joystickHold = nil
            return false
        }
        guard now.isFinite, lastJoystickSampleAt.map({ now >= $0 }) ?? true else { return false }
        if sourceChanged {
            joystickHold = nil
            lastJoystickDirection = nil
        }
        lastJoystickSampleAt = now
        guard let direction, direction == .switchBoardPrevious || direction == .switchBoardNext else {
            // Re-center: how long this deflection lasted is only known now; the device does not report while held.
            if let hold = joystickHold, now >= hold.beganAt, now - hold.beganAt >= 0.6 {
                recordVerticalInput(path: .joystick, completedHold: true)
            }
            joystickHold = nil
            lastJoystickDirection = nil
            if verticalInputPath == .diagnostics || (sourceChanged && verticalInputPath == .joystick) {
                verticalInputPath = .joystick
                var next = snapshot
                next.scrollCount = 0
                snapshot = next
            } else if verticalInputPath == nil {
                verticalInputPath = .joystick
            }
            return true
        }
        // The device reports only when the direction changes, so each deflection is a new one.
        joystickHold = (direction, now, now)
        if lastJoystickDirection != direction || sourceChanged || verticalInputPath == .diagnostics {
            recordVerticalInput(path: .joystick, resetPrevious: sourceChanged)
        }
        lastJoystickDirection = direction
        return true
    }

    /// UI INPUT reports the accepted input queue, independent of page/focus/scroll.
    /// Firmware slashvibe_action_input_t: LEFT=1, RIGHT=2, UP=3, DOWN=4, STOP=6.
    /// Each fresh counter observation exposes only the latest submitted action.
    public func inputDiagnostics(_ input: ScreenDebugInputDiagnostics,
                                 now: TimeInterval = ProcessInfo.processInfo.systemUptime) {
        guard active, snapshot.ready, boardIsAcknowledged(),
              [.scroll, .scenarios, .openConversation].contains(snapshot.step) else { return }
        if snapshot.step == .scroll {
            guard now.isFinite, lastDiagnosticSampleAt.map({ now >= $0 }) ?? true else { return }
            lastDiagnosticSampleAt = now
        }
        guard let previous = previousInputDiagnostics, previous.ready, input.ready,
              previous.resets == input.resets else {
            previousInputDiagnostics = input
            rawInputHold = nil
            lastDiagnosticDirection = nil
            scenarioInputHold = nil
            return
        }
        guard input.submitted > previous.submitted else { return }
        previousInputDiagnostics = input
        if snapshot.step == .openConversation {
            if input.lastSubmitted == 2 && isPracticeDetailVisible { openPracticeConversation() }
            return
        }
        if snapshot.step == .scenarios {
            guard input.lastSubmitted == 1 || input.lastSubmitted == 2 else {
                scenarioInputHold = nil
                return
            }
            let repeatsHold = scenarioInputHold.map {
                $0.direction == input.lastSubmitted && now >= $0.lastAlive && now - $0.lastAlive < 0.65
            } ?? false
            scenarioInputHold = (input.lastSubmitted, now)
            guard !repeatsHold else { return }
            cycleScenario(input.lastSubmitted == 2 ? 1 : -1)
            return
        }
        guard isPracticeDetailVisible else {
            rawInputHold = nil
            return
        }
        guard input.lastSubmitted == 3 || input.lastSubmitted == 4 else {
            rawInputHold = nil
            lastDiagnosticDirection = nil
            return
        }
        if let hold = rawInputHold, hold.direction == input.lastSubmitted {
            let beganAt = now - hold.lastAlive < 0.65 ? hold.beganAt : now
            rawInputHold = (hold.direction, beganAt, now)
            if now - beganAt >= 0.6 {
                recordVerticalInput(path: .diagnostics, completedHold: true)
            }
        } else {
            rawInputHold = (input.lastSubmitted, now, now)
            if lastDiagnosticDirection != input.lastSubmitted {
                recordVerticalInput(path: .diagnostics)
            }
        }
        lastDiagnosticDirection = input.lastSubmitted
    }

    public func navigation(_ state: DisplayNavigationState) {
        guard active else { return }
        observedNavigation = state
        if previousNavigation?.page != state.page || previousNavigation?.detailTaskID != state.detailTaskID {
            joystickHold = nil
            scrollGesture = nil
            rawInputHold = nil
            lastVerticalPhysicalControl = nil
        }
        noteDevice(state)
        guard snapshot.ready, boardIsAcknowledged() else {
            navigationNeedsSynchronization = true
            return
        }
        navigationNeedsSynchronization = false
        if snapshot.step == .request, !snapshot.confirmedRequest {
            if state.page == .list, clarificationPhase == .returnToList {
                var next = snapshot
                next.clarificationPhase = .priority
                snapshot = next
                commitGuidance(immediate: true)
            } else if state.page == .detail, clarificationPhase == .priority, lastListFocus == 0 {
                var next = snapshot
                next.clarificationPhase = .answer
                next.selectedIndex = 0
                snapshot = next
                commitGuidance(immediate: true)
            }
        }
        // Navigation otherwise only guides the user to a session.
        if snapshot.step == .collection {
            previousNavigation = state
            return
        }
        if state.page == .detail {
            // Reading READY can reorder the device list as IDLE. The explicit
            // task identity remains authoritative even when its row has moved.
            if shouldStartScroll(state, snapshot: snapshot) {
                move(.scroll, selectedIndex: 1)
            }
        }
        previousNavigation = state
    }
    private func recordVerticalInput(path: VerticalInputPath, completedHold: Bool = false,
                                     resetPrevious: Bool = false) {
        guard snapshot.step == .scroll, isPracticeDetailVisible else { return }
        let replacesDiagnostics = path == .joystick && verticalInputPath == .diagnostics
        guard verticalInputPath == nil || verticalInputPath == path || replacesDiagnostics else { return }
        // The same joystick action both reports an input event and appears in the UI INPUT diagnostics: count it on only one channel, with the input event taking precedence.
        verticalInputPath = path
        var next = snapshot
        if replacesDiagnostics || resetPrevious { next.scrollCount = 0 }
        next.scrollCount = completedHold ? Self.requiredVerticalInputs : next.scrollCount + 1
        if next.scrollCount >= Self.requiredVerticalInputs {
            next.step = .openConversation
            next.hostConversationOpened = nil
        }
        snapshot = next
        if next.step == .openConversation { commitGuidance(immediate: true) }
    }
    public func completeHeldResponse() {
        generatingTask?.cancel()
        generatingTask = nil
        guard active, snapshot.ready, isHoldingResponse else { return }
        enterRequest()
    }
    private func holdThenEnterRequest() {
        generatingTask?.cancel()
        if responseHold == .zero {
            enterRequest()
            return
        }
        generatingTask = Task { @MainActor in
            try? await Task.sleep(for: responseHold)
            guard !Task.isCancelled, active, snapshot.ready, snapshot.step == .voice else { return }
            enterRequest()
        }
    }
    private func enterRequest() {
        var next = snapshot
        next.step = .request
        next.selectedIndex = 1
        next.confirmedRequest = false
        next.clarificationPhase = .returnToList
        next.clarificationSelectionMade = false
        snapshot = next
        publishPracticeBoard()
        commitGuidance(immediate: true)
    }
    public func selectScenario(_ index: Int) {
        guard snapshot.step == .scenarios, (0..<3).contains(index) else { return }
        var next = snapshot
        next.scenarioIndex = index
        next.seenScenarioMask |= 1 << index
        snapshot = next
    }
    public func cycleScenario(_ delta: Int) {
        guard snapshot.step == .scenarios else { return }
        selectScenario((snapshot.scenarioIndex + delta + 3) % 3)
    }
    private func confirmRequest() {
        questionReturnReceivedAt = nil
        var next = snapshot
        next.confirmedRequest = true
        next.selectedIndex = 0
        snapshot = next
        publishPracticeBoard()
        commitGuidance(immediate: true)
    }
    public func acknowledgePracticeBoard() {
        guard active, snapshot.ready, boardIsAcknowledged() else { return }
        if navigationNeedsSynchronization, let state = observedNavigation {
            // A page during the synchronous wait only establishes a baseline; position changes during that time are not treated as practice actions.
            previousNavigation = nil
            navigation(state)
        }
        guard snapshot.step == .request, snapshot.confirmedRequest else { return }
        move(.result)
    }

    private func shouldStartScroll(_ state: DisplayNavigationState, snapshot: Snapshot) -> Bool {
        snapshot.ready && boardIsAcknowledged() && isPracticeDetail(state)
            && [.select, .detail].contains(snapshot.step)
    }

    private func isPracticeDetail(_ state: DisplayNavigationState) -> Bool {
        state.page == .detail
            && state.detailTaskID == TaskCardInteractionIdentifiers.taskID(for: "onboarding-A")
    }
    /// Called only after the display coordinator validates the rendered snapshot binding.
    /// Returns whether this action was handled by the tutorial: true for a successful open or select, false otherwise.
    @discardableResult
    public func semantic(_ action: ScreenSemanticInteractionAction) -> Bool {
        guard active, snapshot.ready else { return false }
        if action.kind == .openHostSession,
           action.taskID == TaskCardInteractionIdentifiers.taskID(for: "onboarding-A"),
           snapshot.step == .openConversation {
            openPracticeConversation()
            return true
        }
        if action.kind == .submitWaitingOption, snapshot.step == .request,
           clarificationPhase == .answer,
           action.taskID == TaskCardInteractionIdentifiers.taskID(for: "onboarding-B"),
           action.waitingID == board.cards[0].interaction?.waitingID,
           action.optionKind == .normal {
            guard clarificationOptions.contains(where: { $0.id == action.optionID }) else { return false }
            if let received = questionReturnReceivedAt, Date().timeIntervalSince(received) < 1,
               practiceTargetIsFocused(), !snapshot.confirmedRequest {
                // The Screen may report the selected option after global Return reached the Mac.
                // Commit the actual answer and confirmation together; neither event alone passes.
                var next = snapshot
                next.selectedOptionID = action.optionID
                next.clarificationSelectionMade = true
                next.confirmedRequest = true
                next.selectedIndex = 0
                questionReturnReceivedAt = nil
                snapshot = next
                publishPracticeBoard()
                commitGuidance(immediate: true)
            } else {
                selectClarificationOption(action.optionID)
            }
            return true
        }
        // Device option events are navigation, never proof that the Mac received Enter.
        return false
    }
    private var isPracticeDetailVisible: Bool {
        previousNavigation.map { isPracticeDetail($0) } ?? false
    }
    private func openPracticeConversation() {
        guard snapshot.hostConversationOpened != true else { return }
        openRequested = true
        var next = snapshot
        next.hostConversationOpened = true
        next.selectedIndex = 1
        snapshot = next
        publishPracticeBoard()
        focusPractice?()
    }
    public var teachingMotion: String? {
        if isAwaitingPracticeConfirmation || hasUnresolvedPracticeNavigation { return nil }
        if snapshot.step == .result { return "button2" }
        if isRecoveringPath && snapshot.step == .request {
            return displayedMotion
        }
        if snapshot.step == .request {
            switch clarificationPhase {
            case .returnToList: return "left"
            case .priority: return deviceFocus > 0 ? "up" : "right"
            case .answer: return snapshot.clarificationSelectionMade == true ? "button2" : "scroll"
            }
        }
        if snapshot.step == .voice {
            if isHoldingResponse { return nil }
            if voiceExercise == .cancel { return "button3" }
            if voiceExercise == .submit && snapshot.requestID != nil { return "button2" }
            return "button1"
        }
        return displayedMotion
    }
    public func guidanceMotion(voiceButton: Int = 1) -> String? {
        if isAwaitingPracticeConfirmation || hasUnresolvedPracticeNavigation { return nil }
        return displayedMotion ?? Self.guidanceMotion(
            step: snapshot.step,
            pageName: devicePage,
            focus: deviceFocus,
            lastListFocus: lastListFocus,
            voiceButton: voiceButton,
            recovering: isRecoveringPath
        )
    }
    public var isAwaitingPracticeConfirmation: Bool {
        active && [.select, .detail, .scroll].contains(snapshot.step) && (!snapshot.ready || !boardIsAcknowledged())
    }
    private var hasUnresolvedPracticeNavigation: Bool {
        guard active, [.select, .detail, .scroll].contains(snapshot.step),
              let state = observedNavigation else { return false }
        // The device does not report focus on the list page, so staying in the list cannot show whether it deviated; only leaving the list and the detail counts as deviation.
        return state.page != .list && state.page != .detail
    }
    public static func isOffPath(
        step: Step,
        pageName: String,
        focus: Int,
        lastListFocus: Int
    ) -> Bool {
        if pageName.isEmpty { return false }
        let page = pageName.lowercased()
        let detail = page.contains("detail")
        switch step {
        case .select:
            return detail || focus > 1
        case .detail, .scroll, .openConversation, .voice:
            if detail { return lastListFocus != 1 }
            return focus != 1
        case .request:
            if detail { return lastListFocus != 0 }
            return focus != 0
        default:
            return false
        }
    }
    public static func guidanceMotion(
        step: Step,
        pageName: String,
        focus: Int,
        lastListFocus: Int,
        voiceButton: Int = 1,
        recovering: Bool = false
    ) -> String? {
        let page = pageName.lowercased()
        let detail = page.contains("detail")
        func toward(_ target: Int) -> String {
            if focus < target { return "down" }
            if focus > target { return "up" }
            return "right"
        }
        if recovering {
            if detail { return "left" }
            return toward(step == .request ? 0 : 1)
        }
        switch step {
        case .select:
            return detail ? "left" : toward(1)
        case .detail:
            return detail ? "scroll" : toward(1)
        case .scroll:
            return detail ? "scroll" : toward(1)
        case .openConversation:
            return detail ? "right" : toward(1)
        case .voice:
            return "button\(min(max(voiceButton, 1), 3))"
        case .request:
            if detail { return lastListFocus == 0 ? "button2" : "left" }
            return toward(0)
        case .result:
            return "button2"
        case .scenarios:
            return "right"
        default:
            return nil
        }
    }
    private func noteDevice(_ state: DisplayNavigationState) {
        devicePage = state.page.name.uppercased()
        switch state.page {
        case .detail:
            // The device does not report list focus. The position in the practice dashboard of the task entering detail is the list position where the user just was.
            let focus = Self.practiceListFocus(of: state.detailTaskID)
            deviceFocus = focus
            lastListFocus = focus
        case .list:
            // The focus on the list page is unknown; keep the most recent known position.
            break
        case .token, .settings, .diagnostics:
            lastListFocus = -1
        }
        commitGuidance(immediate: false)
    }

    /// Position of the practice card in the device list: onboarding-B is at 0, onboarding-A at 1; other tasks are -1.
    private static func practiceListFocus(of taskID: UInt64) -> Int {
        if taskID == TaskCardInteractionIdentifiers.taskID(for: "onboarding-A") { return 1 }
        if taskID == TaskCardInteractionIdentifiers.taskID(for: "onboarding-B") { return 0 }
        return -1
    }
    private func commitGuidance(immediate: Bool) {
        let focus = deviceFocus
        let off = Self.isOffPath(
            step: snapshot.step,
            pageName: devicePage,
            focus: focus,
            lastListFocus: lastListFocus
        )
        let candidate = Self.guidanceMotion(
            step: snapshot.step,
            pageName: devicePage,
            focus: focus,
            lastListFocus: lastListFocus,
            recovering: off
        )
        let stepChanged = lastGuidanceStep != snapshot.step
        // Once the reported navigation reaches the requested card/page, show
        // its next action immediately. Only off-path noise needs settling.
        if immediate || !off || guidanceHold == .zero || displayedMotion == nil || stepChanged {
            guidanceTask?.cancel()
            pendingGuidance = nil
            displayedMotion = candidate
            isRecoveringPath = off
            lastGuidanceStep = snapshot.step
            return
        }
        if candidate == displayedMotion && off == isRecoveringPath {
            guidanceTask?.cancel()
            pendingGuidance = nil
            return
        }
        let pending = Guidance(step: snapshot.step, motion: candidate, recovering: off)
        // Repeated STATUS polls must not restart the same settling interval.
        // Restarting the 600ms settling interval on every 500ms poll would keep it from ever firing.
        guard pendingGuidance != pending else { return }
        guidanceTask?.cancel()
        pendingGuidance = pending
        guidanceTask = Task { @MainActor in
            try? await Task.sleep(for: guidanceHold)
            guard !Task.isCancelled, pendingGuidance == pending else { return }
            pendingGuidance = nil
            let nowOff = Self.isOffPath(
                step: snapshot.step,
                pageName: devicePage,
                focus: deviceFocus,
                lastListFocus: lastListFocus
            )
            displayedMotion = Self.guidanceMotion(
                step: snapshot.step,
                pageName: devicePage,
                focus: deviceFocus,
                lastListFocus: lastListFocus,
                recovering: nowOff
            )
            isRecoveringPath = nowOff
            lastGuidanceStep = snapshot.step
        }
    }
    private func resetPackingIntro() {
        packingFinished = false
        holdsPackingEnd = false
        introVisible = false
        splitVisible = false
    }

    private func move(_ step: Step, selectedIndex: Int? = nil) {
        let resolved = step
        if resolved == .openConversation, snapshot.step != .openConversation {
            previousInputDiagnostics = nil
        }
        if resolved == .scenarios, snapshot.step != .scenarios {
            previousInputDiagnostics = nil
            scenarioInputHold = nil
        }
        var next = snapshot
        next.step = resolved
        if let selectedIndex { next.selectedIndex = selectedIndex }
        if resolved.rawValue <= Step.openConversation.rawValue { next.hostConversationOpened = nil }
        snapshot = next
        if resolved == .collection { resetPackingIntro() }
        commitGuidance(immediate: true)
    }
    /// Mock cards must not reach the device while the initial packing movie plays.
    /// Restoring a later lesson or explicitly advancing skips that movie.
    private func publishPracticeBoard() {
        guard active else { return }
        let canPresent = packingFinished || snapshot.step.rawValue > Step.collection.rawValue
        boardChanged?(canPresent ? board : nil)
    }

    public var board: TaskBoardSnapshot {
        let cards = OnboardingPracticeBoard.cards(
            submitted: snapshot.submitted,
            confirmedRequest: snapshot.confirmedRequest,
            selectedIndex: snapshot.selectedIndex,
            content: practiceContent,
            clarificationReady: snapshot.clarificationPhase != nil && clarificationPhase != .returnToList,
            selectedOptionID: snapshot.clarificationSelectionMade == true ? snapshot.selectedOptionID : nil
        )
        return TaskBoardSnapshot(cards: cards, selectedCardID: cards[snapshot.selectedIndex].id,
                                 tokenMetrics: OnboardingPracticeBoard.mockTokenMetrics)
    }
}
