import AVFoundation
import Foundation
import Testing
@testable import SlashVibeInfrastructure

@Suite
@MainActor
struct AVDictationAudioPlayerV8Tests {

    @Test
    func naturalCompletionUnloadsStateAndNextToggleReplays() async throws {
        let fixture = try AudioFixture(duration: 0.15)
        defer { fixture.tearDown() }
        let player = AVDictationAudioPlayer()

        _ = player.togglePlayback(url: fixture.url)
        // Under full load (concurrent test shards) AVAudioPlayer's start latency can far exceed the audio duration,
        // so the unload on natural completion must be awaited by polling, and cannot use a fixed window based on the audio duration.
        for _ in 0..<500 {
            if player.playbackState() == nil { break }
            try await Task.sleep(for: .milliseconds(10))
        }

        #expect(player.playbackState() == nil)

        let replaying = try #require(player.togglePlayback(url: fixture.url))
        #expect(replaying.isPlaying)
    }

}

struct AudioFixture {
    let root: URL
    let url: URL

    init(duration: TimeInterval) throws {
        root = FileManager.default.temporaryDirectory
            .appendingPathComponent("dictation-audio-player-v8-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        url = root.appendingPathComponent("audio.wav")

        let sampleRate = 8_000.0
        let format = try #require(
            AVAudioFormat(
                commonFormat: .pcmFormatInt16,
                sampleRate: sampleRate,
                channels: 1,
                interleaved: true
            )
        )
        let frameCount = AVAudioFrameCount(sampleRate * duration)
        let buffer = try #require(
            AVAudioPCMBuffer(pcmFormat: format, frameCapacity: frameCount)
        )
        buffer.frameLength = frameCount
        if let samples = buffer.int16ChannelData?[0] {
            samples.initialize(repeating: 0, count: Int(frameCount))
        }
        let file = try AVAudioFile(
            forWriting: url,
            settings: format.settings,
            commonFormat: .pcmFormatInt16,
            interleaved: true
        )
        try file.write(from: buffer)
    }

    func tearDown() {
        try? FileManager.default.removeItem(at: root)
    }
}
