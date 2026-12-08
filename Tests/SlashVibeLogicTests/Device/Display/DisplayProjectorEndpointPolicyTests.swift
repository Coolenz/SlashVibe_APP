import Foundation
@testable import SlashVibeApplication
import SlashVibeDomain
@testable import SlashVibeDeviceProtocols
import Testing

@Suite
struct DisplayProjectorEndpointPolicyTests {
    @Test
    func voiceActivityDoesNotChangeTheBoardPage() {
        let projected = DefaultDisplayProjector().project(
            sequence: 8,
            input: DisplayProjectionInput(
                preferredPage: .glance,
                endpointStatus: .ready,
                taskBoard: TaskBoardSnapshot(cards: [TaskCardSnapshot(
                    id: "task",
                    providerCode: .codexApp,
                    title: "Task",
                    boardState: .run,
                    progressText: "Working"
                )]),
                voiceState: .recording,
                audioLevelWindow: [],
            ),
            generatedAt: Date(timeIntervalSince1970: 1)
        )

        #expect(projected.snapshot.mode == .multiTaskBoard)
        #expect(projected.displayState.page.active == .glance)
        #expect(projected.displayState.audio.isPushToTalkActive)
    }

    @Test
    func voiceLifecycleUsesExistingScreenPresentationPhases() {
        let cases: [(DisplayVoiceActivity, String, Bool)] = [
            (.idle, "idle", false),
            (.preparing, "listening", true),
            (.connecting, "listening", true),
            (.recording, "recording", true),
            (.finalizing, "finalizing", true),
            (.failed, "failed", false),
        ]

        for (voiceState, expectedState, expectedPushToTalk) in cases {
            let projected = DefaultDisplayProjector().project(
                sequence: 9,
                input: DisplayProjectionInput(
                    preferredPage: .glance,
                    endpointStatus: .ready,
                    voiceState: voiceState,
                    audioLevelWindow: []
                ),
                generatedAt: Date(timeIntervalSince1970: 1)
            )

            #expect(projected.snapshot.waveform?.recordingState == expectedState)
            #expect(projected.displayState.audio.isPushToTalkActive == expectedPushToTalk)
        }
    }

    @Test
    func endpointStatusProducesConsistentBusinessConnectionState() {
        let cases: [(DeviceEndpointStatus, ScreenConnectionPhase, Bool, Bool)] = [
            (.ready, .ready, true, false),
            (.degraded, .degraded, false, true),
            (.failed, .failed, false, true),
            (.disconnected, .disconnected, false, false),
        ]

        for (status, expectedPhase, expectedHostConnected, expectsLinkFault) in cases {
            let output = DefaultDisplayProjector().project(
                sequence: 1,
                input: projectionInput(endpointStatus: status),
                generatedAt: Date(timeIntervalSince1970: 1)
            )

            #expect(output.displayState.connection.phase == expectedPhase)
            #expect(output.displayState.connection.hostConnected == expectedHostConnected)
            #expect(
                (output.displayState.fault?.title == "Display link degraded")
                    == expectsLinkFault
            )
        }
    }

    private func projectionInput(endpointStatus: DeviceEndpointStatus) -> DisplayProjectionInput {
        DisplayProjectionInput(
            endpointStatus: endpointStatus,
            voiceState: .idle,
            audioLevelWindow: []
        )
    }
}
