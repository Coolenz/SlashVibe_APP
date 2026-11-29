@preconcurrency import AVFoundation
import CoreAudio
import Foundation
import SlashVibeDomain
import Testing
@testable import SlashVibeInfrastructure

@Suite("AudioPCMProcessor")
struct AudioPCMProcessingTests {
    @Test
    func downmixAveragesMultiChannelFloatBufferToMono() throws {
        let format = try #require(
            AVAudioFormat(standardFormatWithSampleRate: 44_100, channels: 2)
        )
        let buffer = try #require(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 16))
        buffer.frameLength = 16

        guard let channelData = buffer.floatChannelData else {
            Issue.record("Expected float channel data")
            return
        }

        for frame in 0..<Int(buffer.frameLength) {
            channelData[0][frame] = 0.25
            channelData[1][frame] = 0.75
        }

        let monoBuffer = try #require(AudioPCMProcessor.downmixToMonoFloat32(buffer))
        #expect(monoBuffer.format.channelCount == 1)
        #expect(monoBuffer.frameLength == buffer.frameLength)

        guard let monoData = monoBuffer.floatChannelData?[0] else {
            Issue.record("Expected mono float channel data")
            return
        }

        for frame in 0..<Int(monoBuffer.frameLength) {
            #expect(abs(monoData[frame] - 0.5) < 0.0001)
        }

        // Mono degradation: equivalent copy, no resampling.
        let monoFormat = try #require(
            AVAudioFormat(
                commonFormat: .pcmFormatFloat32,
                sampleRate: 16_000,
                channels: 1,
                interleaved: false
            )
        )
        let monoSource = try #require(AVAudioPCMBuffer(pcmFormat: monoFormat, frameCapacity: 4))
        monoSource.frameLength = 4
        monoSource.floatChannelData?[0].initialize(repeating: 0.25, count: 4)

        let copy = try #require(AudioPCMProcessor.downmixToMonoFloat32(monoSource))
        #expect(copy.format.channelCount == 1)
        #expect(copy.frameLength == 4)
        #expect(copy.floatChannelData?[0][0] == 0.25)
    }
}

@Suite("SystemMicCaptureSource", .serialized)
struct SystemMicCaptureSourceTests {
    @Test
    func missingPreferredDeviceThrowsSelectedDeviceUnavailable() async {
        let source = SystemMicCaptureSource(
            preferredDeviceUIDProvider: { "missing-device-uid-\(UUID().uuidString)" }
        )

        await #expect(throws: AudioInputResolutionError.self) {
            _ = try await source.startCapture()
        }
    }

}

/// Input device binding of the capture engine.
@Suite("CaptureDeviceBinding")
struct CaptureDeviceBindingTests {
    /// Controllable IO unit: reports the current device and records every binding.
    private final class EngineProbe: @unchecked Sendable {
        private let lock = NSLock()
        private var current: AudioDeviceID
        private var binds: [AudioDeviceID] = []

        init(current: AudioDeviceID) {
            self.current = current
        }

        var binding: CaptureDeviceBinding {
            CaptureDeviceBinding(
                currentDeviceID: { _ in self.lock.withLock { self.current } },
                bind: { _, deviceID, _ in self.lock.withLock { self.binds.append(deviceID) } })
        }

        func move(to deviceID: AudioDeviceID) {
            lock.withLock { current = deviceID }
        }

        var bound: [AudioDeviceID] {
            lock.withLock { binds }
        }
    }

    @Test(.bug(id: "mac-audio-capture", "Capture source becomes the system default input after plugging or unplugging another microphone"))
    func bindsAgainAfterTheEngineMovedToAnotherDevice() throws {
        let probe = EngineProbe(current: 90)
        try probe.binding.align(audioUnit: nil, to: 90, uid: "device")

        // After the default input device changes, AVAudioEngine has already switched the IO unit to another device.
        probe.move(to: 146)
        try probe.binding.align(audioUnit: nil, to: 90, uid: "device")

        #expect(probe.bound == [90])
    }

    @Test
    func neverBindsWhileFollowingTheDefaultInput() throws {
        let probe = EngineProbe(current: 146)

        try probe.binding.align(audioUnit: nil, to: nil, uid: "default")

        #expect(probe.bound.isEmpty)
    }
}
