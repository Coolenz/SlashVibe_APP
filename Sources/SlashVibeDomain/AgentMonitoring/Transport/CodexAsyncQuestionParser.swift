import Foundation

/// Wire-contract encoding/decoding for Codex async questions (`request_user_input_async`).
///
/// Authoritative basis: codex-contracts.md "Lifecycle and writeback contract of async questions" (C06).
/// The desktop compares question identity and answered detection by **exact string equality** — the
/// `questionKey` constructed here must be byte-for-byte identical to the desktop `JSON.stringify` output (compact, no spaces,
/// double-quote escaping); a format deviation makes the desktop banner not dismiss and causes duplicate reminders on both sides.
public enum CodexAsyncQuestionParser {

    public static let toolName = "request_user_input_async"
    public static let envelopePrefix = "<send_user_message_question_reply>"
    public static let envelopeSuffix = "</send_user_message_question_reply>"

    /// optionKey of the freeform fallback option (a convention outside the desktop, not a native Codex key): the rollout
    /// parsing side synthesizes this option (tool contract "options are only suggestions, free text is always allowed"), and the steer translation
    /// side uses it to recognize it and take the free text as the answer.
    public static let freeformOptionKey = "__freeform__"

    // MARK: - Question identity

    /// Identity string of each question, byte-for-byte identical to the desktop `JSON.stringify([tool, itemID, index])`.
    /// Also used as SlashVibe's questionKey (shared by inbound parsing, card-close matching and the writeback envelope,
    /// with zero mapping layers).
    public static func questionKey(messageItemID: String, index: Int) -> String {
        "[\"\(toolName)\",\"\(escapeJSONString(messageItemID))\",\(index)]"
    }

    /// Restore the id of the message entry carrying the question from the identity string (used when reducing answer messages back to requestKey);
    /// returns nil if the shape does not match (not this tool's identity).
    public static func messageItemID(fromQuestionKey key: String) -> String? {
        guard let payload = decodeIdentityPayload(key),
              payload.count == 3,
              payload[0] == .string(toolName),
              case .string(let itemID) = payload[1],
              case .number = payload[2] else {
            return nil
        }
        return itemID
    }

    private enum IdentityElement: Equatable {
        case string(String)
        case number
    }

    private static func decodeIdentityPayload(_ key: String) -> [IdentityElement]? {
        guard let data = key.data(using: .utf8),
              let array = try? JSONSerialization.jsonObject(with: data) as? [Any],
              array.count == 3 else {
            return nil
        }
        return array.map { element -> IdentityElement in
            if let string = element as? String {
                return .string(string)
            }
            return .number
        }
    }

    // MARK: - Marker envelope

    public struct EnvelopeAnswer: Sendable, Equatable {
        public let questionKey: String
        public let question: String
        public let answer: String

        public init(questionKey: String, question: String, answer: String) {
            self.questionKey = questionKey
            self.question = question
            self.answer = answer
        }
    }

    /// Construct the answer message text: prefix + `\n` + JSON array + `\n` + suffix,
    /// with the same shape as the desktop serializer (aligned with `slice(34, -35)`).
    public static func envelopeText(_ answers: [EnvelopeAnswer]) -> String {
        let payload = answers.map { answer in
            "{\"questionItemId\":\"\(escapeJSONString(answer.questionKey))\","
                + "\"question\":\"\(escapeJSONString(answer.question))\","
                + "\"answer\":\"\(escapeJSONString(answer.answer))\"}"
        }.joined(separator: ",")
        return "\(envelopePrefix)\n[\(payload)]\n\(envelopeSuffix)"
    }

    /// Parse the answer message text. Only a complete envelope is accepted (both prefix and suffix present); the payload is an array or a single object
    ///(the desktop schema allows a single object to be auto-promoted to an array). Returns nil on parse failure or when there are no valid entries.
    public static func parseEnvelope(_ text: String) -> [EnvelopeAnswer]? {
        guard text.hasPrefix(envelopePrefix), text.hasSuffix(envelopeSuffix) else {
            return nil
        }
        let jsonStart = text.index(text.startIndex, offsetBy: envelopePrefix.count)
        let jsonEnd = text.index(text.endIndex, offsetBy: -envelopeSuffix.count)
        guard jsonStart < jsonEnd else { return nil }
        let jsonText = String(text[jsonStart..<jsonEnd]).trimmingCharacters(in: .whitespacesAndNewlines)
        guard let data = jsonText.data(using: .utf8),
              let object = try? JSONSerialization.jsonObject(with: data) else {
            return nil
        }
        let entries: [[String: Any]]
        if let array = object as? [[String: Any]] {
            entries = array
        } else if let single = object as? [String: Any] {
            entries = [single]
        } else {
            return nil
        }
        var answers: [EnvelopeAnswer] = []
        for entry in entries {
            guard let questionKey = entry["questionItemId"] as? String,
                  let answer = entry["answer"] as? String,
                  !questionKey.isEmpty, !answer.isEmpty else {
                continue
            }
            let question = entry["question"] as? String ?? ""
            answers.append(EnvelopeAnswer(questionKey: questionKey, question: question, answer: answer))
        }
        return answers.isEmpty ? nil : answers
    }

    /// Escaping consistent with the desktop `JSON.stringify`: `"`, `\` and control characters. The JSON spec requires
    /// control characters inside strings to be escaped — a multi-line answer pasted by the user contains newlines, and keeping them literal would make
    /// the envelope payload invalid JSON, which both the desktop zod and `parseEnvelope` would reject (the answer reaches
    /// the model but the desktop banner does not dismiss, causing duplicate reminders on both sides).
    private static func escapeJSONString(_ value: String) -> String {
        var escaped = String()
        for scalar in value.unicodeScalars {
            switch scalar {
            case "\"": escaped += "\\\""
            case "\\": escaped += "\\\\"
            case "\n": escaped += "\\n"
            case "\r": escaped += "\\r"
            case "\t": escaped += "\\t"
            case "\u{08}": escaped += "\\b"
            case "\u{0C}": escaped += "\\f"
            default:
                if scalar.value < 0x20 {
                    escaped += String(format: "\\u%04x", scalar.value)
                } else {
                    escaped.unicodeScalars.append(scalar)
                }
            }
        }
        return escaped
    }
}
