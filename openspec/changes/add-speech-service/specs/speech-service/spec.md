# Spec Delta: speech-service

## Purpose

Defines how `HaloSpeech.xpc` turns 16 kHz mono audio into text: which models it loads and how it keeps them ready, which engine serves which language, how audio and results cross XPC, how it keeps dictation fast, and what it may log.

## ADDED Requirements

### Requirement: Typed speech contract
The speech service SHALL export a typed XPC protocol, defined in `HaloCore`, that extends the service ping with `prepare`, `prewarm`, `beginSession`, `appendAudio`, `finishSession` and `cancelSession`. Audio SHALL cross XPC as raw 16 kHz mono little-endian Float32 samples; structured requests and replies SHALL cross as JSON-encoded values of `HaloCore` types. The app SHALL reach the service only through this contract.

#### Scenario: Ping still answers
- **WHEN** the app's launch diagnostic pings the speech service
- **THEN** the service replies with its kind, version, build and process id as before

#### Scenario: A dictation round trip
- **WHEN** a client begins a session in English, appends 16 kHz mono Float32 audio of speech and finishes the session
- **THEN** the reply is a transcript naming the text, the engine that produced it, the language, the mode (batch or sliding window), the audio length and the decode time in milliseconds

#### Scenario: Malformed audio
- **WHEN** a chunk whose byte count is not a multiple of 4 is appended to a session
- **THEN** finishing that session returns the `invalidAudio` error and no text

### Requirement: Audio order within a session
The service SHALL process a session's appended audio in the order the client sent it, and finishing a session SHALL include every chunk sent before the finish, without the client waiting for intermediate replies.

#### Scenario: Many small chunks
- **WHEN** a client sends 200 chunks one after another on one connection and then finishes the session
- **THEN** the engine receives all 200 chunks, in the order sent, before it produces the transcript

### Requirement: One session at a time
The service SHALL keep at most one open dictation session. Beginning a new session SHALL cancel any open one. Finishing an unknown or cancelled session SHALL return `sessionNotFound`. Finishing a session with no audio SHALL return empty text without running a model.

#### Scenario: New session replaces an old one
- **WHEN** a session is open and the client begins another session
- **THEN** the first session is cancelled and finishing it returns `sessionNotFound`

#### Scenario: Silence at release
- **WHEN** a session is finished without any appended audio, whichever engine serves it
- **THEN** the transcript text is empty and no model runs

### Requirement: Explicit dictation language
Every session SHALL name exactly one language from a fixed set: the 25 Parakeet Ultra languages (en, de, fr, es, pt, it, nl, bg, hr, cs, da, et, fi, el, hu, lv, lt, mt, pl, ro, sk, sl, sv, ru, uk) plus Japanese (ja) and Mandarin (zh). The set SHALL have no automatic value, and the service SHALL never detect or change the language.

#### Scenario: No automatic language
- **WHEN** the set of dictation languages is listed
- **THEN** it has exactly 27 values and none of them means "automatic"

#### Scenario: Japanese never reaches Parakeet
- **WHEN** a Japanese or Mandarin session begins while Parakeet Ultra is ready
- **THEN** the session is served by Apple `SpeechTranscriber` if its `ja-JP` or `zh-CN` asset is installed, and otherwise begins with the `noEngine` error

### Requirement: Engine fallback order
The service SHALL choose one engine per session at `beginSession`. English SHALL use Parakeet Ultra when ready, then Parakeet TDT v2 when ready, then Apple `SpeechTranscriber` when its `en-US` asset is installed. German, French, Spanish, Portuguese and Italian SHALL use Ultra, then `SpeechTranscriber` when their locale asset is installed. Every other Ultra language SHALL use Ultra only. When no engine qualifies, the session SHALL fail with `noEngine` naming the language.

#### Scenario: Ultra still compiling
- **WHEN** an English session begins while Parakeet Ultra is loading for the first time and the `en-US` Apple asset is installed
- **THEN** the session is served by `SpeechTranscriber` and its transcript names that engine

#### Scenario: Ultra failed and v2 installed
- **WHEN** Parakeet Ultra failed to load, v2 is ready, and an English session begins
- **THEN** the session is served by v2

#### Scenario: Dutch without Ultra
- **WHEN** a Dutch session begins and Parakeet Ultra is not ready
- **THEN** the session fails with `noEngine` for Dutch, because no Apple locale exists for Dutch

### Requirement: Client recovery after an interruption
The app's speech client SHALL, when its connection to the speech service is interrupted, send `prepare` to the service again without waiting for a caller, so the relaunched service starts loading its models before the next dictation.

