import Foundation
import SlashVibeDeviceProtocols
import SlashVibeDomain

/// Classifies the snapshot `mcpServer/elicitation/request` node → `CodexIPCPendingElicitation`.
///
/// Classification goes by `_meta.codex_approval_kind` first and mode second (within the form family,
/// whether requestedSchema is empty or not only goes into prompt.detail and does not affect the kind),
/// **not by method name** (authoritative source: design/reduction.md §MCP Elicitation):
/// - `mcp_tool_call` → tool approval (approval family; operation = `.described(message)`,
///   showing the engine message directly with no tool-name extraction; persist two-form normalization)
/// - mode=form → userAction (mainWindow; a summary of form field names goes into prompt.detail)
/// - mode=openai/userVerification → userAction (nativeApp; title/description)
/// - mode=url, the codex_apps equivalent family, and unknown modes → judged ignored (reason is carried in Output for logging)
///
/// A node **within a supported form** that cannot be parsed (missing threadId / turnId / serverName / message,
/// etc.) returns nil: the whole list is invalidated, the same contract as "malformed supported
/// request invalidates the list" in `CodexIPCApprovalParser` — never silently treated as resolved.
public enum CodexIPCElicititationParser {
    public struct Ignored: Sendable, Equatable {
        public let requestID: CodexIPCRequestID
        public let reason: String
    }

    public struct Output: Sendable, Equatable {
        /// Elicitation entries that create cards.
        public let pending: [CodexIPCPendingElicitation]
        /// Number of elicitation nodes consumed in this batch (including ones judged ignored), for the "all supported nodes explained" check.
        public let consumed: Int
        /// Nodes judged ignored and the reason (the caller writes the ignore reason log).
        public let ignored: [Ignored]
    }

    public static func parse(
        snapshot: CodexIPCSnapshotParser.Snapshot,
        epoch: String
    ) -> Output? {
        var pending: [CodexIPCPendingElicitation] = []
        var ignored: [Ignored] = []
        let method = CodexIPCApprovalRoute.Method.elicitation.rawValue
        for raw in snapshot.pendingApprovals where raw.method == method {
            guard let params = try? JSONSerialization.jsonObject(with: raw.rawParams) as? [String: Any],
                  params["threadId"] as? String == snapshot.conversationID,
                  let turn = nonEmpty(params["turnId"]),
                  let server = HookText.sanitized(nonEmpty(params["serverName"]))
            else { return nil }
            let route = CodexIPCApprovalRoute(
                conversationID: snapshot.conversationID,
                requestID: raw.requestID,
                method: .elicitation,
                epoch: epoch
            )
            let message = HookText.sanitized(nonEmpty(params["message"]))
            let meta = params["_meta"] as? [String: Any]

            if meta?["codex_approval_kind"] as? String == "mcp_tool_call" {
                guard let message else { return nil }
                pending.append(
                    CodexIPCPendingElicitation(
                        route: route,
                        turnKey: turn,
                        serverName: server,
                        content: .mcpToolApproval(
                            prompt: ApprovalPrompt(
                                operation: .described(message),
                                // reason and operation share a source: the device-side screen projection consumes reason.
                                reason: message
                            ),
                            availablePersistence: availablePersistence(meta)
                        )
                    )
                )
                continue
            }

            guard let mode = nonEmpty(params["mode"]) else { return nil }
            let content: CodexIPCPendingElicitation.Content?
            let reason: String?
            switch mode {
            case "form":
                guard let message else { return nil }
                content = .userAction(
                    prompt: UserActionPrompt(
                        message: message,
                        detail: schemaPropertySummary(params),
                        destination: .mainWindow
                    )
                )
                reason = nil
            case "openai/form", "openaiForm":
                // legacy form not sampled: with a message, create a card as the form family; without a message, judge ignored.
                guard let message else {
                    content = nil
                    reason = "legacy form mode without message"
                    break
                }
                content = .userAction(
                    prompt: UserActionPrompt(
                        message: message,
                        detail: schemaPropertySummary(params),
                        destination: .mainWindow
                    )
                )
                reason = nil
            case "openai/userVerification":
                guard let title = HookText.sanitized(nonEmpty(params["title"])) else { return nil }
                content = .userAction(
                    prompt: UserActionPrompt(
                        message: title,
                        detail: HookText.sanitized(nonEmpty(params["description"])),
                        destination: .nativeApp
                    )
                )
                reason = nil
            case "url":
                // Opening a link (urlAction) creates no card (codex-contracts.md "MCP elicitation
                // form and write-back contract" C10): urlAction and the codex_apps connectorAuth
                // equivalent family never create cards.
                content = nil
                reason = "url action not integrated (C10)"
            default:
                content = nil
                reason = "unknown elicitation mode \(mode)"
            }
            if let content {
                pending.append(
                    CodexIPCPendingElicitation(
                        route: route, turnKey: turn, serverName: server, content: content
                    )
                )
            } else {
                ignored.append(Ignored(requestID: raw.requestID, reason: reason ?? "not integrated"))
            }
        }
        return Output(pending: pending, consumed: pending.count + ignored.count, ignored: ignored)
    }

    /// Intersection of the `_meta.persist` declaration and the options island offers (always ⊆ {session}; always is filtered out).
    /// The declaration has two forms: an array `["session","always"]` (codex-contracts.md
    /// "MCP server requests information" C09 sampling) and a bare string `"always"` (browser-use), both accepted;
    /// anything unrecognized yields the empty set.
    private static func availablePersistence(_ meta: [String: Any]?) -> Set<ApprovalPersistence> {
        let declared: Set<String>
        switch meta?["persist"] {
        case let arr as [Any]: declared = Set(arr.compactMap { $0 as? String })
        case let raw as String: declared = [raw]
        default: declared = []
        }
        return declared.contains(ApprovalPersistence.session.rawValue) ? [.session] : []
    }

    /// Summary of requestedSchema.properties field names (sorted and joined) — used only to judge "whether to
    /// go fill it in"; Domain does not carry the schema itself (the redaction surface is not widened).
    private static func schemaPropertySummary(_ params: [String: Any]) -> String? {
        guard let schema = params["requestedSchema"] as? [String: Any],
              let properties = schema["properties"] as? [String: Any],
              !properties.isEmpty else { return nil }
        let names = properties.keys.sorted().compactMap { HookText.sanitized($0, max: 120) }
        return names.isEmpty ? nil : names.joined(separator: ", ")
    }

    private static func nonEmpty(_ raw: Any?) -> String? {
        guard let value = raw as? String, !value.isEmpty else { return nil }
        return value
    }
}
