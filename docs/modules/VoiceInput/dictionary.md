# User Dictionary

User Dictionary stores normalized custom hot words (manual and auto-learned) that feed ASR context at every dictation start.

## Source of truth

- Domain: `Sources/SlashVibeDomain/Dictionary/UserDictionary.swift`
- Application coordinator: `Sources/SlashVibeApplication/Dictionary/UserDictionaryCoordinator.swift`
- SQLite adapter: `Sources/SlashVibeInfrastructure/Dictionary/SQLiteUserDictionaryStore.swift`
- UI: `Sources/SlashVibeApp/Features/Dictionary/`

## Invariants

- Words are trim-normalized and internal whitespace runs are collapsed to one space.
- Valid word: non-empty, `String.count <= 30`, no duplicate under Unicode case/diacritic-insensitive fold.
- Hard cap: 200 entries. Adding at cap fails with `wordLimitReached`; edit/delete remain available.
- New words insert at the front; edit preserves position; delete toast supports undo at the previous index.
- SQLite tables live in the single app database `slashvibe.sqlite`: `dictionary_entries` (with `source`: `manual` / `learned`) and `dictionary_rejected_learned` (deleted auto-learned keys that must not be re-added automatically).

## ASR integration

- `VoiceCaptureSessionRunner` reads hot words through an injected async provider at every session start.
- Hot words are normalized and capped to `min(200, selectedProvider.maxHotWords)`; `maxHotWords == 0` sends an empty list.
- When entries exceed the provider's cap, the list is silently truncated.

## Limits

200 words and 30 characters per word (`200 × 30 = 6000` characters, leaving ≥ 4,000 characters of the 10,000-character ASR context budget for `context.text`) are centralized in `UserDictionaryLimit` and not encoded as SQL CHECK constraints.
