import Foundation
import Testing
@testable import SlashVibeInfrastructure
import SlashVibeDomain

@Suite("SQLiteUsageStatsStore")
struct SQLiteUsageStatsStoreTests {
    /// Monthly aggregation and month isolation: the same month accumulates, different months do not affect each other.
    @Test
    func monthlyStatsAccumulateWithinMonthAndIsolateAcrossMonths() async throws {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("usage-stats-\(UUID().uuidString).sqlite")
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: 0)!
        let june = Date(timeIntervalSince1970: 1_771_468_800) // 2026-06-01 UTC
        let july = Date(timeIntervalSince1970: 1_773_139_200) // 2026-07-01 UTC

        let store = try SQLiteUsageStatsStore(databaseURL: url, calendar: calendar)
        try await store.recordVoiceSession(at: june, duration: 10, wordCount: 50)
        try await store.recordVoiceSession(at: july, duration: 30, wordCount: 120)
        try await store.recordVoiceSession(at: july.addingTimeInterval(120), duration: 45, wordCount: 80)

        let juneStats = try await store.monthlyStats(at: june)
        let julyStats = try await store.monthlyStats(at: july)

        #expect(juneStats.voiceSessionCount == 1)
        #expect(juneStats.voiceTotalDuration == 10)
        #expect(juneStats.voiceTotalWords == 50)
        #expect(julyStats.voiceSessionCount == 2)
        #expect(julyStats.voiceTotalDuration == 75)
        #expect(julyStats.voiceTotalWords == 200)
    }

    @Test
    func tokenUsageAccumulatesIntoMonthlyRow() async throws {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("usage-stats-\(UUID().uuidString).sqlite")
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: 0)!
        let july = Date(timeIntervalSince1970: 1_772_000_000)
        let august = Date(timeIntervalSince1970: 1_774_627_200)

        let store = try SQLiteUsageStatsStore(databaseURL: url, calendar: calendar)
        // Runtime scope: each batch delivers only increments, and the store accumulates atomically per "month × provider".
        try await store.addTokenUsage(
            provider: "codex",
            at: july,
            inputTokens: 1_000,
            outputTokens: 200,
            totalTokens: 1_200,
            promptCount: 3
        )
        try await store.addTokenUsage(
            provider: "claude",
            at: july,
            inputTokens: 500,
            outputTokens: 100,
            totalTokens: 600,
            promptCount: 2
        )
        try await store.addTokenUsage(
            provider: "codex",
            at: july,
            inputTokens: 800,
            outputTokens: 160,
            totalTokens: 960,
            promptCount: 2
        )
        try await store.addTokenUsage(
            provider: "claude",
            at: august,
            inputTokens: 100,
            outputTokens: 20,
            totalTokens: 120,
            promptCount: 1
        )

        let julyStats = try await store.monthlyStats(at: july)
        let augustStats = try await store.monthlyStats(at: august)

        #expect(julyStats.tokenInputCount == 2_300)
        #expect(julyStats.tokenOutputCount == 460)
        #expect(julyStats.tokenTotalCount == 2_760)
        #expect(julyStats.promptCount == 7)
        #expect(augustStats.tokenTotalCount == 120)
        #expect(augustStats.promptCount == 1)
    }

    @Test
    func readsCurrentMonthTokenUsageByProvider() async throws {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("usage-stats-\(UUID().uuidString).sqlite")
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: 0)!
        let july = Date(timeIntervalSince1970: 1_772_000_000)

        let store = try SQLiteUsageStatsStore(databaseURL: url, calendar: calendar)
        try await store.addTokenUsage(
            provider: "codex",
            at: july,
            inputTokens: 800,
            outputTokens: 200,
            totalTokens: 1_000,
            promptCount: 1
        )
        let latest = july.addingTimeInterval(60)
        try await store.addTokenUsage(
            provider: "CODEX",
            at: latest,
            inputTokens: 1_600,
            outputTokens: 400,
            totalTokens: 2_000,
            promptCount: 2
        )
        try await store.addTokenUsage(
            provider: "claude",
            at: latest,
            inputTokens: 4_000,
            outputTokens: 1_000,
            totalTokens: 5_000,
            promptCount: 3
        )

        let codex = try await store.monthlyTokenUsage(provider: " Codex ", at: july)
        let missing = try await store.monthlyTokenUsage(provider: "gemini", at: july)

        #expect(codex?.provider == "codex")
        #expect(codex?.totalTokens == 3_000)
        #expect(codex?.updatedAt == latest)
        #expect(missing == nil)
    }
}
