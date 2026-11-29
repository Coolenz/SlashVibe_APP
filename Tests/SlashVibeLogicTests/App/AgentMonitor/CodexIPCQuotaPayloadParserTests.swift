import Foundation
import SlashVibeDomain
import SlashVibeInfrastructure
import Testing

/// Parsing verification for `CodexIPCQuotaPayloadParser` (synthetic `account/rateLimits/updated` frames).
@Suite struct CodexIPCQuotaPayloadParserTests {

    @Test func parsesPrimarySecondaryCreditsPlanType() throws {
        let payload = frame(rateLimits: [
            "limit_id": "codex",
            "plan_type": "pro",
            "credits": 123.0,
            "primary": [
                "used_percent": 42.0,
                "window_minutes": 300,
                "resets_at": "2026-08-27T20:00:00Z",
            ] as [String: Any],
            "secondary": [
                "used_percent": 60.0,
                "window_minutes": 10080,
                "resets_at": "2026-09-01T00:00:00Z",
            ] as [String: Any],
        ])

        let snapshot = try #require(CodexIPCQuotaPayloadParser.parse(payload: payload, observedAt: Date(timeIntervalSince1970: 0)))

        #expect(snapshot.agentId == "codex")
        #expect(snapshot.planType == "pro")
        #expect(snapshot.credits == 123.0)

        let primary = try #require(snapshot.primary)
        #expect(primary.usedPercent == 42.0)
        #expect(primary.windowMinutes == 300)
        let expectedResetsAt = ISO8601DateFormatter()
        expectedResetsAt.formatOptions = [.withInternetDateTime]
        #expect(primary.resetsAt == expectedResetsAt.date(from: "2026-08-27T20:00:00Z"))

        let secondary = try #require(snapshot.secondary)
        #expect(secondary.usedPercent == 60.0)
        #expect(secondary.windowMinutes == 10080)
    }

    @Test func returnsNilForNonRateLimitFrames() {
        // Non-rate-limit method: not parsed.
        let wrongMethod = frame(method: "thread/tokenUsage/updated", rateLimits: [:])
        #expect(CodexIPCQuotaPayloadParser.parse(payload: wrongMethod) == nil)
        // Non-broadcast (response frame): likewise not parsed.
        let nonBroadcast = Data("""
            {"type":"response","requestId":"x","resultType":"success"}
            """.utf8)
        #expect(CodexIPCQuotaPayloadParser.parse(payload: nonBroadcast) == nil)
    }

    @Test func nullWindowsProduceNilOptionals() throws {
        // All null: the snapshot is still returned (agentId/source/observedAt valid), but primary/secondary/credits/planType are nil.
        let payload = frame(rateLimits: [
            "limit_id": "codex",
            "plan_type": NSNull(),
            "credits": NSNull(),
            "primary": NSNull(),
            "secondary": NSNull(),
        ] as [String: Any])
        let snap = try #require(CodexIPCQuotaPayloadParser.parse(payload: payload))
        #expect(snap.primary == nil)
        #expect(snap.secondary == nil)
        #expect(snap.credits == nil)
        #expect(snap.planType == nil)
    }

    @Test func integerUsedPercentParses() throws {
        // An integer used_percent (JSON integer) should also parse as Double.
        let payload = frame(rateLimits: [
            "primary": ["used_percent": 7] as [String: Any],
        ])
        let snap = try #require(CodexIPCQuotaPayloadParser.parse(payload: payload))
        #expect(snap.primary?.usedPercent == 7.0)
    }

    @Test func parsesReadResponseShapes() throws {
        let object: [String: Any] = [
            "id": "quota-1",
            "result": [
                "rateLimits": [
                    "credits": ["balance": "0", "hasCredits": false, "unlimited": false],
                    "planType": "plus",
                    "primary": [
                        "usedPercent": 47,
                        "windowDurationMins": 300,
                        "resetsAt": 1_788_003_766,
                    ],
                    "secondary": [
                        "usedPercent": 28,
                        "windowDurationMins": 10_080,
                        "resetsAt": 1_788_516_085,
                    ],
                ] as [String: Any],
            ] as [String: Any],
        ]
        let payload = try JSONSerialization.data(withJSONObject: object)
        let snapshot = try #require(
            CodexIPCQuotaPayloadParser.parseReadResponse(
                payload: payload,
                observedAt: Date(timeIntervalSince1970: 0)
            )
        )

        #expect(snapshot.planType == "plus")
        #expect(snapshot.credits == 0)
        #expect(snapshot.primary?.usedPercent == 47)
        #expect(snapshot.primary?.windowMinutes == 300)
        #expect(snapshot.primary?.resetsAt == Date(timeIntervalSince1970: 1_788_003_766))
        #expect(snapshot.secondary?.usedPercent == 28)
        #expect(snapshot.secondary?.windowMinutes == 10_080)

        // IPC read response shape (snake_case `used_percent`, window fields missing):
        // same parse entry; a missing window falls to nil, not 0.
        let snakeCase: [String: Any] = [
            "type": "response",
            "requestId": "read-1",
            "resultType": "success",
            "result": [
                "rateLimits": [
                    "primary": ["used_percent": 12.5],
                    "secondary": ["used_percent": 4.0],
                ] as [String: Any],
            ] as [String: Any],
        ]
        let snakeSnapshot = try #require(
            CodexIPCQuotaPayloadParser.parseReadResponse(
                payload: try JSONSerialization.data(withJSONObject: snakeCase),
                observedAt: Date(timeIntervalSince1970: 0)
            )
        )
        #expect(snakeSnapshot.primary?.usedPercent == 12.5)
        #expect(snakeSnapshot.primary?.windowMinutes == nil)
        #expect(snakeSnapshot.secondary?.usedPercent == 4.0)
    }

    // MARK: - Helpers

    private func frame(
        method: String = "account/rateLimits/updated",
        rateLimits: [String: Any]
    ) -> Data {
        let object: [String: Any] = [
            "type": "broadcast",
            "method": method,
            "params": ["rate_limits": rateLimits] as [String: Any],
        ]
        return try! JSONSerialization.data(withJSONObject: object)
    }
}
