import Foundation
import SlashVibeDomain
import SlashVibeInfrastructure
import Testing

@Suite struct ClaudeStatusLineQuotaParserTests {
    private let now = Date(timeIntervalSince1970: 1_800_000_000)

    @Test func subscriptionWindowsUsePercentAndEpochSeconds() throws {
        let snapshot = try #require(parse("""
        {"session_id":"s1","context_window":{"used_percentage":99},"rate_limits":{
          "five_hour":{"used_percentage":0.5,"resets_at":1800000600},
          "seven_day":{"used_percentage":41.2,"resets_at":1800100000}}}
        """))
        #expect(snapshot.agentId == "claude-code")
        #expect(snapshot.observedAt == now)
        #expect(snapshot.primary == AgentQuotaWindow(
            usedPercent: 0.5, windowMinutes: 300, resetsAt: now.addingTimeInterval(600)
        ))
        #expect(snapshot.secondary?.usedPercent == 41.2)
        #expect(snapshot.secondary?.windowMinutes == 10_080)
    }

    @Test(arguments: [
        "null", "{}", "{\"used_percentage\":-1,\"resets_at\":1800000600}",
        "{\"used_percentage\":101,\"resets_at\":1800000600}",
        "{\"used_percentage\":23,\"resets_at\":1800000000}",
        "{\"used_percentage\":23,\"resets_at\":\"2026-09-07T00:00:00Z\"}",
        "{\"utilization\":23,\"resets_at\":1800000600}"
    ])
    func invalidOrExpiredWindowDoesNotEraseOtherWindow(window: String) throws {
        let snapshot = try #require(parse("""
        {"session_id":"s1","rate_limits":{"five_hour":\(window),
        "seven_day":{"used_percentage":0,"resets_at":1800100000}}}
        """))
        #expect(snapshot.primary == nil)
        #expect(snapshot.secondary?.usedPercent == 0)
    }

    @Test(arguments: ["", ",\"rate_limits\":null", ",\"rate_limits\":{}"])
    func absentLimitsAreUnavailableRatherThanZero(suffix: String) throws {
        let snapshot = try #require(parse("{\"session_id\":\"s1\"\(suffix)}"))
        #expect(snapshot.primary == nil)
        #expect(snapshot.secondary == nil)
    }

    @Test(arguments: ["not json", "{}", "{\"session_id\":\"\"}", "{\"session_id\":3}"])
    func invalidPayloadIsRejected(json: String) {
        #expect(parse(json) == nil)
    }

    private func parse(_ json: String) -> AgentQuotaSnapshot? {
        ClaudeStatusLineQuotaParser.parse(Data(json.utf8), observedAt: now)
    }
}
