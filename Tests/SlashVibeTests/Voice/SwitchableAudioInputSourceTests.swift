import Foundation
import SlashVibeApplication
import SlashVibeDeviceProtocols
import Testing
@testable import SlashVibeApp
@testable import SlashVibeInfrastructure
import SlashVibeDomain

@Suite("SwitchableAudioInputSource")
struct SwitchableAudioInputSourceTests {
    @Test
    func preferredDeviceRouteUsesUACWhenAvailable() async throws {
        let system = MockAudioInputSource()
        let uac = MockAudioInputSource()
        let source = makeSource(system: system, uac: uac, prefersUAC: true, uacAvailable: true)

        _ = try await source.startCapture()

        #expect(uac.startCallCount == 1)
        #expect(system.startCallCount == 0)
    }

    @Test
    func preferredDeviceRouteFallsBackToSystemWhenUACUnavailable() async throws {
        let system = MockAudioInputSource()
        let uac = MockAudioInputSource()
        let source = makeSource(system: system, uac: uac, prefersUAC: true, uacAvailable: false)

        _ = try await source.startCapture()

        #expect(uac.startCallCount == 0)
        #expect(system.startCallCount == 1)
    }

    @Test
    func deniedPermissionBlocksForcedUACRouteBeforeCaptureStarts() async {
        let system = MockAudioInputSource()
        system.permissionStatus = .denied
        let uac = MockAudioInputSource()
        let source = SwitchableAudioInputSource(
            systemAudioInputSource: system,
            uacAudioInputSource: uac
        )
        await source.prepare(for: .screen)

        do {
            _ = try await source.startCapture()
            Issue.record("Expected privacy denial to stop forced UAC routing")
        } catch {
            #expect(uac.startCallCount == 0)
            #expect(system.startCallCount == 0)
        }
    }

    @Test
    func failedUACStartFallsBackToSystem() async throws {
        let system = MockAudioInputSource()
        let uac = MockAudioInputSource()
        uac.startError = TestAudioInputError.startFailed
        let source = makeSource(system: system, uac: uac, prefersUAC: true, uacAvailable: true)

        _ = try await source.startCapture()

        #expect(uac.startCallCount == 1)
        #expect(uac.stopCallCount == 1)
        #expect(system.startCallCount == 1)
        #expect(source.consumeAudioRouteFallbackNotice())
        // Capture that falls back to the system microphone does not count as running on the device microphone, and the device does not play the prompt tone.
        #expect(!(await source.isCapturingFromDeviceMicrophone()))
    }

    @Test
    func deniedUACPermissionNeverFallsBackToSystem() async {
        let system = MockAudioInputSource()
        let uac = MockAudioInputSource()
        uac.permissionStatus = .denied
        uac.startError = TestAudioInputError.startFailed
        let source = makeSource(system: system, uac: uac, prefersUAC: true, uacAvailable: true)

        do {
            _ = try await source.startCapture()
            Issue.record("Expected denied UAC start to fail")
        } catch {
            #expect(uac.startCallCount == 0)
            #expect(system.startCallCount == 0)
        }
    }

    @Test
    func screenPhysicalControlSourceUsesUACRoute() async throws {
        let system = MockAudioInputSource()
        let uac = MockAudioInputSource()
        let source = SwitchableAudioInputSource(
            systemAudioInputSource: system,
            uacAudioInputSource: uac
        )
        await source.prepare(for: .screen)

        _ = try await source.startCapture()

        #expect(uac.startCallCount == 1)
        #expect(system.startCallCount == 0)
        #expect(await source.isCapturingFromDeviceMicrophone())
    }

    /// "Mac microphone only" is the one policy that overrides the device the user is holding
    /// (docs/adr/0013-dictation-microphone-policy.md "Decision"): a key on the device then captures from the Mac microphone.
    @Test
    func screenKeyUsesTheMacMicrophoneUnderTheMacOnlyPolicy() async throws {
        let system = MockAudioInputSource()
        let uac = MockAudioInputSource()
        let source = SwitchableAudioInputSource(
            systemAudioInputSource: system,
            uacAudioInputSource: uac,
            forcesDeviceMicrophoneForScreenKeyProvider: { false }
        )
        await source.prepare(for: .screen)

        _ = try await source.startCapture()

        #expect(uac.startCallCount == 0)
        #expect(system.startCallCount == 1)
        #expect(!(await source.isCapturingFromDeviceMicrophone()))
    }

