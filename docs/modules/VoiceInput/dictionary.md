# User Dictionary

The User Dictionary holds the words and phrases the user wants recognized correctly: words added by hand, words imported from a file, and words added automatically after the user corrected a transcription. At every session start the dictionary is sent to the recognition engine as hot words. How corrected words get into it is in [dictionary-auto-learn](dictionary-auto-learn.md).

## Rules

- **Normalization**: leading and trailing whitespace is removed and whitespace runs collapse to one space. Validation and storage use the normalized word.
- **A valid word** is non-empty, at most 30 characters (`String.count`), and has a dedup key that matches no existing word. The dedup key ignores case and diacritics.
- **The cap is 200 words.** Adding at the cap fails with `wordLimitReached`; editing and deleting stay available, and the page's "Add word" button is disabled.
- **Position**: a new word always goes to the front of the list, whether added by hand, imported or learned. An edit keeps the word's position. A deletion can be undone from the toast, and the word returns to its previous position; a word restored this way is always recorded as added by hand.
- **Why 200 × 30**: hot words share the server's recognition context budget with the second-pass `context.text`, so the dictionary is capped at 200 × 30 = 6000 characters and cannot crowd out the text. This is the reasoning recorded in the comment above `UserDictionaryLimit`.
- **Both limits are enforced in Swift**: `UserDictionaryWord.validationError` checks the single word, and the store's insert statement checks the total inside the transaction.

## Storage

- The tables live in the app's single database `slashvibe.sqlite`. `dictionary_entries` stores the words, with a UNIQUE constraint on `word_key`; `dictionary_rejected_learned` stores the dedup keys of auto-added words the user deleted.
- `source` is `manual` (added by hand or imported, shown as "Added by you") or `learned` (auto-added, shown as "Auto-added"). Schema version 8 adds the column; words that existed before are all `manual`.
- Deleting a `learned` word writes its dedup key to `dictionary_rejected_learned`, and the word is not auto-added again. Words added by hand are not affected by this table.

## Sending hot words

- **Readers**: a live dictation reads the dictionary at every session start, starting alongside caps and awaiting it when the request is built; the manual retry of a record reads it at every retry. Both use the same injected provider.
- **Switch**: SlashVibe Cloud has none. With a recognition plugin selected, the dictionary is not sent when the plugin's own "Personal dictionary as hotwords" switch is off.
- **Read failure**: a dictionary that cannot be read logs a warning, and the session continues with empty hot words.
- **Sanitizing** happens in `SpeechSessionRequestBuilder.sanitizedHotWords`, word by word in dictionary order (newest first):
  1. Normalize again; of words with the same dedup key, keep the first.
  2. A word longer than `maxHotWordItemChars` is dropped on its own and the list continues (0: no limit).
  3. When the next word would push the total past `maxHotWordChars`, the list stops there (0: no limit).
  4. At most `min(200, maxHotWords)` words; `maxHotWords == 0` sends an empty list.
- **The three limits come from caps**, from the provider that owns the selected model. The plugin engine's caps are given locally: 200 words, no character limits.
- **Characters are counted two ways**: the dictionary's 30 characters are grapheme clusters; the request's limits count Unicode scalars.
- The user is not told when words are left out.

## Dictionary page

The Dictionary page in the main window's sidebar adds, edits, deletes (undo from the toast) and searches words, and filters them by origin: All, Auto-added, Added by you. When the dictionary cannot be read, the page shows a "could not be read" message in place of the list.

Import reads a word list from a file:

- The file is a UTF-8 `.txt` or a single-column `.csv`, one word per line; empty lines are ignored.
- Each line is classified with one of four results: added, duplicate (already in the dictionary, or earlier in the file), too long (over 30 characters), over the remaining capacity. The classification on the review page is what gets committed.
- The imported words go to the front of the list as one batch in file order, recorded as added by hand. The toast undoes the whole batch. When any word in the batch fails to write, the words already written are rolled back and the error is reported.

## Related

- Related: [[modules/VoiceInput/dictionary-auto-learn]]
- Related: [[modules/VoiceInput/dictation-records]] (the manual retry sends hot words)
- Related: [[modules/VoiceInput/speech-websocket-protocol]], [[modules/VoiceInput/speech-adapter-protocol-v1]] (the start frame of each engine)
- Implemented by: `Sources/SlashVibeDomain/Host/Dictionary/UserDictionary.swift`, `Sources/SlashVibeDomain/Host/Dictionary/UserDictionaryImport.swift`, `Sources/SlashVibeApplication/Dictionary/UserDictionaryCoordinator.swift`, `Sources/SlashVibeInfrastructure/Dictionary/SQLiteUserDictionaryStore.swift`, `Sources/SlashVibeInfrastructure/Dictionary/UserDictionaryImportFileReader.swift`, `Sources/SlashVibeApp/Features/Dictionary/`
- Tests: `Tests/SlashVibeLogicTests/App/Dictionary/` (import, store and coordinator suites), `Tests/SlashVibeLogicTests/App/Voice/SpeechSessionRequestBuilderTests.swift`, `Tests/SlashVibeTests/Dictionary/`
