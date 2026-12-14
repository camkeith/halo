# Proposal: add-transcript-player

## Why

The owner asked on 2026-12-13: "for viewing transcripts for meetings or dictations there should be a waveform and some nice timeline animation under it with words that appear darker if the user plays the audio recording so it is nice to listen and see the transcript. also add 0.5x, 2x and 5x maybe? whatever is standard here." The owner had asked on 2026-12-07 for the meeting half of this ("we should have a nice way to replay a call with the audio and the transcription right?", brief `add-meeting-replay`).

Today a dictation's replay is one secondary button in the detail footer: Play or Pause with "0:04 / 0:12" in Martian Mono (add-dictation-history D8). There is no picture of the audio, no way to seek, no speed control, and the text does not follow the voice. Meetings (add-meeting-capture, draft PR #49) store two encrypted tracks and a timed transcript but have no playback at all.

The parts already exist. Parakeet produces per-token times on every pass and Halo throws them away (`ParakeetBackend.swift`, `DictationSession.swift`; add-speech-timing keeps only their onsets as a count). The audio is already decrypted into memory for replay. This change joins them into one player: a waveform of the recording, a time ruler under it, and the transcript lighting word by word as it plays.

## Magic moment

You open last Tuesday's dictation and press Space. A quiet contour of your own voice draws in under the title, the playhead glides along it, and the words you said darken one by one exactly as you hear them, even though Halo cleaned them up, swapped in your dictionary spelling and expanded a snippet. You press `]` twice to listen at 1.5x with your pitch intact, click a word halfway down to jump there, and the page keeps that word in view without you scrolling. Nothing was stored to make this work: Halo listened to the audio again, on this Mac, the moment you opened it.

The five magic tests (common rules, MAGIC):

- **It already knows.** Speed is remembered per kind; the playhead resumes where you left a dictation in this session; the text that is shown (cleaned, corrected or raw) is the text that lights, with no setting.
- **It is instant.** The waveform comes from samples already decrypted for replay; the word timeline for a dictation of 60 s is ready within 1 s of opening it on the M4 Max (a `history`-priority pass that never delays a dictation); seeking and speed changes act within one audio buffer.
- **It is forgiving.** A dictation starting pauses replay and keeps the position; audio removed by retention still shows its transcript and says when the audio was removed; a timing pass that fails leaves a normal, fully readable transcript.
- **It is calm.** No idle animation, no gold, no outlines; the playhead and the current-word fill are the only things that move, and only while playing; Reduce Motion makes every change instant.
- **It is honest.** Highlighting is shown only where Halo heard the words (a timeline that matches less than half the shown words is not drawn); nothing about timing is persisted; the player says when audio is gone and why.

## What Changes

### Part A (this run): the shared player and the Dictations detail

