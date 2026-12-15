# Spec Delta: speech-service

## ADDED Requirements

### Requirement: Word timing fields in the speech contract
The speech contract SHALL let a session request ask for word times (`SpeechSessionRequest.wordTimes`, default false) and SHALL return them as `Transcript.words`, a list of `TranscriptWord` values (text, start and end in whole milliseconds from the start of the audio). Both fields SHALL be optional in the encoding, so a payload encoded without them decodes with `wordTimes` false and `words` nil.

#### Scenario: Older payloads
- **WHEN** a request or a transcript encoded before this change is decoded
- **THEN** `wordTimes` is false and `words` is nil

#### Scenario: Round trip
- **WHEN** a transcript with three timed words is encoded and decoded
- **THEN** the decoded words equal the originals

### Requirement: Word times only for history sessions
The service SHALL compute words only for a `history` session that asked for them. It SHALL ignore `wordTimes` on `dictation` and `alwaysOn` sessions and reply to them exactly as before, so the dictation path, its reply and its latency do not change.

#### Scenario: A history session asks for word times
- **WHEN** the app opens a `history` session with `wordTimes` true for English audio, sends the samples and finishes it
- **THEN** the reply's `words` is in time order, starts never decrease, and every end is at or after its start and within the audio's length

#### Scenario: A dictation session is unchanged
- **WHEN** a `dictation` session is opened with `wordTimes` true
- **THEN** its reply has `words` nil and its final pass runs the same code and scheduling as a session without the field

### Requirement: Word timing engine choice
For a word timing pass the service SHALL use the session's preferred engine when it can serve the language, as for any session; otherwise it SHALL use Parakeet Ultra when it can serve the language and is ready, else Parakeet TDT v2 for English, else Apple Speech for a language it serves, with audio time ranges. With no such engine the pass SHALL fail with `noEngine`.

#### Scenario: Preferred engine
- **WHEN** Parakeet Ultra and Parakeet TDT v2 are both ready and an English timing pass asks for Parakeet TDT v2
- **THEN** Parakeet TDT v2 times the audio

#### Scenario: No engine
- **WHEN** no installed engine can serve the dictation's language
- **THEN** the pass fails with `noEngine` and no session is left open

#### Scenario: Japanese
- **WHEN** a Japanese dictation is timed and the Apple Japanese locale is installed
- **THEN** the pass uses Apple Speech with audio time ranges

### Requirement: Parakeet timing path
A Parakeet timing pass SHALL cut the buffer into windows of at most 15 s that overlap by 1 s and decode each window with the batch path (with token durations) on a fresh decoder state, grouping tokens into words with FluidAudio's word grouping. It SHALL NOT use the chunked long-audio path, the sliding window, CTC boosting, cleanup or language detection. A window under 1 s SHALL be padded with silence to 1 s.

#### Scenario: Very short audio
- **WHEN** a timing pass runs on 0.6 s of audio
- **THEN** the audio is padded with silence to 1 s before decoding

### Requirement: Stitching timing windows
The pass SHALL offset each window's words by the window's start and keep each word from the window that owns its start, where ownership changes at the midpoint of each overlap, so no word appears twice and starts never decrease.

#### Scenario: Long audio in windows
- **WHEN** a timing pass runs on 40 s of English speech with Parakeet Ultra ready
- **THEN** it decodes three overlapping windows of at most 15 s with the batch path, and the stitched words are in time order with no word repeated from an overlap

### Requirement: Apple timing path
An Apple Speech timing pass SHALL read each word's audio time range, and SHALL shorten any word longer than 1.2 s to its last 1.2 s, because Apple's ranges absorb a preceding pause into the next word.

#### Scenario: Pause absorbed into a word
- **WHEN** Apple reports a word range of 2.0 s after a pause
- **THEN** the word's start is moved to 1.2 s before its end

### Requirement: Word timing pass priority and logging
A Parakeet word timing pass SHALL run each window as its own `historyPass` job, so a dictation's final pass waits for at most the one window in flight, whatever the recording's length. Its only log line SHALL carry the engine id, milliseconds and an outcome code (`history timing engine=<id> ms=<n> ok=1`, or `ok=0 reason=<code>`), and its signpost SHALL be `wordTiming` in category `latency`. No word, text, word count or length SHALL be logged.

#### Scenario: A dictation during a timing pass
- **WHEN** a timing pass of a 10 minute recording is decoding and the user finishes a dictation
- **THEN** the dictation's final pass runs after at most the one window in flight, before any further timing window

#### Scenario: Logs carry codes only
- **WHEN** a timing pass completes with Parakeet Ultra
- **THEN** the only log line it writes is `history timing engine=ultra ms=<n> ok=1`

### Requirement: Cancelling a timing pass
A word timing pass SHALL check for cancellation between windows (Parakeet) or as results arrive (Apple Speech). When its session is cancelled (`cancelSession`) or its finishing task is cancelled, the pass SHALL stop before the next window, discard its partial words and reply `sessionNotFound`, and it SHALL log `history timing engine=<id> ms=<n> ok=0 reason=cancelled`.

#### Scenario: The user moves on
- **WHEN** the app cancels a timing pass of a 10 minute recording while its third window decodes
- **THEN** no fourth window starts and the reply carries no words
