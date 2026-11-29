import Foundation
import SlashVibeDeviceProtocols
import SlashVibeDomain

enum CodexIPCApprovalParser {
    /// A malformed supported request invalidates the list, instead of looking resolved.
    static func parse(
        snapshot: CodexIPCSnapshotParser.Snapshot, epoch: String
    ) -> [CodexIPCPendingApproval]? {
        var result: [CodexIPCPendingApproval] = []
        var ids: Set<CodexIPCRequestID> = []
        for raw in snapshot.pendingApprovals {
            guard let method = CodexIPCApprovalRoute.Method(rawValue: raw.method) else { continue }
            // The elicitation family shares the method name but its params have no itemId; it is classified separately by CodexIPCElicititationParser.
            // Skipped here, and must never fall into the itemId guard below, which would invalidate the whole list.
            guard method != .elicitation else { continue }
            guard ids.insert(raw.requestID).inserted,
                  let params = try? JSONSerialization.jsonObject(with: raw.rawParams) as? [String: Any],
                  params["threadId"] as? String == snapshot.conversationID,
                  let turn = nonEmpty(params["turnId"]),
                  let item = nonEmpty(params["itemId"])
            else { return nil }

            let operation: AgentOperation
            switch method {
            case .command:
                if let context = params["networkApprovalContext"] as? [String: Any] {
                    guard let host = HookText.sanitized(nonEmpty(context["host"])),
                          let scheme = HookText.sanitized(nonEmpty(context["protocol"])) else { return nil }
                    operation = .tool(name: "network-access", inputSummary: "\(scheme)://\(host)")
                } else if let command = HookText.sanitized(nonEmpty(params["command"]), max: 32_000) {
                    operation = .shell(command: command)
                } else { return nil }
            case .file:
                operation = .tool(name: "apply_patch", inputSummary: HookText.sanitized(nonEmpty(params["grantRoot"])))
            case .elicitation:
                // Already filtered by the guard above; this branch only closes the switch exhaustively.
                continue
            }

            let decisions = params["availableDecisions"] as? [Any]
            let simpleDecisions = decisions?.compactMap { $0 as? String }
            // Writing back the two options requires availableDecisions to offer both accept and a deny equivalent.
            // The desktop UI's deny action label is cancel (observed on a real device:
            // ["accept", {acceptWithExecpolicyAmendment…}, "cancel"]), and the write-back still sends
            // the protocol value decline; an amendment object widens authorization, so it is neither mapped nor used in the decision.
            let canRespond = decisions == nil
                || (simpleDecisions?.contains("accept") == true
                    && (simpleDecisions?.contains("decline") == true
                        || simpleDecisions?.contains("cancel") == true))
            result.append(CodexIPCPendingApproval(
                route: CodexIPCApprovalRoute(
                    conversationID: snapshot.conversationID, requestID: raw.requestID,
                    method: method, epoch: epoch
                ),
                turnKey: turn,
                toolActivityKey: item,
                prompt: ApprovalPrompt(operation: operation, reason: HookText.sanitized(nonEmpty(params["reason"]))),
                responseCapability: canRespond ? .writeBack : .sourceOnly
            ))
        }
        return result
    }

    private static func nonEmpty(_ raw: Any?) -> String? {
        guard let value = raw as? String, !value.isEmpty else { return nil }
        return value
    }
}
