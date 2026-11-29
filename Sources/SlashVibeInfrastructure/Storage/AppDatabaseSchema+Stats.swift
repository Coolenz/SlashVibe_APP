import Foundation

extension AppDatabaseSchemaRegistry {
    static let statsStatements: [String] = [
        """
        CREATE TABLE IF NOT EXISTS voice_stats (
            period_key TEXT PRIMARY KEY NOT NULL,
            voice_session_count INTEGER NOT NULL DEFAULT 0 CHECK (voice_session_count >= 0),
            voice_total_duration_ms REAL NOT NULL DEFAULT 0 CHECK (voice_total_duration_ms >= 0),
            voice_total_words INTEGER NOT NULL DEFAULT 0 CHECK (voice_total_words >= 0)
        );
        """,
        // token usage is accumulated in one row per "month x provider" (runtime observation scope, source:
        // docs/modules/AgentMonitoring/design/read-layer.md, "Unified Tick Engine and Read Scope").
        """
        CREATE TABLE IF NOT EXISTS token_monthly_usage (
            period_key TEXT NOT NULL,
            provider TEXT NOT NULL,
            input_tokens INTEGER NOT NULL DEFAULT 0 CHECK (input_tokens >= 0),
            output_tokens INTEGER NOT NULL DEFAULT 0 CHECK (output_tokens >= 0),
            total_tokens INTEGER NOT NULL DEFAULT 0 CHECK (total_tokens >= 0),
            prompt_count INTEGER NOT NULL DEFAULT 0 CHECK (prompt_count >= 0),
            updated_at REAL NOT NULL DEFAULT 0,
            PRIMARY KEY (period_key, provider)
        );
        """,
    ]
}
