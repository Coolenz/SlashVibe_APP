import Foundation
import SlashVibeDeviceProtocols
import SlashVibeDomain

/// Dictation audio WAV recorder: one file per dictation session, PCM written directly, RIFF header back-filled on finish.
/// The PCM is identical to the bytes sent to ASR (s16le / mono / session sample rate).
public final class WAVDictationAudioRecorder: DictationAudioRecorder, @unchecked Sendable {
    private let directoryURL: URL
    private let fileManager: FileManager

    public init(
        directoryURL: URL = DictationRecordPaths.audioDirectoryURL(),
        fileManager: FileManager = .default
    ) {
        self.directoryURL = directoryURL
        self.fileManager = fileManager
    }

    public func startRecording(sampleRate: Int) -> any DictationAudioRecordingSession {
        let fileName = "dictation-\(UUID().uuidString).wav"
        return WAVDictationAudioRecordingSession(
            fileURL: directoryURL.appendingPathComponent(fileName, isDirectory: false),
            sampleRate: sampleRate,
            fileManager: fileManager
        )
    }
}

/// Single-session WAV writer. A serial queue serializes FileHandle access; append only does a non-blocking enqueue.
final class WAVDictationAudioRecordingSession: DictationAudioRecordingSession, @unchecked Sendable {
    private let fileURL: URL
    private let sampleRate: Int
    private let fileManager: FileManager
    private let queue = DispatchQueue(label: "com.slashvibe.dictation.audio-recording", qos: .userInitiated)
    // accessed inside the queue
    private var handle: FileHandle?
    private var dataByteCount: UInt32 = 0

    init(fileURL: URL, sampleRate: Int, fileManager: FileManager) {
        self.fileURL = fileURL
        self.sampleRate = sampleRate
        self.fileManager = fileManager
        self.handle = Self.prepareFile(at: fileURL, fileManager: fileManager)
    }

    func append(_ pcmData: Data) {
        guard !pcmData.isEmpty else { return }
        queue.async { [weak self] in
            guard let self, let handle = self.handle else { return }
            do {
                try handle.write(contentsOf: pcmData)
                self.dataByteCount = self.dataByteCount &+ UInt32(clamping: pcmData.count)
            } catch {
                // A write failure makes the file a reject: stop further writes, finish/discard handle cleanup, and do not throw upward
                self.closeAndRemoveFile()
            }
        }
    }

    func finish(retention: DictationAudioRetention) async -> DictationAudioFile? {
        await withCheckedContinuation { continuation in
            queue.async { [weak self] in
                guard let self, let handle = self.handle else {
                    continuation.resume(returning: nil)
                    return
                }
                var fileByteCount: Int?
                switch retention {
                case .full:
                    // No valid data (0 bytes) = clean up the reject
                    if self.dataByteCount > 0,
                       Self.writeWaveHeader(using: handle, dataByteCount: self.dataByteCount, sampleRate: self.sampleRate) {
                        fileByteCount = DictationAudioFile.wavHeaderByteCount + Int(self.dataByteCount)
                    }
                case .headerShellOnly:
                    // Keep only the header shell: zero the data length and truncate, and trim the already-captured PCM as well (replaying silence is meaningless)
                    if Self.writeWaveHeader(using: handle, dataByteCount: 0, sampleRate: self.sampleRate),
                       (try? handle.truncate(atOffset: UInt64(DictationAudioFile.wavHeaderByteCount))) != nil {
                        fileByteCount = DictationAudioFile.wavHeaderByteCount
                    }
                }
                let fileName = self.fileURL.lastPathComponent
                self.closeFile()
                if let fileByteCount {
                    continuation.resume(returning: DictationAudioFile(fileName: fileName, byteCount: fileByteCount))
                } else {
                    try? self.fileManager.removeItem(at: self.fileURL)
                    continuation.resume(returning: nil)
                }
            }
        }
    }

    func discard() async {
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            queue.async { [weak self] in
                guard let self else {
                    continuation.resume()
                    return
                }
                self.closeAndRemoveFile()
                continuation.resume()
            }
        }
    }

    // MARK: - Inside the queue / stateless file operations

    private func closeFile() {
        try? handle?.close()
        handle = nil
    }

    private func closeAndRemoveFile() {
        closeFile()
        try? fileManager.removeItem(at: fileURL)
        dataByteCount = 0
    }

    private static func prepareFile(at url: URL, fileManager: FileManager) -> FileHandle? {
        do {
            try fileManager.createDirectory(
                at: url.deletingLastPathComponent(),
                withIntermediateDirectories: true
            )
            fileManager.createFile(atPath: url.path, contents: Data())
            guard let handle = FileHandle(forWritingAtPath: url.path) else { return nil }
            // Placeholder header: the real length is back-filled on finish
            try handle.write(contentsOf: Data(repeating: 0, count: DictationAudioFile.wavHeaderByteCount))
            return handle
        } catch {
            return nil
        }
    }

    private static func writeWaveHeader(
        using handle: FileHandle,
        dataByteCount: UInt32,
        sampleRate: Int
    ) -> Bool {
        let channels: UInt16 = 1
        let bitsPerSample: UInt16 = 16
        let byteRate = UInt32(sampleRate) * UInt32(channels) * UInt32(bitsPerSample / 8)
        let blockAlign = channels * (bitsPerSample / 8)
        var header = Data()
        header.append("RIFF".data(using: .ascii)!)
        header.append(contentsOf: littleEndianBytes(of: 36 &+ dataByteCount))
        header.append("WAVE".data(using: .ascii)!)
        header.append("fmt ".data(using: .ascii)!)
        header.append(contentsOf: littleEndianBytes(of: UInt32(16)))
        header.append(contentsOf: littleEndianBytes(of: UInt16(1)))
        header.append(contentsOf: littleEndianBytes(of: channels))
        header.append(contentsOf: littleEndianBytes(of: UInt32(sampleRate)))
        header.append(contentsOf: littleEndianBytes(of: byteRate))
        header.append(contentsOf: littleEndianBytes(of: blockAlign))
        header.append(contentsOf: littleEndianBytes(of: bitsPerSample))
        header.append("data".data(using: .ascii)!)
        header.append(contentsOf: littleEndianBytes(of: dataByteCount))
        do {
            try handle.seek(toOffset: 0)
            try handle.write(contentsOf: header)
            return true
        } catch {
            return false
        }
    }

    private static func littleEndianBytes<T: FixedWidthInteger>(of value: T) -> [UInt8] {
        withUnsafeBytes(of: value.littleEndian) { Array($0) }
    }
}
