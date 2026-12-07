# Usage Stats system

The home page statistics and Settings → Voice monthly usage read a lightweight **monthly bucket counter** `UsageStatsStore`. How agent lines become token and prompt usage is the provider contract in AgentMonitoring: [Unified Tick Engine and Read Scope](../AgentMonitoring/design/read-layer.md#unified-tick-engine-and-read-scope).

## Current implementation

- Domain: `MonthlyUsageStats`, `UsageStatsStore`, `ProviderTokenUsageSource`, `UsageStatsWordCounter` (`Sources/SlashVibeDomain/Host/Stats/UsageStats.swift`).
- Infrastructure: `SQLiteUsageStatsStore` (`Sources/SlashVibeInfrastructure/Stats/`). The sole writer of token rows is `SessionTokenUsageTracker`, an AgentMonitoring read-layer consumer assembled in `AgentMonitorComposition` from the `UsageProvider` descriptors of the agents that contribute usage; `UsageStatsComposition` provides the store.
- Storage: `~/Library/Application Support/SlashVibe/slashvibe.sqlite` (the single `AppSQLiteDatabase`, shared with dictionary and records).

## Data flow

```mermaid
flowchart TB
    subgraph producers [Producers]
        STT[SessionTokenUsageTracker<br/>per provider: manifests + tail pool] -->|"token/prompt increments observed at runtime"| Store
        STT -->|"updates pulse after DB write"| HS
        VS[VoiceSessionCoordinator] -->|"PTT success"| Store
    end
    subgraph store [Store]
        Store[SQLiteUsageStatsStore] --> DB[(slashvibe.sqlite)]
    end
    subgraph consumers [Consumers]
        HS[HomeStatsCoordinator] -->|"re-read and publish monthly snapshot after pulse"| Home[DashboardUsageView]
        Store --> Voice[VoicePageModel]
        Store -->|"ProviderTokenUsageSource"| Device[AgentQuotaTokenMetricsProjection]
    end
```

Token and prompt share one source and path: the tracker subscribes to each provider's manifest streams and line increments, atomically accumulates them into `token_monthly_usage` by "month × provider", and sends one `updates` pulse after the write, which drives `HomeStatsCoordinator` to re-read the monthly snapshot. Voice is written event-driven into `voice_stats` by `VoiceSessionCoordinator` when PTT succeeds.

**Statistics scope = only lines observed while the app is running**: following joins at the current end and never replays history; periods when SlashVibe is offline are not counted and are not backfilled afterwards. Source: [Unified Tick Engine and Read Scope](../AgentMonitoring/design/read-layer.md#unified-tick-engine-and-read-scope).

## Schema

`UsageStatsStore` owns two monthly-bucket tables in `slashvibe.sqlite`, aggregated by `period_key = yyyy-MM`:

| Table | Columns | When written |
|----|------|----------|
| `voice_stats` | `period_key` (PK), `voice_session_count`, `voice_total_duration_ms`, `voice_total_words` | On PTT success; word count via `UsageStatsWordCounter.wordCount(in: polishedTranscript)` |
| `token_monthly_usage` | `period_key` + `provider` (composite PK), `input_tokens`, `output_tokens`, `total_tokens`, `prompt_count`, `updated_at` | `SessionTokenUsageTracker` delivers increments, and the store accumulates atomically |

`voice_total_duration_ms` accumulates the recording duration (capture start → stop intent); when capture never started, the fallback is the session duration, not the settled wall-clock time including handshake and wrap-up waits. Both WPM and monthly voice duration are computed from speaking duration.

One row of `token_monthly_usage` = one provider's cumulative usage for one month. Consumers deliver only increments and the store only adds; whether a provider's reader reports additive usage or a cumulative total, and how the tracker normalizes it, is in the [AgentMonitoring contract](../AgentMonitoring/design/read-layer.md#unified-tick-engine-and-read-scope).

## Word-segmentation semantics

`voice_total_words` is computed on the write side by `UsageStatsWordCounter.wordCount(in:)` (word segmentation cannot be traced back after monthly aggregation), using a mixed strategy:

- **CJK characters** (CJK ideographs, kana, Hangul) each count as 1 word
- **Non-CJK** (Latin letters, digits, an apostrophe in contractions — ASCII `'` or curly `’`) count as 1 word per contiguous alphanumeric sequence, separated by spaces / punctuation
- Punctuation, spaces, and symbols are not counted

Chinese is counted by characters and English by words, so WPM is close to the real speaking rate in both languages.

## Read surface

| Consumer | Read | Display |
|--------|------|---------|
| `HomeStatsCoordinator` | `monthlyStats(at:)`, resident consumption of `SessionTokenUsageTracker.updates` pulses to drive refresh | Publishes the `MonthlyUsageStats` snapshot (lifecycle attached to the composition root, independent of home view rebuilds) |
| `DashboardUsageView` | Subscribes to the snapshot above to render | Average dictation speed (WPM = words/min); completed dictations count comes from `DictationHistoryCoordinator` |
| `AgentQuotaTokenMetricsProjection` | `ProviderTokenUsageSource` (`token_monthly_usage` per provider) | Device Screen token widget monthly usage |
| `VoicePageModel` | `monthlyStats(at:)` | Settings → Voice monthly duration |

`usageStatsStore` / `homeStats` are injected scoped via `AppServices` and do **not** forward `objectWillChange`.

## Migration framework

`slashvibe.sqlite` is managed by `AppDatabaseMigrator` (`Sources/SlashVibeInfrastructure/Storage/AppDatabaseMigrator.swift`)
with a **PRAGMA user_version + migrations-only** strategy:

- On open, read `PRAGMA user_version` (current), run all migrations with `version > current`, each wrapped in a transaction, and set `PRAGMA user_version = version` when done.
- migrations-only: each schema change is defined in exactly one place (one migration) and not repeated in the baseline `CREATE TABLE` — a single source of truth, avoiding baseline/migration double-write drift.
- Migration #1 = the initial schema (full DDL, all `IF NOT EXISTS`), so databases still at `user_version=0` migrate cleanly.
- New migrations are only appended to the end of `AppDatabaseMigrator.migrations`, with version `last + 1`, and history entries are not changed.

## Design trade-offs

- **Month × provider accumulation semantics**: token and prompt share `token_monthly_usage`; consumers deliver only increments and the store atomically adds them to the current month's row, with the booking time determining the month. The tracker normalizes each provider's additive or cumulative signal before delivery, so the store never applies provider-specific arithmetic.
- **Runtime-observation scope**: token/prompt do not depend on a full disk scan nor on whether SlashVibe has installed hooks; the cost is that periods when SlashVibe is offline are not counted. Compared with the full-scan approach (which can backfill offline but needs idempotent de-duplication), this trades for zero directory enumeration and zero loops of resident cost.
- **No migration of old databases**: a fresh launch only creates `slashvibe.sqlite`; `memory-records.sqlite` / `voice-usage.sqlite` are not read. Counts are not backfilled or rolled back.
- **required store**: production and tests both inject `UsageStatsStore`; initialization failure fails fast.
- **No task-count table**: monthly AI interaction count is carried by `token_monthly_usage.prompt_count`; there is no separate `task_stats` table or `recordTaskStarted` write path. Orphan `task_stats` tables in old databases are not cleaned up.

## Related

- Related: [[modules/AgentMonitoring/design/read-layer]]
- Related: [[modules/VoiceInput/overview]]
- Implemented by: `Sources/SlashVibeDomain/Host/Stats/UsageStats.swift`
- Implemented by: `Sources/SlashVibeInfrastructure/Stats/SQLiteUsageStatsStore.swift`
- Implemented by: `Sources/SlashVibeApp/Composition/UsageStatsComposition.swift`
- Implemented by: `Sources/SlashVibeInfrastructure/Storage/AppDatabaseMigrator.swift`
