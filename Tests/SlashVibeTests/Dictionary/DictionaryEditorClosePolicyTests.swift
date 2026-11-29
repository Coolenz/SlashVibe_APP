import Testing
@testable import SlashVibeApp

@Suite
struct DictionaryEditorClosePolicyTests {
    struct CloseRow: CustomTestStringConvertible, Sendable {
        let name: String
        let text: String
        let originalText: String
        let failure: DictionaryEditorFailure
        let requiresConfirmation: Bool

        var testDescription: String { name }
    }

    @Test(arguments: [
        CloseRow(
            name: "rejected duplicate closes a fresh word without prompting",
            text: "SlashVibe", originalText: "", failure: .duplicateWord,
            requiresConfirmation: false),
        CloseRow(
            name: "rejected duplicate closes an edited word without prompting",
            text: "Existing word", originalText: "Original word", failure: .duplicateWord,
            requiresConfirmation: false),
        CloseRow(
            name: "failed save keeps discard protection",
            text: "Changed word", originalText: "Original word", failure: .persistence,
            requiresConfirmation: true),
    ])
    func closePolicyFollowsSaveFailure(row: CloseRow) {
        #expect(DictionaryEditorClosePolicy.requiresConfirmation(
            text: row.text, originalText: row.originalText, failure: row.failure
        ) == row.requiresConfirmation)
    }
}
