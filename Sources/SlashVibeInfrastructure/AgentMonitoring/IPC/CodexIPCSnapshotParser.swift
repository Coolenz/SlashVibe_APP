import Foundation
import SlashVibeDeviceProtocols
import CoreFoundation
import SlashVibeDomain

/// Parses the authoritative requests array, never recursively searches tool payloads.
/// Delta frames must first pass through CodexIPCRequestState. Supported approvals
/// are subsequently decoded by CodexIPCApprovalParser; other families remain diagnostic.
public enum CodexIPCSnapshotParser {

    public struct Snapshot: Sendable, Equatable {
        public let conversationID: String
        public let pendingQuestions: [CodexIPCPendingQuestionRequest]
        public let pendingApprovals: [PendingApprovalRequest]

        init(
            conversationID: String,
            pendingQuestions: [CodexIPCPendingQuestionRequest],
            pendingApprovals: [PendingApprovalRequest] = []
        ) {
            self.conversationID = conversationID
            self.pendingQuestions = pendingQuestions
            self.pendingApprovals = pendingApprovals
        }
    }

    /// Same-family approval pending requests in the snapshot, for observation only.
    ///
    /// The requests[] envelope shape (id + method + params) has been verified; the per-method params field
    /// shapes have not been verified on a real device, so raw JSON bytes (sortedKeys) are kept without interpretation.
    public struct PendingApprovalRequest: Sendable, Equatable {
        public let requestID: CodexIPCRequestID
        public let method: String
        public let rawParams: Data

        init(requestID: CodexIPCRequestID, method: String, rawParams: Data) {
            self.requestID = requestID
            self.method = method
            self.rawParams = rawParams
        }
    }

    /// Approval method family (Layer B server_request_definitions + cross-check with asar thread-follower-*).
    static let approvalFamilyMethods: Set<String> = [
        "item/commandExecution/requestApproval",
        "item/fileChange/requestApproval",
        "item/permissions/requestApproval",
        "mcpServer/elicitation/request",
    ]

    /// Parse the payload of one complete IPC frame; returns nil if it is not a state-changed broadcast or the structure does not match.
    public static func parse(framePayload: Data) -> Snapshot? {
        guard let object = decodeObject(framePayload),
              object["type"] as? String == "broadcast",
              object["method"] as? String == "thread-stream-state-changed",
              let params = object["params"] as? [String: Any],
              let conversationID = nonEmptyString(params["conversationId"]),
              let change = params["change"] as? [String: Any],
              change["type"] as? String == "snapshot",
              let state = change["conversationState"] as? [String: Any],
              let requests = state["requests"] as? [[String: Any]]
        else { return nil }
        return parse(conversationID: conversationID, requests: requests)
    }

    static func parse(conversationID: String, requests: [[String: Any]]) -> Snapshot {
        let questionNodes = requests.filter { $0["method"] as? String == "item/tool/requestUserInput" }
        let approvalNodes = requests.filter { approvalFamilyMethods.contains($0["method"] as? String ?? "") }
        let pending = questionNodes.compactMap { pendingQuestionRequest(conversationID: conversationID, node: $0) }
        let pendingApprovals = approvalNodes.compactMap { pendingApprovalRequest(node: $0) }
        return Snapshot(
            conversationID: conversationID,
            pendingQuestions: pending,
            pendingApprovals: pendingApprovals
        )
    }

    // MARK: - Internals

    private static func pendingQuestionRequest(
        conversationID: String,
        node: [String: Any]
    ) -> CodexIPCPendingQuestionRequest? {
        guard let requestID = requestID(from: node["id"]) else { return nil }
        let params = node["params"] as? [String: Any] ?? [:]
        guard let rawQuestions = params["questions"] as? [[String: Any]], !rawQuestions.isEmpty else {
            return nil
        }
        var questions: [CodexIPCPendingQuestionRequest.Question] = []
        for raw in rawQuestions {
            guard let id = nonEmptyString(raw["id"]),
                  let text = nonEmptyString(raw["question"])
            else { continue }
            let labels = ((raw["options"] as? [[String: Any]]) ?? [])
                .compactMap { nonEmptyString($0["label"]) }
            questions.append(
                CodexIPCPendingQuestionRequest.Question(id: id, text: text, optionLabels: labels)
            )
        }
        guard !questions.isEmpty else { return nil }
        return CodexIPCPendingQuestionRequest(
            conversationID: conversationID,
            requestID: requestID,
            questions: questions
        )
    }

    /// JSON-RPC RequestId is two-state String|int: keep whatever type appears in the snapshot.
    /// Sending an integer id as a string is silently dropped by app-server (verified on a real device).
    static func requestID(from raw: Any?) -> CodexIPCRequestID? {
        if let number = raw as? NSNumber,
           CFGetTypeID(number) != CFBooleanGetTypeID(),
           abs(number.doubleValue) <= 9_007_199_254_740_991,
           number.doubleValue.rounded() == number.doubleValue {
            return .int(number.intValue)
        }
        if let string = nonEmptyString(raw) {
            return .string(string)
        }
        return nil
    }

    /// Shape-agnostic approval-family entry: two-state id preserved + method + re-serialized raw params bytes.
    /// If params cannot be re-serialized (abnormal JSON value), the entry is dropped — observation logs do not accept half-evidence.
    private static func pendingApprovalRequest(node: [String: Any]) -> PendingApprovalRequest? {
        guard let requestID = requestID(from: node["id"]),
              let method = nonEmptyString(node["method"])
        else { return nil }
        let params = node["params"] as? [String: Any] ?? [:]
        guard JSONSerialization.isValidJSONObject(params),
              let rawParams = try? JSONSerialization.data(withJSONObject: params, options: [.sortedKeys])
        else { return nil }
        return PendingApprovalRequest(requestID: requestID, method: method, rawParams: rawParams)
    }

    private static func decodeObject(_ data: Data) -> [String: Any]? {
        try? JSONSerialization.jsonObject(with: data) as? [String: Any]
    }

    private static func nonEmptyString(_ value: Any?) -> String? {
        guard let string = value as? String, !string.isEmpty else { return nil }
        return string
    }
}
