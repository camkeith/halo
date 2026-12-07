# Design: add-model-self-test

## Context

Today (develop at `f5c4f01`):

- `ResourceCoordinator` (`HaloModels`) publishes `ModelReadiness` per model: `missing`, `downloading`, `verifying`, `ready(URL)`, `failed`. `ready` means the SHA-256 of every file matched the pin (`add-model-store` D9). Nothing in the store knows whether the model runs. `refresh()` (each launch, `AppDelegate`) and `verify(_:)` (Settings › Models Verify Now) both go through `verification(of:)`, which sets `.verifying` and then `.ready` for every installed model; only `install(_:)` (download, repair after an integrity failure, and `redownload(_:)`, which removes and then installs) produces a newly installed model.
- The speech service loads models on its first `prepare()` in order, Ultra, v2, then S1-mini, never in parallel with an ANE compile (`SpeechEngine.startLoads`, `parakeetEngines` then cleanup). A Parakeet load ends with a warm-up (one prewarm plus a 1 s silence transcription on `AneScheduler.dictationFinal`), then `SpeechEngineState.ready`. A load over 1 s logs `compile` (report 09 measured an 11 to 15 s Core ML specialization for each Parakeet model on first load, [09-benchmark.md "Cold start and download"]). `prepare()` calls `startLoads()` every time, and `needsLoad` treats `.failed` as needing a load, so a `prepare()` poll moves a failed engine back to `.loading` before it returns: the poll can never observe `.failed` (`SpeechEngine.swift` 60-64 and 150-168).
- `CleanupEngine.load` sets `.ready` with no warm-up generate. `LlamaCleanupHost.generate` computes a request's deadline from its arrival and then queues on the single `LlamaThread`, so a request waiting behind another spends its budget waiting (`CleanupEngine.swift` 240-247). `CleanupPipeline.run` sends `CleanupRouting.deadlineMilliseconds` (250 ms) and takes no deadline parameter (`CleanupPipeline.swift` 19).
- Onboarding (`OnboardingModel`) polls `prepare()` every 1 s for at most 180 s once Parakeet Ultra's install is ready (`pollEngine`), keeps `EngineReadiness` (`loading`, `ready`, `failed`) and stores each poll's `SpeechServiceStatus` in `speechStatus`, which `tryItConditions` reads; `refreshSpeechStatus` skips its own `prepare()` while the poll runs. The ledger (`App/Onboarding/Ledger.swift`, `LedgerRow.make`) shows Ultra as `loading` until then, and every other ready model straight away as its hallmark "on this Mac · SHA-256 315ba01f". S1-mini is never proven before a dictation uses it. `PlateView` gives every `.failed` row Try Again, which re-downloads (`retryModel`); `completionRow` tells "Couldn't start" from "Didn't download" by comparing message strings (`Ledger.swift` 80).
- Try it (`TryItSession`) records through a `CaptureHub` client, transcribes with `preferredEngine: settings.speechPin`, cleans with `DictationCleanup.run`, and stamps "on this Mac · Parakeet Ultra · 0.07 s" (`TryPhase.hallmark`, two decimals). `WaitReason.loading` and `.engineFailed` name Parakeet Ultra in their copy (`OnboardingViewState.swift` 65-67). `DictationController` reads `settings.speechPin` for prewarm and `beginSession` (lines 601 and 817); `DictationRetry` passes its own engine.
- Settings › Models (`SettingsPanes.modelsInput`, `ModelsSettingsViewState`) shows each model's status ("Ready", "Checking the SHA-256", a failure sentence), the dictation engine choice (`SpeechChoice`, persisted as `DictationSettings.speechPin`) and storage.
- The service keeps at most one open session per `SpeechSessionKind` (`SpeechServiceResponder` `table.byKind`). Kinds: `dictation`, `alwaysOn`, `history` (retry and recovery, `AneScheduler.historyPass`, queued after finals and never dropped). `finishSession` removes the session from the table before it runs the final, so a later `cancelSession` finds nothing (lines 126-133, 190-199).
- `DictationGuard` (synthesis row 13, R29) is not on develop. It exists on `feature/add-llm-service` (19 commits, review findings addressed): `Packages/HaloCore/Sources/HaloCore/LLM/DictationGuard.swift`, a pure struct held from each session's `keyDown` until 1 s (`holdOver`) after its `settled`; `ResourceCoordinator` owns "the app's one dictation guard" (`GuardState`, `public nonisolated let shouldPause: @Sendable () -> Bool`, `isGuardHeld`, guard streams of `Bool`), and that branch's `AppDelegate` feeds it from `wiring.controller.signals()`. On develop the only seam is `DictationController.signals()`, which emits `keyDown` and exactly one `settled` per session (add-dictation D10).
- The cleanup model host (`CleanupEngine`) answers `CleanupModelRequest` with text or a failure code; the app's `CleanupPipeline.run` runs the rule pre-pass, the model call and the output guard (`add-dictation-cleanup` D2 to D4).
- `project.yml` sets `CURRENT_PROJECT_VERSION: 1`, so `CFBundleVersion` is `1` on every build until `add-release-pipeline` bumps it.

The owner's request and the flow the owner approved are quoted in proposal.md. This design keeps to that row: prove each pinned model on this Mac after it is verified, show the measured time, fail in plain words with Retry and a speech fallback, and let Try it (and dictation) use what passed.

## Goals and non-goals

Goals: every installed model in `ModelRegistry.all` is proven to run on this Mac before Try it uses it; the proof is a real transcript or a real model answer, timed; no network, no microphone, no shipped audio; the check never starts while the user dictates or uses Try it and never blocks the UI; it re-runs once when Core ML's cache is invalidated by an OS update (and an app update, once builds carry distinct build numbers, D6); a failed speech model is routed around, not silently kept; logs carry codes and milliseconds only.

Non-goals: see proposal.md "Out of scope" (no per-language grading, no speed gate, no user-chosen models, no Diagnostics row).

## Decisions

### D1. Where the pieces live

