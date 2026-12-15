# Spec Delta: meeting-transcription

## Purpose

Defines how `HaloSpeech.xpc` transcribes meetings: the session kinds and XPC methods, the scheduler classes, live captions per track, the meeting language, Silero VAD as a gate, bleed and echo handling, the post-meeting batch pass with its failure and redo, the interim speaker attribution, and the model pins (synthesis D4 to D7, D25, 2.3 items 3 and 5, 7 budgets, row 16; gap-real-audio-meeting-quality F items 5 to 8; report 14 section 9.1).

## ADDED Requirements

### Requirement: Meeting session kinds
`SpeechSessionKind` SHALL add `meetingLive` and `meetingRepass`, and `SpeechSessionRequest` SHALL add `track` (`me` or `others`), `echoReference`, `speakerRanges` and `gatedRanges`; a request without these fields SHALL decode as before.

#### Scenario: Older request still decodes
- **WHEN** a JSON `SpeechSessionRequest` without the new fields is decoded
- **THEN** it decodes with them nil and its kind unchanged

### Requirement: Live update and meeting XPC methods
`HaloSpeechServiceXPC` SHALL add `appendAudioForUpdate(sessionID:samples:withReply:)`, routed by session kind and replying with a `LiveTranscriptUpdate` (confirmed segments with session-timeline start and end milliseconds and text, the volatile tail, one speech flag per completed 256 ms VAD window), `appendMeetingReference(sessionID:samples:)`, `setMeetingGate(sessionID:on:)`, and `finishMeetingSession(sessionID:withReply:)`, replying with a `MeetingTranscript`.

#### Scenario: Round trip
- **WHEN** a `LiveTranscriptUpdate` with two segments and four speech flags is encoded and decoded
- **THEN** the decoded value equals the original

### Requirement: Meeting job classes in the ANE scheduler
`AneJobKind` SHALL add `meetingLive`, ordered after `dictationFinal` and before `alwaysOnLive`, and `meetingRepass`, in one class with `alwaysOnPost` (arrival order within the class). The scheduler SHALL NOT start a `meetingRepass` or `alwaysOnPost` job while a dictation session or a `meetingLive` session is open in the service, and SHALL re-check before each such job.

#### Scenario: Dictation final jumps the queue
- **WHEN** a `meetingLive` window and a `dictationFinal` are queued while another job runs
- **THEN** the dictation final runs first

#### Scenario: Repass waits for a live meeting
- **WHEN** a `meetingRepass` block is queued while a `meetingLive` session is open
- **THEN** it does not start until that session finishes or is cancelled

#### Scenario: Repass waits for a dictation
- **WHEN** a dictation session opens between two repass blocks
- **THEN** the next block starts only after the dictation session finishes

### Requirement: Live captions per track
Each track of a recording meeting in an Ultra language SHALL have its own `meetingLive` session that keeps a 16 kHz ring and, each time 11 s of new audio plus 2 s of right context are available, decodes one 15 s window (2 s left context, 11 s center, 2 s right context). Tokens in the center SHALL become confirmed segments with meeting-timeline times; tokens in the right context SHALL be the volatile tail, which SHALL never be stored.

#### Scenario: Captions arrive
- **WHEN** a fake decoder confirms text for the first window of the Others track
- **THEN** the next `appendAudioForUpdate` reply carries one confirmed segment with track times from 0 to at most 11,000 ms, and the app stores it as a `live` segment on the `others` track

### Requirement: Live decodes inside the scheduler slot
Each live window SHALL be decoded with `AsrManager.transcribe` on the resident Ultra models inside one `meetingLive` scheduler slot and one `meetingLiveHop` signpost. The service SHALL NOT use `SlidingWindowAsrManager` for meetings.

#### Scenario: Decode inside the slot
- **WHEN** a live session decodes a window with a fake decoder that records whether a scheduler slot is held
- **THEN** every decode call happened inside a `meetingLive` slot

### Requirement: Meeting language
A meeting SHALL start in the dictation language and store it in `meeting.language`; the owner SHALL be able to change it from the meeting header. A change while recording SHALL reopen both live sessions in the new language at the next second.

#### Scenario: Change while recording
- **WHEN** the owner switches an English recording to German
- **THEN** both live sessions are finished and reopened in German, and the meeting's `language` is German

### Requirement: Languages without live captions
For Japanese and Chinese, no live captions SHALL be produced and the final pass SHALL run through Apple `SpeechTranscriber` when the locale is installed. For a language with no engine, both tracks SHALL record and the audio SHALL be kept. When a language has no live captions and the voice detector is installed, the service SHALL open a VAD-only `meetingLive` session per track.

