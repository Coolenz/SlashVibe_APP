import Foundation

/// Reverse-locating primitive: scan backward from the end of the file and return the starting byte offset of the **last** complete line
/// satisfying the predicate. Returns nil on no hit (the consumer falls back to offset 0 / the whole file).
///
/// Uses (implemented once, reused in many places):
/// - ingress for newly discovered sessions: reverse-locate the last `task_started`/`turn_started` line
///  (Codex) or the last main-turn human line (Claude), and tail forward from that offset — the current turn's
///   turnKey / progress / abort are all covered, avoiding a full replay on every startup of an over-long session.
/// - Paged loading / memory layer: read only the minimal window of the "most recent turn".
///
/// Implementation: read chunk by chunk from the tail; within each chunk split complete lines by newline from right to left and test the predicate. A line may be extremely long
/// (`base_instructions` measured > 22KB), so cross-chunk fragments are joined, and a newline is not assumed to exist within a fixed window.
public enum RolloutFileLocator {
    public static func lastMatchingLineStart(
        in fileURL: URL,
        matching predicate: @Sendable (String) -> Bool,
        chunkSize: Int = 8_192
    ) throws -> UInt64? {
        let handle = try FileHandle(forReadingFrom: fileURL)
        defer { try? handle.close() }

        var cursor = try handle.seekToEnd()
        // Bytes of the line currently being joined backward (the part to the left in file order not yet read).
        var pending: Data = Data()

        while cursor > 0 {
            let chunkStartOffset = cursor >= UInt64(chunkSize) ? cursor - UInt64(chunkSize) : 0
            try handle.seek(toOffset: chunkStartOffset)
            let chunk = try handle.read(upToCount: Int(cursor - chunkStartOffset)) ?? Data()
            cursor = chunkStartOffset

            // From the right end of the chunk, split line by line toward the left.
            var scanEnd = chunk.count
            while scanEnd > 0 {
                guard let nl = chunk[0..<scanEnd].lastIndex(of: 0x0A) else { break }
                // chunk[nl+1..<scanEnd] is a complete line (without the trailing newline) + the previously pending line tail joined.
                let lineData = Data(chunk[chunk.index(after: nl)..<scanEnd]) + pending
                pending = Data()
                if let line = String(data: lineData, encoding: .utf8), predicate(line) {
                    return chunkStartOffset + UInt64(chunk.distance(
                        from: chunk.startIndex, to: chunk.index(after: nl)))
                }
                scanEnd = nl
            }
            // chunk[0..<scanEnd] is a cross-chunk fragment (earlier data is still missing on the left), joined into pending.
            if scanEnd > 0 {
                pending = Data(chunk[0..<scanEnd]) + pending
            }
        }

        // The file has no newline from start to end (a single over-long line file): the whole file is one line.
        if let line = String(data: pending, encoding: .utf8), !pending.isEmpty, predicate(line) {
            return 0
        }
        return nil
    }
}
