# Spec Delta: dictation-history

## ADDED Requirements

### Requirement: Speaking words count
HaloCore SHALL provide `SpeakingWords.count(_:language:)`, which counts the `NLTokenizer(unit: .word)` tokens of a text tokenized in the dictation's language. Empty or whitespace-only text SHALL count 0. The count SHALL be deterministic for the same text, language and macOS.

#### Scenario: English sentence
- **WHEN** the text is "Send the draft to Siobhan by Friday, okay?" in English
- **THEN** the count is 8

#### Scenario: Japanese and Mandarin
- **WHEN** the text is "明日の会議は十時からです。" in Japanese, or "我们明天上午十点开会。" in Mandarin
- **THEN** the counts are 8 and 5

#### Scenario: Empty text
- **WHEN** the text is empty
- **THEN** the count is 0

### Requirement: Numbers count at spoken length
A token made only of digits, or of digits with the language's grouping and decimal separators, SHALL count as the number of word tokens in its `NumberFormatter` `.spellOut` rendering in that language, with soft hyphens removed. A numeric token of more than 9 digits SHALL count one word per digit. A token that does not parse as a number SHALL count as one word.

#### Scenario: Numbers at spoken length
- **WHEN** the text is "I'll meet you at 3:30 in room 2026." in English
- **THEN** the count is 12 ("2026" counts 4, "3" and "30" count 1 each)

#### Scenario: Grouped and decimal numbers
- **WHEN** the text is "We sold 1,250 units, up 3.5 percent, in Q3." in English
- **THEN** the count is 15 ("1,250" counts 5, "3.5" counts 3, "Q3" counts 1)

#### Scenario: German compound number
- **WHEN** the text is "Das kostet 2026 Euro." in German
- **THEN** the count is 4

#### Scenario: Long digit run
- **WHEN** the text is "call 5551234567 now" in English
- **THEN** the count is 12

### Requirement: Stored speech timing
The `dictation` table SHALL have the nullable integer columns `speech_ms`, `word_count`, `tz_offset_min`, `previous_speech_ms` and `previous_word_count`, added by one new migration file whose SHA-256 is pinned like the earlier migrations. Rows that exist when the migration runs SHALL keep null in every new column; nothing is backfilled.

#### Scenario: Existing rows after the migration
- **WHEN** a store with v5 dictation rows opens with this change
- **THEN** every new column of those rows is null and their other columns are unchanged

#### Scenario: Migration file changed
- **WHEN** the new migration file's text differs from its pinned SHA-256
- **THEN** opening the store fails its migration check, as for v1 to v5

### Requirement: Timing migration survives renumbering
The migration SHALL apply its statements only when `dictation.speech_ms` does not exist yet, so a library already migrated under the provisional identifier opens after the identifier is renumbered.

#### Scenario: Migration renumbered after it ran
- **WHEN** a store that applied this migration under one identifier opens with the same migration registered under another identifier
- **THEN** the store opens, the new identifier is recorded as applied, and each of the five columns exists once

### Requirement: Timing is written with every transcript
Every write of a dictation's transcript (finish, Retry, Transcribe and recovery) SHALL store the transcript's speech time in `speech_ms` (null when the service reported none) and its word count in `word_count`, in the same statement as the text. The word count SHALL be `SpeakingWords.count` of the service's transcript text (`Transcript.text`, before dictionary snapping, snippet expansion and cleanup), computed by the app when it builds the stored fields, never on the insertion path.

#### Scenario: Finished dictation
- **WHEN** a dictation finishes with a transcript of 12 counted words and `speechMilliseconds` 3,400
- **THEN** its row has `word_count` 12 and `speech_ms` 3400

#### Scenario: Apple dictation
- **WHEN** a dictation finishes on the Apple engine
- **THEN** its row has a `word_count` and a null `speech_ms`

#### Scenario: Recovered dictation
- **WHEN** a dictation recovered after a crash is transcribed in the background
- **THEN** its row stores that transcript's `speech_ms` and `word_count` with its text

#### Scenario: Snippet expansion does not inflate words
- **WHEN** a dictation's spoken trigger "my address" expands to a 20-word snippet
- **THEN** `word_count` counts the transcript's words, not the expansion's

### Requirement: Timing follows its transcript through Retry and restore
A Retry SHALL move the current speech time and word count to `previous_speech_ms` and `previous_word_count` together with the previous text, and restoring the previous transcript SHALL swap both pairs back.

#### Scenario: Retry then restore
- **WHEN** a dictation with `speech_ms` 3400 and `word_count` 12 is retried into a transcript with 3,500 and 13, and the previous transcript is then restored
- **THEN** after the retry the row has 3500 and 13 with `previous_speech_ms` 3400 and `previous_word_count` 12, and after the restore it has 3400 and 12 with 3500 and 13 as the previous values

#### Scenario: Retry on an engine without timing
- **WHEN** a dictation with `speech_ms` 3400 is retried on the Apple engine
- **THEN** `speech_ms` becomes null and `previous_speech_ms` is 3400

### Requirement: Words are counted once
Corrections, Undo AI Edit and replacement undo SHALL NOT change `speech_ms` or `word_count`; the count is never recomputed after the transcript write.

#### Scenario: Correction
- **WHEN** the user corrects a dictation's text with Correct…
- **THEN** its `word_count` and `speech_ms` are unchanged

### Requirement: Time zone frozen at creation
When a dictation row is created, the store SHALL write `tz_offset_min`: the offset in minutes east of UTC of the Mac's time zone at the dictation's start (`secondsFromGMT(for: createdAt) / 60`). Later writes SHALL NOT change it.

#### Scenario: Dictation in New York in winter
- **WHEN** a dictation begins at 2026-12-07 15:00 UTC with the time zone America/New_York
- **THEN** its row has `tz_offset_min` -300

#### Scenario: Retry in another zone
- **WHEN** that dictation is retried after the Mac moves to Europe/Berlin
- **THEN** `tz_offset_min` stays -300

### Requirement: Timing figures are never logged
No log line SHALL contain a dictation's speech time, word count or time zone offset.

#### Scenario: History finish line
- **WHEN** a dictation's text is stored
- **THEN** the `history journal finish frames=` line is unchanged and no new log line is written
