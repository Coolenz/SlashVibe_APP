import Foundation

/// Discovery-time reads of a Claude transcript's own shape: where a replay starts, when its last real turn was, and the
/// title, working directory and start time a card is built with. Read by `ClaudeTranscriptIngress` when it discovers a
/// transcript and when it starts a tail.
enum ClaudeTranscriptMeta {

    /// Extract cwd / startedAt (file head ≤64KB) and the title.
    ///
    /// The title does not use the head scan: ai-title / custom-title are written asynchronously by Claude and often land in the
    /// middle or back of the file (the 64KB head scan misses them; 543166c2 verified an update only at 70KB). Use `RolloutFileLocator`
    /// to reverse-locate the **last** title line — the same generic primitive, replicating the discovery-time reading of Codex title completion.
    static func scanMeta(of url: URL) -> (title: String?, cwd: String?, startedAt: Date?) {
        let title = lastTitleLine(in: url).flatMap(Self.title(from:))
        guard let handle = try? FileHandle(forReadingFrom: url) else { return (title, nil, nil) }
        defer { try? handle.close() }
        guard let data = try? handle.read(upToCount: 65_536), !data.isEmpty else { return (title, nil, nil) }

        var cwd: String?
        var startedAt: Date?
        for chunk in data.split(separator: 0x0A, omittingEmptySubsequences: true) {
            guard let object = try? JSONSerialization.jsonObject(with: Data(chunk)) as? [String: Any] else {
                continue
            }
            if cwd == nil, let c = object["cwd"] as? String, !c.isEmpty { cwd = c }
            if startedAt == nil,
               let timestamp = object["timestamp"] as? String {
                // Same reason as the parser: timestamp carries milliseconds, so the `.iso8601` strategy that can parse fractional
                // seconds must be used (ISO8601DateFormatter would return nil).
                startedAt = try? Date(timestamp, strategy: .iso8601)
            }
            if cwd != nil, startedAt != nil { break }
        }
        return (title, cwd, startedAt)
    }

    /// The in-line timestamp of the last real turn line of the transcript (human main turn / assistant message)
    /// — the activity source-of-truth check for registry-sourced entries. Same semantics as Codex recency (last turn boundary line):
    /// loading / launching does not append such lines; the GUI host and the terminal process write the same transcript,
    /// and the real activity of both driving surfaces merges here.
    static func lastTurnActivity(in url: URL) -> Date? {
        guard let offset = try? RolloutFileLocator.lastMatchingLineStart(
            in: url,
            matching: { line in
                (line.contains("\"type\":\"user\"") && line.contains("\"promptId\""))
                    || line.contains("\"type\":\"assistant\"")
            }
        ) else { return nil }
        guard let line = readLine(from: url, at: offset),
              let data = line.data(using: .utf8),
              let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let timestamp = object["timestamp"] as? String else { return nil }
        // Same reason as scanMeta: timestamp carries milliseconds, so a strategy that can parse fractional seconds is required.
        return try? Date(timestamp, strategy: .iso8601)
    }

    /// Tail start point of a new subscription: unconditionally reverse-locate the start of the last main turn and replay (same reading as Codex).
    /// The location excludes tool_result / sidechain / interrupt lines — tool_result carries `promptId` just like the main turn,
    /// and landing on it would miss the prompt text of this turn's human line; landing on an interrupt line would leave currentTurnKey
    /// empty with nowhere for abort to land. When no line matches, fall back to 0 (replay the whole file, idempotent per turnKey in the reducer,
    /// at the bounded cost of one extra read).
    static func replayStartOffset(in url: URL) -> UInt64 {
        (try? RolloutFileLocator.lastMatchingLineStart(
            in: url,
            matching: { line in
                line.contains("\"type\":\"user\"")
                    && line.contains("\"promptId\"")
                    && !line.contains("\"tool_result\"")
                    && !line.contains("\"isSidechain\":true")
                    && !line.contains("[Request interrupted by user")
            }
        )) ?? 0
    }

    /// Reverse-locate the last title line (ai-title / custom-title), returning the whole-line JSON.
    private static func lastTitleLine(in url: URL) -> String? {
        guard let offset = try? RolloutFileLocator.lastMatchingLineStart(
            in: url,
            matching: { line in
                line.contains("\"type\":\"ai-title\"") || line.contains("\"type\":\"custom-title\"")
            }
        ) else { return nil }
        return readLine(from: url, at: offset)
    }

    /// Extract the title from a title line. Fields are camelCase (`aiTitle` / `customTitle`);
    /// the reverse scan takes the "last written" line, and a user's manual-rename custom-title is usually later than ai-title.
    private static func title(from line: String) -> String? {
        guard let data = line.data(using: .utf8),
              let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            return nil
        }
        if let t = object["customTitle"] as? String, !t.isEmpty { return t }
        if let t = object["aiTitle"] as? String, !t.isEmpty { return t }
        return nil
    }

    /// Read a whole line from a given byte offset (to the next newline or end of file, capped at 64KB to guard against over-long single lines).
    private static func readLine(from url: URL, at offset: UInt64) -> String? {
        guard let handle = try? FileHandle(forReadingFrom: url) else { return nil }
        defer { try? handle.close() }
        guard (try? handle.seek(toOffset: offset)) != nil else { return nil }
        var data = Data()
        while data.count <= 65_536,
              let chunk = try? handle.read(upToCount: 8_192), !chunk.isEmpty {
            data.append(chunk)
            if data.firstIndex(of: 0x0A) != nil { break }
        }
        guard let newline = data.firstIndex(of: 0x0A) else {
            return data.isEmpty ? nil : String(data: data, encoding: .utf8)
        }
        return String(data: data[data.startIndex..<newline], encoding: .utf8)
    }
}
