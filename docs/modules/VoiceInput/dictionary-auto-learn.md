---
doc_type: architecture
status: accepted
project: slashvibe
scope: module
module: VoiceInput
tags:
  - dictionary
  - auto-learn
---

# Auto-Add to Dictionary (Learning Words from Corrections)

## What It Does

After voice text is pasted into another app, users often fix misheard names and terms by hand. SlashVibe records the corrected word and puts it in the personal dictionary (source marked "Auto-added"). The dictionary is uploaded as hot words with every recognition, so the next time it is heard correctly.

Switch: Settings › Voice › "Auto-add corrected words", on by default.

## Prior Art

| Project | License | How it works | What we took |
|---|---|---|---|
| [OpenWhispr](https://github.com/OpenWhispr/openwhispr) `src/utils/correctionLearner.js`, `src/helpers/textEditMonitor.js` | MIT | After pasting, read the input field through Accessibility every 0.5 seconds for up to 30 seconds; align the original and the edited text word by word, and look for "one word replaced by another" | Polling interval; a change of more than half counts as a rewrite; do not learn short or common words; edit distance threshold 0.65; common word list |
| [VoiceInk](https://github.com/Beingpax/VoiceInk) `Features/Dictionary/AutoLearn/` | GPL-3.0 | Observe for up to 60 seconds, ending early when focus leaves; use 16 characters before and after the paste position as anchors to find the changed segment in the final text; at most 3 per run; word-form changes do not count | 60 seconds, end when focus leaves; 16-character anchors; 3 per run; word-form change filter; English phrases of at most 3 words |
| [Wispr Flow](https://docs.wisprflow.ai/articles/4052411709-Teach-Flow-your-words-with-the-dictionary) (closed source) | — | A settings switch; auto words the user deleted are not added back | Deleted auto words are recorded and not added back automatically |

The code was written by us and nothing was copied. Both open-source projects split words only by spaces, which does not work for Chinese; the Chinese part is our own approach (see below).

## Flow

1. **Trigger**: voice text is delivered successfully by "paste" (`TranscriptDeliveryOutcome.pasted`) and the switch is on. The delivery result is returned as is, and observation runs in the background; a new delivery cancels the previous observation that has not finished.
   Entry: `SlashVibeApp/Composition/AutoLearningTranscriptPublisher.swift`.
2. **Find the pasted segment** (`AXDictationEditObserver`): read the system focused input field (not this app, not a password field). After pasting, wait 0.3 seconds and then read, trying up to 4 times, until this text appears in `AXValue`. The position prefers the cursor (after pasting the cursor is at the end of this segment); when the cursor cannot be read, require the text to appear only once in the input field, otherwise give up.
3. **Wait for the user to finish editing**: read once every 0.5 seconds. It ends when focus leaves this input field, the input field is cleared (mostly sent by pressing Return), or 60 seconds pass, taking the last content read.
4. **Find the edited segment**: use 16 characters before and after the paste position as anchors to locate it in the final content; give up if the anchors are not unique, and do not guess.
5. **Extract words** (`DictationCorrectionLearner`, a pure algorithm in the domain layer): see below.
6. **Store** (`UserDictionaryCoordinator.learn(from:)`): skip words already in the dictionary or deleted by the user; when the dictionary is full (200 entries) nothing is added, and the user's own words are not pushed out. One learning run publishes only one snapshot.

## Extraction Rules

Segmentation: a run of Latin letters and digits (including hyphens and apostrophes inside a word) counts as one word; each Chinese character (and kana and Hangul) counts on its own; the rest are separators. Words are aligned by longest common subsequence, comparing case-sensitively. Only replacements of the form "delete a segment, immediately insert a segment" are taken; pure additions or pure deletions do not count as corrections.

Overall filter: if the replaced words (by character for Chinese) exceed half of the original, it is treated as a rewrite and nothing is learned. At most 3 words are learned per run.

English (including mixed text):

- A learned phrase has at most 3 words (e.g. "Claude Code"); when more words were changed in a row and the word counts before and after are equal, words are paired one to one and judged individually.
- At least 3 characters; not in the common word list.
- Word-form changes (adding s, es, ed, ing, etc.) do not count.
- Edit distance of the old and new words with spaces removed / the length of the longer one ≤ 0.65.
- Only case or spacing changed: learned only if there is an uppercase letter in the middle (github → GitHub, iphone → iPhone) or the words were joined (open whisper → OpenWhispr); changing only the first letter of a sentence to uppercase is not learned.

Chinese:

- The length difference before and after does not exceed one times (mostly misheard, not rewritten).
- Use the system word segmentation (Foundation `enumerateSubstrings(.byWords)`, which supports Chinese) to find the word where the change sits. Names and terms not in the system dictionary are split into single characters (the person name "Zhang San-feng" splits as "Zhang San / feng", "Feishu" as "Fei / shu", the person name "Li Lei" as "Li / Lei"), and these are exactly the words to learn: adjacent single-character segments are merged in; if that is still fewer than two characters, the immediately adjacent short word (at most 3 characters) is merged in.
- A learned word is 2 to 6 characters.

Examples (all in the tests; the Chinese examples are described in English):

| Original | After | Learned |
|---|---|---|
| Please send the deck to Shunade by Friday | …to Sinead by Friday | Sinead |
| I use github every day | I use GitHub every day | GitHub |
| "Use cloud code to change this" (Chinese sentence) | "Use Claude Code to change this" | Claude Code |
| "Hand this to Doubao-misheard-as-another-word" (Chinese sentence, a misheard name of a chatbot product) | the same sentence with the correct product name | the corrected product name (Doubao) |
| "Today meeting with Zhang San-feng (misheard final character)" (Chinese sentence) | the same sentence with the correct final character | the corrected person name (Zhang San-feng) |
| why did it break | what did it break | (not learned: common word) |
| run the test again | run the tests again | (not learned: word-form change) |

## Data

- `dictionary_entries.source`: `manual` (added by the user or imported) or `learned`. Database migration #8 adds the column, and existing words are all `manual`.
- `dictionary_rejected_learned`: dedup keys of auto words the user deleted. Written when a `learned` word is deleted; these words are not added back automatically, and manual additions by the user are unaffected.
- The "Auto-added" category of the dictionary page shows `learned` words; when there are none it explains where words come from, and when the switch is off it says where to turn it on.

## Privacy and Boundaries

- Read-only, writes no Accessibility attribute; password fields are not read; this app's own input fields are not read.
- Only the pasted segment and 16 characters before and after it are looked at; content does not leave this Mac and is not written to logs (the log records only "how many words were learned").
- Requires the Accessibility permission (which voice input needs anyway); without the permission nothing is observed.

## Known Limitations

- The input fields of some apps do not expose content through Accessibility (some Electron apps, web editors, terminals), and nothing is learned there.
- If the user edits only after 60 seconds, or does not leave the input field or send after finishing and more than 60 seconds pass, the content at 60 seconds is used.
- Chinese relies on the system word segmentation, and occasionally a word is learned as a phrase with one extra character; the user can delete it on the dictionary page, and deleted ones are not added back.
- There is no "learned a new word" notification; learned words can be seen only in the "Auto-added" category of the dictionary page.
