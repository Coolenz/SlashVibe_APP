# User Dictionary

User Dictionary formal domain document (the original domain-draft was deleted after promotion; the code is the source of truth).

## Source of truth

- Domain: `Sources/SlashVibeDomain/Dictionary/UserDictionary.swift`
- Application coordinator: `Sources/SlashVibeApplication/Dictionary/UserDictionaryCoordinator.swift`
- SQLite adapter: `Sources/SlashVibeInfrastructure/Dictionary/SQLiteUserDictionaryStore.swift`
- UI: `Sources/SlashVibeApp/Features/Dictionary/`

## Invariants

- Words are trim-normalized and internal whitespace runs are collapsed to one space.
- Valid word: non-empty, `String.count <= 50`, no duplicate under Unicode case/diacritic-insensitive fold.
- Hard cap: 200 entries. Adding at cap fails with `wordLimitReached`; edit/delete remain available.
- New words insert at the front; edit preserves position; delete toast supports undo at the previous index.
- SQLite table lives in the single app database `slashvibe.sqlite`, feature table `dictionary_entries`.

## ASR integration

- `VoiceCaptureSessionRunner` reads hot words through an injected async provider at every session start.
- Hot words are normalized and capped to `min(200, selectedProvider.maxHotWords)`; `maxHotWords == 0` sends an empty list.
- The truncation policy is silent truncation. TODO(product): a user-visible truncation policy.

## Temporary limits

200 words and 50 characters per word are front-end conservative limits. They are centralized in `UserDictionaryLimit` and not encoded as SQL CHECK constraints.
