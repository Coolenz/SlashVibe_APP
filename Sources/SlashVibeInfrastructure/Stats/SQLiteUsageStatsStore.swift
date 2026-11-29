import Foundation
import SlashVibeDomain

public enum SQLiteUsageStatsStoreError: Error, Equatable, Sendable {
    case openFailed(String)
    case schemaFailed(String)
    case prepareFailed(String)
    case bindFailed
    case stepFailed(String)
}

public actor SQLiteUsageStatsStore: UsageStatsStore, ProviderTokenUsageSource {
    private let database: AppSQLiteDatabase
    private let calendar: Calendar

    public init(
        database: AppSQLiteDatabase,
        calendar: Calendar = .current
    ) {
        self.database = database
        self.calendar = calendar
    }

    /// Convenience initializer for tests / standalone scenarios: opens a dedicated temporary database.
    /// App entry composition root must go through `init(database:)`, ensuring the whole app has only one shared connection.
    public init(
        databaseURL: URL = AppDatabasePaths.defaultStoreURL(),
        calendar: Calendar = .current
    ) throws {
        self.database = try AppSQLiteDatabase(databaseURL: databaseURL)
        self.calendar = calendar
    }

    public func recordVoiceSession(
        at date: Date,
        duration: TimeInterval,
        wordCount: Int
    ) async throws {
        let periodKey = Self.periodKey(for: date, calendar: calendar)
        let normalizedDuration = max(0, duration)
        let normalizedWordCount = max(0, wordCount)
        let sql = """
        INSERT INTO voice_stats (
            period_key, voice_session_count, voice_total_duration_ms, voice_total_words
        ) VALUES (?, 1, ?, ?)
        ON CONFLICT(period_key) DO UPDATE SET
            voice_session_count = voice_session_count + 1,
            voice_total_duration_ms = voice_total_duration_ms + excluded.voice_total_duration_ms,
            voice_total_words = voice_total_words + excluded.voice_total_words;
        """
        try await executeUpdate(
            sql: sql,
            bindings: [
                .text(periodKey),
                .double(normalizedDuration * 1_000),
                .int(Int64(normalizedWordCount)),
            ]
        )
    }

    public func addTokenUsage(
        provider: String,
        at date: Date,
        inputTokens: Int,
        outputTokens: Int,
        totalTokens: Int,
        promptCount: Int
    ) async throws {
        let periodKey = Self.periodKey(for: date, calendar: calendar)
        let normalizedProvider = provider.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let normalizedInput = max(0, inputTokens)
        let normalizedOutput = max(0, outputTokens)
        let normalizedTotal = max(0, totalTokens)
        let normalizedPromptCount = max(0, promptCount)
        let updatedAt = date.timeIntervalSince1970
        let sql = """
        INSERT INTO token_monthly_usage (
            period_key, provider, input_tokens, output_tokens, total_tokens, prompt_count, updated_at
        ) VALUES (?, ?, ?, ?, ?, ?, ?)
        ON CONFLICT(period_key, provider) DO UPDATE SET
            input_tokens = input_tokens + excluded.input_tokens,
            output_tokens = output_tokens + excluded.output_tokens,
            total_tokens = total_tokens + excluded.total_tokens,
            prompt_count = prompt_count + excluded.prompt_count,
            updated_at = excluded.updated_at;
        """
        try await executeUpdate(
            sql: sql,
            bindings: [
                .text(periodKey),
                .text(normalizedProvider),
                .int(Int64(normalizedInput)),
                .int(Int64(normalizedOutput)),
                .int(Int64(normalizedTotal)),
                .int(Int64(normalizedPromptCount)),
                .double(updatedAt),
            ]
        )
    }

    public func monthlyStats(at date: Date) async throws -> MonthlyUsageStats {
        let periodKey = Self.periodKey(for: date, calendar: calendar)
        let voiceStats = try await queryVoiceStats(periodKey: periodKey)
        let tokenStats = try await queryTokenStats(periodKey: periodKey)
        return MonthlyUsageStats(
            voiceSessionCount: voiceStats.sessionCount,
            voiceTotalDuration: voiceStats.totalDuration,
            voiceTotalWords: voiceStats.totalWords,
            tokenInputCount: tokenStats.inputCount,
            tokenOutputCount: tokenStats.outputCount,
            tokenTotalCount: tokenStats.totalCount,
            promptCount: tokenStats.promptCount
        )
    }

    public func monthlyTokenUsage(
        provider: String,
        at date: Date
    ) async throws -> ProviderTokenUsageSnapshot? {
        let normalizedProvider = provider.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !normalizedProvider.isEmpty else { return nil }
        let periodKey = Self.periodKey(for: date, calendar: calendar)
        let sql = """
        SELECT
            COALESCE(total_tokens, 0),
            updated_at
        FROM token_monthly_usage
        WHERE period_key = ? AND LOWER(provider) = ?;
        """
        do {
            guard let row = try await database.query(
                sql,
                bindings: [.text(periodKey), .text(normalizedProvider)]
            ).first else {
                return nil
            }
            return ProviderTokenUsageSnapshot(
                provider: normalizedProvider,
                totalTokens: row.intValue(at: 0) ?? 0,
                updatedAt: row.doubleValue(at: 1).map(Date.init(timeIntervalSince1970:))
            )
        } catch {
            throw map(error)
        }
    }

    private struct TokenStatsRow {
        var inputCount: Int
        var outputCount: Int
        var totalCount: Int
        var promptCount: Int
    }

    private func queryTokenStats(periodKey: String) async throws -> TokenStatsRow {
        let sql = """
        SELECT
            COALESCE(SUM(input_tokens), 0),
            COALESCE(SUM(output_tokens), 0),
            COALESCE(SUM(total_tokens), 0),
            COALESCE(SUM(prompt_count), 0)
        FROM token_monthly_usage
        WHERE period_key = ?;
        """
        do {
            let rows = try await database.query(sql, bindings: [.text(periodKey)])
            guard let row = rows.first else {
                return TokenStatsRow(inputCount: 0, outputCount: 0, totalCount: 0, promptCount: 0)
            }
            return TokenStatsRow(
                inputCount: row.intValue(at: 0) ?? 0,
                outputCount: row.intValue(at: 1) ?? 0,
                totalCount: row.intValue(at: 2) ?? 0,
                promptCount: row.intValue(at: 3) ?? 0
            )
        } catch {
            throw map(error)
        }
    }

    private struct VoiceStatsRow {
        var sessionCount: Int
        var totalDuration: TimeInterval
        var totalWords: Int
    }

    private func queryVoiceStats(periodKey: String) async throws -> VoiceStatsRow {
        let sql = """
        SELECT
            COALESCE(voice_session_count, 0),
            COALESCE(voice_total_duration_ms, 0),
            COALESCE(voice_total_words, 0)
        FROM voice_stats
        WHERE period_key = ?;
        """
        do {
            let rows = try await database.query(sql, bindings: [.text(periodKey)])
            guard let row = rows.first else {
                return VoiceStatsRow(sessionCount: 0, totalDuration: 0, totalWords: 0)
            }
            return VoiceStatsRow(
                sessionCount: row.intValue(at: 0) ?? 0,
                totalDuration: (row.doubleValue(at: 1) ?? 0) / 1_000,
                totalWords: row.intValue(at: 2) ?? 0
            )
        } catch {
            throw map(error)
        }
    }

    private func executeUpdate(sql: String, bindings: [SQLiteBindingValue]) async throws {
        do {
            try await database.execute(sql, bindings: bindings)
        } catch {
            throw map(error)
        }
    }

    private func map(_ error: Error) -> SQLiteUsageStatsStoreError {
        guard let databaseError = error as? AppSQLiteDatabaseError else {
            return .stepFailed(error.localizedDescription)
        }
        switch databaseError {
        case .openFailed(let message):
            return .openFailed(message)
        case .schemaFailed(let message):
            return .schemaFailed(message)
        case .prepareFailed(let message):
            return .prepareFailed(message)
        case .bindFailed:
            return .bindFailed
        case .stepFailed(let message):
            return .stepFailed(message)
        case .invalidValue:
            return .stepFailed("SQLite returned an unexpected value")
        }
    }

    private static func periodKey(for date: Date, calendar: Calendar) -> String {
        let components = calendar.dateComponents([.year, .month], from: date)
        let year = components.year ?? 0
        let month = components.month ?? 0
        return String(format: "%04d-%02d", year, month)
    }
}