    /// The Screen voice key reads the current endpoint's device microphone (ADR 0008 decision 11): when the simulated device takes over it reads its selected
    /// input device, and does not look for the real device's UAC microphone.
    @Test(.bug(id: "screen-voice-key-cannot-dictate-on-simulated-device",
               "Without hardware the Screen voice key is forced to read the UAC microphone, capture cannot start, and the simulated device voice key is unusable"))
    func screenPhysicalControlSourceReadsTheActiveEndpointsMicrophone() async throws {
        let system = MockAudioInputSource()
        let physicalMicrophone = MockAudioInputSource()
        let simulatedMicrophone = MockAudioInputSource()
        let deviceMicrophone = ActiveDeviceAudio(
            physicalMicrophone: physicalMicrophone,
            physicalSpeaker: nil,
            simulatedMicrophone: simulatedMicrophone)
        let arbitration = AsyncStream<DeviceServiceAvailabilityObserver.Endpoint?>.makeStream()
        deviceMicrophone.follow(arbitration.stream)
        arbitration.continuation.yield(.simulator)
        try await Task.sleep(for: .milliseconds(50))
        let source = SwitchableAudioInputSource(
            systemAudioInputSource: system,
            uacAudioInputSource: deviceMicrophone
        )

        await source.prepare(for: .screen)
        _ = try await source.startCapture()

        #expect(simulatedMicrophone.startCallCount == 1)
        #expect(physicalMicrophone.startCallCount == 0)
        #expect(system.startCallCount == 0)
    }

    /// What the Screen voice key selects is the device's built-in microphone: if start fails it fails, and no other microphone is substituted.
    @Test
    func forcedUACRouteFailureIsTerminal() async {
        let system = MockAudioInputSource()
        let uac = MockAudioInputSource()
        uac.startError = TestAudioInputError.startFailed
        let source = SwitchableAudioInputSource(
            systemAudioInputSource: system,
            uacAudioInputSource: uac
        )
        await source.prepare(for: .screen)

        do {
            _ = try await source.startCapture()
            Issue.record("Expected forced UAC route failure to fail the capture")
        } catch {
            #expect(uac.startCallCount == 1)
            #expect(system.startCallCount == 0)
            #expect(!source.consumeAudioRouteFallbackNotice())
        }
    }

    @Test
    func concurrentStartsSerializeStopBeforeRestart() async throws {
        let system = TransitionTrackingAudioInputSource()
        let source = SwitchableAudioInputSource(systemAudioInputSource: system)

        let first = Task { try await source.startCapture() }
        try await Task.sleep(for: .milliseconds(5))
        let second = Task { try await source.startCapture() }
        _ = try await first.value
        _ = try await second.value

        #expect(system.startCallCount == 2)
        #expect(system.stopCallCount == 1)
        #expect(system.maximumConcurrentOperations == 1)
        await source.stopCapture()
    }

    private func makeSource(
        system: MockAudioInputSource,
        uac: MockAudioInputSource,
        prefersUAC: Bool,
        uacAvailable: Bool
    ) -> SwitchableAudioInputSource {
        SwitchableAudioInputSource(
            systemAudioInputSource: system,
            uacAudioInputSource: uac,
            prefersUACProvider: { prefersUAC },
            isUACAvailableProvider: { uacAvailable }
        )
    }
}

private final class TransitionTrackingAudioInputSource: AudioInputSource, @unchecked Sendable {
    let audioLevels = AsyncStream<AudioLevelSample> { $0.finish() }
    private let lock = NSLock()
    private var activeOperations = 0
    private var maximumOperations = 0
    private var starts = 0
    private var stops = 0

    var startCallCount: Int { lock.withLock { starts } }
    var stopCallCount: Int { lock.withLock { stops } }
    var maximumConcurrentOperations: Int { lock.withLock { maximumOperations } }

    func currentRecordPermissionStatus() -> AudioInputPermissionStatus { .granted }
    func requestRecordPermission() async -> AudioInputPermissionStatus { .granted }

    func startCapture() async throws -> AsyncThrowingStream<AudioChunk, Error> {
        beginOperation { starts += 1 }
        try await Task.sleep(for: .milliseconds(30))
        endOperation()
        return AsyncThrowingStream { _ in }
    }

    func stopCapture() async {
        beginOperation { stops += 1 }
        try? await Task.sleep(for: .milliseconds(10))
        endOperation()
    }

    private func beginOperation(_ update: () -> Void) {
        lock.withLock {
            update()
            activeOperations += 1
            maximumOperations = max(maximumOperations, activeOperations)
        }
    }

    private func endOperation() {
        lock.withLock { activeOperations -= 1 }
    }
}

private enum TestAudioInputError: Error {
    case startFailed
}
