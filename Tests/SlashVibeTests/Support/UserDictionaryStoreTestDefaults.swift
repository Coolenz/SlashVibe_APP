import Foundation
import SlashVibeDomain

/// Most dictionary store test doubles do not care about auto-add to the dictionary: by default auto words are added as ordinary words and there are no deleted auto words.
/// Effective only in the test module; the production SQLite store has its own implementation.
extension UserDictionaryStore {
    func addLearnedWord(_ word: String) async throws -> UserDictionaryEntry { try await addWord(word) }
    func rejectedLearnedKeys() async throws -> Set<String> { [] }
    func rejectLearnedWord(key: String) async throws {}
}
