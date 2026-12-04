import Combine
import Foundation
import Testing
import SlashVibeApplication
import SlashVibeDomain
import SlashVibeInfrastructure

@Suite("VoiceSessionCoordinator", .serialized)
@MainActor
struct VoiceSessionCoordinatorTests {
    // MARK: - PTT main path

    @Test
    func pushToTalkPressReleaseDeliversTranscript() async throws {
        let physicalControls = MockPhysicalControlEventSource()
        let audio = MockAudioInputSource()
        let starter = MockSpeechSessionStarter()
        let publisher = MockTranscriptPublisher()
        let usageStats = TestUsageStatsStore()

        let coordinator = makeTestVoiceCoordinator(
            physicalControlSource: physicalControls,
            audioInputSource: audio,
            starter: starter,
            publisher: publisher,
            usageStats: usageStats,
            minimumRecordingDuration: .zero
        )
        coordinator.start()

        physicalControls.send(PhysicalControlEvent(source: .onScreenButton, kind: .pushToTalkPressed))
        try await eventually { coordinator.snapshot.state == .recording }

        physicalControls.send(PhysicalControlEvent(source: .onScreenButton, kind: .pushToTalkReleased))
        try await eventually { coordinator.snapshot.state == .finalizing }

        starter.client.emit(.final(text: "hello world", secondPass: nil))
        starter.client.emit(.closed)
        try await eventually { coordinator.snapshot.state == .idle }

        let published = await publisher.snapshot()
        #expect(published == ["hello world"])
        #expect(coordinator.snapshot.userMessage?.key == "voice.outcome.pasted")
        let stats = await usageStats.voiceSessions
        #expect(stats.count == 1)
        #expect(stats.first?.wordCount == 2)
    }

    @Test
    func repeatedPressWhileRecordingDoesNotStartSecondSession() async throws {
        let physicalControls = MockPhysicalControlEventSource()
        let starter = MockSpeechSessionStarter()
        let coordinator = makeTestVoiceCoordinator(
            physicalControlSource: physicalControls,
            audioInputSource: MockAudioInputSource(),
            starter: starter
        )
        coordinator.start()

        physicalControls.send(PhysicalControlEvent(source: .onScreenButton, kind: .pushToTalkPressed))
        try await eventually { coordinator.snapshot.state == .recording }

        // macOS source repeated press: debounce, do not open a new session
        physicalControls.send(PhysicalControlEvent(source: .onScreenButton, kind: .pushToTalkPressed))
        try await Task.sleep(for: .milliseconds(50))

        #expect(starter.startRequests.count == 1)
        #expect(coordinator.snapshot.state == .recording)
    }

    // MARK: - Cancel / undo

    @Test
    func dismissSelectedCancelsActiveSession() async throws {
        let physicalControls = MockPhysicalControlEventSource()
        let starter = MockSpeechSessionStarter()
        let publisher = MockTranscriptPublisher()
        let coordinator = makeTestVoiceCoordinator(
            physicalControlSource: physicalControls,
            audioInputSource: MockAudioInputSource(),
            starter: starter,
            publisher: publisher
        )
        coordinator.start()

        physicalControls.send(PhysicalControlEvent(source: .screen, kind: .pushToTalkPressed))
        try await eventually { coordinator.snapshot.state == .recording }

        physicalControls.send(PhysicalControlEvent(source: .screen, kind: .dismissSelected))
        try await eventually { coordinator.snapshot.state == .idle }

        let published = await publisher.snapshot()
        #expect(published.isEmpty)
    }

    // MARK: - Window switch / Return / interception

    @Test
    func switchBoardEventsTriggerWindowSwitching() async throws {
        let physicalControls = MockPhysicalControlEventSource()
        let windowSwitcher = MockWindowSwitcher()
        let coordinator = makeTestVoiceCoordinator(
            physicalControlSource: physicalControls,
            windowSwitcher: windowSwitcher
        )
        coordinator.start()

        physicalControls.send(PhysicalControlEvent(source: .keyboardRotaryTest, kind: .rotaryClockwise))
        physicalControls.send(PhysicalControlEvent(source: .keyboardRotaryTest, kind: .rotaryCounterClockwise))
        try await Task.sleep(for: .milliseconds(50))

        let directions = await windowSwitcher.snapshot()
        #expect(directions == [.next, .previous])
    }

    @Test
    func pressPrimaryTriggersReturnKeyHandler() async throws {
        let physicalControls = MockPhysicalControlEventSource()
        let returnCounter = MockReturnKeyPressCounter()
        let coordinator = makeTestVoiceCoordinator(
            physicalControlSource: physicalControls,
            returnKeyHandler: { returnCounter.press() }
        )
        coordinator.start()

        physicalControls.send(PhysicalControlEvent(source: .keyboardRotaryTest, kind: .pressPrimary))
        try await Task.sleep(for: .milliseconds(30))

        #expect(returnCounter.snapshot() == 1)
    }

    @Test
    func pressSecondaryFinalizesActiveScreenSession() async throws {
        let physicalControls = MockPhysicalControlEventSource()
        let starter = MockSpeechSessionStarter()
        let coordinator = makeTestVoiceCoordinator(
            physicalControlSource: physicalControls,
            starter: starter,
            minimumRecordingDuration: .zero
        )
        coordinator.start()

        physicalControls.send(PhysicalControlEvent(source: .screen, kind: .pushToTalkPressed))
        try await eventually { coordinator.snapshot.state == .recording }

        physicalControls.send(PhysicalControlEvent(source: .screen, kind: .pressSecondary))

        try await eventually { coordinator.snapshot.state == .finalizing }
        #expect(starter.client.finalizeCallCount == 1)
    }

    // MARK: - board tap/hold via coordinator

    // MARK: - Audio level

    // MARK: - Gate start/stop

    /// Regression: stop() cancelling the consumer task makes the underlying AsyncStream terminate permanently (guided trial dictation endVoicePreview →
    /// after formal activation the hotkey stops working, and after logout/login all physical-control events stop working). Start/stop may only touch the routing gate.
    @Test
    func restartAfterStopStillRoutesPhysicalControlEvents() async throws {
        let physicalControls = MockPhysicalControlEventSource()
        let returnCounter = MockReturnKeyPressCounter()
        let coordinator = makeTestVoiceCoordinator(
            physicalControlSource: physicalControls,
            returnKeyHandler: { returnCounter.press() }
        )
        coordinator.start()
        physicalControls.send(PhysicalControlEvent(source: .onScreenButton, kind: .pressPrimary))
        try await eventually { returnCounter.snapshot() == 1 }

        // Gate disabled: events are no longer routed
        coordinator.stop()
        physicalControls.send(PhysicalControlEvent(source: .onScreenButton, kind: .pressPrimary))
        try await Task.sleep(for: .milliseconds(50))
        #expect(returnCounter.snapshot() == 1)

        // Re-activated: events resume routing (when routing is not restored, all later events are lost)
        coordinator.start()
        physicalControls.send(PhysicalControlEvent(source: .onScreenButton, kind: .pressPrimary))
        try await eventually { returnCounter.snapshot() == 2 }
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
