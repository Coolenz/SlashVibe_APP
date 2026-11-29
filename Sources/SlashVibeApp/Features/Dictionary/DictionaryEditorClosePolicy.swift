import SlashVibeDomain

enum DictionaryEditorClosePolicy {
    static func requiresConfirmation(
        text: String,
        originalText: String,
        failure: DictionaryEditorFailure?
    ) -> Bool {
        guard failure != .duplicateWord else { return false }
        return UserDictionaryWord.normalize(text) != UserDictionaryWord.normalize(originalText)
    }
}
