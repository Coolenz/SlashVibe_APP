import Foundation
import SlashVibeDomain

/// Pure-function parsing of a Codex quota payload → `AgentQuotaSnapshot`.
///
/// Supports the desktop Layer A `account/rateLimits/updated` broadcast:
/// `{type:"broadcast", method:"account/rateLimits/updated",
///   params:{rate_limits:{limit_id, plan_type?, credits?, primary?, secondary?}}}`,
/// and the official app-server's `account/rateLimits/read` JSON-RPC response. At the boundary, fields are
/// uniformly compatible with snake_case / camelCase and Unix seconds / ISO8601 reset times.
///
/// Parse failure (non-target method / structure mismatch / missing used_percent) returns nil; the consumer (source)
/// skips nil and does not emit a lowered value. `observedAt` defaults to the parse moment (when SV received the push).
public enum CodexIPCQuotaPayloadParser {

    public static let agentId = "codex"
    public static let method = "account/rateLimits/updated"

    public static func parse(payload: Data, observedAt: Date = Date()) -> AgentQuotaSnapshot? {
        guard let object = try? JSONSerialization.jsonObject(with: payload) as? [String: Any] else {
            return nil
        }
        guard object["type"] as? String == "broadcast",
              object["method"] as? String == method
        else { return nil }
        let params = object["params"] as? [String: Any] ?? [:]
        guard let rateLimits = params["rate_limits"] as? [String: Any] ??
            params["rateLimits"] as? [String: Any]
        else { return nil }

        return snapshot(from: rateLimits, observedAt: observedAt)
    }

    /// Parse the one-shot response of `account/rateLimits/read`. The production path uses the app-server
    /// JSON-RPC `{id,result}`; the historical Layer A `{type,resultType,result}` wrapper is also accepted,
    /// but it no longer relies on the desktop router to carry this RPC.
    public static func parseReadResponse(
        payload: Data,
        observedAt: Date = Date()
    ) -> AgentQuotaSnapshot? {
        guard let object = try? JSONSerialization.jsonObject(with: payload) as? [String: Any],
              object["error"] == nil,
              let result = object["result"] as? [String: Any]
        else { return nil }
        if object["type"] != nil {
            guard object["type"] as? String == "response",
                  object["resultType"] as? String == "success"
            else { return nil }
        }

        let buckets = result["rateLimitsByLimitId"] as? [String: Any]
        let codexBucket = buckets?["codex"] as? [String: Any]
        guard let rateLimits = codexBucket ??
            result["rate_limits"] as? [String: Any] ??
            result["rateLimits"] as? [String: Any]
        else { return nil }
        return snapshot(from: rateLimits, observedAt: observedAt)
    }

    private static func snapshot(
        from rateLimits: [String: Any],
        observedAt: Date
    ) -> AgentQuotaSnapshot {

        return AgentQuotaSnapshot(
            agentId: agentId,
            observedAt: observedAt,
            primary: window(from: rateLimits["primary"]),
            secondary: window(from: rateLimits["secondary"]),
            credits: creditsValue(rateLimits["credits"]),
            planType: rateLimits["plan_type"] as? String ?? rateLimits["planType"] as? String
        )
    }

    private static func window(from raw: Any?) -> AgentQuotaWindow? {
        guard let dict = raw as? [String: Any] else { return nil }
        // Field naming across app-server versions has two forms, snake_case and camelCase;
        // the window sometimes gives seconds directly (consistent with the web usage API) and is uniformly normalized to minutes.
        guard let usedPercent = doubleValue(
            dict["used_percent"] ?? dict["usedPercent"]
        ) else { return nil }
        let windowMinutes = intValue(
            dict["window_minutes"] ?? dict["windowMinutes"] ?? dict["windowDurationMins"]
        )
            ?? intValue(dict["window_seconds"] ?? dict["windowSeconds"])
                .map { max(0, $0) / 60 }
            ?? intValue(dict["limit_window_seconds"])
                .map { max(0, $0) / 60 }
        let rawReset = dict["resets_at"] ?? dict["resetsAt"]
        let resetsAt: Date?
        if let text = rawReset as? String {
            resetsAt = Self.parseISO8601(text)
        } else if let seconds = doubleValue(rawReset) {
            resetsAt = Date(timeIntervalSince1970: seconds)
        } else {
            resetsAt = nil
        }
        return AgentQuotaWindow(usedPercent: usedPercent, windowMinutes: windowMinutes, resetsAt: resetsAt)
    }

    /// Explicit "currently unavailable" observation: all optional fields are nil (the Domain's established semantics: nil = unavailable,
    /// the UI hides the badge). The source emits one when its subscription drops, to override the old value for the same agent; the newer-wins merge
    /// rule makes it take effect naturally, and the coordinator need not be aware of the connection lifecycle.
    public static func unavailableSnapshot(observedAt: Date = Date()) -> AgentQuotaSnapshot {
        AgentQuotaSnapshot(
            agentId: agentId,
            observedAt: observedAt,
            primary: nil,
            secondary: nil,
            credits: nil,
            planType: nil
        )
    }

    private static func doubleValue(_ raw: Any?) -> Double? {
        if let number = raw as? NSNumber { return number.doubleValue }
        if let text = raw as? String { return Double(text) }
        return nil
    }

    private static func creditsValue(_ raw: Any?) -> Double? {
        if let credits = raw as? [String: Any] {
            return doubleValue(credits["balance"])
        }
        return doubleValue(raw)
    }

    private static func intValue(_ raw: Any?) -> Int? {
        guard let number = raw as? NSNumber else { return nil }
        return number.intValue
    }

    /// Lenient ISO8601 parsing: try with fractional seconds first, and on failure fall back to without (rate_limits' resets_at was measured as whole-second Z).
    /// The formatter is constructed locally each time (ISO8601DateFormatter is not Sendable and cannot be static storage).
    static func parseISO8601(_ text: String) -> Date? {
        let withFractional = ISO8601DateFormatter()
        withFractional.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        if let date = withFractional.date(from: text) { return date }
        let fallback = ISO8601DateFormatter()
        fallback.formatOptions = [.withInternetDateTime]
        return fallback.date(from: text)
    }
}
