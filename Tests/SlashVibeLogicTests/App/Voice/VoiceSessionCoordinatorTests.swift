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
        let hardware = MockHardwareEventSource()
        let audio = MockAudioInputSource()
        let starter = MockSpeechSessionStarter()
        let publisher = MockTranscriptPublisher()
        let usageStats = TestUsageStatsStore()

        let coordinator = makeTestVoiceCoordinator(
            hardwareSource: hardware,
            audioInputSource: audio,
            starter: starter,
            publisher: publisher,
            usageStats: usageStats,
            minimumRecordingDuration: .zero
        )
        coordinator.start()

        hardware.send(HardwareEvent(source: .onScreenButton, kind: .pushToTalkPressed))
        try await eventually { coordinator.snapshot.state == .recording }

        hardware.send(HardwareEvent(source: .onScreenButton, kind: .pushToTalkReleased))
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
        let hardware = MockHardwareEventSource()
        let starter = MockSpeechSessionStarter()
        let coordinator = makeTestVoiceCoordinator(
            hardwareSource: hardware,
            audioInputSource: MockAudioInputSource(),
            starter: starter
        )
        coordinator.start()

        hardware.send(HardwareEvent(source: .onScreenButton, kind: .pushToTalkPressed))
        try await eventually { coordinator.snapshot.state == .recording }

        // macOS source repeated press: debounce, do not open a new session
        hardware.send(HardwareEvent(source: .onScreenButton, kind: .pushToTalkPressed))
        try await Task.sleep(for: .milliseconds(50))

        #expect(starter.startRequests.count == 1)
        #expect(coordinator.snapshot.state == .recording)
    }

    // MARK: - Cancel / undo

    @Test
    func dismissSelectedCancelsActiveSession() async throws {
        let hardware = MockHardwareEventSource()
        let starter = MockSpeechSessionStarter()
        let publisher = MockTranscriptPublisher()
        let coordinator = makeTestVoiceCoordinator(
            hardwareSource: hardware,
            audioInputSource: MockAudioInputSource(),
            starter: starter,
            publisher: publisher
        )
        coordinator.start()

        hardware.send(HardwareEvent(source: .screen, kind: .pushToTalkPressed))
        try await eventually { coordinator.snapshot.state == .recording }

        hardware.send(HardwareEvent(source: .screen, kind: .dismissSelected))
        try await eventually { coordinator.snapshot.state == .idle }

        let published = await publisher.snapshot()
        #expect(published.isEmpty)
    }

    // MARK: - Window switch / Return / interception

    @Test
    func switchBoardEventsTriggerWindowSwitching() async throws {
        let hardware = MockHardwareEventSource()
        let windowSwitcher = MockWindowSwitcher()
        let coordinator = makeTestVoiceCoordinator(
            hardwareSource: hardware,
            windowSwitcher: windowSwitcher
        )
        coordinator.start()

        hardware.send(HardwareEvent(source: .keyboardRotaryTest, kind: .rotaryClockwise))
        hardware.send(HardwareEvent(source: .keyboardRotaryTest, kind: .rotaryCounterClockwise))
        try await Task.sleep(for: .milliseconds(50))

        let directions = await windowSwitcher.snapshot()
        #expect(directions == [.next, .previous])
    }

    @Test
    func pressPrimaryTriggersReturnKeyHandler() async throws {
        let hardware = MockHardwareEventSource()
        let returnCounter = MockReturnKeyPressCounter()
        let coordinator = makeTestVoiceCoordinator(
            hardwareSource: hardware,
            returnKeyHandler: { returnCounter.press() }
        )
        coordinator.start()

        hardware.send(HardwareEvent(source: .keyboardRotaryTest, kind: .pressPrimary))
        try await Task.sleep(for: .milliseconds(30))

        #expect(returnCounter.snapshot() == 1)
    }

    @Test
    func pressSecondaryFinalizesActiveScreenSession() async throws {
        let hardware = MockHardwareEventSource()
        let starter = MockSpeechSessionStarter()
        let coordinator = makeTestVoiceCoordinator(
            hardwareSource: hardware,
            starter: starter,
            minimumRecordingDuration: .zero
        )
        coordinator.start()

        hardware.send(HardwareEvent(source: .screen, kind: .pushToTalkPressed))
        try await eventually { coordinator.snapshot.state == .recording }

        hardware.send(HardwareEvent(source: .screen, kind: .pressSecondary))

        try await eventually { coordinator.snapshot.state == .finalizing }
        #expect(starter.client.finalizeCallCount == 1)
    }

    // MARK: - board tap/hold via coordinator

    // MARK: - Audio level

    // MARK: - Gate start/stop

    /// Regression: stop() cancelling the consumer task makes the underlying AsyncStream terminate permanently (guided trial dictation endVoicePreview →
    /// after formal activation the hotkey stops working, and after logout/login all hardware events stop working). Start/stop may only touch the routing gate.
    @Test
    func restartAfterStopStillRoutesHardwareEvents() async throws {
        let hardware = MockHardwareEventSource()
        let returnCounter = MockReturnKeyPressCounter()
        let coordinator = makeTestVoiceCoordinator(
            hardwareSource: hardware,
            returnKeyHandler: { returnCounter.press() }
        )
        coordinator.start()
        hardware.send(HardwareEvent(source: .onScreenButton, kind: .pressPrimary))
        try await eventually { returnCounter.snapshot() == 1 }

        // Gate disabled: events are no longer routed
        coordinator.stop()
        hardware.send(HardwareEvent(source: .onScreenButton, kind: .pressPrimary))
        try await Task.sleep(for: .milliseconds(50))
        #expect(returnCounter.snapshot() == 1)

        // Re-activated: events resume routing (when routing is not restored, all later events are lost)
        coordinator.start()
        hardware.send(HardwareEvent(source: .onScreenButton, kind: .pressPrimary))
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
