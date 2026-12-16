# Change: add-speech-timing

## Why

The owner asked on 2026-12-07 for analysis and stats of their own voice, "e.g., words spoken / minute". That request moves "Insights (WPM ...)" from "later" (docs/research/00-synthesis.md, section 4.4 row "Insights words corrected" and section 4.9 row "Insights (WPM, streaks, heatmap)") into three ordered changes: add-speech-timing, add-insights and add-insights-calls (halo-notes `insights/design.md` section 9). This is change 1 of 3.

Pace cannot be computed honestly from what Halo stores today. `dictation.audio_ms` is the held time (key-down to release, minus pauses), which includes silence and thinking gaps, so words per `audio_ms` understates pace and moves with how long the key is held. Wispr Flow measures "on speech duration excluding silence" (docs/research/01-wispr-flow.md, section 3.15). Halo's speech service already has per-token timings for every Parakeet batch pass, uses them only for CTC rescoring, and throws them away; the sliding-window path (over 15 s) receives timed window updates from FluidAudio and drops them.

It lands first and alone because pace history only accrues from the day timing is stored: rows written before it stay null forever, and dictation history keeps 30 days by default, so every week of delay is a week of pace that can never be computed.

Magic moment: none on screen in this change. The magic it enables is honest: when add-insights ships, the first Insights view already has weeks of real pace behind it instead of an empty chart, and every figure is measured speech, never held-key time.

## What Changes

- **Speech time from the service.** `Transcript` (HaloCore speech contract) gains `speechMilliseconds: Int?`, decoded with `decodeIfPresent` like `boostReplacements`. Only the number crosses XPC. `HaloSpeech.xpc` computes it from token onsets with HaloCore's pure `SpeechTime.milliseconds(tokenStarts:)`: each token covers its 80 ms encoder frame, gaps under 1 s are bridged and gaps of 1 s or more are excluded (the 1 s rule of `MeetingSegmenter` on add-meeting-capture). It is nil when no timing exists, never 0.
  - Batch path: from `ParakeetPass.tokenTimings`.
  - Sliding-window path: from the timed `SlidingWindowTranscriptionUpdate`s of every window, collected for every sliding session (today only boosted sessions collect updates). Their times are absolute (FluidAudio adds each window's frame offset), and the union of spans counts a re-decoded overlap once.
  - Apple `SpeechTranscriber` path: nil. The audio-time-range spike ran on 2026-12-07 and did not pass (design.md D4), so Apple dictations count for words but not speech time.
- **Speaking words.** HaloCore gains `SpeakingWords.count(_:language:)`: `NLTokenizer(unit: .word)` tokens of the verbatim ASR text, with numeric tokens counted at their spoken length through `NumberFormatter` `.spellOut` in the dictation's language. The app computes it once, at write time, from `Transcript.text`, and it is never recounted.
- **Store.** A new migration (provisional file name `v8-speech-timing.sql`; the lead renumbers it at merge, design.md D8) adds nullable `dictation.speech_ms`, `dictation.word_count`, `dictation.tz_offset_min`, `dictation.previous_speech_ms` and `dictation.previous_word_count`, pinned by SHA-256 like v1 to v5. `DictationTextFields` carries speech time and word count, so finish, Retry and recovery store them with the text; Retry moves the current values to `previous_*` with the previous text, and restore swaps them back. `tz_offset_min` is written once when the dictation row is created. Old rows stay null; nothing is backfilled.
- **Privacy Policy.** One new sentence in `docs/legal/privacy.md` (and its byte copy in `App/Resources/Legal/`) names the new stored details, how long you spoke, how many words and the time zone when you dictated, and says this build does not show them yet. It sits after the list of details shown with each dictation, not inside it (design.md D11).
- **Docs.** README.md, CLAUDE.md, `Packages/HaloCore/CLAUDE.md`, `Packages/HaloData/CLAUDE.md` and `Packages/HaloML/CLAUDE.md`, and the synthesis: section 10 gains rows 12a (this change), 12b `add-insights` and 16d `add-insights-calls` (both proposed), and the two Insights rows in sections 4.4 and 4.9 point at them instead of "later", with leaderboards still out.

## Out of Scope

- Any Insights UI, figure, popover, Settings row, Home figure or log line with pace or word counts (add-insights; insights design D33 keeps Home free of WPM).
- Insight tables (`insight_item`, `insight_day` and the rest), sealing on expiry and backfill of old rows (add-insights).
- Meeting speech time, talk share, bleed fraction and coverage (add-insights-calls, after add-meeting-capture).
- Apple `SpeechTranscriber` speech time (reopened only if a later spike passes, design.md D4), and pace for Japanese and Mandarin (insights design 3.1).
- Token confidence filtering and the V1 dictation pace gate (add-insights, insights design 3.3 and 10).
- Recounting words after a correction, Undo AI Edit or a replacement undo (D6: counted once at transcript write).
- Any change to the dictation hot path beyond collecting the timings the engine already produces.

## Impact

- Affected specs: `speech-service` (ADDED: speech time in the transcript), `dictation-history` (ADDED: speaking words, stored speech timing).
- Affected code: `Packages/HaloCore` (`Speech/SpeechContract.swift`, new `Speech/SpeechTime.swift`, new `Speech/SpeakingWords.swift`), `Packages/HaloML` (`SpeechBackends.swift`, `ParakeetBackend.swift`, `DictationSession.swift`, `AppleSpeechBackend.swift`, `SpeechServiceResponder.swift`, test fakes), `Packages/HaloData` (new migration file, `LocalStore.swift` digest pin, `LocalStore+Dictations.swift`, `DictationRecord.swift`), `App/Dictations/DictationHistory.swift` (the fields it builds, and its `DictationHistoryStore` protocol, whose `beginDictationJournal` requirement gains `timeZone:` so `LocalStore` still conforms, design.md D7), `App/Dictations/DictationRetry.swift`, `AppTests/DictationHistoryTests.swift` (its store double), `docs/legal/privacy.md` and its app copy, and `docs/research/00-synthesis.md`.
- XPC: additive and backward compatible in both directions (an older service's reply decodes with nil speech time).
- Schema: one additive migration; no table rebuild, no index, no backfill.
- Latency: a paired run of the pre-change and post-change optimized builds in one session (before, after, after, before) with the existing `-HaloTranscribeFile` harness and `endOfSpeechToText` lines (design.md D10); the gate is no measurable regression.
- Dependencies: none added; FluidAudio stays at 0.18.5.
