import Foundation
import SlashVibeDomain

/// SQLite adapter for the user's personal dictionary.
/// Accesses only the `dictionary_entries` table in the unified `AppSQLiteDatabase`.
public actor SQLiteUserDictionaryStore: UserDictionaryStore {
    private let database: AppSQLiteDatabase

    public init(database: AppSQLiteDatabase) {
        self.database = database
    }

    public func fetchEntries() async throws -> [UserDictionaryEntry] {
        let sql = """
        SELECT id, word, created_at, updated_at, source
        FROM dictionary_entries
        ORDER BY sort_order ASC, id ASC;
        """
        do {
            let rows = try await database.query(sql)
            return rows.compactMap(Self.entry(from:))
        } catch {
            throw map(error)
        }
    }

    public func addWord(_ word: String) async throws -> UserDictionaryEntry {
        try await insertWord(word, at: 0)
    }

    public func insertWord(_ word: String, at index: Int) async throws -> UserDictionaryEntry {
        try await insertWord(word, at: index, source: .manual)
    }

    public func addLearnedWord(_ word: String) async throws -> UserDictionaryEntry {
        try await insertWord(word, at: 0, source: .learned)
    }

    public func rejectedLearnedKeys() async throws -> Set<String> {
        do {
            let rows = try await database.query("SELECT word_key FROM dictionary_rejected_learned;")
            return Set(rows.compactMap { $0.textValue(at: 0) })
        } catch {
            throw map(error)
        }
    }

    public func rejectLearnedWord(key: String) async throws {
        do {
            try await database.runTransaction([
                AppSQLiteStatement(
                    "INSERT OR REPLACE INTO dictionary_rejected_learned (word_key, rejected_at) VALUES (?, ?);",
                    bindings: [.text(key), .double(Date().timeIntervalSince1970)]
                ),
            ])
        } catch {
            throw map(error)
        }
    }

    private func insertWord(_ word: String, at index: Int, source: UserDictionaryEntry.Origin) async throws -> UserDictionaryEntry {
        let normalized = UserDictionaryWord.normalize(word)
        let existingKeys = try await loadExistingKeys()
        if let validationError = UserDictionaryWord.validationError(
            for: normalized,
            existingKeys: existingKeys
        ) {
            throw validationError
        }
        guard existingKeys.count < UserDictionaryLimit.maxWords else {
            throw UserDictionaryError.wordLimitReached(limit: UserDictionaryLimit.maxWords)
        }

        let resolvedIndex = min(max(0, index), existingKeys.count)
        let timestamp = Date().timeIntervalSince1970
        let key = UserDictionaryWord.duplicateKey(for: normalized)

        do {
            // First do a conditional insert with a temporary sort_order = -1; shift positions uniformly only after it succeeds, to avoid, when the limit is reached,
            // the transaction having already incremented all old rows by 1 with no new row inserted.
            let changes = try await database.runTransaction([
                AppSQLiteStatement(
                    """
                    INSERT INTO dictionary_entries (word, word_key, sort_order, created_at, updated_at, source)
                    SELECT ?, ?, -1, ?, ?, ?
                    WHERE (SELECT COUNT(*) FROM dictionary_entries) < ?;
                    """,
                    bindings: [
                        .text(normalized),
                        .text(key),
                        .double(timestamp),
                        .double(timestamp),
                        .text(source.rawValue),
                        .int(Int64(UserDictionaryLimit.maxWords)),
                    ]
                ),
                AppSQLiteStatement(
                    """
                    UPDATE dictionary_entries
                    SET sort_order = sort_order + 1
                    WHERE sort_order >= ?
                      AND word_key != ?
                      AND EXISTS (SELECT 1 FROM dictionary_entries WHERE word_key = ?);
                    """,
                    bindings: [
                        .int(Int64(resolvedIndex)),
                        .text(key),
                        .text(key),
                    ]
                ),
                AppSQLiteStatement(
                    """
                    UPDATE dictionary_entries
                    SET sort_order = ?
                    WHERE word_key = ? AND sort_order = -1;
                    """,
                    bindings: [
                        .int(Int64(resolvedIndex)),
                        .text(key),
                    ]
                ),
            ])
            guard changes.count > 0, changes[0] > 0 else {
                throw UserDictionaryError.wordLimitReached(limit: UserDictionaryLimit.maxWords)
            }
            return try await entry(forKey: key)
        } catch let error as UserDictionaryError {
            throw error
        } catch {
            throw map(error)
        }
    }

    public func updateWord(id: Int64, word: String) async throws -> UserDictionaryEntry {
        let normalized = UserDictionaryWord.normalize(word)
        guard let current = try await entry(forID: id) else {
            throw UserDictionaryError.entryNotFound
        }

        let existingKeys = try await loadExistingKeys()
        let currentKey = UserDictionaryWord.duplicateKey(for: current.word)
        if let validationError = UserDictionaryWord.validationError(
            for: normalized,
            existingKeys: existingKeys,
            ignoringKey: currentKey
        ) {
            throw validationError
        }

        let timestamp = Date().timeIntervalSince1970
        let key = UserDictionaryWord.duplicateKey(for: normalized)
        do {
            let changes = try await database.execute(
                """
                UPDATE dictionary_entries
                SET word = ?, word_key = ?, updated_at = ?
                WHERE id = ?;
                """,
                bindings: [
                    .text(normalized),
                    .text(key),
                    .double(timestamp),
                    .int(id),
                ]
            )
            guard changes > 0 else {
                throw UserDictionaryError.entryNotFound
            }
            return try await entry(forID: id) ?? current
        } catch let error as UserDictionaryError {
            throw error
        } catch {
            throw map(error)
        }
    }

    public func deleteWord(id: Int64) async throws -> UserDictionaryEntry {
        guard let entry = try await entry(forID: id) else {
            throw UserDictionaryError.entryNotFound
        }

        let sortOrder = try await sortOrder(forID: id) ?? 0
        do {
            try await database.runTransaction([
                AppSQLiteStatement(
                    "DELETE FROM dictionary_entries WHERE id = ?;",
                    bindings: [.int(id)]
                ),
                AppSQLiteStatement(
                    "UPDATE dictionary_entries SET sort_order = sort_order - 1 WHERE sort_order > ?;",
                    bindings: [.int(Int64(sortOrder))]
                ),
            ])
            return entry
        } catch {
            throw map(error)
        }
    }

    private func loadExistingKeys() async throws -> Set<String> {
        do {
            let rows = try await database.query("SELECT word_key FROM dictionary_entries;")
            return Set(rows.compactMap { $0.textValue(at: 0) })
        } catch {
            throw map(error)
        }
    }

    private func entry(forID id: Int64) async throws -> UserDictionaryEntry? {
        let sql = """
        SELECT id, word, created_at, updated_at, source
        FROM dictionary_entries
        WHERE id = ?;
        """
        do {
            let rows = try await database.query(sql, bindings: [.int(id)])
            return rows.first.flatMap(Self.entry(from:))
        } catch {
            throw map(error)
        }
    }

    private func entry(forKey key: String) async throws -> UserDictionaryEntry {
        let sql = """
        SELECT id, word, created_at, updated_at, source
        FROM dictionary_entries
        WHERE word_key = ?
        ORDER BY sort_order ASC, id ASC
        LIMIT 1;
        """
        do {
            let rows = try await database.query(sql, bindings: [.text(key)])
            guard let entry = rows.first.flatMap(Self.entry(from:)) else {
                throw UserDictionaryError.persistenceFailed
            }
            return entry
        } catch let error as UserDictionaryError {
            throw error
        } catch {
            throw map(error)
        }
    }

    private func sortOrder(forID id: Int64) async throws -> Int? {
        do {
            let rows = try await database.query(
                "SELECT sort_order FROM dictionary_entries WHERE id = ?;",
                bindings: [.int(id)]
            )
            return rows.first?.intValue(at: 0)
        } catch {
            throw map(error)
        }
    }

    private nonisolated static func entry(from row: SQLiteRow) -> UserDictionaryEntry? {
        guard let id = row.int64Value(at: 0),
              let word = row.textValue(at: 1) else {
            return nil
        }
        let createdAt = row.doubleValue(at: 2).map(Date.init(timeIntervalSince1970:)) ?? Date(timeIntervalSince1970: 0)
        let updatedAt = row.doubleValue(at: 3).map(Date.init(timeIntervalSince1970:)) ?? createdAt
        return UserDictionaryEntry(
            id: id,
            word: word,
            createdAt: createdAt,
            updatedAt: updatedAt,
            source: row.textValue(at: 4).flatMap(UserDictionaryEntry.Origin.init(rawValue:)) ?? .manual
        )
    }

    private func map(_ error: Error) -> UserDictionaryError {
        guard let databaseError = error as? AppSQLiteDatabaseError else {
            return .persistenceFailed
        }
        if case .stepFailed(let message) = databaseError,
           message.localizedCaseInsensitiveContains("UNIQUE constraint failed: dictionary_entries.word_key") {
            return .duplicateWord
        }
        return .persistenceFailed
    }
}
