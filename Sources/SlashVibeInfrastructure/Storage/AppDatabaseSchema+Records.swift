import Foundation

extension AppDatabaseSchemaRegistry {
    static let recordsStatements: [String] = [
        // audio_bytes: -1 = unknown (derived state is treated as having audio); ≤44 = empty-recording placeholder shell.
        // no_speech: 0 = normal; 1 = no speech detected (WS_NO_SPEECH / empty-text wrap-up), the basis for an empty recording state.
        """
        CREATE TABLE IF NOT EXISTS dictation_records (
            id TEXT PRIMARY KEY,
            created_at REAL NOT NULL,
            duration_seconds REAL NOT NULL,
            raw_text TEXT NOT NULL,
            polished_text TEXT,
            audio_file_name TEXT,
            attempt_count INTEGER NOT NULL DEFAULT 0,
            polish_changed INTEGER NOT NULL DEFAULT -1,
            polish_status TEXT,
            server_session_id TEXT,
            variant TEXT,
            second_pass TEXT,
            audio_bytes INTEGER NOT NULL DEFAULT -1,
            no_speech INTEGER NOT NULL DEFAULT 0,
            -- source_*: dictation source context frozen at capture time (DictationSourceContext); NULL = not captured.
            source_bundle_identifier TEXT,
            source_app_name TEXT,
            source_scene TEXT,
            source_match_source TEXT
        );
        """,
        """
        CREATE INDEX IF NOT EXISTS idx_dictation_records_created_at
        ON dictation_records (created_at DESC);
        """,
    ]
}