- **`HaloCore` (`Models/ModelSelfTest.swift`), pure:** `ModelSelfTestSample` (the fixed sentence and the fixed cleanup input), `ModelSelfTestCheck.transcriptPasses(_:)` (D2), `ModelSelfTestStamp` (OS build, app build, model revision), `ModelSelfTestRecord` (`Codable`: model id, stamp, outcome `passed(milliseconds: Int?, engine: SpeechEngineID?)` or `failed(ModelSelfTestFailure)`; a nil time means the model loaded but no sample could be made, D2 step 4) and `ModelSelfTestFailure` (codes: `loadFailed`, `loadTimedOut`, `noEngine`, `transcriptMismatch`, `sessionFailed`, `cleanupFailed`, `connection`). `HaloCore` imports no media framework (lint guards 1 and 2), so synthesis is not here. The speech contract gains a read-only `status` request (D2).
- **`HaloModels`:** `ResourceCoordinator` gains one observable counter, `public private(set) var installCompletions: [ModelSpec.ID: Int]`, incremented only inside `install(_:)`'s task when its outcome is `.ready` (D6). Nothing else in the store changes; readiness stays the store's fact (bytes verified), and the check stays a runtime fact layered on top, so `HaloModels` keeps no speech dependency.
- **`HaloPlatform` (`SelfTest/SelfTestSpeechSample.swift`):** the run-time synthesis of the sentence into 16 kHz mono Float32 (D3). `HaloPlatform` already links AVFoundation for the capture hub, and only `Halo.app` links it (lint guard 8). `DictationCleaner.live` gains `allowsModel` (D10) and `DictationController` gains an injected engine choice (D9).
- **App (`App/Models/`):** `ModelSelfTests` (`@MainActor @Observable`), the orchestrator: triggers (D6), the quiet gate (D7), the runs (D2, D4), the published `checks: [ModelSpec.ID: ModelCheckPhase]` and `speechStatus: SpeechServiceStatus?` read by the ledger, Try it and Settings, the speech route-around and fallback (D9) and the cleanup gate (D10). `ModelSelfTestStore` reads and writes the records in UserDefaults key `models.selfTest` (one JSON string of `[String: ModelSelfTestRecord]` with sorted keys, so `defaults read` shows it; tests use `UserDefaults(suiteName:)`). `ModelCheckPhase` is app-side: `queued`, `checking(since: Date)`, `passed(milliseconds: Int?, engine: SpeechEngineID?)`, `failed(ModelSelfTestFailure)`. `ModelSelfTests` observes `ResourceCoordinator.readiness` and `installCompletions` with `withObservationTracking`, as `OnboardingModel.watchReadiness` does.

`OnboardingModel.pollEngine` moves into `ModelSelfTests` (same 1 s interval and 180 s timeout, injected), so there is one status poll instead of two. The poll also publishes the last `SpeechServiceStatus` as `ModelSelfTests.speechStatus`; `OnboardingModel.speechStatus` becomes a read of it (Try it's language and engine conditions, and D9's Apple languages), and `refreshSpeechStatus` asks `ModelSelfTests` for one status read instead of calling `prepare()` itself. `OnboardingModel`'s `EngineReadiness` becomes a computed mapping of the routed engine's check (D9). That is the only refactor, and it removes code rather than adding a second poll.

### D2. The speech check

For a speech model `m` with engine `e` (`ultra` for Parakeet Ultra, `parakeetV2` for v2, `appleSpeech` only as a chosen fallback):

1. `checks[m] = .queued`.
2. Wait for the engine, with a status read that never restarts a load. The contract gains `SpeechServiceClient.status()` (XPC `status(withReply:)`, answered by a new `SpeechEngine.currentStatus()` that refreshes the Apple languages and returns `status` without calling `startLoads`). A check calls `prepare()` once when it begins (that starts any load not yet started, and restarts a failed load once, which is what Check Again means), then reads `status()` every 1 s until `status.engines[e] == .ready` (Apple: `status.appleLanguages.contains(.en)`), for at most 180 s. Because `status()` starts nothing, a `.failed` engine stays visible: `.failed` records `loadFailed` at once; the timeout records `loadTimedOut`. One poll serves every pending check. This wait covers the Core ML compile after an install or an update (about 11 s for Ultra on the M4 Max, report 09).
3. Wait for quiet (D7), then join the run queue (D6 order).
4. Get the sample (D3). If synthesis fails (no English voice, or the 10 s ceiling), the check cannot judge the model: it records `passed(milliseconds: nil, engine: e)` with the engine's ready state as the proof, and the row reads `ready` without a time. The log says `selfTest sample=unavailable`. A missing system voice must not fail a good model.
5. `beginSession(SpeechSessionRequest(sessionID:, language: .en, kind: .selfTest, preferredEngine: e))`. If the service starts a different engine (the pin could not be served), cancel and record `noEngine`.
6. Append the sample in 1 s chunks from one task (the `SpeechServiceClient` ordering rule), then time `finishSession(sessionID:kind: .selfTest)` with `ContinuousClock`. A throw from the connection records `connection`; a `SpeechServiceError` records `sessionFailed`. A 30 s ceiling on the finish records `sessionFailed`.
7. `ModelSelfTestCheck.transcriptPasses(text)`: lowercase, strip punctuation, split on whitespace; pass when the longest common subsequence with the expected words is at least 70 percent of the expected word count (8 of 11). That tolerates a misheard word or two (TTS prosody) and rejects an empty, repeated or unrelated transcript. Else `transcriptMismatch`.
8. Record and publish `passed(milliseconds:, engine: e)` or `failed(code)`.

The fixed sentence (`ModelSelfTestSample.sentence`): "This short sentence checks that speech recognition works on this computer." Eleven common English words, no names, no numbers (a number could come back as digits), no user data. The transcript is compared in memory and dropped; it is never logged or stored.

The measured time is the `finishSession` round trip after the last append: the same "end of speech to text" span Try it reports, so the ledger's `0.07 s` and Try it's hallmark agree in meaning. The sample is about 4.45 s of audio at 16 kHz (3.85 s of speech, re-measured on this Mac, plus 300 ms of padding at each end; Records), so it takes the batch path (under 15 s).

### D3. The sample audio: synthesized on this Mac at run time

Options considered:

| Option | Verdict |
|---|---|
| Generate a clip with `/usr/bin/say` at build time and ship it in the bundle | **Rejected.** The macOS license (read on this Mac, `/Library/Documentation/License.lpdf/Contents/Resources/English.lproj/License.html`, section F "Voices") permits System Voices "(1) while running the Apple Software and (2) to create your own original content and projects for your personal, non-commercial use" and states "No other creation or use of the System Voices ... is permitted ..., including but not limited to the use, reproduction, display, performance, recording, publishing or redistribution of any of the System Voices ... in a profit, non-profit, public sharing or commercial context." Halo is distributed under PolyForm Small Business plus a commercial license, so a recorded `say` clip in the bundle is a redistributed recording. |
| A third-party recording (LibriSpeech and similar) | Rejected by the lead's constraint (never a third-party recording) and by attribution overhead. |
| An owner-recorded clip under the project's license | Viable, but needs the owner at a microphone. Kept as the fallback if the owner rejects run-time synthesis (open question 1). |
| Synthesize at run time on the user's Mac with `AVSpeechSynthesizer.write(_:toBufferCallback:)` into memory | **Chosen.** Nothing is shipped, recorded to disk or redistributed: the user's own Mac speaks the sentence through the public API apps use for speech, into a buffer that lives for one check. |

