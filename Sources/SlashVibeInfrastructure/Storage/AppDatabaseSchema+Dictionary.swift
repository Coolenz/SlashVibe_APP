import Foundation

extension AppDatabaseSchemaRegistry {
    static let dictionaryStatements: [String] = [
        """
        CREATE TABLE IF NOT EXISTS dictionary_entries (
            id INTEGER PRIMARY KEY AUTOINCREMENT,
            word TEXT NOT NULL,
            word_key TEXT NOT NULL UNIQUE,
            sort_order INTEGER NOT NULL,
            created_at REAL NOT NULL,
            updated_at REAL NOT NULL
        );
        """,
        """
        CREATE INDEX IF NOT EXISTS idx_dictionary_entries_sort
        ON dictionary_entries (sort_order, id);
        """,
    ]
}
