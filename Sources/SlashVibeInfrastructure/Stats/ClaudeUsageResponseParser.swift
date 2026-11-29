import Foundation
import SlashVibeDomain
import SlashVibeDeviceProtocols

enum ClaudeUsageResponseParser {
    static func parse(_ data: Data, now: Date) throws -> AgentQuotaSnapshot {
        guard data.count <= 65_536,
              let body = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              body.keys.contains("five_hour") || body.keys.contains("seven_day") else {
            throw ClaudeDesktopUsageCacheReader.Failure.invalidData
        }
        func window(_ key: String, minutes: Int) -> AgentQuotaWindow? {
            guard let value = body[key] as? [String: Any],
                  let percentage = value["utilization"] as? NSNumber,
                  CFGetTypeID(percentage) != CFBooleanGetTypeID(),
                  percentage.doubleValue.isFinite, (0...100).contains(percentage.doubleValue),
                  let timestamp = value["resets_at"] as? String else { return nil }
            let formatter = ISO8601DateFormatter()
            formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
            let fractionalDate = formatter.date(from: timestamp)
            formatter.formatOptions = [.withInternetDateTime]
            guard let reset = fractionalDate ?? formatter.date(from: timestamp), reset > now else { return nil }
            return AgentQuotaWindow(usedPercent: percentage.doubleValue, windowMinutes: minutes, resetsAt: reset)
        }
        return AgentQuotaSnapshot(
            agentId: ClaudeStatusLineQuotaParser.agentID, observedAt: now,
            primary: window("five_hour", minutes: 300), secondary: window("seven_day", minutes: 10_080)
        )
    }

}
