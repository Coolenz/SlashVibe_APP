---
doc_type: architecture
status: accepted
project: slashvibe
scope: system
module: SlashVibeInfrastructure
tags:
  - stats
  - local-first
---

# Usage Stats system

## Current implementation

The home page statistics and Settings → Voice monthly usage are provided by a lightweight **monthly bucket counter** `UsageStatsStore`.

- Domain: `MonthlyUsageStats`, `UsageStatsStore`, `ProviderTokenUsageSource` (`Sources/SlashVibeDomain/Stats/UsageStats.swift`)
- Infrastructure: `SQLiteUsageStatsStore` (`Sources/SlashVibeInfrastructure/Stats/`). The only writer of token rows is `SessionTokenUsageTracker` — an AgentMonitoring read-layer consumer, assembled in `AgentComposition` (depends on the two tail pools and the manifest source); the store itself is provided by `UsageStatsComposition`
- Storage path: `~/Library/Application Support/SlashVibe/slashvibe.sqlite` (shares the single database `AppSQLiteDatabase` with dictionary / records)

## Data flow

```mermaid
flowchart TB
    subgraph producers [Producers]
        STT[SessionTokenUsageTracker<br/>tail subscribes to Claude/Codex session files] -->|"token/prompt increments observed at runtime"| Store
        STT -->|"updates pulse after DB write"| HS
        VS[VoiceSessionCoordinator] -->|"PTT success"| Store
    end
    subgraph store [Store]
        Store[SQLiteUsageStatsStore] --> DB[(slashvibe.sqlite)]
    end
    subgraph consumers [Consumers]
        HS[HomeStatsCoordinator] -->|"re-read and publish monthly snapshot after pulse"| Home[HomePageModel]
        Store --> Voice[VoicePageModel]
    end
```

Token and prompt share the same source and path: `SessionTokenUsageTracker` subscribes to the line-increment streams of Claude transcripts and Codex rollouts, atomically accumulates the increments by "month × provider" into `token_monthly_usage`, and after writing sends one `updates` pulse that drives `HomeStatsCoordinator` to re-read the monthly snapshot. Voice is written event-driven into `voice_stats` by `VoiceSessionCoordinator` when PTT succeeds.

**Statistics scope = only lines observed while the app is running**: tailing always starts from the current end and does not replay history; periods when SlashVibe is offline are not counted and are not backfilled afterwards. Source of the conclusion: [AgentMonitoring design](../AgentMonitoring/design/read-layer.md) "Unified tick engine and deleted read paths".

## Schema

One database, two statistics tables, aggregated by monthly bucket `period_key = yyyy-MM`:

| Table | Columns | When written |
|----|------|----------|
| `voice_stats` | `voice_session_count`, `voice_total_duration_ms`, `voice_total_words` | On PTT success; word count via `UsageStatsWordCounter.wordCount(in: polishedTranscript)` |
| `token_monthly_usage` | `period_key` + `provider` (composite PK), `input_tokens`, `output_tokens`, `total_tokens`, `prompt_count`, `updated_at` | `SessionTokenUsageTracker` delivers increments, and the store accumulates atomically |

`voice_total_duration_ms` accumulates the recording duration (capture start → stop intent), not the settled wall-clock time including handshake and wrap-up waits; both WPM and monthly voice duration are computed from speaking duration.

One row of `token_monthly_usage` = one provider's cumulative usage for one month. Consumers deliver only increments and the store only adds: Claude = assistant-line usage added directly, Codex = difference of `token_count` cumulative values (the first sighting is the baseline and counts 0). Known gaps (a few lines in the tailing gap and the gap of compaction rename re-subscription are not counted; replaying the whole file when a Claude transcript is truncated in place double-counts) are accepted and recorded in the header note of `SessionTokenUsageTracker`.

## Word-segmentation semantics

`voice_total_words` is computed on the write side by `UsageStatsWordCounter.wordCount(in:)` (word segmentation cannot be traced back after monthly aggregation), using a mixed strategy:

- **CJK characters** (CJK ideographs, kana, Hangul) each count as 1 word
- **Non-CJK** (Latin letters, digits, apostrophe in contractions `'`) count as 1 word per contiguous alphanumeric sequence, separated by spaces / punctuation
- Punctuation, spaces, and symbols are not counted

Chinese is counted by characters and English by words, so WPM is close to the real speaking rate in both languages. In an old database, the character count stored in this column's predecessor `voice_total_characters` reads as an inflated word count until the current month bucket rolls over and resets to zero (no backfill).

## Read surface

| Consumer | Read | Display |
|--------|------|------|
| `HomeStatsCoordinator` | `monthlyStats(at:)`, resident consumption of `SessionTokenUsageTracker.updates` pulses to drive refresh | Publishes the `MonthlyUsageStats` snapshot (lifecycle attached to the composition root, independent of home view rebuilds) |
| `HomePageModel` | Subscribes to the snapshot above to render | AI prompts sent (`promptCount`), Token Usage, Average dictation speed (WPM = words/min) |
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

- **Month × provider accumulation semantics**: token and prompt share the same table `token_monthly_usage`; consumers deliver only increments and the store atomically adds to the current month's row, with the booking time determining the month. The difference between Claude's direct add and Codex's cumulative difference is normalized by the tracker, and the store does not distinguish provider semantics.
- **Codex prompt source**: `CodexRolloutTokenReader` recognizes two rollout envelopes: `event_msg/user_message` with a non-empty message (the old envelope), and the `UserMessage` entry of `event_msg/item_completed`, with the text taken by concatenating `item.content[].text` (the unified envelope since Codex CLI 0.149; all rollout files on this machine have only this one). `task_started`/`turn_started` only create a turn and carry no text, so they are not counted; the role=user mirror lines of `response_item` contain injected noise such as AGENTS.md and environment_context, so they are not counted. `CodexRolloutParser` also emits `.taskStarted` from the `UserMessage` entry, but the envelope of an asynchronous question answer is reduced there back to the question request and is not a prompt — the statistics side does not filter, so the **scope = number of user messages** (an answer is also a message sent by the user).
- **Claude prompt source**: `ClaudeTranscriptTokenReader` counts human prompt lines (non-sidechain, not `tool_result`, with `promptId`, origin absent or `kind == human`, not an interruption line of `[Request interrupted by user`), mirroring `ClaudeTranscriptParser.parseUser`. A missing origin is let through (`/compact` and compaction injection still count as real new turns), and consistency with the parser's judgment takes priority over setting up separate rules in the stats layer.
- **Runtime-observation scope**: token/prompt do not depend on a full disk scan nor on whether SlashVibe has installed hooks; the cost is that periods when SlashVibe is offline are not counted. Compared with the full-scan approach (which can backfill offline but needs idempotent de-duplication), this trades for zero directory enumeration and zero loops of resident cost.
- **No migration of old databases**: a fresh launch only creates `slashvibe.sqlite`; `memory-records.sqlite` / `voice-usage.sqlite` are not read. Counts are not backfilled or rolled back. The `voice_total_characters` column keeps its name even though it predates the current naming rules; renaming it is out of scope for the migration framework.
- **required store**: production and tests both inject `UsageStatsStore`; initialization failure fails fast.
- **No task-count table**: monthly AI interaction count is carried by `token_monthly_usage.prompt_count`; there is no separate `task_stats` table or `recordTaskStarted` write path. Orphan `task_stats` tables in old databases are not cleaned up.