Spike on this Mac (macOS 26.1 `25B78`, recorded under Records): `AVSpeechSynthesisVoice(language: "en-US")` is `com.apple.voice.compact.en-US.Samantha`; `write` delivered 84,956 frames of 22,050 Hz mono Float32 (3.85 s), identical across runs, in 3.2 s wall time cold and 0.38 s warm. Which thread runs the buffer callback depends on the caller: with the main run loop running, every callback ran on the main thread; a review spike with `dispatchMain()` saw every callback off the main thread, with the end-of-stream buffer still delivered and no isolation check inserted. `AVSpeechSynthesizer.BufferCallback` is imported as a plain, non-`@Sendable` block, so a closure written inside main-actor code would be treated as main-actor isolated by the compiler while it may run elsewhere.

`SelfTestSpeechSample.make() async throws -> [Float]`:
- The synthesizer is created and kept alive from the main actor until the stream ends. The buffer callback is an explicit `@Sendable` closure that assumes no thread and no run loop: it copies each buffer's samples (or converts them in place) into an `OSAllocatedUnfairLock`-guarded accumulator, and on the first zero-length buffer resumes a single `CheckedContinuation` exactly once (a flag inside the same lock guards against a double resume). A 10 s ceiling resumes the continuation with `.timedOut` through the same guarded path. Synthesis is asynchronous, so the UI never waits.
- Voice: `AVSpeechSynthesisVoice(language: "en-US")`, else any voice whose language starts with `en`, else throws `noVoice`. Rate and pitch stay at their defaults so the audio is the same on every run of one OS build.
- Converts to 16 kHz mono Float32 with one `AVAudioConverter` (the speech contract's `SpeechAudioFormat`), and pads 300 ms of silence at both ends so the first and last words are never clipped by the engine's framing.
- Nothing is cached across runs; a fresh synthesis takes under 4 s cold and keeps no audio in memory between checks.

### D4. The cleanup check

For S1-mini:

1. `checks[s1] = .queued`; wait for `status.cleanup == .ready` with the D2 status poll (`.failed` gives `loadFailed`, 180 s gives `loadTimedOut`); wait for quiet (D7).
2. **Warm-up, untimed:** run `CleanupPipeline.run(transcript: ModelSelfTestSample.cleanupInput, language: .en, route: .model, reason: .none, control: CleanupControl(style: .standard, lists: false, email: false), terminal: false)` once. `CleanupPipeline` hard-codes the dictation's 250 ms deadline, so the check's model closure replaces `request.deadlineMilliseconds` before it calls the client: 2,000 ms for the warm-up. The closure calls `SpeechServiceClient.cleanup` directly; it is never the app's gated `DictationCleaner` (D10), so Check Again after a failure can reach the model.
3. **Timed:** run the same call again with a 1,000 ms deadline, timed with `ContinuousClock` around the closure. CleanupEngine has no warm-up generate after a load, so the first generate is the cold one; timing the second request stores a figure close to what dictation gets warm, which is the figure Settings shows until the next re-run.
4. Pass when the timed outcome's route is `.model` (the model answered and the guard accepted it); else `cleanupFailed` (the outcome's reason, `deadline`, `guardTripped`, `modelFailed`, `modelNotReady`, is logged as a code). A warm-up that does not come back on the model route also records `cleanupFailed` without the second request. `status.cleanup == .failed` records `loadFailed`.
5. **Never alongside a dictation:** each of the two requests is sent only while the quiet gate is open (D7). If the guard becomes held while a request is in flight, its result is dropped and the cleanup check returns to the queue after quiet.

The fixed input (`ModelSelfTestSample.cleanupInput`): "um so this is a quick check that cleanup works on this computer you know". The rule pre-pass removes the fillers it knows; the model still runs, because the model route always calls it for English under 40 words. The deadlines are for the check only: the check proves the model answers, not that it meets the dictation's 250 ms deadline (that stays with `add-dictation-cleanup`). The time shown is what was measured.

The check goes through the same request contract as dictation (`CleanupModelRequest`) and through the app, so the caret context and glossary rules hold trivially: the input is fixed and has neither.

### D5. A `selfTest` session kind

`SpeechSessionKind` gains `selfTest`. Reasons: the responder keeps one open session per kind, so reusing `history` would replace a running Retry or recovery pass in the Dictations window; a separate kind also keeps the timing out of both `endOfSpeechToText` and `historyPass` logs. Mapping in `SpeechEngine.beginSession`: `selfTest` runs its jobs on `AneJobKind.historyPass` (queued after any dictation final and always-on live job, never dropped) and re-warms at `.utility`. `AneJobKind.background` is not used because the scheduler drops a background job when busy, and a session final must not be dropped. `SpeechServiceClient.finishSession(kind: .selfTest)` skips the `endOfSpeechToText` signpost and logs `selfTest ms=<ms> engine=<id>`. `SpeechSessionRequest`'s decoder already defaults a missing kind to `dictation`; an older service that does not know `selfTest` fails to decode the request and answers `sessionFailed`, which cannot happen in one bundle (app and service ship together).

### D6. When a check runs, the order, and the stamp

A check for model `m` starts when one of these holds and `m`'s readiness is `.ready`:

1. **Fresh install:** `coordinator.installCompletions[m]` increased in this process. Only `install(_:)` increments it, when its outcome is `.ready`: a download, a repair after an integrity failure, and Re-download (which removes, then installs). `refresh()` at launch and `verify(_:)` (Verify Now) pass through `.verifying` to `.ready` without touching the counter, so they never start a check. The `.verifying` to `.ready` edge is not used: observation can coalesce changes, and both re-hash paths produce that edge for a model that was installed long ago. The stored record for `m` is cleared first.
2. **No record:** at launch, after the coordinator's first `refresh()`, an installed model has no stored record (installed before this change shipped).
3. **Stale record:** the stored stamp differs from the current stamp: `kern.osversion` (the OS build, for example `25B78`; an OS update invalidates the Core ML cache), the app's `CFBundleVersion`, or `m`'s pinned revision. This is "re-runs once after an OS or app update"; once the run finishes, pass or fail, the record carries the current stamp and nothing runs at the next launch. The app-build half takes effect once `add-release-pipeline` bumps `CFBundleVersion` per build (today `CURRENT_PROJECT_VERSION: 1` keeps it at `1`); until then an OS build or a model revision change re-runs the check (Integration).
4. **Retry:** Check Again on the ledger, in Settings, or on Try it for an engine that failed its check.

