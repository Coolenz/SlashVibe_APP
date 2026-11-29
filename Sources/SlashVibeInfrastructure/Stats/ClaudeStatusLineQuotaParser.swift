import Foundation
import SlashVibeDomain
import SlashVibeDeviceProtocols

/// The subscription windows of the Claude Code statusLine; context_window (context usage) and credentials are not consumed.
/// Official contract: https://code.claude.com/docs/en/statusline#rate-limit-usage
public enum ClaudeStatusLineQuotaParser {
    public static let agentID = "claude-code"

    public static func parse(_ data: Data, observedAt: Date) -> AgentQuotaSnapshot? {
        guard let body = try? JSONDecoder().decode(Body.self, from: data),
              !body.sessionID.isEmpty else { return nil }
        return AgentQuotaSnapshot(
            agentId: agentID,
            observedAt: observedAt,
            primary: window(body.rateLimits?.fiveHour, minutes: 300, now: observedAt),
            secondary: window(body.rateLimits?.sevenDay, minutes: 10_080, now: observedAt)
        )
    }

    private static func window(_ body: Window?, minutes: Int, now: Date) -> AgentQuotaWindow? {
        guard let body, body.usedPercentage.isFinite,
              (0...100).contains(body.usedPercentage),
              body.resetsAt.isFinite else { return nil }
        let reset = Date(timeIntervalSince1970: body.resetsAt)
        guard reset > now else { return nil }
        return AgentQuotaWindow(usedPercent: body.usedPercentage, windowMinutes: minutes, resetsAt: reset)
    }

    private struct Body: Decodable {
        let sessionID: String
        let rateLimits: Limits?

        enum CodingKeys: String, CodingKey {
            case sessionID = "session_id"
            case rateLimits = "rate_limits"
        }
    }

    private struct Limits: Decodable {
        let fiveHour: Window?
        let sevenDay: Window?

        enum CodingKeys: String, CodingKey {
            case fiveHour = "five_hour"
            case sevenDay = "seven_day"
        }

        init(from decoder: Decoder) throws {
            let container = try decoder.container(keyedBy: CodingKeys.self)
            // The two windows are independently usable; a missing single window or a format change does not wipe the other.
            fiveHour = try? container.decodeIfPresent(Window.self, forKey: .fiveHour)
            sevenDay = try? container.decodeIfPresent(Window.self, forKey: .sevenDay)
        }
    }

    private struct Window: Decodable {
        let usedPercentage: Double
        let resetsAt: Double

        enum CodingKeys: String, CodingKey {
            case usedPercentage = "used_percentage"
            case resetsAt = "resets_at"
        }
    }
}
