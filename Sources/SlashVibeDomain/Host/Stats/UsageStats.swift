import Foundation

public struct MonthlyUsageStats: Sendable, Equatable {
    public var voiceSessionCount: Int
    public var voiceTotalDuration: TimeInterval
    public var voiceTotalWords: Int
    public var tokenInputCount: Int
    public var tokenOutputCount: Int
    public var tokenTotalCount: Int
    public var promptCount: Int

    public init(
        voiceSessionCount: Int = 0,
        voiceTotalDuration: TimeInterval = 0,
        voiceTotalWords: Int = 0,
        tokenInputCount: Int = 0,
        tokenOutputCount: Int = 0,
        tokenTotalCount: Int = 0,
        promptCount: Int = 0
    ) {
        self.voiceSessionCount = voiceSessionCount
        self.voiceTotalDuration = voiceTotalDuration
        self.voiceTotalWords = voiceTotalWords
        self.tokenInputCount = tokenInputCount
        self.tokenOutputCount = tokenOutputCount
        self.tokenTotalCount = tokenTotalCount
        self.promptCount = promptCount
    }
}

/// Persisted token total for one provider in the current reporting month.
/// This is usage truth, distinct from subscription quota windows.
public struct ProviderTokenUsageSnapshot: Sendable, Equatable {
    public var provider: String
    public var totalTokens: Int
    public var updatedAt: Date?

    public init(provider: String, totalTokens: Int, updatedAt: Date? = nil) {
        self.provider = provider
        self.totalTokens = max(0, totalTokens)
        self.updatedAt = updatedAt
    }
}

public protocol ProviderTokenUsageSource: Sendable {
    func monthlyTokenUsage(provider: String, at date: Date) async throws
        -> ProviderTokenUsageSnapshot?
}

public protocol UsageStatsStore: Sendable {
    func recordVoiceSession(at: Date, duration: TimeInterval, wordCount: Int) async throws
    /// Token usage is accumulated per "month × provider" (runtime observation basis: consumers submit only increments;
    /// persistence semantics = atomically add to the current month's row, with the booking time determining the month).
    func addTokenUsage(
        provider: String,
        at date: Date,
        inputTokens: Int,
        outputTokens: Int,
        totalTokens: Int,
        promptCount: Int
    ) async throws
    func monthlyStats(at: Date) async throws -> MonthlyUsageStats
}

/// Mixed-language word counter so "words per minute" stays accurate for both
/// Chinese (where one ideograph ≈ one word) and English (where words are
/// whitespace-separated). Without this, English dictation would be counted by
/// character and inflate WPM roughly 5x.
public enum UsageStatsWordCounter {
    public static func wordCount(in text: String) -> Int {
        var count = 0
        var inWord = false
        for scalar in text.unicodeScalars {
            if isCJKIdeographic(scalar) {
                if inWord { count += 1; inWord = false }
                count += 1
            } else if isWordCharacter(scalar) {
                if !inWord { inWord = true }
            } else {
                if inWord { count += 1; inWord = false }
            }
        }
        if inWord { count += 1 }
        return count
    }

    private static func isCJKIdeographic(_ scalar: Unicode.Scalar) -> Bool {
        let v = scalar.value
        if (0x4E00...0x9FFF).contains(v) { return true } // CJK Unified Ideographs
        if (0x3400...0x4DBF).contains(v) { return true } // CJK Extension A
        if (0xF900...0xFAFF).contains(v) { return true } // CJK Compatibility Ideographs
        if (0x20000...0x2FFFF).contains(v) { return true } // CJK Supplementary (Ext B+)
        if (0x3040...0x309F).contains(v) { return true } // Hiragana
        if (0x30A0...0x30FF).contains(v) { return true } // Katakana
        if (0xAC00...0xD7AF).contains(v) { return true } // Hangul Syllables
        if (0x1100...0x11FF).contains(v) { return true } // Hangul Jamo
        if (0x3130...0x318F).contains(v) { return true } // Hangul Compatibility Jamo
        return false
    }

    private static func isWordCharacter(_ scalar: Unicode.Scalar) -> Bool {
        if scalar.properties.isAlphabetic { return true }
        if scalar.properties.numericType != nil { return true }
        if scalar == "'" || scalar == "\u{2019}" { return true } // keep contractions together
        return false
    }
}