#### Scenario: Service crash between dictations
- **WHEN** the speech service exits unexpectedly while the app holds a connection to it
- **THEN** the client sends `prepare` on its own, the service is relaunched and starts loading Parakeet Ultra before the user's next key-down

### Requirement: Excluded engines and downloads
The service SHALL never load or run Parakeet v3, and SHALL never request an Apple speech asset download or install.

#### Scenario: Engines in use
- **WHEN** the engines the service can choose are listed
- **THEN** they are Parakeet Ultra, Parakeet TDT v2 and Apple `SpeechTranscriber`, and no code path maps to Parakeet v3

#### Scenario: Missing Apple asset
- **WHEN** a German session begins, Ultra is not ready and the `de-DE` asset is not installed
- **THEN** the session fails with `noEngine` for German and no asset download is requested

### Requirement: Verified local models only
The service SHALL load a Parakeet model only from the install directory that `HaloCore`'s `ModelStoreLocation` computes for its registry entry, only after `ModelVerifier` has verified that directory in the service's own process, and only on the CPU and Neural Engine. It SHALL never download a model, never accept a model path from a client, and never run speech recognition on the GPU.

#### Scenario: Model not installed
- **WHEN** the service prepares and Parakeet Ultra's install directory does not exist
- **THEN** Ultra's state is `notInstalled` and no load is attempted

#### Scenario: Corrupt model
- **WHEN** one byte of an installed Ultra file differs from its registry digest
- **THEN** Ultra's state is `failed` with a reason naming the integrity error and the file's repo-relative path, and Core ML never opens the file

#### Scenario: Unlisted model bundle in the install directory
- **WHEN** the install directory holds a model bundle that FluidAudio would open but the registry manifest does not list, such as `CtcHead.mlmodelc`
- **THEN** the model's state is `failed` naming that path and no load is attempted

#### Scenario: Compute units
- **WHEN** a Parakeet model is loaded
- **THEN** its Core ML configuration uses the CPU and Neural Engine compute units and never the GPU

### Requirement: Resident models
The service SHALL start loading Parakeet Ultra, then v2 if installed, when it receives its first speech request (`prepare`, `prewarm` or `beginSession`), and SHALL NOT load any model at process launch or for a ping alone. It SHALL NOT block sessions or replies while a model compiles. A loaded model SHALL stay loaded for the life of the service, and once a model is ready the service SHALL hold an XPC transaction so it is not exited for inactivity.

#### Scenario: Ping alone loads nothing
- **WHEN** the speech service is launched and receives only pings, as in a test host
- **THEN** no model is verified or opened and no XPC transaction is held

#### Scenario: Idle service stays alive
- **WHEN** Ultra is ready and no request arrives for three minutes
- **THEN** the speech service is still running with the same process id and Ultra still loaded

### Requirement: Idempotent preparation
`prepare` SHALL return the state of every engine without waiting for a load, and SHALL start loading any model whose state is not installed or failed, so a model installed after launch is picked up. Calling it again SHALL NOT start a second load of a model that is loading or ready.

#### Scenario: Prepare during a compile
- **WHEN** the app calls `prepare` while Ultra's first compile is still running
- **THEN** the reply arrives without waiting for the compile and reports Ultra as `loading`

#### Scenario: Prepare twice
- **WHEN** `prepare` is called twice in a row before a load finishes
- **THEN** each model is loaded once

#### Scenario: Model installed after launch
- **WHEN** Ultra was `notInstalled` at launch, the app then installs it and calls `prepare`
- **THEN** the service verifies and loads it and later reports it `ready`

### Requirement: Batch and sliding-window transcription
A Parakeet session SHALL be transcribed in one batch pass at finish while it holds at most 15 s of audio (240,000 samples). When its audio passes 15 s the session SHALL switch to FluidAudio's sliding-window recognizer (11 s chunks with 2 s of left and right context), feed it all audio so far and every later chunk, and finish with the sliding window's final result and no extra batch pass.

#### Scenario: Short dictation
- **WHEN** a session receives exactly 240,000 samples and is finished
- **THEN** one batch pass runs on exactly those samples and the transcript's mode is batch

#### Scenario: Long dictation
- **WHEN** a session receives 240,001 samples or more
- **THEN** the sliding-window recognizer receives every sample in order, no batch pass runs, and the transcript's mode is sliding window

