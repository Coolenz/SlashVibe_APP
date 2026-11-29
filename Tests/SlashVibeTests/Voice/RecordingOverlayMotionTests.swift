import Foundation
import Testing
import SlashVibeDomain
@testable import SlashVibeApp

@Suite("RecordingOverlayMotion")
struct RecordingOverlayMotionTests {
    @Test @MainActor func outcomesSelectCompletionWithoutHidingPolishFailure() {
        for key in ["voice.outcome.pasted", "voice.outcome.pastedPolishFailed"] {
            #expect(VoiceCapsulePresentation.mode(state: .idle, message: UserFacingMessage(key: key)) == .delivered)
        }
        for key in ["voice.error.internal"] {
            #expect(VoiceCapsulePresentation.mode(state: .idle, message: UserFacingMessage(key: key)) == .notice)
        }
        for key in ["voice.outcome.copied", "voice.outcome.copiedPolishFailed"] {
            #expect(VoiceCapsulePresentation.mode(state: .idle, message: UserFacingMessage(key: key)) == .clipboard)
        }
        #expect(VoiceCapsulePresentation.mode(state: .idle, message: UserFacingMessage(key: "voice.error.clipboardWriteFailed")) == .notice)
        #expect(VoiceCapsulePresentation.mode(state: .finalizing, message: nil) == .processing)
    }

    /// A new capture starts while the completion hint is pending: the pending dismissal is cleared and no longer delays fading.
    @Test @MainActor func startingNewCaptureClearsCompletionDismissal() {
        let model = VoiceCapsulePresentation(), start = Date(timeIntervalSince1970: 100)
        model.update(mode: .processing, samples: [], reduceMotion: false, now: start)
        let completion = start.addingTimeInterval(2)
        model.update(mode: .clipboard, samples: [], reduceMotion: false, now: completion)
        model.update(mode: .capture, samples: [], reduceMotion: false, now: completion.addingTimeInterval(1))
        #expect(model.snapshot.collapseStartedAt == nil)
        #expect(model.successDismissalDelay(now: completion) == 0)
    }

    @Test @MainActor func terminalEmptyProjectionIsADismissalWithoutNoticeContent() {
        #expect(VoiceCapsulePresentation.isDismissal(state: .idle, message: nil))
        #expect(!VoiceCapsulePresentation.isDismissal(state: .idle, message: UserFacingMessage(key: "voice.outcome.pasted")))
        #expect(!VoiceCapsulePresentation.isDismissal(state: .failed, message: UserFacingMessage(key: "voice.error.networkUnavailable")))
        #expect(VoiceCapsulePresentation.notice(state: .idle, message: nil) == .hidden)
        #expect(VoiceCapsulePresentation.notice(state: .recording, message: UserFacingMessage(key: "voice.hint.audioIdle")) == .hidden)
        #expect(VoiceCapsulePresentation.notice(state: .idle, message: UserFacingMessage(key: "voice.outcome.pasted")) == .hidden)
        #expect(VoiceCapsulePresentation.notice(state: .failed, message: nil) == .failure(nil))
        #expect(
            VoiceCapsulePresentation.notice(state: .failed, message: UserFacingMessage(key: "voice.error.networkUnavailable"))
                == .failure(UserFacingMessage(key: "voice.error.networkUnavailable"))
        )
    }

}
