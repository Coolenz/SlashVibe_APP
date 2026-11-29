import Foundation
import SlashVibeDomain

/// Writeback serializer — the pure-function serializer of the outbound write-back chain.
///
/// Serializes the domain `ApprovalSubmission` / `QuestionSubmission` into provider-agnostic
/// minimal wire JSON. The hook relay (hook installation) translates the wire bytes into each
/// provider's hook format; this type does not know provider formats.
///
/// - Approval: `{"kind":"approval","decision":"approve"|"deny"}`
/// - Question: `{"kind":"question","answers":[{"questionKey":"<text>","value":{...}}]}`
///   - questionKey = QuestionID.questionKey (the question text, scheme A)
///   - optionKey = QuestionOptionID.optionKey (the option label)
///   - freeText → `{"type":"text","text":...}`
///   - singleChoice → `{"type":"singleChoice","optionKey":...,"freeformText":...}`
///   - multipleChoice → `{"type":"multipleChoice","optionKeys":[...],"freeformText":...}`
///
/// Pure functions, no side effects; raw wire bytes do not enter logs/diagnostics/persistence.
public enum WritebackSerializer {

    public static func serialize(_ submission: ApprovalSubmission) -> Data {
        let decision: String = (submission.decision == .approve) ? "approve" : "deny"
        let envelope: [String: Any] = [
            "kind": "approval",
            "decision": decision,
        ]
        return data(envelope)
    }

    public static func serialize(_ submission: QuestionSubmission) -> Data {
        let answers: [[String: Any]] = submission.answers.map { answer in
            serializedAnswer(answer)
        }
        let envelope: [String: Any] = [
            "kind": "question",
            "answers": answers,
        ]
        return data(envelope)
    }

    /// PlanApproval: `{"kind":"planApproval","responseOptionKey":"<optionKey>","feedback":"<optional>"}`
    /// responseOptionKey has already been validated in `PlanApprovalSubmission.init` to hit one of the request's option keys;
    /// feedback is non-empty only on revise-type (allowsFeedback) options.
    public static func serialize(_ submission: PlanApprovalSubmission) -> Data {
        var envelope: [String: Any] = [
            "kind": "planApproval",
            "responseOptionKey": submission.responseOptionKey,
        ]
        if let feedback = submission.feedback {
            envelope["feedback"] = feedback
        }
        return data(envelope)
    }

    private static func serializedAnswer(_ answer: QuestionAnswer) -> [String: Any] {
        let questionKey = answer.questionID.questionKey
        switch answer.value {
        case .text(let text):
            return [
                "questionKey": questionKey,
                "value": [
                    "type": "text",
                    "text": text,
                ] as [String: Any],
            ]
        case .singleChoice(let optionID, let freeformText):
            return [
                "questionKey": questionKey,
                "value": [
                    "type": "singleChoice",
                    "optionKey": optionID.optionKey,
                    "freeformText": freeformText ?? NSNull(),
                ] as [String: Any],
            ]
        case .multipleChoice(let optionIDs, let freeformText):
            return [
                "questionKey": questionKey,
                "value": [
                    "type": "multipleChoice",
                    "optionKeys": optionIDs.map(\.optionKey),
                    "freeformText": freeformText ?? NSNull(),
                ] as [String: Any],
            ]
        }
    }

    private static func data(_ object: [String: Any]) -> Data {
        guard JSONSerialization.isValidJSONObject(object),
              let data = try? JSONSerialization.data(withJSONObject: object, options: [.sortedKeys]) else {
            // The submission was already validated non-empty at the Domain layer; reaching here means the serialization contract was broken, exposed per let-it-crash.
            preconditionFailure("WritebackSerializer: invalid submission envelope")
        }
        return data
    }
}
