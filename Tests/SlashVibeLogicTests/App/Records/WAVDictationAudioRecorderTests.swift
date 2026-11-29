import Foundation
import SlashVibeDeviceProtocols
import Testing
@testable import SlashVibeInfrastructure
import SlashVibeDomain

@Suite("WAVDictationAudioRecorder")
struct WAVDictationAudioRecorderTests {
    struct RetentionRow: Sendable {
        let retention: DictationAudioRetention
        let expectsPlaceholder: Bool
    }

    @Test
    func finishWritesValidWAVFile() async throws {
        let fixture = makeFixture()
        defer { fixture.tearDown() }

        let recorder = WAVDictationAudioRecorder(directoryURL: fixture.directory)
        let session = recorder.startRecording(sampleRate: 16_000)
        let pcm = Data((0..<3_200).map { UInt8(truncatingIfNeeded: $0 &* 7) })
        session.append(pcm)

        let file = await session.finish(retention: .full)
        #expect(file != nil)
        #expect(file?.byteCount == 44 + pcm.count)

        let url = fixture.directory.appendingPathComponent(file!.fileName, isDirectory: false)
        let data = try Data(contentsOf: url)
        #expect(data.count == 44 + pcm.count)

        // RIFF header fields
        #expect(String(data: data.subdata(in: 0..<4), encoding: .ascii) == "RIFF")
        #expect(String(data: data.subdata(in: 8..<12), encoding: .ascii) == "WAVE")
        #expect(data.readLittleEndianUInt32(at: 4) == UInt32(36 + pcm.count))
        #expect(data.readLittleEndianUInt32(at: 40) == UInt32(pcm.count))
        // fmt: PCM(1) / mono / 16000Hz / 16bit
        #expect(data.readLittleEndianUInt16(at: 20) == 1)
        #expect(data.readLittleEndianUInt16(at: 22) == 1)
        #expect(data.readLittleEndianUInt32(at: 24) == 16_000)
        #expect(data.readLittleEndianUInt16(at: 34) == 16)
        #expect(data.subdata(in: 44..<data.count) == pcm)
    }

    /// Retention policy matrix when there is no capture data: full deletes the empty file and returns nil;
    /// headerShellOnly keeps the 44-byte header shell as evidence that "the recording is empty".
    @Test(arguments: [
        RetentionRow(retention: .full, expectsPlaceholder: false),
        RetentionRow(retention: .headerShellOnly, expectsPlaceholder: true),
    ])
    func finishWithoutDataFollowsRetention(_ row: RetentionRow) async throws {
        let fixture = makeFixture()
        defer { fixture.tearDown() }

        let recorder = WAVDictationAudioRecorder(directoryURL: fixture.directory)
        let session = recorder.startRecording(sampleRate: 16_000)
        let file = await session.finish(retention: row.retention)

        let entries = try FileManager.default.contentsOfDirectory(at: fixture.directory, includingPropertiesForKeys: nil)
        if row.expectsPlaceholder {
            #expect(file != nil)
            #expect(file?.byteCount == 44)
            let url = fixture.directory.appendingPathComponent(try #require(file?.fileName), isDirectory: false)
            let data = try Data(contentsOf: url)
            #expect(data.count == 44)
            #expect(String(data: data.subdata(in: 0..<4), encoding: .ascii) == "RIFF")
            #expect(data.readLittleEndianUInt32(at: 40) == 0)
        } else {
            #expect(file == nil)
            #expect(entries.isEmpty)
        }
    }

    @Test
    func concurrentSessionsWriteIndependentFiles() async throws {
        let fixture = makeFixture()
        defer { fixture.tearDown() }

        let recorder = WAVDictationAudioRecorder(directoryURL: fixture.directory)
        let first = recorder.startRecording(sampleRate: 16_000)
        let second = recorder.startRecording(sampleRate: 16_000)
        first.append(Data(repeating: 0x11, count: 320))
        second.append(Data(repeating: 0x22, count: 640))

        let firstFile = await first.finish(retention: .full)
        let secondFile = await second.finish(retention: .full)
        #expect(firstFile?.fileName != secondFile?.fileName)

        let firstData = try Data(contentsOf: fixture.directory.appendingPathComponent(firstFile!.fileName))
        let secondData = try Data(contentsOf: fixture.directory.appendingPathComponent(secondFile!.fileName))
        #expect(firstData.count == 44 + 320)
        #expect(secondData.count == 44 + 640)
        #expect(firstData.readLittleEndianUInt32(at: 40) == 320)
        #expect(secondData.readLittleEndianUInt32(at: 40) == 640)
    }

}

// MARK: - Fixture

private struct RecorderFixture {
    let root: URL
    let directory: URL

    func tearDown() {
        try? FileManager.default.removeItem(at: root)
    }
}

private func makeFixture() -> RecorderFixture {
    let root = FileManager.default.temporaryDirectory
        .appendingPathComponent("dictation-audio-\(UUID().uuidString)", isDirectory: true)
    return RecorderFixture(root: root, directory: root.appendingPathComponent("audio", isDirectory: true))
}

private extension Data {
    func readLittleEndianUInt32(at offset: Int) -> UInt32 {
        let bytes = [self[startIndex + offset], self[startIndex + offset + 1], self[startIndex + offset + 2], self[startIndex + offset + 3]]
        return UInt32(bytes[0]) | (UInt32(bytes[1]) << 8) | (UInt32(bytes[2]) << 16) | (UInt32(bytes[3]) << 24)
    }

    func readLittleEndianUInt16(at offset: Int) -> UInt16 {
        let bytes = [self[startIndex + offset], self[startIndex + offset + 1]]
        return UInt16(bytes[0]) | (UInt16(bytes[1]) << 8)
    }
}
