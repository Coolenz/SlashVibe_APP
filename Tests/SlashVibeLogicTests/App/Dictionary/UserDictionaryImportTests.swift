import Foundation
import Testing
import SlashVibeDomain

@Suite("UserDictionaryImport")
struct UserDictionaryImportTests {
    struct Row: Sendable {
        let text: String
        let existingWords: [String]
        let remainingCapacity: Int
        let expectedStatuses: [UserDictionaryImport.CandidateStatus]
        let expectedWords: [String]?
        let expectedAddedWords: [String]
        let expectedAddedCount: Int?
        let expectedDuplicateCount: Int?
        let usesTooLongWord: Bool
    }

    /// Classification matrix: new/duplicate, whitespace normalization, case and diacritic dedup, longest first, capacity consumed only by additions.
    @Test(arguments: [
        Row(text: "pull request\nKubernetes", existingWords: ["kubernetes"], remainingCapacity: 10,
            expectedStatuses: [.added, .duplicate], expectedWords: nil,
            expectedAddedWords: ["pull request"], expectedAddedCount: 1, expectedDuplicateCount: 1,
            usesTooLongWord: false),
        Row(text: "\n  code   review  \r\n\r\n   \nstandup", existingWords: [], remainingCapacity: 10,
            expectedStatuses: [.added, .added], expectedWords: ["code review", "standup"],
            expectedAddedWords: ["code review", "standup"], expectedAddedCount: nil, expectedDuplicateCount: nil,
            usesTooLongWord: false),
        Row(text: "KUBERNETES\ncafé", existingWords: ["Kubernetes", "cafe"], remainingCapacity: 10,
            expectedStatuses: [.duplicate, .duplicate], expectedWords: nil,
            expectedAddedWords: [], expectedAddedCount: nil, expectedDuplicateCount: nil,
            usesTooLongWord: false),
        Row(text: "", existingWords: [], remainingCapacity: 10,
            expectedStatuses: [.tooLong, .tooLong], expectedWords: nil,
            expectedAddedWords: [], expectedAddedCount: nil, expectedDuplicateCount: nil,
            usesTooLongWord: true),
        Row(text: "one\ntwo\nthree\nKubernetes\nfour", existingWords: ["kubernetes"], remainingCapacity: 2,
            expectedStatuses: [.added, .added, .overLimit, .duplicate, .overLimit], expectedWords: nil,
            expectedAddedWords: ["one", "two"], expectedAddedCount: nil, expectedDuplicateCount: nil,
            usesTooLongWord: false),
    ])
    func classifiesAgainstExistingDictionaryAndCapacity(_ row: Row) {
        let text: String
        if row.usesTooLongWord {
            let longWord = String(repeating: "a", count: UserDictionaryLimit.maxCharactersPerWord + 1)
            text = longWord + "\n" + longWord
        } else {
            text = row.text
        }
        let plan = UserDictionaryImport.makePlan(
            fileName: "words.txt",
            text: text,
            existingWords: row.existingWords,
            remainingCapacity: row.remainingCapacity
        )
        #expect(plan.candidates.map(\.status) == row.expectedStatuses)
        if let expectedWords = row.expectedWords {
            #expect(plan.candidates.map(\.word) == expectedWords)
        }
        #expect(plan.addedWords == row.expectedAddedWords)
        if let expectedAddedCount = row.expectedAddedCount {
            #expect(plan.addedCount == expectedAddedCount)
        }
        if let expectedDuplicateCount = row.expectedDuplicateCount {
            #expect(plan.duplicateCount == expectedDuplicateCount)
        }
    }

    @Test
    func addedWordsKeepFileOrder() {
        let plan = UserDictionaryImport.makePlan(
            fileName: "words.txt",
            text: "alpha\nbeta\ngamma",
            existingWords: [],
            remainingCapacity: 10
        )

        #expect(plan.addedWords == ["alpha", "beta", "gamma"])
    }

}
