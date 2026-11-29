import Foundation

// Hot word limit and length convention (200 entries / 30 characters).
// The limit is tied to the ASR upstream budget: the Soniox context total budget of 10000 characters is shared by the hot word terms and
// the second-pass context.text, with 200×30 = 6000 as the cap, so hot words can never squeeze out the second-pass text budget (≥4000);
// typical users rarely use more than 100 entries. Length is counted by code point (same convention as the server's rune).
public enum UserDictionaryLimit {
    public static let maxWords = 200
    public static let maxCharactersPerWord = 30
}

public struct UserDictionaryEntry: Identifiable, Sendable, Equatable {
    /// Where a word comes from: added by the user (including imports), or learned automatically from the user's corrections to transcription results.
    public enum Origin: String, Sendable, Equatable {
        case manual
        case learned
    }

    public let id: Int64
    public let word: String
    public let createdAt: Date
    public let updatedAt: Date
    public let source: Origin

    public init(
        id: Int64,
        word: String,
        createdAt: Date,
        updatedAt: Date,
        source: Origin = .manual
    ) {
        self.id = id
        self.word = word
        self.createdAt = createdAt
        self.updatedAt = updatedAt
        self.source = source
    }
}

public struct UserDictionarySnapshot: Sendable, Equatable {
    public let entries: [UserDictionaryEntry]
    public let maxWords: Int
    public let maxCharactersPerWord: Int

    public init(
        entries: [UserDictionaryEntry],
        maxWords: Int = UserDictionaryLimit.maxWords,
        maxCharactersPerWord: Int = UserDictionaryLimit.maxCharactersPerWord
    ) {
        self.entries = entries
        self.maxWords = maxWords
        self.maxCharactersPerWord = maxCharactersPerWord
    }

    public var isFull: Bool {
        entries.count >= maxWords
    }

    public static let empty = UserDictionarySnapshot(entries: [])
}

public enum UserDictionaryError: Error, Sendable, Equatable {
    case emptyWord
    case wordTooLong(limit: Int)
    case duplicateWord
    case wordLimitReached(limit: Int)
    case entryNotFound
    case persistenceFailed
}

public protocol UserDictionaryStore: Sendable {
    func fetchEntries() async throws -> [UserDictionaryEntry]
    func addWord(_ word: String) async throws -> UserDictionaryEntry
    func insertWord(_ word: String, at index: Int) async throws -> UserDictionaryEntry
    func updateWord(id: Int64, word: String) async throws -> UserDictionaryEntry
    func deleteWord(id: Int64) async throws -> UserDictionaryEntry
    func fetchHotWords() async throws -> [String]
    /// Add an automatically learned word (source recorded as `.learned`), inserted at the front. Validation and limits are the same as `addWord`.
    func addLearnedWord(_ word: String) async throws -> UserDictionaryEntry
    /// Dedup keys of auto words the user has deleted: these words are not automatically added back (manual additions by the user are unaffected).
    func rejectedLearnedKeys() async throws -> Set<String>
    func rejectLearnedWord(key: String) async throws
}

public extension UserDictionaryStore {
    func fetchHotWords() async throws -> [String] {
        try await fetchEntries().map(\.word)
    }
}

public enum UserDictionaryWord {
    /// Trim leading and trailing whitespace and collapse consecutive Unicode whitespace into one ordinary space.
    public static func normalize(_ raw: String) -> String {
        raw
            .split(whereSeparator: { $0.isWhitespace })
            .joined(separator: " ")
    }

    /// Dedup key: case/diacritic insensitive, using a fixed locale to stay stable across languages and environments.
    public static func duplicateKey(for word: String) -> String {
        word
            .folding(
                options: [.caseInsensitive, .diacriticInsensitive],
                locale: Locale(identifier: "en_US_POSIX")
            )
            .lowercased()
    }

    public static func validationError(
        for rawWord: String,
        existingKeys: Set<String>,
        ignoringKey: String? = nil,
        maxCharacters: Int = UserDictionaryLimit.maxCharactersPerWord
    ) -> UserDictionaryError? {
        let normalized = normalize(rawWord)
        guard !normalized.isEmpty else { return .emptyWord }
        guard normalized.count <= maxCharacters else {
            return .wordTooLong(limit: maxCharacters)
        }
        let key = duplicateKey(for: normalized)
        guard key == ignoringKey || !existingKeys.contains(key) else {
            return .duplicateWord
        }
        return nil
    }
}