- **Shared player.** A HaloUI `TranscriptPlayerView` (waveform envelope, played and unplayed tint, playhead, time ruler, hover read-out, play and speed controls) driven by a value state plus a position closure, and an app-side `TranscriptPlayer` controller (`@MainActor @Observable`) that replaces `DictationPlayer`: `AVAudioEngine` with an `AVAudioPlayerNode` into an `AVAudioUnitTimePitch` (pitch kept), seek, speed, one player app-wide, buffers zeroed on unload.
- **Speeds** 0.5x, 0.75x, 1x, 1.25x, 1.5x, 1.75x, 2x and 3x, remembered per kind (dictation, meeting) as a plain setting. 5x is not offered (lead decision: not a standard step and not intelligible).
- **Word timeline without a migration.** The speech service gains an opt-in word-timing pass on a `history` session (`SpeechSessionRequest.wordTimes`, `Transcript.words`), which decodes the stored audio once with Parakeet (or Apple Speech's audio time ranges for Japanese and Chinese) and returns words with start and end times. The app aligns those words to whatever text the detail shows (raw, cleaned, corrected, with dictionary replacements and snippet expansions) with a pure HaloCore aligner, and keeps the result in memory only. Nothing is written to the store; the migration order is untouched.
- **Reading text follows playback.** Unplayed words are ink-2, played words ink, and the current word sits on a soft neutral fill that glides from word to word (never gold, never an outline). Click a word to seek there; Play from Here in the word's context menu plays from it. The page keeps the current word in view and stops following when you scroll, with Jump to Playing to come back.
- **Keyboard, menus and VoiceOver.** A Controls menu (Play or Pause, Skip Back and Skip Forward 5 s, Slower, Faster) with Space, `[` and `]`; arrows on the focused waveform; the waveform is an adjustable VoiceOver element.
- **Expired audio.** The player is replaced by one line: "Audio removed on December 8, after 7 days. The transcript stays."
- **DESIGN.md** amends "no waveform bars" to allow a replay envelope (not bars, not live, never gold) and records the player's anatomy, colors and motion in the Decisions Log.

### Part B (specified here, built in a later run after add-meeting-capture merges)

The meeting page (`MeetingView` on `codex/meeting-capture-resume`) gains the same player as a docked bar: two waveform lanes (Me and Others), back 15 s and forward 30 s, speed, Skip Silences with the time it saves, per-track volume, the transcript following playback by segment and by word, Jump to Playing, click any word or timestamp to seek, Replay Segment (R) and Loop Selection, a resume position in the encrypted store, media keys and Now Playing, expired-track handling, and frame-range decryption for long recordings. Part B's tasks stay unchecked in this change.

## Out of scope

- Persisting word timings. No existing column fits (`dictation` has text and numbers only; `transcript_segment` has segment times only), and the migration order is fixed through `v8-speech-timing` with `v9` to `v11` reserved for wave 2. On-demand timing makes persistence unnecessary for dictations; if meetings later want stored word times, that is a follow-up change with its own migration.
- Meeting resume storage is specified in Part B and needs one column; it is not built here and its migration number is the lead's (open question 1 in design.md).
- Lecture and imported recording views (add-recording-import) reuse the player later; citations, action items and Ask open a span through Part B's `play(span:)` once they exist.
- Editing audio, exporting audio (Wispr's "extract WAV"), waveform zoom, and chapters or bookmarks (no feature produces them yet).
- The Ask chat surfaces. The owner's same message also asked that the in-chat components be clean (common rules, CLEAN CHAT); that belongs to the Ask changes, not this one. The player follows the same no-outline and soft-hover rule.
- Notch and floating bar renditions. Replay is a library surface and shows no bar or notch state (NOTCH PARITY has nothing to mirror).

## Capabilities

### New Capabilities

- `transcript-player`: the shared waveform player, playback control, speeds, the word timeline and its alignment to shown text, reading-text highlighting, keyboard and VoiceOver, expired audio, privacy of decrypted audio, and (Part B) the meeting replay.

### Modified Capabilities

- `speech-service` (not archived yet; its requirements live in `add-speech-service`): adds the opt-in word-timing pass on `history` sessions.
- `dictation-history` (not archived yet): its Replay requirement (add-dictation-history D8) is superseded by `transcript-player`; its D10 rule that nothing acts while the reading text has focus changes for Space (design.md D13). Both are stated as ADDED requirements in `transcript-player` because `openspec/specs/` holds no archived `dictation-history` to modify.

## Impact

- `Packages/HaloCore`: `Speech/SpeechContract.swift` (`TranscriptWord`, `SpeechSessionRequest.wordTimes`, `Transcript.words`, both decoded with `decodeIfPresent`), new `Playback/` (`WordTimeline` aligner, `PlaybackSpeed`, `WaveformEnvelope`, `TimeRuler`). Tests in `make test-core`.
- `Packages/HaloML`: `ParakeetBackend.swift` (a full-buffer timed pass using FluidAudio's `buildWordTimings`), `AppleSpeechBackend.swift` (audio time ranges for a timing pass), `SpeechEngine.swift` and `DictationSession.swift` (honor `wordTimes` only on `history` sessions, never boost).
- `Packages/HaloUI`: new `Player/` (`TranscriptPlayerView`, `TranscriptPlayerState`, `WaveformLayer`, `TimeRulerView`, `PlayerSymbols`), `Dictations/DictationDetailView.swift` (sticky player row, reading-text highlight, word click, Jump to Playing), `Dictations/DictationsViewState.swift` (player state, removed-audio line).
- `App`: `Dictations/DictationPlayer.swift` becomes `Player/TranscriptPlayer.swift` (+ `EngineAudioOutput` with time pitch and seek), new `Player/WordTimingCache.swift`, `Dictations/DictationRetry.swift` (the timing pass shares the one `history` queue), `Dictations/DictationsModel.swift`, `MainMenu` Controls menu, `WindowSnapshot.swift` entries, `Dictations/DictationsFixtures.swift`.
- `DESIGN.md` (waveform amendment, player anatomy, Decisions Log), `README.md`, `CLAUDE.md`, `Packages/HaloCore/CLAUDE.md`, `Packages/HaloUI/CLAUDE.md`, `Packages/HaloML/CLAUDE.md`.
- No new dependency, no migration, no network, no new permission.
