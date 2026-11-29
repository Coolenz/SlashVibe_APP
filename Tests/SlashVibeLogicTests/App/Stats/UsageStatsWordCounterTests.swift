import Foundation
import Testing
import SlashVibeDomain

@Suite("UsageStatsWordCounter")
struct UsageStatsWordCounterTests {
    struct Row: Sendable {
        let text: String
        let expected: Int
    }

    /// Word-count matrix: English split on whitespace, Chinese counted per character, mixed adds up.
    @Test(arguments: [
        Row(text: "hello world", expected: 2),
        Row(text: "\u{4F60}\u{597D}\u{4E16}\u{754C}", expected: 4),
        Row(text: "hello \u{4E16}\u{754C}", expected: 3),
    ])
    func wordCountFollowsScriptRules(_ row: Row) {
        #expect(UsageStatsWordCounter.wordCount(in: row.text) == row.expected)
    }

}
