import Combine
import Foundation
import SlashVibeDomain
import SlashVibeDeviceProtocols

/// Screen's Other inline dictation: recording ownership stays with this coordinator, and the display coordinator handles only the candidate and the backfill.
@MainActor
public protocol DisplayOtherDictationPort: AnyObject {
    /// Opens one recording round as `.screenOther`. When `.started` is returned the recording is accepted and `completion` is called back at the terminal state;
    /// when `.stoppedPrevious` is returned this press only stopped the old recording and the new candidate is not confirmed; a failed acceptance throws.
    func beginScreenOtherDictation(
        completion: @escaping @MainActor (VoiceSessionCompletion) -> Void
    ) throws(VoiceCaptureStartError) -> ScreenOtherStart
}

public enum ScreenOtherStart: Sendable, Equatable {
    case started
    case stoppedPrevious
}

/// The Screen holds only recording ownership; context capture, paste and completion status are all handled by the shared dictation flow.
@MainActor
public final class ScreenVoiceInputCoordinator: DisplayVoiceStateSource, DisplayOtherDictationPort {
    public private(set) var activeCaptureID: UUID?

    private let capture: any VoiceCapturePort
    private let voiceState: any DisplayVoiceStateSource
    private let focusedInputHandler: @MainActor (PhysicalControlEventKind) -> Void
    private let log: @Sendable (String, LogLevel) -> Void
    private var hasUnconfirmedPaste = false
    private var completions: AnyCancellable?

    public var voiceActivity: DisplayVoiceActivity { voiceState.voiceActivity }
    public var audioLevelWindow: [AudioLevelSample] { voiceState.audioLevelWindow }
    public var voiceActivityPublisher: AnyPublisher<DisplayVoiceActivity, Never> {
        voiceState.voiceActivityPublisher
    }

    public init(
        capture: any VoiceCapturePort,
        voiceState: any DisplayVoiceStateSource,
        focusedInputHandler: @escaping @MainActor (PhysicalControlEventKind) -> Void,
        log: @escaping @Sendable (String, LogLevel) -> Void = { _, _ in }
    ) {
        self.capture = capture
        self.voiceState = voiceState
        self.focusedInputHandler = focusedInputHandler
        self.log = log
        completions = capture.completionPublisher.sink { [weak self] completion in
            self?.hasUnconfirmedPaste = completion.outcome == .pasted
        }
    }

    public func handle(_ kind: PhysicalControlEventKind, target: VoiceTarget) {
        if let id = activeCaptureID {
            switch kind {
            case .pushToTalkPressed: capture.repeatCapturePress(id: id)
            case .pushToTalkReleased: capture.releaseCapture(id: id)
            // During recording the send key does not end the recording or send Return; stopping is still the recording key's job.
            case .pressPrimary, .pressSecondary: break
            case .dismissSelected: capture.cancelCapture(id: id)
            default: break
            }
            return
        }
        switch kind {
        case .pushToTalkPressed:
            do {
                activeCaptureID = try capture.beginCapture(
                    source: .screen, delivery: .focusedInput
                ) { [weak self] _ in
                    self?.activeCaptureID = nil
                }
                hasUnconfirmedPaste = false
            } catch {
                log("Device voice capture rejected: \(error)", .warning)
            }
        case .pushToTalkReleased:
            break // A rejected or already ended physical-control recording must not release another source's microphone.
        case .dismissSelected:
            // Cancellation is handled above. An idle click may stop a focused host session,
            // even when no text has just been pasted.
            if target == .unresolvedDetail && !hasUnconfirmedPaste { return }
            hasUnconfirmedPaste = false
            focusedInputHandler(kind)
        case .pressPrimary, .pressSecondary:
            guard target == .focusedInput || hasUnconfirmedPaste else { return }
            hasUnconfirmedPaste = false
            focusedInputHandler(kind)
        default:
            focusedInputHandler(kind)
        }
    }

    public func beginScreenOtherDictation(
        completion: @escaping @MainActor (VoiceSessionCompletion) -> Void
    ) throws(VoiceCaptureStartError) -> ScreenOtherStart {
        if let id = activeCaptureID {
            // A press only stops the old recording and does not confirm the new candidate.
            capture.repeatCapturePress(id: id)
            return .stoppedPrevious
        }
        let id = try capture.beginCapture(
            source: .screen, delivery: .screenOther
        ) { [weak self] result in
            self?.activeCaptureID = nil
            completion(result)
        }
        activeCaptureID = id
        hasUnconfirmedPaste = false
        return .started
    }

    public func reset() {
        hasUnconfirmedPaste = false
        if let id = activeCaptureID {            capture.interruptCapture(id: id)
        }
    }
}