### Requirement: Language hint to the recognizer
Every Parakeet pass for an Ultra language other than French SHALL pass that language to FluidAudio's language filter, on the batch and the sliding-window path alike. French SHALL pass no hint.

#### Scenario: Language hint on both paths
- **WHEN** a Polish session runs in batch mode, and another Polish session passes 15 s and runs in the sliding window
- **THEN** both passes give FluidAudio the Polish language hint; a French session gives no hint

### Requirement: Key-down prewarm
The service SHALL accept a one-way `prewarm` for a language. For a Parakeet engine it SHALL run one encoder-only call when the model has not run for at least 2 seconds, and skip it otherwise. While a batch-mode session is open, the service SHALL repeat that prewarm at user-initiated priority whenever 2 seconds pass without a model call, and SHALL start no such re-warm once `finishSession` for that session has arrived. A prewarm SHALL never fail or delay the caller.

#### Scenario: First dictation after a pause
- **WHEN** Ultra has been idle for 30 seconds and the client sends `prewarm` for English
- **THEN** one encoder-only call runs before the user's audio arrives

#### Scenario: Back-to-back dictations
- **WHEN** Ultra ran 1 second ago and the client sends `prewarm`
- **THEN** no model call runs

#### Scenario: No re-warm after finish
- **WHEN** `finishSession` has arrived and an append it drains finds Ultra unused for 2 seconds
- **THEN** no re-warm runs, so the final does not queue behind one

### Requirement: Dictation-first Neural Engine scheduling
All Parakeet Core ML work that Halo submits, except the chunk decodes a sliding-window session runs while it streams, SHALL go through one scheduler that runs one job at a time, runs any queued dictation final before queued background work, and drops a background job (such as a prewarm) instead of queueing it when other work is running or queued.

#### Scenario: Final arrives while a prewarm runs
- **WHEN** a prewarm is running and a dictation final and another prewarm are submitted
- **THEN** the final runs next and the second prewarm is dropped

### Requirement: Dictation priority on the final path
The service SHALL run the work of `finishSession` at user-initiated priority or higher from the moment the request arrives until the reply is sent.

#### Scenario: Final pass priority
- **WHEN** a session is finished
- **THEN** every task the service creates for that finish carries user-initiated priority or higher

### Requirement: Latency signposts
The app and the service SHALL emit `os_signpost` intervals on subsystem `io.github.camkeith.halo`, category `latency`: `prewarm` and `finalPass` and `modelLoad` in the service, and `endOfSpeechToText` in the app from sending `finishSession` to decoding its reply. The app SHALL also log one `.notice` line per finished session with the end-of-speech-to-text milliseconds, the engine, the mode and the audio length, and no text.

#### Scenario: Measured round trip
- **WHEN** a session is finished through the app's speech client
- **THEN** an `endOfSpeechToText` interval is emitted and the `speech` log has one line with its milliseconds, engine, mode and audio milliseconds

### Requirement: Speech logging privacy
Neither Halo nor the speech libraries it hosts SHALL write transcript text, transcript length or audio samples to the unified log or to standard error. Halo's own speech log lines SHALL use `.notice` with public values limited to ids, states, languages, modes and timings. The FluidAudio logger SHALL be limited to warnings and above with console mirroring off before the library is first used.

#### Scenario: FluidAudio logging policy
- **WHEN** the speech service starts
- **THEN** FluidAudio's minimum log level is `warning` and its console mirroring is off before any model loads

#### Scenario: Session end log
- **WHEN** a session finishes with text
- **THEN** the `speech` log line for it names the engine, mode and timings and contains none of the text

### Requirement: Debug transcription trigger
Debug builds SHALL accept `-HaloTranscribeFile <path>` (with optional `-HaloTranscribeLanguage <code>` and `-HaloTranscribeRepeat <n>`) as launch arguments only, stream that 16 kHz mono WAV file to the speech service in 100 ms chunks at real-time pace after a prewarm, and write the transcript to `<path>.txt`. Debug builds SHALL accept `-HaloInstallModel <id>` to install one registry model. Release builds SHALL contain neither argument.

#### Scenario: Transcribe a synthesized file
- **WHEN** a Debug build is opened with `--args -HaloTranscribeFile /tmp/x/u.wav` and Ultra is installed
- **THEN** `/tmp/x/u.wav.txt` holds the transcript and the `speech` log holds an `endOfSpeechToText` line for it

#### Scenario: Release build
- **WHEN** the Release app binary is searched for `HaloTranscribeFile` and `HaloInstallModel`
- **THEN** neither string is found
