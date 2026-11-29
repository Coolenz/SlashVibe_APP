import Foundation
import Testing
import SlashVibeDomain

@Suite("UserDictionaryWord")
struct UserDictionaryWordTests {

    @Test
    func duplicateKeyIsCaseAndDiacriticInsensitive() {
        #expect(
            UserDictionaryWord.duplicateKey(for: "SlashVibe")
                == UserDictionaryWord.duplicateKey(for: "slashvibe")
        )
        #expect(
            UserDictionaryWord.duplicateKey(for: "café")
                == UserDictionaryWord.duplicateKey(for: "Cafe")
        )
    }

    @Test
    func validationReportsExpectedErrors() {
        #expect(
            UserDictionaryWord.validationError(for: "   ", existingKeys: [])
                == .emptyWord
        )
        #expect(
            UserDictionaryWord.validationError(
                for: String(repeating: "a", count: 31),
                existingKeys: []
            ) == .wordTooLong(limit: 30)
        )
        #expect(
            UserDictionaryWord.validationError(
                for: "SlashVibe",
                existingKeys: ["slashvibe"]
            ) == .duplicateWord
        )
        #expect(
            UserDictionaryWord.validationError(
                for: "SlashVibe",
                existingKeys: ["slashvibe"],
                ignoringKey: "slashvibe"
            ) == nil
        )
    }
}
