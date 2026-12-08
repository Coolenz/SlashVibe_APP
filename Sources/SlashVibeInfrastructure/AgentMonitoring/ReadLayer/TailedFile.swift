import Foundation
import SlashVibeDeviceProtocols

/// One line of incremental text + its line-start byte offset (recounted by replay offset after a truncation re-read).
/// The offset is used only inside the tail pool for subscriber gating and does not enter the `FileLineIncrement` public layer.
public struct TailedLine: Sendable, Equatable {
    public let text: String
    public let startOffset: UInt64

    public init(text: String, startOffset: UInt64) {
        self.text = text
        self.startOffset = startOffset
    }
}

/// TailedFile — shared pure-technical file reading (persisted integration).
///
/// It knows only: the file path, which offset to read from, buffering incomplete lines, and whether to drop the first-line fragment. It does not know what the line content
/// is, the provider, the session, or when to start from a non-zero offset. Agent updates do not affect this component.
/// When the file is truncated (fileSize < offset) it automatically resets to 0 and re-reads.
public struct TailedFile {

    public let url: URL
    public private(set) var offset: UInt64
    private var pendingBuffer: Data
    /// The file offset corresponding to the first byte of pendingBuffer — the bookkeeping baseline for the start of delivered lines.
    private var pendingOrigin: UInt64
    private var discardLeadingPartial: Bool

    public init(url: URL, startOffset: UInt64 = 0, discardLeadingPartial: Bool = false) {
        self.url = url
        self.offset = startOffset
        self.pendingBuffer = Data()
        self.pendingOrigin = startOffset
        self.discardLeadingPartial = discardLeadingPartial
    }

    /// Read the new complete lines since the last call (with their line-start offsets). Returns empty when there is no new data.
    /// On file truncation (fileSize < offset) reset to 0 and re-read. Throws when the file cannot be opened or positioned.
    mutating func readNewLines() throws -> [TailedLine] {
        // A file that cannot be opened throws before anything moves: the caller keeps the cursor and reads again next round.
        let fileHandle = try FileHandle(forReadingFrom: url)
        defer { try? fileHandle.close() }

        let fileSize = UInt64(try fileHandle.seekToEnd())
        if fileSize < offset {
            // Truncation: reset.
            offset = 0
            pendingBuffer = Data()
            pendingOrigin = 0
            discardLeadingPartial = false
        }

        guard fileSize > offset else { return [] }
        try fileHandle.seek(toOffset: offset)

        if pendingBuffer.isEmpty {
            pendingOrigin = offset
        }
        let chunk = fileHandle.readDataToEndOfFile()
        offset += UInt64(chunk.count)
        pendingBuffer.append(chunk)

        var lines: [TailedLine] = []
        var cursor = 0
        var lineStart = pendingOrigin
        let newline: UInt8 = 0x0A
        while let nlIndex = pendingBuffer[cursor...].firstIndex(of: newline) {
            let lineData = pendingBuffer[cursor..<nlIndex]
            cursor = nlIndex + 1

            if discardLeadingPartial {
                // Drop the first fragment (excluding the starting newline), then proceed normally.
                discardLeadingPartial = false
            } else if let line = String(data: lineData, encoding: .utf8) {
                lines.append(TailedLine(text: line, startOffset: lineStart))
            }
            lineStart += UInt64(lineData.count) + 1
        }
        // Keep the unfinished tail in the buffer.
        pendingBuffer = Data(pendingBuffer[cursor...])
        pendingOrigin = lineStart
        return lines
    }
}