A fresh, matching record publishes its outcome at launch without any work, so Settings and the ledger show `ready · 0.07 s` from the last check. A removal (`ResourceCoordinator.remove`) cancels a running check for that model and deletes its record.

**Order.** The engine load wait is not part of the run slot: one status poll watches every pending model, and a model joins the run queue when its engine reports ready. Sample runs go one at a time, so the ANE and the CPU model never compete. Among models in the queue, the engine Try it and dictation route to (D9) always runs next, ahead of a queued cleanup check that has not started; the rest follow the service's load order (Ultra, v2, S1-mini, `SpeechEngine.startLoads`), so the cleanup check never delays Try it.

The stamp is read once per process: `sysctlbyname("kern.osversion")` (a new read; `SystemFacts.read()` uses `ProcessInfo.operatingSystemVersion`, which has no build string) and `Bundle.main` `CFBundleVersion`.

### D7. The quiet gate: never during dictation or Try it

The gate is an injected seam shaped like `DictationGuard`: `isHeld: @MainActor () -> Bool` and `heldChanges: AsyncStream<Bool>`, plus Try it's `tryItBusy: @MainActor () -> Bool` (Try it's phase is listening, hands-free or transcribing) and a Try it phase-change stream.

- **Binding.** When `add-llm-service` is on develop before this change starts (task 1.2 checks), the gate binds to `ResourceCoordinator.isGuardHeld` and its guard stream, the app's one `DictationGuard`. Otherwise the app builds a small adapter, `SignalsQuietGate`, over `DictationController.signals()` with the same rule (held from `keyDown` until 1 s after the matching `settled`); at merge the lead replaces the adapter with the coordinator binding and deletes it, with no change to `ModelSelfTests`. Only the cancel below is self-test-specific code.
- **Start.** A sample run (D2 step 3, each D4 request) does not start while the gate is held or Try it is busy; it waits for the gate to release (which already includes the 1 s hold-over) and Try it to be idle.
- **Cancel during append.** When `heldChanges` turns true while a speech check's session is open and its finish is not yet sent, `ModelSelfTests` calls `cancelSession(sessionID:)` on the main actor (one main-actor hop after `keyDown`; one one-way XPC message, nothing awaited on the hotkey path), discards the partial run and returns the check to the queue.
- **During the finish.** Once `finishSession` is sent, the service has already removed the session from its table, so a cancel has no effect. The result is dropped and the check returns to the queue. At most one running `historyPass` job (about 0.1 s for a warm Ultra) can delay the dictation's final, because the scheduler does not preempt a running job; queued self-test work always runs after the final.
- **Cleanup in flight.** A cleanup check request already on the llama thread when a `keyDown` arrives is not cancellable. The llama thread runs requests in order and a dictation request's deadline counts from arrival, so if a dictation's cleanup request arrives while a check request is still generating, that one dictation can miss its 250 ms deadline and take the rules. The window is bounded: a request starts only after 1 s of quiet, the warm-up (the slow one) is the first request after a load, and the timed request is warm (well under 250 ms on this Mac). At most one dictation's cleanup can fall to the rules per check request.

Because a check can overlap the start of a dictation in those two bounded ways, this change adds background work that can coincide with a dictation, and synthesis D21 and R29 ask for `make g0` before merge. That run takes the screen for about 30 minutes, so it is a lead-scheduled, deferred task (task 10.6), not out of scope.

### D8. What the user sees

**Ledger (onboarding plate).** `LedgerRow.Phase` replaces `.loading` with `.queued` and `.checking(since: Date)`, and adds `.checkFailed(message: String, fallbackTitle: String?, fallbackChecking: Date?)`, distinct from the download `.failed(message:)`. `LedgerRow` gains `measured: String?` (`"0.07 s"`). `PlateView`'s buttons, `completionRow` and the accessibility values switch on the phase, never on message strings: `.failed` (a download failure) keeps Try Again (`retryModel`, which re-downloads); `.checkFailed` shows Check Again and never Try Again.

| Check | Readiness | Row |
|---|---|---|
| any | not `.ready` | unchanged (not downloaded, queued download, downloading, verifying SHA-256, failed download) |
| `queued` | `.ready` | name; the 2 pt `sunken` track, still, with no segment and no timer. VoiceOver value: "Waiting to check on this Mac". |
| `checking(since)` | `.ready` | name; nothing for the first 300 ms (the row keeps its previous look, so a fast check does not flicker); then the track with a graphite segment one quarter of the track wide that travels left to right in 1.2 s with ease-in-out and starts over (`CheckTrack`); from 3 s, the Martian Mono status shows the elapsed time since `since` (`0:07`, `LedgerRow.duration`), refreshed once a second by a `TimelineView(.periodic(from:by: 1))`; no gold. `since` is when this model's own work begins: the service is loading this model (every model before it in the load order is ready, failed or not installed) or its sample run starts. VoiceOver value: "Checking on this Mac". |
| `passed(ms)` | `.ready` | status `ready · 0.07 s` (Martian Mono, ink-2); the SHA-256 hallmark as today, stamping in with the `stamp` motion (90 ms, scale 1.04 to 1.0) when the row arrives from `checking`; the check glyph and remove control as today. Help tag and VoiceOver value: "Checked on this Mac with a built-in sentence; nothing was recorded. 0.07 seconds from end of speech to text." (S1-mini: "... 0.19 seconds for the cleanup model to answer."). |
| passed without a sample | `.ready` | status `ready`, hallmark, no time. |
| `failed(code)` | `.ready` | `.checkFailed`: the sentence for the code and route (below), Check Again (secondary, small), and the fallback button when D9 offers one. |

The in-between state is motion first: the travelling segment says "working" and the timer says "for this long", with no percentage the check cannot know (a Core ML compile reports no progress). `CheckTrack` draws its track with the plate's existing 2 pt `ProgressBar` (made internal in `PlateView.swift` and reused, not a second track view) and adds the segment; it is a solid graphite bar, not a gradient, highlight or opacity pulse, so it stays inside Touchstone's "no glow, shimmer or pulse" rule; DESIGN.md gains a decision-log row for it. Reduce Motion: the segment is not drawn (the track stays still) and the timer remains; the hallmark appears with the 120 ms opacity change instead of the stamp. Whether the segment is drawn is a pure function (`CheckTrack.drawsSegment(reduceMotion:frozen:)`) so it can be unit-tested.

Failure sentences (SF Pro caption, ink-2, one line where it fits):

