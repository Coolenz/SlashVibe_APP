# Auto-add to dictionary

After voice text is pasted into another app, users often fix misheard names and terms by hand. When they do, SlashVibe adds the corrected word to the dictionary (origin `learned`, shown as "Auto-added"), and it is sent as a hot word with the next recognition. The switch is "Auto-add corrected words" in the Writing group of Settings › Voice, on by default.

## Flow

1. **Trigger**: the delivery outcome is `pasted` and the switch is on. The outcome is returned unchanged and the observation runs in the background; a new delivery cancels the previous observation that has not finished. The entry point is `AutoLearningTranscriptPublisher`. What `pasted` means is in [text-delivery](text-delivery.md).
2. **Find the pasted segment**: read the system's focused input field (it belongs to another app and is not a password field). After the paste, read every 0.3 seconds, up to 4 times, until the text appears in `AXValue`.
   - The position prefers the cursor: after a paste the cursor sits at the end of the pasted text, so the text of equal length before the cursor is compared.
   - When the cursor cannot be read or does not match, the pasted text must appear exactly once in the field; otherwise the observation gives up.
   - A paste longer than 12,000 characters is skipped.
3. **Wait for the user's edit**: read every 0.5 seconds until focus leaves the field, the field is cleared (mostly by pressing Return to send), the value can no longer be read, or 60 seconds pass. The last content read is used.
4. **Find the edited segment**: the last 16 characters before the paste position and the first 16 after it are anchors that locate the segment in the final content. When the paste sits at the start or the end of the field, the missing side is not required. Each anchor must occur exactly once, compared character for character with case; a missing or ambiguous anchor ends the observation, and nothing is guessed.
5. **Extract words**: `DictationCorrectionLearner`, a pure function in the domain layer; the rules are in the next section.
6. **Store**: `UserDictionaryCoordinator.learn(from:)`. Words already in the dictionary and auto-added words the user deleted are skipped. When the dictionary is full nothing is added, and the user's own words are never pushed out. One learning run writes at most the remaining capacity and publishes one snapshot.

## Extraction rules

**Segmentation**: a run of letters and digits is one word; a hyphen or apostrophe inside the run is part of the word, a trailing one is not. Each Chinese character, kana and Hangul syllable is a word on its own. Everything else is a separator. The two word sequences are aligned by longest common subsequence, comparing case-sensitively. Only a replacement counts as a correction: a span deleted and a span inserted at the same place. Pure additions and pure deletions are ignored.

**Overall filter**: when the replaced words exceed half of the original (counted by character for Chinese), the edit is a rewrite and nothing is learned. At most 3 words are learned from one edit.

The approach follows two open-source dictation tools, OpenWhispr and VoiceInk's Auto Learn. Both split words on spaces only, which does not work for Chinese, so the Chinese rules are this project's own. The sources are cited in the comments above `DictationCorrectionLearner` and `AXDictationEditObserver`.

### English

- A learned phrase has at most 3 words, for example "Claude Code". When more than 3 words changed in a row and the counts before and after are equal, the words are paired one to one and judged individually.
- A word has at least 3 characters, at most 30, contains a letter, and is not in the common word list.
- A word-form change is not a correction: one word is the other plus the suffix s, es, ed, d, ing, er, est or 's.
- With spaces removed and lowercased, the edit distance between the old and the new word divided by the length of the longer one is at most 0.65.
- When only case or spacing changed, the word is learned in two cases only: an uppercase letter follows the first character (github → GitHub, iphone → iPhone), or the word count differs, meaning words were split or joined (open whisper → OpenWhispr). Capitalizing the first letter alone is not learned.

### Chinese

- The new and old spans differ by at most about twice: the longer one is at most the shorter one × 2 + 1. A larger difference is a rewrite.
- The system word segmentation (Foundation `enumerateSubstrings(.byWords)`) finds the word the change sits in. Names and terms missing from the system dictionary are split into single characters, and those are exactly the words to learn: adjacent single characters are merged in first; when the span is still under two characters, the adjacent word of at most 3 characters is merged in, the one before first, otherwise the one after.
- A learned word has 2 to 6 characters.

### Examples

| Original | After edit | Learned |
|---|---|---|
| Please send the deck to Shunade by Friday | …to Sinead by Friday | Sinead |
| I use github every day | I use GitHub every day | GitHub |
| 今天和张三丰开会， | 今天和张三峰开会， | 张三峰 (a person's name; the last character was misheard) |
| 请联系李蕾确认 | 请联系李雷确认 | 李雷 (a person's name) |
| why did it break | what did it break | Nothing: common word |
| run the test again | run the tests again | Nothing: word-form change |

## What the user sees

- **Notice**: when words are learned, "Added to dictionary: …" appears at the bottom center of the screen, above the recording capsule, with an Undo button; it disappears after 5 seconds. Undo deletes the words learned in that run; because their origin is `learned`, they are not auto-added again.
- **Dictionary page**: the "Auto-added" filter shows the `learned` words. While there are none, the page explains where the words come from; when the switch is off, it says to turn it on in Settings › Voice.

## Privacy and boundaries

- **Read-only**: the observer only reads Accessibility attributes and writes none. It reads other apps' fields only and skips password fields.
- **The field's text stays on this Mac**: the observer reads the whole field value on every poll but hands only the pasted segment, before and after the edit, to word extraction. Logs carry outcomes and counts only.
- **A learned word is stored in the dictionary**, and from then on it is sent like every other dictionary word, as a hot word at session start; the rules are in [dictionary](dictionary.md).
- **Permission**: Accessibility is required; without the permission there is no observation.

## Known limitations

- Some apps do not expose their input fields through Accessibility (some Electron apps, web editors, terminals), and nothing is learned there.
- Chinese relies on the system word segmentation, and occasionally a word is learned as a phrase with one extra character. The user can delete it on the Dictionary page, and a deleted word is not auto-added again.

## Related

- Related: [[modules/VoiceInput/dictionary]]
- Related: [[modules/VoiceInput/text-delivery]]
- Implemented by: `Sources/SlashVibeApp/Composition/AutoLearningTranscriptPublisher.swift`, `Sources/SlashVibeInfrastructure/Dictionary/AXDictationEditObserver.swift`, `Sources/SlashVibeDomain/Host/Dictionary/DictationCorrectionLearner.swift`, `Sources/SlashVibeApp/Overlays/LearnedWord/LearnedWordToastController.swift`; wired in `Sources/SlashVibeApp/Composition/SpeechComposition.swift` and `Sources/SlashVibeApp/Composition/AppDependencies.swift`
- Tests: `Tests/SlashVibeLogicTests/App/Dictionary/DictationCorrectionLearnerTests.swift`, `Tests/SlashVibeLogicTests/App/Dictionary/AXDictationEditObserverTests.swift`, `Tests/SlashVibeLogicTests/App/Dictionary/UserDictionaryAutoLearnTests.swift`
