import Foundation

/// Translation of the hook relay's writeback wire → provider hook stdout (per-source stateless pure functions).
/// Input is the provider-agnostic write-back wire of SlashVibe (the output of `WritebackSerializer`); output is the provider hook stdout format.
enum RelayResponseSerializer {

    /// Translates the SlashVibe writeback wire into provider hook stdout bytes. Returns nil on failure.
    static func translate(
        source: String,
        wire: String,
        originalPayload: [String: Any]
    ) -> Data? {
        guard let data = wire.data(using: .utf8),
              let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            return nil
        }
        switch source {
        case "claude": return translateClaude(object: object, originalPayload: originalPayload)
        case "codex":  return translateCodex(object: object)
        case "opencode": return translateOpenCode(object: object)
        default: return nil
        }
    }

    // MARK: - Claude

    /// `updatedInput` of PermissionRequest is a full replacement, not a patch. A question must echo back
    /// the original `tool_input` (especially the required `questions`), then append answers.
    private static func translateClaude(
        object: [String: Any],
        originalPayload: [String: Any]
    ) -> Data? {
        guard let kind = nonEmpty(object["kind"] as? String) else { return nil }
        switch kind {
        case "approval":
            let decision = nonEmpty(object["decision"] as? String) ?? "deny"
            if decision == "approve" {
                return serialize([
                    "hookSpecificOutput": [
                        "hookEventName": "PermissionRequest",
                        "decision": ["behavior": "allow"] as [String: Any],
                    ] as [String: Any],
                ])
            }
            return serialize([
                "hookSpecificOutput": [
                    "hookEventName": "PermissionRequest",
                    "decision": [
                        "behavior": "deny",
                        "message": "Denied by SlashVibe",
                    ] as [String: Any],
                ] as [String: Any],
            ])
        case "question":
            guard var updatedInput = originalPayload["tool_input"] as? [String: Any],
                  updatedInput["questions"] is [Any] else {
                return nil
            }
            let answers = answersDict(from: object["answers"] as? [Any])
            updatedInput["answers"] = answers
            return serialize([
                "continue": true,
                "suppressOutput": true,
                "hookSpecificOutput": [
                    "hookEventName": "PermissionRequest",
                    "decision": [
                        "behavior": "allow",
                        "updatedInput": updatedInput,
                    ] as [String: Any],
                ] as [String: Any],
            ])
        case "planApproval":
            // Claude ExitPlanMode four-option writeback (responseOptionKey of the SlashVibe catalog):
            // auto → allow+updatedInput+setMode(auto); manual → allow+updatedInput+setMode(default);
            // revise → deny + message=user feedback (the model keeps re-planning); reject → deny+interrupt
            // (= GUI reject / CLI ESC interrupt semantics, the turn stops immediately). ExitPlanMode is a tool that "needs
            // user interaction" (hooks reference: Returning "allow" alone is not sufficient
            // for these tools) -- allow must return updatedInput along with the decision (echo back
            // plan/planFilePath of tool_input verbatim, same as the AskUserQuestion branch echoing questions+answers),
            // otherwise Claude does not accept the decision and the native dialog keeps waiting (observed: island
            // click got no response for 30 minutes). Missing/unknown values are a broken wire -- do not silently coerce to deny;
            // return nil so the relay does not respond and Claude falls back to the native dialog (Let It Crash).
            guard let responseOptionKey = nonEmpty(object["responseOptionKey"] as? String) else {
                return nil
            }
            switch responseOptionKey {
            case "auto", "manual":
                let mode = (responseOptionKey == "auto") ? "auto" : "default"
                guard let updatedInput = originalPayload["tool_input"] as? [String: Any] else {
                    return nil
                }
                return serialize([
                    "hookSpecificOutput": [
                        "hookEventName": "PermissionRequest",
                        "decision": [
                            "behavior": "allow",
                            "updatedInput": updatedInput,
                            "updatedPermissions": [
                                ["type": "setMode", "mode": mode, "destination": "session"] as [String: Any],
                            ] as [Any],
                        ] as [String: Any],
                    ] as [String: Any],
                ])
            case "revise":
                // The raw feedback text is the rejection reason, and the model re-plans accordingly; missing feedback is a broken wire.
                guard let feedback = nonEmpty(object["feedback"] as? String) else {
                    return nil
                }
                return serialize([
                    "hookSpecificOutput": [
                        "hookEventName": "PermissionRequest",
                        "decision": [
                            "behavior": "deny",
                            "message": feedback,
                        ] as [String: Any],
                    ] as [String: Any],
                ])
            case "reject":
                return serialize([
                    "hookSpecificOutput": [
                        "hookEventName": "PermissionRequest",
                        "decision": [
                            "behavior": "deny",
                            "message": "Rejected by SlashVibe",
                            "interrupt": true,
                        ] as [String: Any],
                    ] as [String: Any],
                ])
            default:
                // Unknown responseOptionKey: submission already validated that it matches an option key, so reaching here means a broken wire.
                return nil
            }
        default:
            return nil
        }
    }

    // MARK: - Codex (official decision.behavior; empty stdout = no decision → CLI continues approval)

    /// approval → `{"hookSpecificOutput":{"hookEventName":"PermissionRequest","decision":{"behavior":"allow"|"deny"}}}`.
    /// question → `{"hookSpecificOutput":{"hookEventName":"UserPromptSubmit","additionalContext":"..."}}`.
    private static func translateCodex(object: [String: Any]) -> Data? {
        guard let kind = nonEmpty(object["kind"] as? String) else { return nil }
        switch kind {
        case "approval":
            let decision = nonEmpty(object["decision"] as? String) ?? "deny"
            if decision == "approve" {
                return serialize([
                    "hookSpecificOutput": [
                        "hookEventName": "PermissionRequest",
                        "decision": ["behavior": "allow"] as [String: Any],
                    ] as [String: Any],
                ])
            }
            return serialize([
                "hookSpecificOutput": [
                    "hookEventName": "PermissionRequest",
                    "decision": [
                        "behavior": "deny",
                        "message": "Denied by SlashVibe",
                    ] as [String: Any],
                ] as [String: Any],
            ])
        case "question":
            return serialize([
                "hookSpecificOutput": [
                    "hookEventName": "UserPromptSubmit",
                    "additionalContext": joinedAnswers(from: object["answers"] as? [Any]),
                ] as [String: Any],
            ])
        default:
            return nil
        }
    }

    // MARK: - OpenCode (the plugin reads stdout and calls ctx.permission.reply inside the server process; no HTTP/password)

    /// approval → `{"decision":"once"|"reject"}`. approve→once (allow this time); deny→reject
    /// (OpenCode native semantics: ends all pending approvals of the session and interrupts the turn).
    /// question / planApproval have no outbound expression (questions are read-only); unknown kind is a broken wire → nil.
    private static func translateOpenCode(object: [String: Any]) -> Data? {
        guard let kind = nonEmpty(object["kind"] as? String) else { return nil }
        switch kind {
        case "approval":
            let decision = nonEmpty(object["decision"] as? String) ?? "deny"
            return decision == "approve"
                ? serialize(["decision": "once"])
                : serialize(["decision": "reject"])
        default:
            return nil
        }
    }

    // MARK: - wire answers → provider answers

    /// Single choice takes freeformText or optionKey;
    /// multiple choice joins options and Other text following OpenCode's answer-list convention, so options are not lost when text is present.
    private static func answersDict(from answers: [Any]?) -> [String: String] {
        guard let answers else { return [:] }
        var result: [String: String] = [:]
        for entry in answers {
            guard let entry = entry as? [String: Any],
                  let questionKey = nonEmpty(entry["questionKey"] as? String),
                  let value = entry["value"] as? [String: Any],
                  let answerValue = answerValueString(from: value) else { continue }
            result[questionKey] = answerValue
        }
        return result
    }

    private static func answerValueString(from value: [String: Any]) -> String? {
        guard let type = nonEmpty(value["type"] as? String) else { return nil }
        switch type {
        case "text":
            return nonEmpty(value["text"] as? String)
        case "singleChoice":
            return nonEmpty(value["freeformText"] as? String) ?? nonEmpty(value["optionKey"] as? String)
        case "multipleChoice":
            var values = (value["optionKeys"] as? [String] ?? []).filter { nonEmpty($0) != nil }
            if let freeform = nonEmpty(value["freeformText"] as? String) {
                values.append(freeform)
            }
            return values.isEmpty ? nil : values.joined(separator: ", ")
        default:
            return nil
        }
    }

    private static func joinedAnswers(from answers: [Any]?) -> String {
        answersDict(from: answers)
            .sorted { $0.key < $1.key }
            .map { "\($0.key): \($0.value)" }
            .joined(separator: "\n")
    }

    private static func serialize(_ object: [String: Any]) -> Data? {
        guard JSONSerialization.isValidJSONObject(object) else { return nil }
        return try? JSONSerialization.data(withJSONObject: object, options: [.sortedKeys])
    }
}

func nonEmpty(_ value: String?) -> String? {
    guard let value else { return nil }
    let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
    return trimmed.isEmpty ? nil : trimmed
}
