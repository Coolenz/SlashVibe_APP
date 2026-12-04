import Combine
import Foundation
import Testing
import SlashVibeApplication
import SlashVibeDomain
import SlashVibeInfrastructure

@Suite("StatusBarSnapshotObservation")
struct StatusBarTranscriptObservationTests {
    /// Non-status events (audio level, ASR text) publish no status snapshot: only the delivery loop returning to idle publishes one or more.
    @Test
    @MainActor
    func nonStateEventsDoNotPublishStateSnapshotUntilDelivery() async throws {
        let physicalControls = MockPhysicalControlEventSource()
        let audio = MockAudioInputSource()
        let starter = MockSpeechSessionStarter()
        let publisher = MockTranscriptPublisher()

        let coordinator = makeTestVoiceCoordinator(
            physicalControlSource: physicalControls,
            audioInputSource: audio,
            starter: starter,
            publisher: publisher,
            minimumRecordingDuration: .zero
        )

        coordinator.start()
        physicalControls.send(PhysicalControlEvent(source: .onScreenButton, kind: .pushToTalkPressed))

        try await eventually {
            coordinator.snapshot.state == .recording
        }

        var statePublishCount = 0
        let observation = coordinator.$snapshot
            .dropFirst()
            .sink { _ in
                statePublishCount += 1
            }

        let startedAt = Date()
        for index in 0..<3 {
            audio.emit(
                level: AudioLevelSample(
                    level: Double(index + 1) / 3.0,
                    peak: Double(index + 1) / 3.0,
                    capturedAt: startedAt.addingTimeInterval(Double(index) * 0.08)
                )
            )
            try await Task.sleep(for: .milliseconds(60))
        }

        try await eventually {
            coordinator.audioLevelWindow.count == 3
        }
        #expect(statePublishCount == 0)

        // ASR text events (final / polishDone) do not drive the state snapshot: no interim display
        starter.client.emit(.final(text: "hello world", secondPass: nil))
        try await Task.sleep(for: .milliseconds(50))
        #expect(statePublishCount == 0)

        // closed delivery after stop -> back to idle + result copy (a closed during recording only marks recognition interrupted)
        physicalControls.send(PhysicalControlEvent(source: .onScreenButton, kind: .pushToTalkReleased))
        try await eventually {
            coordinator.snapshot.state == .finalizing
        }
        starter.client.emit(.closed)
        try await eventually {
            coordinator.snapshot.state == .idle
        }
        observation.cancel()

        #expect(statePublishCount >= 1)
        #expect(coordinator.snapshot.userMessage != nil)
        #expect(coordinator.audioLevelWindow.count == 3)
        let published = await publisher.snapshot()
        #expect(published == ["hello world"])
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
