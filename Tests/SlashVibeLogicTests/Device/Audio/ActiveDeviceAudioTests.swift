import Foundation
import SlashVibeDomain
@testable import SlashVibeApplication
import Testing

/// The plugin's device microphone and speaker follow the device endpoint (ADR 0008 decision 11): for a real device they are its UAC microphone and
/// speaker, and for a simulated device they are the input and output devices the user selected. Who owns the endpoint is arbitrated by the device availability observer.
@MainActor
@Suite
struct ActiveDeviceAudioTests {
    @Test(.bug(id: "simulated-device-mic-silently-uses-mac-default-input",
               "When a simulated device takes over, the plugin's device microphone silently switches to the Mac default input, so speech to the selected device is not received"))
    func captureAndSpeakerFollowTheEndpointThatOwnsTheDevice() async throws {
        let physicalMicrophone = MockAudioInputSource()
        let physicalSpeaker = SpeakerSinkStub()
        let simulatedMicrophone = MockAudioInputSource()
        let simulatedSpeaker = SpeakerSinkStub()
        let audio = ActiveDeviceAudio(
            physicalMicrophone: physicalMicrophone,
            physicalSpeaker: physicalSpeaker,
            simulatedMicrophone: simulatedMicrophone,
            simulatedSpeaker: simulatedSpeaker)
        let arbitration = AsyncStream<DeviceServiceAvailabilityObserver.Endpoint?>.makeStream()
        audio.follow(arbitration.stream)

        // The real device is the endpoint: capture goes through its microphone, and PCM is handed to its speaker.
        arbitration.continuation.yield(.physicalDevice)
        try await Task.sleep(for: .milliseconds(50))
        _ = try await audio.startCapture()
        await audio.submitSpeakerPCM(Data([1]))
        await audio.stopCapture()
        #expect(physicalMicrophone.startCallCount == 1)
        #expect(physicalMicrophone.stopCallCount == 1)
        #expect(simulatedMicrophone.startCallCount == 0)
        #expect(physicalSpeaker.pcm == [Data([1])])
        #expect(simulatedSpeaker.pcm.isEmpty)

        // The simulated device is the endpoint: switch to its microphone and speaker, and the real device's two paths are no longer used.
        arbitration.continuation.yield(.simulator)
        try await Task.sleep(for: .milliseconds(50))
        _ = try await audio.startCapture()
        await audio.submitSpeakerPCM(Data([2]))
        await audio.stopCapture()
        await audio.stopSpeaker()
        #expect(simulatedMicrophone.startCallCount == 1)
        #expect(physicalMicrophone.startCallCount == 1)
        #expect(simulatedSpeaker.pcm == [Data([2])])
        #expect(physicalSpeaker.pcm == [Data([1])])
        #expect(physicalSpeaker.stopCount == 1)
        #expect(simulatedSpeaker.stopCount == 1)
    }

    @Test
    func anEndpointWithoutSocketsReportsTheMicrophoneUnavailableAndDropsPCM() async throws {
        // The simulated device has no input/output device selected: capture reports unavailable and does not fall back to the real device's microphone; PCM is dropped.
        let physicalMicrophone = MockAudioInputSource()
        let physicalSpeaker = SpeakerSinkStub()
        let audio = ActiveDeviceAudio(
            physicalMicrophone: physicalMicrophone, physicalSpeaker: physicalSpeaker)
        let arbitration = AsyncStream<DeviceServiceAvailabilityObserver.Endpoint?>.makeStream()
        audio.follow(arbitration.stream)
        arbitration.continuation.yield(.simulator)
        try await Task.sleep(for: .milliseconds(50))

        let hasMicrophone = await audio.hasMicrophone()
        #expect(!hasMicrophone)
        await #expect(throws: ActiveDeviceAudio.CaptureError.self) {
            _ = try await audio.startCapture()
        }
        await audio.submitSpeakerPCM(Data([1]))
        #expect(physicalMicrophone.startCallCount == 0)
        #expect(physicalSpeaker.pcm.isEmpty)
    }
}

/// Speaker stand-in that records received PCM and stop counts.
private final class SpeakerSinkStub: DevicePluginSpeakerSinkPort, @unchecked Sendable {
    private let lock = NSLock()
    private var storedPCM: [Data] = []
    private var storedStopCount = 0

    var pcm: [Data] { lock.withLock { storedPCM } }
    var stopCount: Int { lock.withLock { storedStopCount } }

    func submitSpeakerPCM(_ pcm: Data) async {
        lock.withLock { storedPCM.append(pcm) }
    }

    func stopSpeaker() async {
        lock.withLock { storedStopCount += 1 }
    }
}