#### Scenario: Japanese meeting
- **WHEN** a meeting starts with the dictation language set to Japanese and the Japanese locale installed
- **THEN** both tracks record, no caption segments arrive, speech flags arrive, and after Stop the final pass runs through `SpeechTranscriber`

#### Scenario: Language without an engine
- **WHEN** a meeting starts in a language the routing table cannot serve
- **THEN** both tracks record, no final pass runs, and the meeting's audio is kept

### Requirement: Silero VAD loading
The service SHALL load Silero VAD only from its verified install directory with `MLModel(contentsOf:configuration:)` and CPU-only compute units, then `VadManager(config: VadConfig(computeUnits: .cpuOnly), vadModel:)`. It SHALL NOT call `VadManager(config:modelDirectory:)`, `VadManager()`, `ModelHub` or `DownloadUtils`.

#### Scenario: No download path
- **WHEN** `make lint` runs on this change
- **THEN** `meetingOffline` finds none of those calls under `Packages/HaloML/Sources`

### Requirement: Silero VAD as a gate only
The service SHALL run VAD on each live track with one stream state and a remainder buffer so flags come from contiguous 4,096-sample windows. The flags SHALL be used only for the 15-minute no-speech auto-stop, bleed gating, the in-meeting zeros signal and the "no one spoke" stop copy, and SHALL NOT cut ASR segments on a track with no detected bleed.

#### Scenario: Flags from contiguous windows
- **WHEN** 3 s of audio arrive in 1 s appends
- **THEN** exactly 11 flags are returned in total (the 11 complete 4,096-sample windows) and the remaining samples carry into the next append

#### Scenario: Finishing with a partial window
- **WHEN** a live caption session finishes with bleed gating on, or a post-meeting pass finishes with a partial window that overlaps a bleed-gated span
- **THEN** the service pads only the detector input, keeps the original samples for a speech result and substitutes equal-length silence for a non-speech result; the padding never reaches the decoder or extends the timeline
- **AND** a partial window outside gating passes through unchanged

#### Scenario: VAD not installed
- **WHEN** the VAD model is not installed during a meeting
- **THEN** speech flags are absent, captions continue, the silence auto-stop is off for that meeting, and nothing is downloaded

### Requirement: Output route
`OutputRoute` SHALL classify the default output as headphones (Bluetooth or Bluetooth LE transport, a USB device with an input stream, or a built-in output whose data source is headphones) or speakers (everything else), sampled at start and on every output change, and the app SHALL store each speakers interval as a `speakers` span.

#### Scenario: Unknown output
- **WHEN** the default output is an HDMI display
- **THEN** the route is speakers

### Requirement: Bleed gating
`BleedDetector` (`HaloPlatform`), in the app, SHALL mark a confirmed Me segment as bleed when at least 3 of its lower-cased word trigrams appear in Others segments overlapping it within 3 s. On speakers, after 2 bleed segments within 60 s, the app SHALL turn on gating of the live Me session with `setMeetingGate` for the rest of that route span and store a `bleedGate` span; on headphones nothing SHALL be gated.

#### Scenario: Echo on speakers
- **WHEN** on speakers two Me segments repeat Others words within 60 s
- **THEN** the app calls `setMeetingGate(on: true)` once, later live Me audio reaches the live windows only in windows flagged as speech, a `bleedGate` span is stored, and `meeting bleed gate=on` is logged once

#### Scenario: Headphones
- **WHEN** the route is headphones and a Me segment repeats Others words
- **THEN** no gating happens

### Requirement: Post-meeting batch pass
After stop or recovery, each kept track SHALL use the language's final engine (batch Ultra with library defaults for Ultra languages). The track SHALL be split into pieces of at most 15 s, each ending at the lowest-RMS 200 ms in its last 4 s unless it ends the track. Each `meetingRepass` job SHALL cover one block of at most two pieces, decoded concurrently for Ultra. Ultra ASR SHALL take at most 3 s per 10 minutes on the M4 Max.

#### Scenario: Block boundaries
- **WHEN** 75 s of synthetic audio with silences at 13.5 s, 27 s, 40.5 s, 54 s and 67.5 s is split
- **THEN** the pieces end inside those silences, no piece exceeds 15 s, and the three blocks of two pieces each end inside the silences at 27 s and 54 s and at the track's end

#### Scenario: One job per block
- **WHEN** a block's first piece is decoding and a dictation opens before the block's second piece starts
- **THEN** the second piece runs inside the same job, and the next block starts only after the dictation's P3 gate clears

