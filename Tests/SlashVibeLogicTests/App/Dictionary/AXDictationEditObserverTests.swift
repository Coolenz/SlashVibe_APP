import Testing
@testable import SlashVibeInfrastructure

@Suite
struct AXDictationEditObserverTests {
    typealias Baseline = AXDictationEditObserver.Baseline

    struct Row: Sendable {
        let field: String
        let pasted: String
        let caretAtEnd: Bool
        let expectsNil: Bool
        let expectedBefore: String?
        let expectedAfter: String?
    }

    /// Paste placement matrix: duplicated text finds the second run by the caret; without a caret the paste must be unique; unique without a caret still establishes a baseline.
    @Test(arguments: [
        Row(field: "ask Shunade. ask Shunade.", pasted: "ask Shunade.", caretAtEnd: true,
            expectsNil: false, expectedBefore: "ask Shunade. ", expectedAfter: ""),
        Row(field: "hi hi", pasted: "hi", caretAtEnd: false,
            expectsNil: true, expectedBefore: nil, expectedAfter: nil),
        Row(field: "Dear team, ask Shunade today", pasted: "ask Shunade", caretAtEnd: false,
            expectsNil: false, expectedBefore: nil, expectedAfter: nil),
    ])
    func baselineFindsThePasteAtTheCaretOrByUniqueness(_ row: Row) throws {
        let baseline = Baseline(
            field: row.field,
            pasted: row.pasted,
            caret: row.caretAtEnd ? row.field.utf16.count : nil
        )
        if row.expectsNil {
            #expect(baseline == nil)
            return
        }
        let found = try #require(baseline)
        if let before = row.expectedBefore {
            #expect(found.before == before)
        }
        if let after = row.expectedAfter {
            #expect(found.after == after)
            #expect(found.after.isEmpty)
        }
    }

    @Test func recoversTheEditedSpanBetweenTheUntouchedContext() throws {
        let baseline = try #require(Baseline(field: "Dear team, ask Shunade today. Thanks", pasted: "ask Shunade today.", caret: nil))
        #expect(baseline.correctedPastedText(in: "Dear team, ask Sinead today. Thanks") == "ask Sinead today.")
        // Surrounding text was modified and the anchor cannot be found: give up, do not guess.
        #expect(baseline.correctedPastedText(in: "Hello all, ask Sinead today. Cheers") == nil)
    }

    @Test func worksForChineseAndAFieldThatHoldsOnlyThePaste() throws {
        let baseline = try #require(Baseline(field: "\u{628A}\u{8FD9}\u{4E2A}\u{4EA4}\u{7ED9}\u{6597}\u{5B9D}\u{5904}\u{7406}", pasted: "\u{628A}\u{8FD9}\u{4E2A}\u{4EA4}\u{7ED9}\u{6597}\u{5B9D}\u{5904}\u{7406}", caret: 9)) // Chinese dictation text: replace a misrecognized word and correct the pasted text
        #expect(baseline.correctedPastedText(in: "\u{628A}\u{8FD9}\u{4E2A}\u{4EA4}\u{7ED9}\u{8C46}\u{5305}\u{5904}\u{7406}") == "\u{628A}\u{8FD9}\u{4E2A}\u{4EA4}\u{7ED9}\u{8C46}\u{5305}\u{5904}\u{7406}")
    }
}
