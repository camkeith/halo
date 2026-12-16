# Spec Delta: speech-service

## ADDED Requirements

### Requirement: Speech time rule
HaloCore SHALL provide a pure function that turns token onset times into speech time in whole milliseconds. Each token SHALL cover the 80 ms encoder frame that starts at its onset. Tokens SHALL be taken in onset order and joined into one run while the gap from the end of the run to the next onset is under 1,000 ms; a gap of 1,000 ms or more SHALL start a new run. Speech time SHALL be the sum of the run lengths, so overlapping or repeated tokens count once. An empty list SHALL give nil, never 0.

#### Scenario: Gap under one second is bridged
- **WHEN** the onsets are 0.00 s and 0.98 s (a gap of 900 ms after the first frame)
- **THEN** speech time is 1,060 ms

#### Scenario: Gap of one second is excluded
- **WHEN** the onsets are 0.00 s and 1.08 s (a gap of exactly 1,000 ms after the first frame)
- **THEN** speech time is 160 ms

#### Scenario: Repeated tokens count once
- **WHEN** the same onsets appear twice in the list, in any order
- **THEN** speech time equals the speech time of the list without the repeats

#### Scenario: No timing
- **WHEN** the onset list is empty
- **THEN** the result is nil

### Requirement: Transcript carries speech time
`Transcript` SHALL have an optional `speechMilliseconds` field. In dictation and always-on replies only this number SHALL cross XPC for timing: no token, token time or word list. The reply to a `history` session that asked for `wordTimes` (add-transcript-player D4) MAY also carry its timed words; that list is not speech time. A transcript encoded without the field SHALL decode with nil, and an encoded transcript with nil SHALL decode with nil.

#### Scenario: Older service reply
- **WHEN** the app decodes a `Transcript` JSON written before this change, which has no `speechMilliseconds` key
- **THEN** decoding succeeds and `speechMilliseconds` is nil

#### Scenario: Value is a number
- **WHEN** a `Transcript` with `speechMilliseconds` 4,200 and no words is encoded
- **THEN** the JSON value for `speechMilliseconds` is the integer 4200 and the payload has no other new key

#### Scenario: Dictation replies carry no word list
- **WHEN** a dictation session finishes
- **THEN** its `Transcript` has nil `words`, and the only timing value it carries is `speechMilliseconds`

### Requirement: Batch passes report speech time
A Parakeet batch session SHALL compute speech time from the onsets of its pass's token timings and return it with the text, whether or not word boosting rescored the text. A batch session with no audio, or a pass with no token timings, SHALL report nil.

#### Scenario: Timed batch pass
- **WHEN** a batch pass returns token timings with onsets 0.00 s, 0.40 s and 2.00 s
- **THEN** the session reports 560 ms (a run of 480 ms and a run of 80 ms) and `mode` `batch`

#### Scenario: Untimed batch pass
- **WHEN** a batch pass returns text with an empty timing list
- **THEN** the session reports nil speech time and the text unchanged

### Requirement: Sliding-window sessions report speech time
Every Parakeet sliding-window session SHALL collect the token timings of every window update it receives, confirmed or not, and report speech time over all of them by the speech time rule when it finishes. Collecting SHALL NOT depend on word boosting. A window that re-decodes words of an earlier window SHALL NOT count their time twice.

#### Scenario: Unboosted long dictation
- **WHEN** a dictation runs past 15 s without a boost vocabulary and its windows report timed tokens
- **THEN** the finished transcript has `mode` `slidingWindow` and a non-nil `speechMilliseconds`

#### Scenario: Overlapping windows
- **WHEN** a second window update repeats the last word of the first with onsets within 5 frames of the first window's onsets for that word
- **THEN** speech time equals the value computed with that word counted once

#### Scenario: Sliding and batch agree
- **WHEN** the opt-in real-model suite runs a sliding-window session and a batch pass of Parakeet Ultra over the same 25 s English recording
- **THEN** the two speech times differ by at most 3 percent

### Requirement: Apple speech reports no speech time
An Apple `SpeechTranscriber` session SHALL report nil speech time, because its word ranges include the silence before a word (design.md D4).

#### Scenario: Apple fallback dictation
- **WHEN** a dictation is served by the Apple engine
- **THEN** the transcript's `speechMilliseconds` is nil

### Requirement: Speech timing stays out of logs and off the hot path
Speech time SHALL NOT be written to any log line, and computing it SHALL add no measurable time from the end of speech to the final text.

#### Scenario: Session end line
- **WHEN** a session finishes
- **THEN** the `session end` log line has the same fields as before this change

#### Scenario: Latency before and after
- **WHEN** the `-HaloTranscribeFile` harness runs an optimized build from before this change and one with it back to back in one session, in the order before, after, after, before, with 20 repetitions of a 10 s and a 25 s recording per run
- **THEN** for each recording the pooled p50 `endOfSpeechToText` of the build with the change is at most 2 ms above that of the build before it, and the pooled p95 at most 5 ms above
