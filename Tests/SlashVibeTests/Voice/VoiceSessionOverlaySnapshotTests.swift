import Combine
import Foundation
import Testing
import SlashVibeApplication
import SlashVibeDomain
import SlashVibeInfrastructure
@testable import SlashVibeApp

@Suite("VoiceSessionSnapshot")
struct VoiceSessionOverlaySnapshotTests {
    @Test
    @MainActor
    func cancelCapturePublishesSingleStateSnapshot() async throws {
        let physicalControls = MockPhysicalControlEventSource()
        let audio = MockAudioInputSource()
        let starter = MockSpeechSessionStarter()
        let publisher = MockTranscriptPublisher()

        let coordinator = makeTestVoiceCoordinator(
            physicalControlSource: physicalControls,
            audioInputSource: audio,
            starter: starter,
            publisher: publisher
        )

        coordinator.start()
        physicalControls.send(PhysicalControlEvent(source: .onScreenButton, kind: .pushToTalkPressed))

        try await eventually {
            coordinator.snapshot.state == .recording
        }

        var publishCount = 0
        let observation = coordinator.$snapshot
            .dropFirst()
            .sink {
                _ = $0
                publishCount += 1
            }

        coordinator.cancelCaptureFromOverlay()

        try await eventually {
            coordinator.snapshot.state == .idle
        }
        observation.cancel()

        #expect(publishCount == 1)
    }

}

/// Login is no longer a prerequisite for dictation (docs/modules/Auth/browser-sign-in.md "What works without signing in"):
/// the recording entry only looks at whether onboarding is complete.
@Suite("RecordingServiceSignInIndependence")
@MainActor
struct RecordingStoreSignInIndependenceTests {
    @Test(arguments: [true, false])
    func recordingActionAvailabilityFollowsOnboarding(isOnboardingCompleted: Bool) {
        let coordinator = makeTestVoiceCoordinator(
            physicalControlSource: MockPhysicalControlEventSource(),
            audioInputSource: MockAudioInputSource(),
            starter: MockSpeechSessionStarter(),
            publisher: MockTranscriptPublisher()
        )
        let service = RecordingStore(
            coordinator: coordinator,
            pushToTalkSource: OnScreenPushToTalkSource(),
            isOnboardingCompleted: { isOnboardingCompleted }
        )
        #expect(service.isActionDisabled == !isOnboardingCompleted)
    }
}

@MainActor
private func eventually(
    timeout: TimeInterval = 2,
    pollInterval: TimeInterval = 0.01,
    condition: @escaping () -> Bool
) async throws {
    let deadline = Date().addingTimeInterval(timeout)
    while Date() < deadline {
        if condition() {
            return
        }
        try await Task.sleep(for: .seconds(pollInterval))
    }
    Issue.record("Condition not met before timeout")
}