| Code, route | Speech model | S1-mini |
|---|---|---|
| `loadFailed`, `loadTimedOut`, no passed fallback | "<Name> couldn't start on this Mac." | "S1-mini couldn't start. Dictation uses Halo's rules until it does." |
| `transcriptMismatch`, `sessionFailed`, `noEngine`, no passed fallback | "<Name> didn't pass its check on this Mac." | n/a |
| `cleanupFailed` | n/a | "S1-mini didn't pass its check. Dictation uses Halo's rules until it does." |
| `connection` | "Halo's speech engine stopped. Check Again restarts it." | same |
| any speech failure, a fallback engine passed (D9) | "<Name> didn't pass its check on this Mac, so dictation uses <Fallback> · 0.31 s" (time in Martian Mono) | n/a |
| any speech failure, the fallback is checking | "Checking <Fallback>" with the track and timer on the failed row | n/a |
| any speech failure, the fallback also failed | "<Name> and <Fallback> didn't pass their checks on this Mac." | n/a |
| any speech failure, the user pinned this engine in Settings | "<Name> didn't pass its check on this Mac. Dictation still uses it because it's chosen in Settings." | n/a |

The Complete step's row for a passed model shows the hallmark with the time placed after the place ("on this Mac · 0.07 s · SHA-256 315ba01f"), following DESIGN.md's "place first, then facts"; `queued` and `checking` read "Checking" (`status(.pending)`), `.checkFailed` reads "Didn't pass" (`status(.problem)`), and a route-around reads "Uses <Fallback>" (`status(.pending)`).

**Settings › Models.** `ModelsSettingsInput.Model` gains `check: ModelsSettingsInput.Check = .none` (`none`, `queued`, `checking(since: Date)`, `passed(String?)`, `failed(String, fallbackTitle: String?, fallbackChecking: Date?)`); `Row` gains `measured: String?`, `checking: Date?`, `checkAgainTitle: String?` ("Check Again") and `fallbackTitle: String?`. A ready model reads "Ready" with `0.07 s on this Mac` in Martian Mono after it, with the same help tag as the ledger; checking reads "Checking on this Mac" with the same `CheckTrack`, 300 ms delay and 3 s timer rule; failed reads the D8 sentence with Check Again and the fallback button. The engine status line follows the route: "Automatic. English uses Parakeet Ultra." when Ultra passed, "Automatic. English uses Parakeet v2 because Parakeet Ultra didn't pass its check." when D9 routes around it.

### D9. Speech route-around, fallback, and what Try it and dictation use

**Route-around (Automatic).** With the pin on Automatic, when the engine the routing table would use for English (`SpeechServiceStatus.engine(for: .en, ...)`, `add-speech-service` D4) has a latest check of `failed`, the app passes the first engine after it in routing order (Ultra, Parakeet v2, Apple Speech) whose latest check `passed` as `preferredEngine`. `ModelSelfTests.preferredEngine(pin:) -> SpeechEngineID?` computes it (the pin itself when the user chose one; else the route-around engine; else nil, as today). `DictationController` gains an injected `preferredEngine: @MainActor () -> SpeechEngineID?` (default: `{ settings.speechPin }`) that replaces its two reads of `settings.speechPin`; `TryItSession` uses the same closure. The service's routing still applies: a preferred engine that cannot serve the session's language is ignored, as today. No setting is written, so nothing has to be restored: when the failed model later passes (Check Again, or the next stale-stamp run), Automatic routes to it again on the next session.

**Fallback button.** Only when no engine after the failed one has passed:

- "Use Parakeet v2" when v2 is installed and its check has not run (for example it is queued behind the failed model); pressing it moves v2's check to the front of the queue;
- else "Use Apple Speech" when `status.appleLanguages.contains(.en)` and Apple Speech has no failed check; its help tag says "Apple Speech also runs on this Mac." Pressing it runs the D2 check on Apple Speech (record keyed `apple-speech-en`, stamped with the OS build only); on a pass, the route-around uses it;
- else no fallback button: the ledger's existing v2 checkbox row is the way to get one, and Try it shows its engine-failed state with Check Again.

A pinned engine (Settings › Models engine choice) is the user's choice and is honored even when its check failed; the row and the Settings status line say so (D8).

**Try it.** `WaitReason` carries the routed engine's display name and, for a failure, its class (`couldn'tStart` for `loadFailed` and `loadTimedOut`, `didn'tPass` for the rest), so its copy matches the ledger: `.loading(engine:)` reads "<Engine> is starting on this Mac. The first start takes up to a minute." and `.engineFailed(engine:, class:)` reads "<Engine> couldn't start on this Mac." or "<Engine> didn't pass its check on this Mac.". Try it waits on, and reads the check of, the engine `preferredEngine(pin:)` resolves to (Ultra when nil): `queued` or `checking` gives `.loading`, `passed` gives ready, `failed` gives `.engineFailed`. In the failed state, when D9 offers a fallback button, that button is Try it's primary action and Check Again the secondary; otherwise Check Again is primary. So Try it never records into an engine that failed, and uses whichever engine passed.

### D10. A failed S1-mini check keeps cleanup on the rules

`DictationCleaner.live(_ client:, allowsModel: @escaping @Sendable () -> Bool = { true })`: when `allowsModel()` is false the cleaner answers `CleanupModelReply(text: nil, failure: .modelNotReady, modelMilliseconds: nil)` without an XPC call, and `CleanupPipeline` takes its existing `modelNotReady` fallback to the rules. The app passes a closure that reads an `OSAllocatedUnfairLock<Bool>` that `ModelSelfTests` sets to false only while S1-mini's latest check is `failed` (a running or absent check does not block the model, so a first dictation during the first check still gets cleanup if the model answers). Try it, dictation and history's Retry share the cleaner, so all three follow the check. The check's own cleaner bypasses this gate (D4 step 2).

### D11. Attention after onboarding

`needsAttention(...)` gains `failedChecks: Set<ModelSpec.ID> = []`; a selected model in that set raises the status item's "Halo Needs Attention" item, which opens Settings › Models (the existing route for a failed model). A failed check of a model the user did not select (v2 downloaded by hand) shows only in Settings.

### D12. Logging

`HaloLog.models` at `.notice` with `privacy: .public` (codes and numbers only; `.notice`, like the onboarding `engine=ready` line, so `log show` without `--info` shows it):
- `selfTest start model=<id> reason=<install|missing|stale|retry|fallback>`
- `selfTest load model=<id> ms=<ms> state=<ready|failed|timeout>`
- `selfTest result model=<id> engine=<id> ok=1 ms=<ms>` or `ok=0 code=<code>`
- `selfTest deferred model=<id> reason=<dictating|tryIt>` and `selfTest cancelled model=<id> reason=keyDown`
- `selfTest sample=unavailable`

Never the transcript, its length, the sample, the cleanup output, a voice name or a path. The speech service's existing `session begin` and the client's `selfTest ms=` line come from D5.

