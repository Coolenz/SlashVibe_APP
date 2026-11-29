import Foundation

/// Shared helpers for JSONL line-level parsing (shared by the token reader / parser).
enum JSONLineParser {
    static func jsonObject(from line: String) -> [String: Any]? {
        guard let data = line.data(using: .utf8),
              let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            return nil
        }
        return object
    }

    static func nonEmptyString(_ value: Any?) -> String? {
        guard let text = value as? String else { return nil }
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }

    static func intValue(_ value: Any?) -> Int {
        if let intValue = value as? Int { return max(0, intValue) }
        if let int64Value = value as? Int64 { return max(0, Int(int64Value)) }
        if let doubleValue = value as? Double { return max(0, Int(doubleValue)) }
        if let stringValue = value as? String, let parsed = Int(stringValue) {
            return max(0, parsed)
        }
        return 0
    }

    static func parseISO8601(_ string: String?) -> Date? {
        guard let string else { return nil }
        let trimmed = string.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        if let date = try? Date.ISO8601FormatStyle().parse(trimmed) { return date }
        return try? Date.ISO8601FormatStyle(dateSeparator: .dash, timeSeparator: .colon).parse(trimmed)
    }
}
