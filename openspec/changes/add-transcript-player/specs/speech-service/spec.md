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
For a word timing pass the service SHALL use Parakeet Ultra when it can serve the language and is ready, else Parakeet TDT v2 for English, else Apple Speech for a language it serves, with audio time ranges. With no such engine the pass SHALL fail with `noEngine`.

#### Scenario: No engine
- **WHEN** no installed engine can serve the dictation's language
- **THEN** the pass fails with `noEngine` and no session is left open

#### Scenario: Japanese
- **WHEN** a Japanese dictation is timed and the Apple Japanese locale is installed
- **THEN** the pass uses Apple Speech with audio time ranges

### Requirement: Parakeet timing path
A Parakeet timing pass SHALL decode the whole buffer with the batch path (chunked past 15 s, with token durations) on a fresh decoder state and group tokens into words with FluidAudio's word grouping. It SHALL NOT use the sliding window, CTC boosting, cleanup or language detection. Audio under 1 s SHALL be padded with silence to 1 s.

#### Scenario: Long audio keeps real word ends
- **WHEN** a timing pass runs on 40 s of English speech with Parakeet Ultra ready
- **THEN** the words come from the chunked batch path, not the sliding window

#### Scenario: Very short audio
- **WHEN** a timing pass runs on 0.6 s of audio
- **THEN** the audio is padded with silence to 1 s before decoding

### Requirement: Apple timing path
An Apple Speech timing pass SHALL read each word's audio time range, and SHALL shorten any word longer than 1.2 s to its last 1.2 s, because Apple's ranges absorb a preceding pause into the next word.

#### Scenario: Pause absorbed into a word
- **WHEN** Apple reports a word range of 2.0 s after a pause
- **THEN** the word's start is moved to 1.2 s before its end

### Requirement: Word timing pass priority and logging
A word timing pass SHALL run as a `historyPass` job. Its only log line SHALL carry the engine id, milliseconds and an outcome code (`history timing engine=<id> ms=<n> ok=1`, or `ok=0 reason=<code>`), and its signpost SHALL be `wordTiming` in category `latency`. No word, text, word count or length SHALL be logged.

#### Scenario: A dictation during a timing pass
- **WHEN** a timing pass is decoding and the user finishes a dictation
- **THEN** the dictation's final pass is scheduled before any further timing work

#### Scenario: Logs carry codes only
- **WHEN** a timing pass completes with Parakeet Ultra
- **THEN** the only log line it writes is `history timing engine=ultra ms=<n> ok=1`