### D13. Debug probe

`-HaloSelfTestProbe <absolute file>` (Debug only, `#if DEBUG`, `App/Models/SelfTestProbe.swift`): it branches in `applicationDidFinishLaunching` exactly like `PermissionProbe.runIfRequested()` (before `LocalStore`, the health monitor, hotkeys, the status item and onboarding are created), builds only a `ResourceCoordinator` (with `.live()` store, then `refresh()`) and a `SpeechServiceClient`, ignores stored records, checks every installed model in D6 order with the quiet gate open, appends one JSON line per model to the file (`{"model":"<id>","ok":true,"engine":"ultra","ms":71,"loadMs":11234}` or `{"model":"<id>","ok":false,"code":"transcriptMismatch"}`) and quits. It writes nothing to `models.selfTest` (its store is in memory). Launched through `open` so macOS attributes it to Halo. It is how this change's real-model acceptance runs on this Mac without input events (task 10.2).

### D14. Tests

- `HaloCoreTests` (`make test-core`): `transcriptPasses` (exact, punctuation and case, two words wrong passes, four wrong fails, empty fails, the sentence repeated passes only once counted), stamp equality and staleness, record `Codable` round trip, `SpeechSessionKind.selfTest` round trip and the missing-kind default, the `status` request round trip.
- `HaloModelsTests`: `installCompletions` increments once for an install whose outcome is `.ready`, and not for `refresh()`, `verify(_:)`, a failed install or a cancelled one.
- `HaloSpeechEngineTests` (`make test`): "selfTest session runs on historyPass"; "selfTest and history sessions stay open together"; "dictation final runs before the next selfTest job" (fakes, no models); "status read after a failed load reports failed and starts no load" (a fake loader fails; `currentStatus()` reports `.failed`; the loader's call count stays 1).
- `HaloPlatformTests`: `SelfTestSpeechSample` against a fake synthesizer seam (conversion to 16 kHz, padding, ceiling, `noVoice`, `.empty`, a callback delivered off the main thread, a second end-of-stream buffer that does not resume twice). One real synthesis test, opt-in only (`HALO_SYNTH_TESTS=1` for `swift test`, `TEST_RUNNER_HALO_SYNTH_TESTS=1` for `make test`; never in CI): duration 2.5 to 7 s at 16 kHz including padding, RMS above 0.01; no audio leaves memory. `DictationCleaner` with `allowsModel` false makes no call and answers `modelNotReady`. `DictationController` uses the injected `preferredEngine` for prewarm and `beginSession`.
- `AppTests` (`ModelSelfTestsTests`): with a fake transcriber, fake prepare and status, fake cleaner, fake sample, a fake quiet gate, injected clock and a `UserDefaults(suiteName:)` store:
  - install then pass; mismatch fails; load failure (recorded on the first status read) and timeout;
  - stale stamp re-runs once and a matching record runs nothing; no record at launch runs once; `refresh()` of an installed model with a matching record runs nothing; `verify(id)` runs nothing; the OS build read is non-empty;
  - held gate during append cancels the open session (one hop) and the check reruns after release; held gate during the finish drops the result and reruns the check; no start while Try it is busy;
  - order: S1-mini ready first and Ultra ready during S1-mini's quiet wait, Ultra's sample run goes first;
  - S1-mini pass (a fake cleaner returns text the guard accepts: `passed` with ms; two requests, deadlines 2,000 ms then 1,000 ms; the second is the timed one); fails for a guard trip (a reply that drops words), `modelFailed` and `deadline`, each `cleanupFailed`; `status.cleanup == .failed` records `loadFailed`; failure closes the cleaner gate and a pass opens it; after a failure, Check Again reaches the model and passes (the check's cleaner is not gated);
  - the sample maker throws `noVoice` (and `.timedOut`) with the engine ready: the record is `passed(milliseconds: nil, engine: .ultra)` and no session began;
  - route-around: Ultra failed and v2 passed, pin Automatic, `preferredEngine(pin: nil)` is v2; pin set to Ultra stays Ultra; Ultra passes later and `preferredEngine(pin: nil)` is nil again; v2 installed and failed with Apple English installed offers "Use Apple Speech"; Apple fallback check pass makes it the route;
  - removal cancels and deletes the record; the stored JSON holds no field beyond id, stamp, milliseconds, engine or code.
  `LedgerTests` for every D8 row (`checkFailedNeverShowsTryAgain`, `checkFailedFallbackPassed`, `checkFailedNoFallback`, `queuedHasNoTimer`, the completion rows); `AttentionTests` "failedChecks raises attention for a selected model"; `SettingsInputsTests` for the Settings rows and the route-around status line; `OnboardingModelTests` for Try it's wait reasons per check state, engine names and the fallback as primary action.
- `HaloUITests`: ledger row status text and accessibility values per phase, `.checkFailed` button choice, `CheckTrack.drawsSegment` (false under Reduce Motion and when frozen), Settings row fields.
- Opt-in, never CI: `RealModelTests` (`TEST_RUNNER_HALO_MODEL_TESTS=1 make test`) gains one case that synthesizes the sentence inside the test with `AVSpeechSynthesizer` and checks Ultra's transcript with `transcriptPasses`.

### D15. Snapshots

`App/WindowSnapshot.swift` (fixtures in `OnboardingFixtures` and `SettingsFixtures`; `checking` fixtures use `since = now - 7 s` so the timer reads `0:07`):

- Renamed: `onboarding-ledger-loading` becomes `onboarding-ledger-checking` (Ultra checking, S1-mini queued).
- Updated: `onboarding-ledger-ready` (`ready · 0.07 s` and S1-mini `ready · 0.19 s`), `onboarding-complete` (rows with measured times), `settings-models` (`modelsState` carries passed checks, Ultra `0.07 s` and S1-mini `0.19 s`).
- New (14): `onboarding-ledger-check-failed-fallback-passed` (Ultra failed, "so dictation uses Parakeet v2 · 0.09 s"), `onboarding-ledger-check-failed-apple` ("Use Apple Speech"), `onboarding-ledger-check-failed-no-fallback`, `onboarding-ledger-fallback-checking`, `onboarding-ledger-fallback-failed`, `onboarding-ledger-cleanup-check-failed`, `onboarding-try-checking` (Try it waiting while the plate shows the check), `onboarding-try-waiting-v2` (Try it waiting on Parakeet v2), `onboarding-try-check-failed-fallback` (Try it failed with "Use Apple Speech" as primary), `onboarding-complete-check-pending`, `settings-models-checking`, `settings-models-check-failed`, `settings-models-fallback-checking`, `settings-models-fallback-passed`.

The registry grows by 14 entries (CLAUDE.md documents 150 entries and 300 PNGs on develop today; after this change 164 and 328, or develop's count at implementation plus 14 and 28); CLAUDE.md's and README.md's counts follow. Snapshot rendering draws `CheckTrack` frozen (the segment at its first frame) and past the 300 ms and 3 s thresholds, as the snapshot run already freezes other motion.

## Integration with in-flight changes

Read with `git show <branch>:<path>` and `git diff develop...<branch> --stat` on 2026-12-07; the lead merges in dependency order.

- `feature/add-llm-service` adds `DictationGuard` (HaloCore) and the coordinator's guard (`shouldPause`, `isGuardHeld`, guard streams), edits `ResourceCoordinator.swift` heavily (download queue, `install(_:)`'s task, guard), `App/AppDelegate.swift`, `App/Onboarding/Ledger.swift` (readiness `queued` and `paused`), `Attention.swift`, `SettingsPanes.swift` and the Models view state. Resolutions: the quiet gate binds to the coordinator's guard and `SignalsQuietGate` is deleted (D7); `installCompletions` is incremented where that branch's install task sets `.ready`; its readiness cases map as it defines them and the `.ready` branch takes this change's check mapping; `needsAttention` keeps both new parameters with defaults.
- `feature/add-meeting-capture` adds `SpeechSessionKind.meetingLive` and `meetingRepass`, `AneScheduler` cases, edits `SpeechContract.swift` (the XPC protocol this change extends with `status(withReply:)`), `SpeechEngine.swift`, `SpeechServiceResponder`, `App/AppDelegate.swift` and `Packages/HaloUI/Sources/HaloUI/Onboarding/PlateView.swift` (it makes `ProgressBar` and `GrainView` internal). Resolutions: keep every enum case and protocol method; `selfTest` maps to `historyPass`; the `ProgressBar` visibility change is the same one this change makes, so keep one.
- `feature/add-personalization` adds `SpeechServiceStatus.boosting`, edits `SpeechContract.swift`, `SpeechServiceClient.swift`, `OnboardingModel.swift`, `ModelsSettingsViewState.swift`, `App/AppDelegate.swift` and `App/Dictation/DictationWiring.swift` (where `DictationCleaner.live` is built; task 9.1 changes that call). Resolutions: keep both field sets; any new status reads go through `ModelSelfTests.speechStatus`; keep both changes to the cleaner construction.
- `feature/add-notes-editor` edits `App/AppDelegate.swift` and `App/Dictation/DictationWiring.swift`. Resolution: additive; keep both.
- `add-release-pipeline` (planned): bumping `CFBundleVersion` per build is what makes the app-build half of the stamp re-run the check after an app update (D6).
- `docs/legal/privacy.md`, its app copy and `docs/research/00-synthesis.md` are edited by the branches above: the lead keeps every added sentence and row.

## Dependency pins

No new dependency. `AVSpeechSynthesizer`, `AVSpeechSynthesisVoice` and `AVAudioConverter` are AVFoundation system APIs available since before macOS 26.0 (the deployment target). The existing pins are unchanged: FluidAudio, llama.cpp `b12887`, swift-huggingface 1.0.1, KeyboardShortcuts 3.1.0, SQLCipher 4.20.0, GRDB fork 7.12.1. The System Voices license is recorded in D3 from the license file installed on this Mac (macOS 26.1), read 2026-12-07.

## Risks

- **K1. The license reading.** Run-time synthesis on the user's Mac is the API's intended use, and nothing is recorded or redistributed, but the clause is broad. Mitigation: D3 records the reading and the alternative; open question 1 asks the owner; switching to an owner-recorded clip replaces only `SelfTestSpeechSample.make()` and adds one bundled resource.
- **K2. The voice changes with the OS.** A new compact voice could be harder to transcribe or longer. Mitigation: the 70 percent rule tolerates two or three misheard words; the duration bound has headroom (2.5 to 7 s); a stale stamp after an OS update re-runs the check anyway; a mismatch routes around the model and offers Check Again rather than blocking dictation silently.
- **K3. The synthesizer's callback thread is not fixed.** It depends on the caller's run loop (D3 spike). Mitigation: the callback is `@Sendable`, touches only lock-guarded state and resumes one guarded continuation, so it is correct on any thread; a 10 s ceiling turns a stuck synthesizer into `sample=unavailable`.
- **K4. A first-load compile is long on small Macs.** Report 09's 11 to 15 s is the M4 Max; base chips may take longer. Mitigation: the 180 s ceiling (unchanged from onboarding today) and an honest timer; a timeout says "couldn't start" with Check Again.
- **K5. A check can coincide with the start of a dictation.** A cleanup check request already on the llama thread can make at most one dictation's cleanup miss its 250 ms deadline and take the rules; a running self-test `historyPass` job (about 0.1 s) can delay one final (D7). Mitigation: requests start only after 1 s of quiet, the timed request is warm, results that overlap a `keyDown` are dropped and rerun; `make g0` measures it (task 10.6, deferred to the idle-Mac run).
- **K6. Merge conflicts** with four in-flight branches (Integration). Mitigation: small seams, recorded resolutions.
- **K7. A model that passes the check can still fail a real dictation** (another language, a long dictation). The check proves the model runs; it is not an accuracy gate (Out of scope).
- **K8. A status read is a new XPC method.** An older service would not answer it; app and service ship in one bundle, so this cannot happen outside a broken install.

## Open questions

1. **Owner: is run-time synthesis with the macOS voice acceptable, or should the owner record the sentence once?** Default adopted: run-time synthesis (D3); nothing ships.
2. Should a passed time over the dictation's budget (for example S1-mini over 250 ms) be flagged? Default: no; the time is shown as measured and the cleanup deadline already falls back to the rules per dictation.
3. Should Diagnostics' Copy Report carry the check codes? Default: not in this change (the log lines carry them).

## Review decisions

Plan review of 2026-12-07 (scope, platform, verification and product lenses). Every finding was checked against the code on develop and the in-flight branches; all were accepted. Where a finding offered options, the choice is recorded here.

- Fresh-install trigger: confirmed that `refresh()` and `verify(_:)` produce `.verifying` to `.ready`. Chosen: the `installCompletions` counter set only by `install(_:)` (covers download, repair and Re-download), over observing an edge out of `.downloading`, because observation can coalesce changes and an install can complete without a progress update. This replaces the earlier "no change to `ResourceCoordinator`" (D1, D6).
- DictationGuard: confirmed on `feature/add-llm-service`. Chosen: an injected guard-shaped seam with a temporary adapter on develop (D7).
- `make g0`: no longer out of scope; deferred, lead-scheduled task; K5 and D7 state the bounded effect.
- `CFBundleVersion`: documented as depending on `add-release-pipeline` rather than stamping the service executable's `LC_UUID`, which would re-run checks on every Debug rebuild.
- Load order and priority (two findings): merged into D6's order: load waits off the slot, the routed engine first, then the service's load order.
- `speechStatus`: `ModelSelfTests` publishes it (D1).
- The `prepare()` poll: chosen a new read-only `status()` request over a flag on `prepare`, so `prepare` keeps one meaning.
- Sample length: re-measured on this Mac (84,956 frames, 3.85 s; Records); bounds now 2.5 to 7 s in D14 and task 5.4.
- Synthesizer callback: `@Sendable` accumulator and a single guarded resume (D3, K3).
- Cleanup overlap and the cold figure (two findings): a warm-up request then a timed one, each sent only while quiet, results dropped on a `keyDown` (D4, D7).
- Task 9.3 (two findings): the stale-stamp path is proven by AppTests; the real full-launch run keeps the fixed wait loop (one result line and one stored key per installed model) and is deferred to the lead-scheduled idle-Mac run with no other Halo instance running, because every worktree's Debug build shares one bundle id and defaults domain. The probe now branches before `LocalStore` (D13).
- Speech fallback: replaced the pin-based fallback with route-around for Automatic (D9). This also removes `fallbackFrom` and the pin-restore logic. The fallback button remains only when no later engine has passed; the "(on this Mac)" fact is in the button's help tag rather than its title, to keep the small button short.
- Try it copy, the distinct `.checkFailed` phase, the undefined fallback states, the snapshot omissions, the flicker and queue timer, the help tag and the connection wording: applied as described in D8, D9 and D15.
- Section order in tasks.md: HaloUI types now land before the onboarding mapping, and `ModelSelfTests` is constructed in `AppDelegate` in the same task that hands it to onboarding; `Model.check` defaults to `.none`.

## Records

- 2026-12-07 (proposal): `AVSpeechSynthesizer.write` spike on this Mac (macOS 26.1, M4 Max): voice `com.apple.voice.compact.en-US.Samantha`; first recorded as 51,366 frames, which a review re-run showed to be wrong.
- 2026-12-07 (plan review): spike re-run with the exact `ModelSelfTestSample.sentence` (macOS 26.1 `25B78`, `swiftc`, `RunLoop.main`): 84,956 frames at 22,050 Hz mono Float32 (3.85 s) on two runs, 3.16 s wall cold and 0.38 s warm, all 333 callbacks on the main thread under the main run loop. With 300 ms of padding at each end the sample is about 4.45 s at 16 kHz. A reviewer's `dispatchMain()` run delivered every callback off the main thread.
- 2026-12-07 (proposal): macOS license section F "Voices" read from `/Library/Documentation/License.lpdf/Contents/Resources/English.lproj/License.html` (quoted in D3).
- 2026-12-07 (task 1.1): baseline on `feature/add-model-self-test` at `b459bcd` (fresh worktree, `make bootstrap` first): `make build` succeeded; `make test` passed 1,546 of 1,562 tests, 16 skipped, 0 failed. The first run failed three window tests (`rowsAreOneLabeledElement`, `dayCellsAreOneLabeledElement`, `toolbarRegionMatchesDetail` with ScreenCaptureKit error -3811) while another worktree's Halo ran `-HaloSnapshotWindows`; the single rerun after it finished passed.
- 2026-12-07 (task 1.2): all five seams present (`SpeechSessionKind.history`, `OnboardingModel.pollEngine` and `EngineReadiness`, `DictationController.signals()`, `DictationCleaner.live`, `SpeechEngine.prepare` and `startLoads`). `Packages/HaloCore/Sources/HaloCore/LLM/DictationGuard.swift` does not exist on this branch (`add-llm-service` is in flight, not merged), so task 6.2 adds `SignalsQuietGate` over `DictationController.signals()`.
- 2026-12-07 (section 2): `swift build --package-path Packages/HaloCore` succeeded; `make test-core` passed 164 tests in 21 suites, `make lint` passed. `make build` fails only with `SpeechServiceResponder` not conforming to `HaloSpeechServiceXPC` (the new `status(withReply:)`); tasks 4.1 and 4.2 add the `.selfTest` mapping and the responder method, so the app builds again after section 4.
- 2026-12-07 (section 4): `.selfTest` maps to `AneJobKind.historyPass` with `.utility` re-warm; `SpeechEngine.currentStatus()` answers `status(withReply:)` and starts no load. `make build`, `make lint` and `make smoke` passed. The four task 4.3 tests and an extra "status over XPC starts no load" passed in every `make test` run (HaloSpeechEngineTests 63 passed, 9 skipped, 0 failed; 1,585 tests in all). No full run reached `"result" : "Passed"`: with sibling worktrees building (load average 87 to 290 on this Mac) each of four runs failed only window, accessibility or timing tests outside `HaloML` (`LibraryAccessibilityTests` `rowsAreOneLabeledElement` and `dayCellsAreOneLabeledElement` with 0 AX elements in every run, plus at most four of `MainWindowChromeTests`, `OnboardingWindowTests.columnEdgesAreGround`, `SilencePauseLinkTests` and `AneSchedulerTests.alwaysOnLiveWaitsBehindFinalAndRunsBeforePost`); a run on an idle Mac confirms the suite (task 14.4).
- 2026-12-07 (section 5): `SelfTestSpeechSample` (the `Synthesize` seam, a `@Sendable` buffer callback into an `OSAllocatedUnfairLock` accumulator that resumes once, 16 kHz conversion through `MicrophoneCapture`'s converter helpers, 300 ms padding), `DictationCleaner.live(_:allowsModel:)` and `DictationController.Dependencies.preferredEngine` (default `{ settings.speechPin }`, which is now the controller's only `settings.speechPin` read). The task 5.4 filter passed 9 tests in 3 suites (the opt-in real test skipped); the opt-in real synthesis also passed once on this Mac (`HALO_SYNTH_TESTS=1`, 4.3 s), ahead of task 10.3. `make lint` and `make build` passed; `make test` passed on its second run (1,577 passed, 17 skipped, 0 failed of 1,594; the first run's only failure was the load-sensitive `AneSchedulerTests.alwaysOnLiveWaitsBehindFinalAndRunsBeforePost` time allowance). A full `swift test --package-path Packages/HaloPlatform` under sibling load (load average 76 to 186) crashed with "Attempted to read an unowned reference but object ... was already deallocated" in the `DictationRig` controller tests and failed the timing test `LegacyCadenceCaptureTests.finishWaitsTheOldTailThenEndsWithEverySample`; the same crash reproduces on an untouched `git archive` copy of `a4319df`, so it predates this section.