#### Scenario: Budget (opt-in)
- **WHEN** `TEST_RUNNER_HALO_MODEL_TESTS=1 make test` runs the repass budget test on a 10-minute fixture on the M4 Max
- **THEN** the measured ASR time is at most 3 s and is recorded with chip, macOS build and power state

#### Scenario: Split costs little accuracy (opt-in)
- **WHEN** the same run decodes the fixture as blocks and as one whole-file call
- **THEN** the blocks' WER is at most 0.3 points above the whole-file WER

### Requirement: Atomic final transcript publication
Only after every track with kept audio finishes decoding SHALL one transaction replace the previous segments of all reprocessed tracks, update final metadata, and mark the meeting `done`.

#### Scenario: Live text replaced
- **WHEN** the final pass of the meeting finishes successfully
- **THEN** every reprocessed track has only `final` segments and search on those tracks finds only final text

### Requirement: Final pass failure and redo
When the final pass fails, the meeting SHALL become `failed` with `final_stopped_ms`, keep its live segments, and log `meeting repass failed code=`. Retry and Redo Final Transcript SHALL rerun the pass on the kept audio; Redo Final Transcript SHALL be available while the meeting's audio is kept.

#### Scenario: The second track fails
- **WHEN** Me finishes decoding but Others fails
- **THEN** neither track's earlier transcript is replaced and both remain searchable

#### Scenario: Retry succeeds
- **WHEN** a failed meeting's Retry runs and the fake service succeeds
- **THEN** the meeting is `done` with only `final` segments

### Requirement: Echo removal in the post pass
For Me-track spans captured on speakers (`speakerRanges`), the post pass SHALL run LocalVQE v1.3 (256 ms, CPU-only, loaded locally) through one stream per span, feeding each block's Me and Others samples to `enhance(mic:reference:)` and calling `flush()` at the span's end, before ASR. Inside `gatedRanges` it SHALL transcribe only VAD speech windows, marking segments `gated`. Headphone spans SHALL NOT be processed, no extra delay compensation SHALL be applied, and stored Me audio SHALL stay raw.

#### Scenario: Speaker span
- **WHEN** a meeting's Me track has a speakers span from 2 to 8 minutes
- **THEN** only that span goes through the canceller with the Others samples of the same span as reference, and the stored recording is unchanged

#### Scenario: Alignment
- **WHEN** a synthetic impulse at sample i of a speaker span passes through the fake stream across a 30 s block boundary
- **THEN** the output impulse is at sample i and the span's output length equals its input length

#### Scenario: Canceller not installed
- **WHEN** LocalVQE is not installed
- **THEN** the post pass transcribes the raw Me track, applies bleed gating, and the meeting is marked echo not removed

### Requirement: Interim speaker attribution
Until the FluidAudio `Diarizer` trait is available, the Others track SHALL be presented as one speaker labelled "Others" (or the owner's rename) and the Me track as "Me" ("In the room" for an in-person meeting); no surface SHALL show per-person labels for the Others track.

#### Scenario: Three people on the call
- **WHEN** a meeting's Others track holds three voices
- **THEN** every Others turn reads the one Others label

### Requirement: Meeting model pins
`ModelRegistry` SHALL pin `sileroVad` (`FluidInference/silero-vad-coreml` at `b419383c55c110e2c9271fa6ee0ea83d03c70d96`, MIT) and `localVqe` (`FluidInference/localvqe-coreml` at `4205430781c240397073d6f7bf676fb4c732fc12`, Apache-2.0) with every file's size and SHA-256 as listed in design.md, in a `ModelRegistry.meetings` list and in neither `ModelRegistry.all` nor `ModelRegistry.onboarding`; the service SHALL load them only from verified install directories and SHALL never download.

#### Scenario: Registry
- **WHEN** `RegistryTests` run
- **THEN** both specs have 40-hex revisions, every file has a 64-hex SHA-256, `ModelRegistry.meetings` holds both, and neither is in `ModelRegistry.all` or `ModelRegistry.onboarding`

#### Scenario: Pins match upstream (opt-in)
- **WHEN** `HALO_NETWORK_TESTS=1 swift test --package-path Packages/HaloModels --filter RegistryPinTests` runs
- **THEN** both meeting pins' file sizes and LFS hashes match the Hugging Face API at the pinned revision

### Requirement: Meeting speech lines and signposts
The service and `SpeechServiceClient` SHALL log meeting work with codes and milliseconds only and SHALL wrap each live window decode in a `meetingLiveHop` signpost and each repass block in a `meetingRepassBlock` signpost, never in `endOfSpeechToText`.

#### Scenario: No dictation latency mixing
- **WHEN** a meeting repass finishes through `SpeechServiceClient`
- **THEN** no `endOfSpeechToText` interval is emitted
