import Testing
import SlashVibeApplication
import SlashVibeDeviceProtocols
@testable import SlashVibeApp

@Suite("OnboardingFlowGate")
struct OnboardingFlowGateTests {
    typealias Step = DeviceTutorialCoordinator.Step

    @Test func onlyPreparationShowsPermissionPage() {
        for step in Step.allCases {
            #expect(OnboardingFlowGate.showsPermissions(step: step) == (step == .preparation))
        }
    }

    @Test func nextStaysAvailableWithoutPermissionsOrDevice() {
        for step in Step.allCases where step != .complete {
            #expect(OnboardingFlowGate.canGoForward(step: step, isPreview: false))
        }
        #expect(!OnboardingFlowGate.canGoForward(step: .complete, isPreview: false))
    }

    @Test func lostDeviceAsksToReconnectBeforePermissions() {
        #expect(OnboardingFlowGate.notice(step: .scroll, isPreview: false,
            deviceReady: false, missingPermissions: true) == .reconnect)
        #expect(OnboardingFlowGate.notice(step: .voice, isPreview: false,
            deviceReady: true, missingPermissions: true) == .missingPermissions)
        #expect(OnboardingFlowGate.notice(step: .voice, isPreview: false,
            deviceReady: true, missingPermissions: false) == .none)
        for step in [Step.preparation, .complete] {
            #expect(OnboardingFlowGate.notice(step: step, isPreview: false,
                deviceReady: false, missingPermissions: true) == .none)
        }
        #expect(OnboardingFlowGate.notice(step: .voice, isPreview: true,
            deviceReady: false, missingPermissions: true) == .none)
    }

    @Test(.bug(id: "first-run-onboarding-waits-for-battery-on-simulated-device",
               "On first run with only a simulated device, the connection confirmation keeps waiting for the battery and onboarding cannot proceed"))
    func connectionConfirmedAcceptsALoopbackEndpointWithoutAPowerReading() {
        func confirmed(_ phase: ScreenConnectionPhase, loopback: Bool, verified: Bool) -> Bool {
            OnboardingFlowGate.connectionConfirmed(
                state: ScreenConnectionState(
                    phase: phase,
                    deviceInfo: ScreenDeviceInfo(
                        deviceID: "any", firmwareVersion: "any", transportKind: loopback ? .loopback : .cdc)),
                hasVerifiedDeviceCommunication: verified)
        }
        // The simulated device is inside the host process and has no battery to read: confirmed as soon as the endpoint is ready.
        #expect(confirmed(.ready, loopback: true, verified: false))
        #expect(!confirmed(.connecting, loopback: true, verified: false))
        // A real device still counts as communication verified only after the battery level is read.
        #expect(!confirmed(.ready, loopback: false, verified: false))
        #expect(confirmed(.ready, loopback: false, verified: true))
    }

    @Test func onlyVoiceWaitsForMicrophoneAndNoLessonWaitsForAccessibility() {
        func ready(_ step: Step, device: Bool = true, mic: Bool = true) -> Bool {
            OnboardingFlowGate.practiceReady(step: step, deviceReady: device, microphone: mic)
        }
        #expect(!ready(.scroll, device: false))
        #expect(ready(.scroll, mic: false))
        #expect(ready(.request, mic: false))
        #expect(!ready(.voice, mic: false))
        #expect(ready(.voice))
    }
}
