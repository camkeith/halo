# Design: add-speech-service

## Context

Sources, cited by section. "Synthesis" is `docs/research/00-synthesis.md`; report names drop the `docs/research/` prefix and `.md`.

| Decision input | Source |
|---|---|
| Change scope: FluidAudio engine in `HaloSpeech.xpc`, Ultra resident, v2 fallback, key-down prewarm, ANE scheduler with dictation priority, batch and sliding-window ASR, PCM over XPC, SpeechTranscriber fallback, explicit language setting, latency signposts; depends on change 4; no gate | synthesis section 10, row 5 |
| Ultra int8 on the ANE; batch on release up to about 15 s, `SlidingWindowAsrManager` (11 s chunks, 2 s context) beyond; fallbacks v2 (English) then Apple `SpeechTranscriber`; never v3; never ASR on the GPU | synthesis D3, section 3 rows "ASR fallback" and "Long dictation"; 09 TL;DR (GPU ASR 18x slower under contention); gap-real-audio-meeting-quality section F items 1 and 6 |
| Sliding window beats batch above 15 s; release flat at 54 to 135 ms up to 20 min; promote push-to-talk to sliding window when a hold gets long | gap-long-hands-free-dictation-pipeline TL;DR items 1 to 3, sections 2.1, 2.3, 2.4 |
| Key-down encoder-only dummy call (median 64 ms vs 94 ms after 30 s idle); re-warm while recording; final pass at `.userInitiated` or higher end to end | synthesis section 2.2 step 1; gap-runtime-process-topology TL;DR item 9, sections 6.1b, 6.2 |
| The ANE releases an idle model about 11 s (9.3 to 11.4 s) after its last use; treat "last use under 10 s" as resident; a loaded but unused v2 costs about 30 MB | gap-whole-stack-budget-min-hardware TL;DR item 3, section 2.3 |
| Scheduler: one actor owns all ANE submissions; dictation final first; when a final is pending submit no new background work | gap-runtime-process-topology section 6.3 last bullet |
| Load once, keep resident, warm every shape; hold an XPC transaction so the service is never idle-exited; fall back to `SpeechTranscriber` while a compile runs; treat a load over 1 s as a compile | gap-runtime-process-topology sections 4.3, 5.5 items 1, 2, 4, 5; synthesis R4 |
| First Core ML compile 11 to 25 s (up to 59 s observed in the spike); warm load about 0.2 s; Core ML cache keyed by process name or bundle id, OS build, model path and inode | 09 "Cold start and download"; gap-runtime-process-topology sections 4.1, 5.1, 5.3; CLAUDE.md section 3 ("XPC service bundle ids are permanent") |
| Explicit language setting, no auto-detection; Ultra emits confident gibberish outside its 25 languages; ja and zh beta through Apple `SpeechTranscriber`; only English Apple assets are installed by default; five reserved locales per app; no Dutch Apple locale | synthesis D25, R17, section 4.8; gap-multilingual-v1-scope TL;DR items 2 and 5, sections Q1 and Q5 |
| `SpeechTranscriber`: about 84 ms median, no TCC prompt for transcription on macOS 26.1, runs in `localspeechrecognition.xpc`, must be fed small buffers (one 10-minute buffer silently lost 455 s), about 1.5 s cold first call | 09 "Per-engine notes" (Apple) and verification row 6; 04 verification row 6 |
| Audio over XPC: 6 s of 16 kHz Float32 (384 KB) costs 0.095 ms median | gap-runtime-process-topology TL;DR item 4, section 4.1 |
| Memory: Ultra adds 35 to 40 MB of process footprint and 578 MB of ANE memory while in use; v2 25 to 35 MB and 438 MB | gap-whole-stack-budget-min-hardware section 2.2 |
| Budget: end of speech to final ASR text, utterance up to 15 s, p50 at most 65 ms and p95 at most 160 ms on M4 Max; every committed number states chip, RAM, macOS build, power state and load | synthesis section 7 |
| Services never download; they load only from verified store directories; `ModelVerifier` is in `HaloCore`; open question 1 is decided here | `openspec/changes/add-model-store/design.md` D1, D6, D10, open question 1; lint guard 6 |
| Never log transcript text; PCM and results may cross XPC | CLAUDE.md section 8 ("Logging", "XPC") |
| Model, GPU and latency tests never run in pull-request CI | CLAUDE.md section 8 ("Tests"); synthesis D22 |

What exists today (read for this plan): `Services/HaloSpeech/main.swift` calls `ServiceHost.run(kind: .speech)`; `HaloCore` has `ServiceKind`, `PingReply`, the `@objc` `HaloServiceXPC` protocol (`ping(withReply:)`), `ServiceClient` (actor, lazy `NSXPCConnection`, once-only reply), `ServiceHost`/`ServiceListenerDelegate`/`PingResponder` (fixed `HaloServiceXPC` interface), `HaloLog` (`speech` category exists), and the model types (`ModelSpec`, `ModelRegistry` with `parakeetUltra`, `s1MiniQ4KM`, `onboarding`, `all`; `ModelStoreLocation`; `ModelVerifier`). `Packages/HaloML` has a `HaloSpeechEngine` target whose only file is `import FluidAudio`, no test target, and no dependency on `HaloCore`. `HaloModels` holds `ResourceCoordinator`; `App/AppDelegate.swift` runs `refresh()` at launch and has the `-HaloInstallOnboardingModels YES` Debug trigger. Parakeet Ultra is installed on the dev Mac at `~/Library/Application Support/io.github.camkeith.halo/Models/FluidInference/parakeet-ultra-coreml@95eaa59a39d4394f047a4dc5cce480388a60d1b6`. FluidAudio 0.18.5 source (checked out under `.spm/checkouts/FluidAudio`, tag commit `84f3724`) provides `AsrModels.loadLocal(from:version:configuration:)`, the `AsrManager` actor with `transcribe(_ samples: [Float], decoderState: inout TdtDecoderState, language:)`, `TdtDecoderState.make(decoderLayers:)`, `SlidingWindowAsrManager` (`loadModels(_:)`, `startStreaming(source:)`, `streamAudio(_: AVAudioPCMBuffer)`, `finish()`, `cancel()`), `ASRConstants.maxModelSamples = 240_000` (15 s), and `AppLogger.minimumLevel` / `AppLogger.mirrorsToConsole`.

## Goals / Non-Goals

**Goals**
- A typed XPC API that takes 16 kHz mono PCM and returns text, with an explicit language on every session.
- Parakeet Ultra loaded on the service's first speech request from a verified store directory, resident for the life of the service, on the CPU and ANE only.
- English fallback to v2 when installed, then Apple `SpeechTranscriber`; ja and zh through `SpeechTranscriber` when their asset is installed; never v3, never the GPU.
- Batch on release up to 15 s, sliding window beyond, chosen by the service from the audio length.
- Key-down prewarm and a dictation-first scheduler.
- Signposts and one measured latency number against the budget.
- `make test` stays model-free and network-free.

**Non-Goals** (see proposal "Out of scope" for the owning change): capture, hotkeys, insertion, the persisted language setting and picker, live preview text, VAD, meetings, diarization, keyword boosting, cleanup, Apple asset downloads, warm-child compiles and cache watching, memory budgets, a separate Debug bundle id.

## Decisions

### D1. Where the code lives

| Where | What | Why |
|---|---|---|
| `Packages/HaloCore/Sources/HaloCore/Speech/SpeechContract.swift` | `DictationLanguage`, `SpeechAudioFormat` (PCM helpers), `SpeechEngineID`, `SpeechEngineState`, `SpeechServiceStatus`, `SpeechSessionRequest`, `SessionStartOutcome`, `Transcript`, `TranscriptionMode`, `TranscriptionOutcome`, `SpeechServiceError`, `@objc HaloSpeechServiceXPC` | XPC contracts are typed and live in `HaloCore` (CLAUDE.md section 8); the app and the service both link it; no media import needed (PCM is `Data`) |
| `.../Speech/SpeechServiceClient.swift` | actor `SpeechServiceClient` (typed async calls) | the app's side; testable with `swift test` against an anonymous listener |
| `.../ServiceHost.swift` | `run(kind:interface:makeResponder:)` overload, `interface: @escaping @Sendable () -> NSXPCInterface` and `makeResponder: (PingResponder) -> any HaloServiceXPC & Sendable`: `run` reads the bundle version and build once, builds the `PingResponder` and hands it in, and `run(kind:)` passes `{ NSXPCInterface(with: HaloServiceXPC.self) }` and `{ $0 }`; `ServiceListenerDelegate.init(responder:makeInterface:)` stores the `@Sendable` factory (default the ping interface) and calls it in `shouldAcceptNewConnection` | the speech service exports a larger protocol; the LLM service stays unchanged; neither `NSXPCInterface` nor the ObjC `Protocol` object is `Sendable`, so the `Sendable` delegate stores a factory, and `main.swift` does not copy the version-reading code |
| `.../HaloLog.swift` | `HaloLog.signposter` (`OSSignposter`, category `latency`) | one signpost identity for app and service |
| `.../Models/ModelRegistry.swift` | `parakeetV2`; `all` gains it, `onboarding` does not | D10 |
| `Packages/HaloML/Sources/HaloSpeechEngine/` | `SpeechRouting` (pure routing), `AneScheduler`, `DictationSession` (batch or sliding), `SpeechEngine` (actor: engine states, prepare, prewarm, sessions), `ParakeetBackend` (verify, load, warm, prewarm, FluidAudio runner), `AppleSpeechBackend` (`SpeechTranscriber`), `SpeechServiceResponder` (`@objc`, session table), `SpeechLibraryLogging` | only `HaloML` may import FluidAudio (lint guard 5); `Speech`, `CoreML` and `AVFoundation` stay out of `HaloCore` (lint guard 1) |
| `Packages/HaloML/Tests/HaloSpeechEngineTests/` | offline suites with fakes; opt-in `RealModelTests` | run only through `make test` (xcodebuild), never `swift test` (the package contains MLX) |
| `Services/HaloSpeech/main.swift` | apply the logging policy, create the live `SpeechEngine`, then `ServiceHost.run(kind: .speech, interface: { NSXPCInterface(with: HaloSpeechServiceXPC.self) }, makeResponder: { SpeechServiceResponder(ping: $0, engine: engine) })` | loading starts on the first speech-interface message (D3), never at process launch or on a ping, so `make test` (whose test host only pings) opens no model |
| `App/AppDelegate.swift`, `App/SpeechDebugTrigger.swift` | `prepare` after `refresh()`; Debug triggers `-HaloInstallModel` and `-HaloTranscribeFile` | D11 |

`HaloML/Package.swift` gains `.package(path: "../HaloCore")`, the `HaloCore` product on `HaloSpeechEngine`, and a `HaloSpeechEngineTests` test target (dependencies `HaloSpeechEngine`, `HaloCore` and `.product(name: "FluidAudio", package: "FluidAudio")`, because `SpeechLibraryLoggingTests` and `RoutingTests` name FluidAudio types; warnings as errors). `HaloLLMEngine` does not gain `HaloCore` (nothing needs it). The scheme in `project.yml` gains `package: HaloML/HaloSpeechEngineTests`.

The seams in `HaloSpeechEngine` (`SpeechRecognizerBackend` for Apple: `installedLanguages() async -> Set<DictationLanguage>` and `makeSession(language:) async throws -> any TranscriptionSession`; `TranscriptionSession`; `ParakeetRunner`; `SlidingSession`; `typealias ParakeetLoader = @Sendable (URL, SpeechEngineID) async throws -> any ParakeetRunner`; an injected clock; and injected model specs `[SpeechEngineID: ModelSpec]`, default Ultra and v2 from the registry) exist because `make test` must run without models, not for flexibility. Each has one live implementation and one test fake. The specs are injected so tests can verify a few-byte fake install with the real `ModelVerifier`.

FluidAudio 0.18.5 also exports a top-level `ModelRegistry`, so every file in `HaloSpeechEngine` and its tests that imports both modules writes `HaloCore.ModelRegistry` (otherwise "ambiguous for type lookup"). No other D1 or D2 name collides with a FluidAudio public top-level type.

### D2. The XPC contract

```swift
@objc(HaloSpeechServiceXPC) public protocol HaloSpeechServiceXPC: HaloServiceXPC {
    func prepare(withReply reply: @escaping @Sendable (Data) -> Void)            // SpeechServiceStatus
    func prewarm(language: String)                                                // one way
    func beginSession(_ request: Data, withReply reply: @escaping @Sendable (Data) -> Void)  // SpeechSessionRequest -> SessionStartOutcome
    func appendAudio(sessionID: String, samples: Data)                           // one way; Float32 16 kHz mono
    func finishSession(sessionID: String, withReply reply: @escaping @Sendable (Data) -> Void)  // TranscriptionOutcome
    func cancelSession(sessionID: String)                                         // one way
}
```

- **Encodings.** Structured values are `Codable` and cross as JSON `Data` (the `PingReply` pattern). `SpeechSessionRequest` is `{ sessionID: UUID, language: DictationLanguage }`. `SessionStartOutcome` is `.started(SpeechEngineID)` or `.failed(SpeechServiceError)`. `TranscriptionOutcome` is `.transcribed(Transcript)` or `.failed(SpeechServiceError)`. `Transcript` is `{ text, engine: SpeechEngineID, language, mode: TranscriptionMode (.batch or .slidingWindow), audioMilliseconds: Int, decodeMilliseconds: Int }`. `SpeechServiceError` cases: `noEngine(DictationLanguage)` (nothing can serve that language now), `sessionNotFound`, `invalidAudio`, `engineFailed(description: String)`. `SpeechServiceStatus` is `{ engines: [SpeechEngineID: SpeechEngineState], appleLanguages: [DictationLanguage] }` with `SpeechEngineState` `.notInstalled`, `.loading`, `.ready`, `.failed(description: String)`.
- **PCM.** `SpeechAudioFormat.sampleRate = 16_000`, one channel, little-endian Float32. `SpeechAudioFormat.data(from: [Float]) -> Data` and `samples(from: Data) throws(SpeechServiceError) -> [Float]` (byte count not a multiple of 4 throws `invalidAudio`). The app converts its capture format to this before sending (`add-dictation`); the service never resamples.
- **Ordering.** `NSXPCConnection` delivers the messages of one connection in order, one at a time, on its queue. `SpeechServiceResponder` therefore does all session bookkeeping synchronously inside each callback, under an `OSAllocatedUnfairLock`: `beginSession` creates the session's `AsyncStream<[Float]>` continuation, `appendAudio` yields into it, `finishSession` finishes it and then awaits the session's result, `cancelSession` cancels it. Only model work is asynchronous. So appends are processed in the order they were sent, and a `finishSession` sent after the last append sees all of it, even if the client does not wait for `beginSession`'s reply. `SpeechServiceClient` callers must still send appends from one task in order (an actor does not order calls from different tasks). `SpeechServiceResponderTests` sends 200 chunks through a real in-process connection and checks order and count (K6).
- **Sessions.** One session at a time: `beginSession` while another is open cancels the old one (the app may have lost track of it after an interruption); a later `finishSession` for the old id gets `sessionNotFound`. `appendAudio` and `cancelSession` for an unknown id are ignored. A chunk whose byte count is not a multiple of 4 marks the session invalid; its `finishSession` returns `invalidAudio`. A session with no audio finishes with empty text and calls no model, on every engine: for an Apple session the responder cancels the session and replies `Transcript(text: "")` without calling its `finish()` (which would run `finalizeAndFinishThroughEndOfInput()` in Apple's process).
- **Engine choice at begin.** The engine is chosen once, at `beginSession` (D4), and serves the whole session even if a better engine becomes ready meanwhile.
- **Priority.** The responder runs `finishSession` work in `Task(priority: .userInitiated)` and every queue, actor hop and task inside the service on the final path carries an explicit priority (gap-runtime-process-topology section 6.2: QoS made a 62 vs 102 to 159 ms difference).
- **Client.** `SpeechServiceClient` (actor) offers `prepare() async throws -> SpeechServiceStatus`, `prewarm(_:)`, `beginSession(_:) async throws -> SpeechEngineID`, `appendAudio(sessionID:samples:)`, `finishSession(sessionID:) async throws -> Transcript`, `cancelSession(sessionID:)`. Errors are `SpeechServiceError` (from the reply) or `ServiceClientError` (connection, bad reply). It shares the once-only reply and connection code with `ServiceClient` through an internal helper instead of copying it. It wraps `finishSession` in a signpost interval `endOfSpeechToText` and logs one `.notice` line `endOfSpeechToText ms=<n> engine=<id> mode=<mode> audioMs=<n>` on `HaloLog.speech` (D9).
- **Interruption.** The research this change implements says the app treats `interrupted` as "reconnect and call `prepare()`" (gap-runtime-process-topology section 4.3 and its decision list). launchd relaunches an interrupted service only when the next message arrives, so without this the first message after a crash would be the user's next key-down, arriving while Ultra still verifies and loads, and the session would go to Apple or fail with `noEngine` for Ultra-only languages. `SpeechServiceClient` therefore sets the connection's `interruptionHandler` to call an internal `connectionInterrupted()` that sends a fire-and-forget `prepare` (reply ignored) on the same connection; that relaunches the service and starts the loads before the next key-down. An open session is lost on interruption: its `finishSession` returns `sessionNotFound` (new process) or throws `ServiceClientError.connectionFailed`, and the caller (`add-dictation`) handles that. The shared connection helper takes the interruption action as a parameter, so `ServiceClient` keeps its log-only handler.
- **Ping.** `HaloSpeechServiceXPC` inherits `ping`, so the launch diagnostic (`ServicePingCheck`, which talks `HaloServiceXPC`) keeps working against the speech service.

Alternatives rejected: one `transcribe(pcm:)` call at release (a 20-minute hands-free session would arrive at once and run as a 2.5 to 5.4 s batch at release, gap-long-hands-free-dictation-pipeline section 2.3; streaming is what lets the sliding window keep release flat); sequence numbers on appends (needless once bookkeeping is synchronous on the ordered connection queue); `NSSecureCoding` classes instead of JSON (more code, no gain at these sizes).

### D3. Loading: verify in the service, load once, keep resident (decides add-model-store open question 1)

**Decision (2026-12-02):** `HaloSpeech.xpc` re-verifies a model with `ModelVerifier.verify(_:in:)` immediately before loading it, and computes the install directory itself with `ModelStoreLocation.installDirectory(for:root: ModelStoreLocation.defaultRoot())` from the `ModelRegistry` spec. It never receives a model path over XPC and never trusts a "verified" flag from the app.

Why: the cost is small and off the hot path (Ultra verified in 0.245 s warm on this Mac, add-model-store design.md K4; loading happens once per service process, not per dictation); the service can be relaunched by launchd after a crash or interruption without the app re-running `refresh()`, so a check passed in the app may be stale; a path parameter would let any client of the service's interface point Core ML at arbitrary files; and it keeps the service independent of the order in which the app runs `refresh()` and `prepare`. Rejected: trust the app's check over XPC (adds a contract field and an ordering dependency, and a stale result after a relaunch). Residual risk (K5 of add-model-store): a same-user process could swap a file between the check and Core ML's read; the store moves into the app group container in `add-local-store`.

When it starts: on the first speech-interface message the process receives (`prepare`, `prewarm` or `beginSession`), never at process launch and never on `ping`. The app's launch diagnostic only pings, and in a test host the app never sends `prepare` (D11), so `make test` on a Mac with Ultra installed opens no store model, holds no ANE memory and takes no transaction. After a crash the relaunch is covered: the client's interruption handler sends `prepare` (D2), and any later `prewarm` or `beginSession` also starts the sequence (`SpeechEngine.startLoadsIfNeeded()`, a one-shot that the responder calls from those two messages; `prepare` itself is idempotent).

Load sequence for each Parakeet model, Ultra first, then v2 (one at a time, because Core ML loads in one process queue behind an ANE compile, gap-runtime-process-topology section 4.5):
1. If the install directory does not exist: state `.notInstalled`, no load.
2. `ModelVerifier.verify`; a failure gives `.failed(description:)` naming the error case and repo-relative path, no load. Then, if `<install>/CtcHead.mlmodelc` exists and the spec's manifest lists no file under it, `.failed(description:)` naming that path, no load: FluidAudio 0.18.5 `AsrModels.loadLocal` (`AsrModels.swift` lines 417 to 420) opens `CtcHead.mlmodelc` whenever it exists, and `ModelVerifier` ignores files the manifest does not list, so without this check an unverified model would reach Core ML. Neither pinned manifest lists it (the Ultra install on this Mac has no such directory).
3. `AsrModels.loadLocal(from:version:configuration:)` with `version` `.ultra` or `.v2` and an `MLModelConfiguration` whose `computeUnits` is `.cpuAndNeuralEngine` (the preprocessor stays CPU inside FluidAudio). `loadLocal` is synchronous, so it runs on a dedicated serial `DispatchQueue` (`io.github.camkeith.halo.speech.load`, QoS `.utility`) bridged back with `withCheckedThrowingContinuation`, **not on the `SpeechEngine` actor and not on a cooperative-pool thread**: a first compile takes 11 to 59 s, the actor must keep serving fallback sessions meanwhile (state `.loading`), and parking a Swift-concurrency worker for that long costs a large share of the pool on 8-core base chips (synthesis R5). Never `.all`, `.cpuAndGPU` or the GPU encoder option (D3 of the synthesis); `ParakeetBackend.configuration()` is unit-tested for this.
4. Warm once: one encoder-only prewarm call (D6) and one batch transcription of 1 s of silence (gap-runtime-process-topology section 5.5 item 1: warm every function shape the session will use; the sliding window uses the same 15 s encoder shape as the batch path).
5. State `.ready`. Log at `.notice` on `HaloLog.speech`: model id and load milliseconds (a load over 1,000 ms is logged as `compile`, section 5.5 item 4). A signpost interval `modelLoad` covers steps 2 to 4.
6. After the first model becomes ready, the service calls `xpc_transaction_begin()` once and never ends it in this change (no deliberate unload exists yet), so launchd does not idle-exit it (section 4.3). The macro `XPC_TRANSACTION_DEPRECATED` expands to nothing in the macOS 26 SDK; the call is not deprecated there.

`prepare` is idempotent: it starts the sequence for models in `.notInstalled` or `.failed` and returns the current status at once (it never waits for a compile). The app calls `prepare` after its own `refresh()` (not in a test host) and after a Debug install (D11), which is how a model installed after launch gets loaded, and the client calls it again after an interruption (D2). Never unload Ultra (synthesis section 2.4: "Ultra and audio capture are never shed").

### D4. Routing and the explicit language

`DictationLanguage` (String raw values) has exactly 27 cases: the 25 Parakeet Ultra languages `en, de, fr, es, pt, it, nl, bg, hr, cs, da, et, fi, el, hu, lv, lt, mt, pl, ro, sk, sl, sv, ru, uk`, and `ja`, `zh`. There is no `auto` case and no detection anywhere (D25, R17). The v1 tiers (full, beta) are UI and belong to the setting's change.

`SpeechRouting.engine(for:ultra:v2:appleLanguages:) -> SpeechEngineID?` is a pure function, evaluated at `beginSession`:

| Language | First choice | Then | Then | Else |
|---|---|---|---|---|
| `en` | Ultra if `.ready` | v2 if `.ready` | Apple if `en-US` asset installed | `noEngine(.en)` |
| `de`, `fr`, `es`, `pt`, `it` | Ultra if `.ready` | Apple if its locale is installed | | `noEngine` |
| other Ultra languages (including `nl`) | Ultra if `.ready` | | | `noEngine` |
| `ja`, `zh` | Apple if its locale is installed | | | `noEngine` |

- Apple locale per language, one each: `en-US`, `de-DE`, `fr-FR`, `es-ES`, `pt-BR`, `it-IT`, `ja-JP`, `zh-CN` (D25 names Mandarin zh-CN). "Installed" means the identifier appears in `SpeechTranscriber.installedLocales` (compared as BCP 47). The service reads it at `prepare` and before routing an Apple session; it never requests an asset install (onboarding's job; ja and zh assets took 385 s and 533 s, gap-multilingual-v1-scope section Q5).
- Language hint to FluidAudio: `SpeechRouting.languageHint(for:)` returns `Language(rawValue: language.rawValue)` for every Ultra language except `fr`, and nil for `fr`, `ja` and `zh` (all 25 Ultra codes exist in FluidAudio 0.18.5's `Language` enum). The hint is passed on both paths: `AsrManager.transcribe(_:decoderState:language:)` for batch and `SlidingWindowAsrConfig.default.applying(language:)` for the sliding window. Why every language and not only Cyrillic and Greek: the filter exists because v3-family decoders emit wrong-script tokens, for example Cyrillic while transcribing Polish (FluidAudio issue #512); `.czech` and `.slovak` also apply letter filters (Ultra cs_cz WER 8.90 to 8.79 %); and `SlidingWindowAsrConfig.language` notes that streaming windows are more prone to wrong-script tokens ("Cyrillic while transcribing German"). The "byte-identical to no hint" result in FluidAudio's `TokenLanguageFilter` doc covers only es/it/pt/de FLEURS clips, not every Latin language. `.french` is the one exception: it also applies an English function-word blocklist (gap-multilingual-v1-scope section Q1) that could drop real English words in code-switched French; Halo has not measured it, so French gets no hint (open question 5). v2 ignores hints.
- **The row's "explicit language setting" (decision, 2026-12-02).** Synthesis section 10 row 5 lists "explicit language setting". This change meets it with the contract: every session carries a required `DictationLanguage` and there is no auto value, so nothing can dictate without an explicit language. The persisted user setting (default `en`) moves to `add-dictation`, because its capture path is the first code that reads one; storing it here would be speculative. Row 7 (`add-dictation`) does not list it today, so task 10.5 adds "persisted dictation language setting" to synthesis section 10 row 7, where the next proposal reads its scope. The bar's picker stays with `add-floating-bar` (synthesis section 4).
- Routing `ja` or `zh` to `SpeechTranscriber` costs nothing extra here, because the same backend is the English fallback; so it ships in this change. Asset installation and the five-locale reservation cap are deferred (proposal).
- `SpeechEngineID` has `ultra`, `parakeetV2`, `appleSpeech`. The mapping to FluidAudio is `.ultra -> AsrModelVersion.ultra`, `.parakeetV2 -> .v2`; no code path names `.v3` (tested in `RoutingTests`).

### D5. One session, batch or sliding window

`DictationSession` buffers samples. While the buffer holds at most `ASRConstants.maxModelSamples` (240,000 samples, 15.0 s, one encoder window), finishing runs one batch `AsrManager.transcribe` on the buffer with a fresh `TdtDecoderState.make(decoderLayers: await manager.decoderLayerCount)` passed `inout` (the FluidAudio README's older API is wrong here) and the D4 language hint. The session passes its `DictationLanguage` to the runner (`transcribe(_:language:)`, `makeSlidingSession(language:)`) and the live runner maps it with `SpeechRouting.languageHint(for:)`. When an append makes the buffer exceed 240,000 samples, the session starts a `SlidingWindowAsrManager` (`SlidingWindowAsrConfig.default.applying(language:)` with the D4 hint: 11 s chunks, 2 s left and right context), loads the already-loaded `AsrModels` into it (it shares them, gap-whole-stack-budget-min-hardware section 2.2), calls `startStreaming(source: .microphone)` (a label only), streams the whole buffer and then every later append as 16 kHz mono `AVAudioPCMBuffer`s, and drops its own buffer. Finishing a promoted session calls `finish()`; no batch pass follows (gap-long-hands-free-dictation-pipeline section 2.4: it is slower and not more accurate). `Transcript.mode` says which path ran.

Why 15 s and not 10 or 11 s: D3 states batch up to about 15 s, and FluidAudio's batch path is a single window exactly up to 240,000 samples; release latency is similar either way below 15 s (40 to 110 ms batch, 54 to 76 ms sliding at 30 s). Memory stays bounded: at most 15 s (960 KB) is buffered by Halo; the sliding window's own memory is constant in session length.

Apple sessions do not use this type (D8).

### D6. Prewarm and re-warm

- `prewarm(language:)` routes like `beginSession` (D4). For a Parakeet engine it submits a background job to the scheduler (D7) that runs the model's encoder once on zero input: inputs built from `encoder.modelDescription.inputDescriptionsByName`, `mel` a zero `MLMultiArray` of its declared shape and data type, `mel_length` set to the mel frame count (`shape[2]`), the way FluidAudio's own `declaringFullMelLength` builds a full-length input. The decoder and joint are not touched (the encoder-only dummy beat a full silent transcription, 64 vs 84 ms median, gap-runtime-process-topology section 6.1b). For Apple, prewarm does nothing (out-of-process model). `prewarm` is one-way and never fails the caller; a failure is logged once at `.error` with the error case only.
- **Residency window, 8 s.** A prewarm runs only if the engine's last Core ML use (any prewarm, warm-up or final) was at least 8 s ago; otherwise it is skipped as resident. The ANE released Ultra at 9.3 to 11.4 s idle (gap-whole-stack-budget-min-hardware section 2.3), so 8 s leaves margin; this also covers that report's "last use under 10 s is resident" rule.
- **Re-warm during a hold.** While a batch-mode session is open, each `appendAudio` checks the residency window and submits a prewarm when it has expired, so a 14 s hold that started with a prewarm gets one more at about 8 s and the final finds the model resident (gap-runtime-process-topology section 6.1b: re-warm while recording). After promotion to the sliding window no re-warm runs: its windows keep the ANE busy (gap-long-hands-free-dictation-pipeline section 9, last row).
- The clock is injected so tests can move time.

If the encoder-only call throws on the real model (FluidAudio's input names are not public API, K4), task 6.4 falls back to a 1 s silence batch transcription for prewarm and records the change here; it is not a runtime fallback.

### D7. ANE scheduler

`AneScheduler` (actor) is the one place Halo submits Core ML work for the Parakeet models.

- Two classes today: `.dictationFinal` (batch finals, a promoted session's `finish()`, load-time warm-up) and `.background` (prewarm, re-warm).
- At most one job runs at a time. Queued finals run before any queued background job, in arrival order.
- A background job is dropped, not queued, when any job is running or queued, or when the engine is inside its residency window (D6). So a prewarm never delays a final, and dictation waits for at most the one job already running (gap-runtime-process-topology section 6.3: "dictation waits for at most one in-flight meeting request").
- It records each engine's last-use time for D6.
- Not routed through it: chunk decodes that `SlidingWindowAsrManager` runs on its own task while a long session streams (they are dictation work for the session that is open; there is one session at a time), and Apple `SpeechTranscriber` (another process). `add-meeting-capture` adds the meeting classes (`meetingLive`, `meetingRepass`, below dictation) and must route its own windows through this actor (K7).

This is the minimum that meets "ANE scheduler with dictation priority" with the only clients that exist today; the meeting classes are not anticipated in code.

### D8. Apple `SpeechTranscriber` fallback

- `AppleSpeechBackend` creates, per session, `SpeechTranscriber(locale:preset: .transcription)` and a `SpeechAnalyzer` with it, starts it on an `AsyncStream<AnalyzerInput>` at `beginSession`, and converts each appended chunk to `SpeechAnalyzer.bestAvailableAudioFormat(compatibleWith:)` with `AVAudioConverter`, yielding buffers of at most 1 s (09: one large buffer silently lost text; 1 s buffers gave 0.58 % WER). Results are collected from `transcriber.results` (final results only). `finishSession` finishes the stream, calls `finalizeAndFinishThroughEndOfInput()` and joins the final texts. Streaming during capture keeps release time short instead of transcribing the whole buffer at release (Apple scales at about 15 ms per audio second, 09).
- No asset download and no reservation calls: the backend serves only locales in `installedLocales` (D4). If the opt-in real test shows that an installed locale still needs `AssetInventory.reserve(locale:)` before analysis, task 6.5 adds that call for the routed locale and records it here.
- TCC: on macOS 26.1 transcription ran with no Speech Recognition grant and no prompt (09 verification row 6). Whether that holds inside an XPC service and on macOS 27.x is checked by task 9.4 on macOS 26 only (open question 4).
- Which process reserves: `SpeechTranscriber` runs in `HaloSpeech.xpc`, which has its own bundle id (`io.github.camkeith.halo.speech`). Nothing in the research shows that a reservation made by the app (`AssetInventory.reserve(locale:)`, five locales per app) covers the service; the 09 test used a plain CLI binary. Task 9.4(b) logs `AssetInventory.reservedLocales` from the service once (locale identifiers only) so `add-permissions-onboarding` knows which process must reserve (open question 4, K5).
- The cold first call costs about 1.5 s (04 verification row 6). Keeping a warm analyzer is not done here: this is a fallback, its latency is recorded (task 9.4) but not held to the Ultra budget.

### D9. Logging privacy and signposts

- **FluidAudio's logger.** `AppLogger` mirrors every level to stderr in Debug builds of the package and writes debug lines that can contain transcript text (`SlidingWindowAsrManager` logs volatile text at `.debug`). `SpeechLibraryLogging.apply()` sets `AppLogger.minimumLevel = .warning` and `AppLogger.mirrorsToConsole = false`; `main.swift` calls it before anything touches FluidAudio. Its remaining lines go to the unified log as dynamic strings, which are private (redacted) by default. A unit test checks both values after `apply()`.
- **Halo's own lines** (`HaloLog.speech`, `.notice`, every interpolation `privacy: .public`, as in add-model-store D9): service start, engine state transitions with model id and reason, load time, session begin (engine, language), session end (engine, mode, `audioMs`, `decodeMs`), prewarm run or skipped, and the client's `endOfSpeechToText`. Never text, never a character count, never PCM.
- **Signposts** on `HaloLog.signposter` (subsystem `io.github.camkeith.halo`, category `latency`): `prewarm` (service, the encoder call), `finalPass` (service, `finishSession` received to text ready), `modelLoad` (service, D3), `endOfSpeechToText` (app, `finishSession` sent to reply decoded). Viewable in Instruments' os_signpost instrument; the `.notice` lines carry the same numbers for scripts.

### D10. Registry: Parakeet TDT v2 Core ML

Read from the Hub API on 2026-12-02 (`/api/models/FluidInference/parakeet-tdt-0.6b-v2-coreml`: `sha` `ee09c569f73759e6d44c9bd16766f477b2b36d39`, last modified 2025-09-25, `gated: false`, `cardData.license` `cc-by-4.0`; `/tree/<revision>?recursive=true`). For LFS files the SHA-256 is the LFS `oid` (a `HEAD` on the encoder weight returned `x-repo-commit` equal to the revision and `x-linked-etag` equal to its digest); the 9 non-LFS files were downloaded at the pinned commit and hashed, and each file's `git hash-object` matched the tree's blob id. The upstream model `nvidia/parakeet-tdt-0.6b-v2` is `cc-by-4.0`, not gated.

`ModelRegistry.parakeetV2` (`id: "parakeet-tdt-v2-coreml"`): repo `FluidInference/parakeet-tdt-0.6b-v2-coreml`, revision `ee09c569f73759e6d44c9bd16766f477b2b36d39`, license CC-BY-4.0, attribution "Parakeet TDT 0.6B v2 by NVIDIA (nvidia/parakeet-tdt-0.6b-v2), Core ML conversion by FluidInference. CC BY 4.0." The file set is what FluidAudio 0.18.5 `AsrModels.loadLocal(from:version: .v2)` reads (`ModelNames.ASR.requiredModels`: `Preprocessor`, `Encoder`, `Decoder`, `JointDecision` `.mlmodelc`, plus `parakeet_vocab.json`), every file inside those bundles. Not downloaded: `.gitattributes`, `README.md`, `config.json`, and the other bundles (`Melspectogram`, `Melspectrogram_v2`, `ParakeetDecoder`, `ParakeetEncoder`, `ParakeetEncoder_4bit_par`, `ParakeetEncoder_v2`, `RNNTJoint`). 21 files, 464,413,247 bytes:

| Path | Bytes | SHA-256 |
|---|---:|---|
| `Decoder.mlmodelc/analytics/coremldata.bin` | 243 | `46de1a6fe2e49d19a2125bc91acf020df7f2aea84ba821532aade8427a440b05` |
| `Decoder.mlmodelc/coremldata.bin` | 554 | `d200ca07694a347f6d02a3886a062ae839831e094e443222f2e48a14945966a8` |
| `Decoder.mlmodelc/metadata.json` | 3427 | `90a279b822496316458febc0ce761ab05954fadd9d66aa97bea077a35fc8f2b2` |
| `Decoder.mlmodelc/model.mil` | 13106 | `7b95a5a6b672c652000348a67b6d4d92bb8e176b978c6666fe73c28a4d7ec579` |
| `Decoder.mlmodelc/weights/weight.bin` | 14429952 | `27d26890221d82322c1092fd99d7b40578e435d5cf4b83c887c42603caf97aba` |
| `Encoder.mlmodelc/analytics/coremldata.bin` | 243 | `42e638870d73f26b332918a3496ce36793fbb413a81cbd3d16ba01328637a105` |
| `Encoder.mlmodelc/coremldata.bin` | 485 | `4def7aa848599ad0e17a8b9a982edcdbf33cf92e1f4b798de32e2ca0bc74b030` |
| `Encoder.mlmodelc/metadata.json` | 2926 | `58222fbc48c13c49d9715567803cd50cb9c23e4360462e0f8ffcea59a2c73c63` |
| `Encoder.mlmodelc/model.mil` | 959769 | `ed7b19156ca29fa7dfd6891deb9fda4b0e8893f68597c985d135736546a43808` |
| `Encoder.mlmodelc/weights/weight.bin` | 445187200 | `4adc7ad44f9d05e1bffeb2b06d3bb02861a5c7602dff63a6b494aed3bf8a6c3e` |
| `JointDecision.mlmodelc/analytics/coremldata.bin` | 243 | `f1183ba213bb94a918c8d2cad19ab045320618f97f6ca662245b3936d7b090f7` |
| `JointDecision.mlmodelc/coremldata.bin` | 534 | `e2c6752f1c8cf2d3f6f26ec93195c9bfa759ad59edf9f806696a138154f96f11` |
| `JointDecision.mlmodelc/metadata.json` | 2936 | `ba8d309417b9acd4a175fdb15687de6a941db2f5b06666a60e7cf3cc8e2d3c3c` |
| `JointDecision.mlmodelc/model.mil` | 9722 | `93bf82042235127cb81ab537dcae47a1c2e7e242ce4ffdaf772981b45eedc4f0` |
| `JointDecision.mlmodelc/weights/weight.bin` | 3453388 | `ca22a65903a05e64137677da608077578a8606090a598abf4875fa6199aaa19d` |
| `Preprocessor.mlmodelc/analytics/coremldata.bin` | 243 | `03ab3c1327a054c54c07a40325db967ec574f2c91dcc8192bfa44aa561bcf2d8` |
| `Preprocessor.mlmodelc/coremldata.bin` | 494 | `d88ea1fc349459c9e100d6a96688c5b29a1f0d865f544be103001724b986b6d6` |
| `Preprocessor.mlmodelc/metadata.json` | 2974 | `fb16c581ff5e1b962e7cb2181ed892cd32f9f84c12b6e80ff3e089f28e35bcbb` |
| `Preprocessor.mlmodelc/model.mil` | 27166 | `3e06d16fd061294c8a75be68c43a3b1ed1f593d4a9c35249e9cdbccadc59721e` |
| `Preprocessor.mlmodelc/weights/weight.bin` | 298880 | `a5f7df6c7f47147ae9486fe18cc7792f9a44d093ec3c6a11e91ef2dc363c48dc` |
| `parakeet_vocab.json` | 18762 | `57019fe3c745772ca83a1b048a4bb951cd51329504ea33d4d83316b96e279a97` |

- `ModelRegistry.all` becomes `[parakeetUltra, s1MiniQ4KM, parakeetV2]` (so `ResourceCoordinator` tracks it and `RegistryPinTests` re-checks it); `onboarding` stays `[parakeetUltra, s1MiniQ4KM]`. Synthesis row 4 names only Ultra and s1-mini for onboarding, and the lead's notes say v2 joins it only if the synthesis says so; whether onboarding later downloads v2 in the background is open question 2. The registry then holds 42 unique digests.
- `RegistryPinTests` (opt-in) now also hashes v2's 9 non-LFS files (about 1.04 MB more).
- Ultra pin re-checked today: `FluidInference/parakeet-ultra-coreml` head is still `95eaa59a39d4394f047a4dc5cce480388a60d1b6`, not gated.
- 2026-12-02 (task 2.5): `ModelRegistry.parakeetV2` added from the table above; the registry holds 42 unique digests; `HALO_NETWORK_TESTS=1 swift test --package-path Packages/HaloModels --filter RegistryPinTests` passed all 42 cases (Ultra 18, s1-mini 3, v2 21) against the Hub. `ResourceCoordinatorTests` now derives its expected readiness from `ModelRegistry.all`.

### D11. App wiring and Debug triggers

- After `refresh()` (and after any Debug install), `AppDelegate` calls `SpeechServiceClient.embedded().prepare()` and logs the returned status on `HaloLog.speech` (engine ids and state names). A test host skips it, like the coordinator (add-model-store D3): the client is created after the test-host guard, so a test host never sends a speech-interface message and the service loads nothing (D3).
- `#if DEBUG`, arguments read from `ProcessInfo.processInfo.arguments` only (never `UserDefaults`, add-model-store D11):
  - `-HaloInstallModel <id>`: after `refresh()`, install that one `ModelRegistry.all` id with `ResourceCoordinator.install(_:)` and await it. Used to install v2 for acceptance (464 MB). An unknown id logs an error and does nothing.
  - `-HaloTranscribeFile <path>` with optional `-HaloTranscribeLanguage <code>` (default `en`) and `-HaloTranscribeRepeat <n>` (default 1): if the language's `DictationLanguage.isUltraLanguage` (from `HaloCore`; the app must not import `HaloSpeechEngine`, which links FluidAudio) is true, poll `prepare` each second while any Parakeet engine in the status (Ultra or v2) is `.loading`, at most 180 s, then run anyway (so a missing or failed model goes straight to the fallback, and an `en` run with Ultra moved aside waits for v2 instead of racing it to Apple); for `ja` and `zh` there is nothing to wait for. Read the WAV with `AVAudioFile` (it must be 16 kHz mono; otherwise log an error and stop), then `n` times: wait 12 s, `prewarm`, `beginSession`, append 100 ms chunks at real-time pace (sleep 100 ms between chunks), `finishSession`. The 12 s wait comes before every repetition, the first included: it is longer than the ANE's 9 to 11 s release and the 8 s residency window, so every repetition, including the one right after the load-time warm-up, starts cold like a real dictation after a pause and logs `prewarm run`. Write the last transcript's text to `<path>.txt` (never to the log). Timing comes from the client's `endOfSpeechToText` lines.
  - The code lives in `App/SpeechDebugTrigger.swift`, entirely inside `#if DEBUG`; task 8.3 checks that Release contains none of the argument strings.
- 2026-12-02 (task 7.3): the wait also ends as soon as any Parakeet engine is `.ready`. `prepare` retries a model in `.notInstalled` or `.failed` and reports it `.loading` again (D3), so with v2 not installed every poll saw v2 `.loading` and the first run waited the full 180 s although Ultra was ready. With both Parakeet models missing or failed the trigger still waits up to 180 s before falling back (Debug only). The app's status line lists only the engines the service reports (Parakeet ones; Apple appears as its languages). A Debug end-to-end run on this Mac (plain Debug build, Ultra installed, v2 not) wrote the correct text for a 2.75 s `say` clip; not a 9.3 measurement.
- `ResourceCoordinator` is not changed: footprints and budgets arrive with `add-llm-service` (add-model-store D2).

### D12. Tests: offline by default, real models only on request

| Suite (Swift Testing) | Package | Runs in | Covers |
|---|---|---|---|
| `SpeechContractTests` | HaloCore | `make test-core`, `make test` | JSON round trip of every contract type; `DictationLanguage.allCases.count == 27`, no `auto`; PCM round trip; a 6-byte chunk throws `invalidAudio` |
| `SpeechServiceClientTests` | HaloCore | same | against an anonymous listener served through `ServiceListenerDelegate(responder:makeInterface:)` with a test responder: typed decoding of each reply; 200 appended chunks arrive in order; `SpeechServiceError` replies surface as thrown errors; a dead connection fails once with `connectionFailed`; the connection's `interruptionHandler` is set, and calling the client's `connectionInterrupted()` makes the responder receive `prepare` |
| `RegistryTests` (updated) | HaloCore | same | v2 has 21 files and 464,413,247 bytes; `all` ids in order; `onboarding` unchanged |
| `RoutingTests` | HaloSpeechEngine | `make test` | the D4 table, including `nl` with no Apple fallback, `ja`/`zh` never to Parakeet, English order Ultra, v2, Apple; `languageHint` is non-nil with the same raw value for exactly the 24 Ultra languages other than `fr`, nil for `fr`, `ja`, `zh`; engine-to-`AsrModelVersion` mapping never `.v3`; `ParakeetBackend.configuration().computeUnits == .cpuAndNeuralEngine` |
| `AneSchedulerTests` | HaloSpeechEngine | `make test` | one job at a time; queued finals before queued background; background dropped when busy; residency window with an injected clock; a `.dictationFinal` job sees `Task.currentPriority >= .userInitiated` and a background job sees `.utility` |
| `DictationSessionTests` | HaloSpeechEngine | `make test` | fake runner: 240,000 samples run one batch with exactly those samples; 240,001 promote, the sliding fake receives every sample in order and batch is never called; the batch call and the sliding session both receive the session's language; empty audio returns empty text with no runner call; cancel stops a sliding session; the `rewarm` closure is called on each append before promotion and never after (the timed re-warm is in `SpeechEngineTests`) |
| `SpeechEngineTests` | HaloSpeechEngine | `make test` | temporary store root, injected test specs (a few small files each) with the real `ModelVerifier`, and fake loader: missing directory gives `.notInstalled` and no load; the same model installed afterwards and a second `prepare` give one load and `.ready`; a flipped byte gives `.failed` and no load; an unlisted `CtcHead.mlmodelc` gives `.failed` and no load; a good install loads from exactly `installDirectory(for:root:)`; while the Ultra loader is blocked an `en` session is served by the Apple fake; v2 serves `en` when Ultra failed; `prepare` twice loads once; the transaction hook fires once after the first ready model; re-warm during a batch session follows the 8 s window with the manual clock and stops after promotion |
| `SpeechServiceResponderTests` | HaloSpeechEngine | `make test` | real `NSXPCConnection` (anonymous listener) with `SpeechServiceClient` and fake backends: `ping` works on the speech interface and starts no load; begin, 200 appends, finish returns a fake transcript that encodes the sample count and an order checksum, with `engine`, `language`, `mode`, `audioMilliseconds` and `decodeMilliseconds` as the scenario lists; the batch call made for the finish saw `Task.currentPriority >= .userInitiated`; unknown session gives `sessionNotFound`; an odd-length chunk gives `invalidAudio`; a second `beginSession` cancels the first; an Apple-routed session finished with no audio returns empty text without the fake Apple session's `finish()` |
| `SpeechLibraryLoggingTests` | HaloSpeechEngine | `make test` | after `apply()`: `AppLogger.minimumLevel == .warning`, `mirrorsToConsole == false` |
| `RealModelTests` | HaloSpeechEngine | **opt-in** `HALO_MODEL_TESTS=1` | reads the installed store (never writes, never downloads; after the suite it re-runs `ModelVerifier.verify` on the Ultra install, which would catch a rewritten file that a directory modification date would miss); synthesizes speech with `/usr/bin/say -o <tmp>/x.wav --file-format=WAVE --data-format=LEF32@16000 "<text>"` into a temporary directory it deletes; Ultra batch (about 6 s) text contains "quick brown fox"; Ultra session over 15 s (the sentence three times) reports `.slidingWindow` and contains "quick brown fox"; v2 the same if installed (skipped with a message otherwise); Apple `en-US` the same if installed; an engine that is not installed fails Ultra's test with "install with -HaloInstallOnboardingModels YES" |

Every suite above whose fakes can block (`AneSchedulerTests`, `SpeechEngineTests`, `SpeechServiceResponderTests`, `SpeechServiceClientTests`) carries `.timeLimit(.minutes(1))`, like the existing HaloCore XPC suites, so a deadlock fails CI instead of hanging it.

Opt-in: `@Suite(.enabled(if: ProcessInfo.processInfo.environment["HALO_MODEL_TESTS"] == "1"))`. `HaloSpeechEngineTests` builds only through Xcode, so it runs as `TEST_RUNNER_HALO_MODEL_TESTS=1 make test` (xcodebuild passes `TEST_RUNNER_`-prefixed variables to the test process without the prefix). The first run compiles Ultra for the `xctest` process name (its own Core ML cache, 11 to 59 s). Never in CI: `.github/workflows/` must not name the variable. No audio file is committed.

- 2026-12-02 (task 6.2): `TEST_RUNNER_HALO_MODEL_TESTS=1 make test` on the dev Mac (M4 Max, macOS 26.1, Debug build, no compile running, load average 4.7): `ultraBatch`, `ultraSlidingWindow`, `ultraPrewarm` (encoder-only prewarm, D6 unchanged) and `appleEnglish` (`en-US` installed, no `AssetInventory.reserve` needed, D8 unchanged) passed; `v2Batch` skipped ("Parakeet v2 is not installed"). First load of Ultra in the `xctest` process (verify plus `loadLocal` plus `AsrManager.loadModels`, the test's own print): 11.3 s; suite 17.9 s. Ultra re-verified unchanged after each Ultra test.

### D13. Latency measurement on the dev Mac

Method (task 9.3): a quiet machine (no `swift-frontend`, `xcodebuild` or MLX compile running; record load average), on AC; an optimized build of the Debug configuration, `make build BUILD_SETTINGS='SWIFT_OPTIMIZATION_LEVEL=-O'`. Why optimized: in a plain Debug build Xcode compiles FluidAudio at `-Onone`, including its Swift TDT greedy-decode loop that runs per token between Core ML calls, while every number behind the budget came from `swift build -c release` (09 "Reproduce"; gap-long-hands-free-dictation-pipeline section 12), so a plain Debug number is not comparable. The Debug configuration keeps `#if DEBUG`, so the trigger is present while Release still excludes it; this build is never shipped. `BUILD_SETTINGS` is a new Makefile variable (empty by default) appended to `XCODEBUILD_FLAGS`; task 8.4 adds it and checks in the build log that FluidAudio compiled with `-O`. If that check fails, the number is recorded labelled "Debug, -Onone, upper bound, not comparable" and a miss is not treated as a budget failure; a 6.4 s `say` utterance; `-HaloTranscribeRepeat 20` (12 s apart, so every repetition follows an ANE release and exercises the key-down prewarm); read the 20 `endOfSpeechToText ms=` values from `log show`; report p50 and p95 (nearest rank) with the build configuration and optimization level, chip, RAM, macOS build, power state and load (synthesis section 7). The trigger waits 12 s before every repetition, the first included (D11), so all 20 start cold and 20 `prewarm run` lines are expected. Pass: p50 at most 65 ms and p95 at most 160 ms. If the budget is missed, record the numbers and stop for the lead rather than tune blindly. Also record the first-launch Ultra load time under the `HaloSpeech` bundle id (expected 11 to 59 s once, then about 0.2 s).

Measured results are recorded here, dated, by tasks 9.3 and 9.4.

## Dependency pins

Checked against upstream on 2026-12-02 (GitHub API, HF API).

| Dependency | Pin | License | Source and evidence |
|---|---|---|---|
| `FluidInference/FluidAudio` | unchanged: `exact: "0.18.5"`, `traits: []` in `Packages/HaloML/Package.swift`; tag commit `84f3724aa6fd7b53cb90360270acdf0276665fb4`, released 2026-11-29 | Apache-2.0 (GitHub license API) | https://github.com/FluidInference/FluidAudio ; the releases API lists 0.18.5 as the newest release (0.18.4 2026-11-19, 0.18.3 2026-11-07) and the tags API has nothing newer, so there is nothing to move to. 0.18.5 already resolves and builds in `Halo.xcodeproj` on Xcode 26.0.1 (Swift 6.2 reads `Package@swift-6.2.swift`, whose traits `TTS`, `Diarizer`, `NemoTextProcessing` stay off; ASR is not trait-gated). Ultra support: `AsrModelVersion.ultra` in `AsrModels.swift` |
| Apple `Speech` (`SpeechAnalyzer`, `SpeechTranscriber`, `AssetInventory`), `CoreML`, `AVFoundation` | system frameworks, macOS 26.0 SDK | Apple | `SpeechTranscriber.installedLocales`, `SpeechAnalyzer.bestAvailableAudioFormat(compatibleWith:)`, `finalizeAndFinishThroughEndOfInput()` present in the MacOSX26.0 SDK's `Speech.swiftinterface` |
| `HaloCore` from `HaloML` | `.package(path: "../HaloCore")` (local) | n/a | new edge; lint guard 2 restricts only `HaloCore`'s own manifest |

No new remote package; `Package.resolved` does not change (task 1.3 checks). Model pins: D10 (v2) and add-model-store D4 (Ultra, unchanged).

- 2026-12-02 (tasks 1.2 to 1.4): upstream re-checked; v0.18.5 is still the newest FluidAudio release (tag commit `84f3724aa6fd7b53cb90360270acdf0276665fb4`), so the FluidAudio pin is unchanged at 0.18.5; the Ultra and v2 Hub heads are still `95eaa59a39d4394f047a4dc5cce480388a60d1b6` and `ee09c569f73759e6d44c9bd16766f477b2b36d39`, both ungated; after wiring `HaloML` to `HaloCore` and adding `HaloSpeechEngineTests`, `make generate` left `Package.resolved` unchanged.

## Risks / Trade-offs

| # | Risk | Mitigation |
|---|---|---|
| K1 | First Core ML compile of Ultra under `io.github.camkeith.halo.speech` takes 11 to 59 s; any OS update or storage purge repeats it | load at service launch off the engine actor; route to Apple `SpeechTranscriber` while `.loading` (D3, D4); keep resident (D3 step 6); the bundle id is permanent (CLAUDE.md section 3); warm-child compile and cache watching are deferred (open question 3) |
| K2 | Storage-pressure purges evict the Core ML cache; the dev Mac has 86 GB free (91 % used) today | above the 25 GB threshold of gap-runtime-process-topology section 5.5 item 7; measurement task records free space |
| K3 | FluidAudio API churn (weekly releases, outdated README, synthesis R6) | exact pin; all FluidAudio calls sit behind `ParakeetRunner` and `SlidingSession` in two files; `RealModelTests` catch behavior changes on upgrade |
| K4 | The encoder-only prewarm builds Core ML inputs by name (`mel`, `mel_length`), which FluidAudio does not promise | a failed prewarm is logged and harmless (dictation still works, about 30 ms slower after idle); task 6.4 proves it on the real model and records a fallback if needed (D6) |
| K5 | `SpeechTranscriber` inside an XPC service and on macOS 27.x is unverified (TCC, asset access, and whether an asset reservation made by the app covers the service's own bundle id) | macOS 26 checked by task 9.4, which also logs the service's `AssetInventory.reservedLocales` (D8); macOS 27 and the reserving process are open question 4 (canary or `upgrade-toolchain-xcode-27`; `add-permissions-onboarding`) |
| K6 | The ordering design relies on NSXPC delivering one connection's messages in order | `SpeechServiceResponderTests` sends 200 chunks over a real connection; bookkeeping is synchronous in the callbacks (D2) |
| K7 | Sliding-window chunk decodes bypass `AneScheduler` | one dictation session at a time today; `add-meeting-capture` must route meeting windows through the scheduler and decide how dictation preempts them |
| K8 | FluidAudio Debug builds log transcript text to stderr | `SpeechLibraryLogging.apply()` before first use, unit-tested (D9) |
| K9 | Measurements on a loaded machine are not comparable (synthesis caveat, R21) | D13 requires a quiet machine and records load average |
| K10 | v2 is not downloaded by default, so the English fallback after an Ultra failure is usually Apple, not v2 | Apple `en-US` is installed by default and measured at 1.76 % WER (09); v2 for users is open question 2 |
| K11 | Moving the Ultra directory aside for acceptance (task 9.4) could cost one recompile when it returns | `mv` keeps the inode and path, so a cache hit is expected; the task records the next load time |
| K12 | `BUILD_SETTINGS='SWIFT_OPTIMIZATION_LEVEL=-O'` might not reach the FluidAudio package target, or the optimized Debug build might differ from Release in a way that matters | task 8.4 greps the build log for FluidAudio's compile with `-O`; D13 labels the result with its configuration; a Release-configuration measurement needs the trigger, which Release excludes by requirement |

- 2026-12-02 (task 1.1): `df -g ~` shows 88 GB available on the dev Mac, above the 25 GB threshold (K2).

## Migration Plan

No data exists. The service gains state only in memory. Rollback: revert the change; the store is untouched (the service only reads it), and v2, if installed by the Debug trigger, can be deleted from `~/Library/Application Support/io.github.camkeith.halo/Models/FluidInference/`.

## Open Questions

None blocks this change; each has an adopted default.

1. (Decided, D3) Services re-verify before loading and compute their own paths.
2. Should onboarding download v2 in the background after the onboarding set, so the English fallback after an Ultra failure is v2 rather than Apple? Default: no; `add-permissions-onboarding` decides with its download UI.
3. Who owns the warm-child compile, Core ML cache watching, OS-build re-warm and the low-disk warning (gap-runtime-process-topology section 5.5 items 3, 4, 7)? The synthesis lists them under R4 but names no change. Proposed default: `add-permissions-onboarding` takes the low-disk warning (it owns Diagnostics) and a small follow-up after `add-dictation` takes the warm child and cache watch, once real dictation shows how often recompiles happen.
4. Does `SpeechTranscriber` need a TCC grant or behave differently on macOS 27.x, and does an asset reservation made by the app cover `HaloSpeech.xpc`? Default: assume no grant (macOS 26.1 measured); check when the dev Mac upgrades (`upgrade-toolchain-xcode-27`); task 9.4(b) records the service's `reservedLocales` so `add-permissions-onboarding` decides which process reserves.
5. Should French pass FluidAudio's language hint, which adds an English function-word blocklist? Default: no hint for French only (every other Ultra language passes its hint, D4); revisit with a code-switching measurement in `add-dictation-cleanup` or `add-personalization`.
6. Is 8 s the right residency window on base chips? Default: 8 s from the M4 Max release time; re-measure on an M1 (synthesis R5).

## Review decisions

Plan review, 2026-12-02. Every finding was checked against the code, the vendored FluidAudio 0.18.5 source and the research before it was applied. None was rejected.

| Finding | Outcome |
|---|---|
| Client never re-prepares after an interruption | Applied: D2 "Interruption", spec requirement "Client recovery after an interruption", task 2.4 (handler plus test through the internal `connectionInterrupted()` hook, since an in-process anonymous listener cannot produce a real interruption). |
| "Explicit language setting" moved to a change whose row does not list it | Applied: D4 decision, task 10.5 edits synthesis section 10 row 7, workflow follow-up. |
| Debug trigger pointed at `SpeechRouting` | Applied: D11 and task 7.3 use `DictationLanguage.isUltraLanguage`, plus a grep verify. |
| `run(kind:interface:responder:)` cannot build the ping responder | Applied: `run(kind:interface:makeResponder:)` (D1, tasks 2.3, 4.5, 5.1). |
| Language-hint rationale misread FluidAudio; sliding window got no hint | Applied, confirmed in `Documentation/ASR/TokenLanguageFilter.md` and `SlidingWindowAsrConfig.language`: hint for 24 languages (all but `fr`) on both paths (D4, D5, tasks 3.1, 3.2, 3.4, 4.2, spec scenario), open question 5 narrowed to French. |
| `make test` loads Ultra through the test host | Applied, confirmed (`ServicePingCheck` runs before the test-host guard in `AppDelegate`): loads start on the first speech request, never at launch or on ping (D3, spec "Resident models", tasks 4.4, 4.5, 5.1, 7.1). The alternative (skip the launch ping in a test host) was not taken because it changes scaffold behaviour. |
| Latency measured in Debug (two findings) | Applied as one fix: an optimized Debug-configuration build through a new `BUILD_SETTINGS` Makefile pass-through (D13, K12, task 8.4, build-system requirement). An opt-in Release test was not chosen because Release test builds lack testability and the Release app excludes the trigger by requirement. |
| "prewarm run at least 20" fails (two findings) | Applied as one fix: the trigger waits 12 s before every repetition, the first included (D11, D13, tasks 7.3, 9.3), so 20 cold runs are expected. |
| `ModelRegistry` ambiguous in `HaloSpeechEngine` | Applied, confirmed (`Sources/FluidAudio/ModelRegistry.swift:6`): write `HaloCore.ModelRegistry` (D1, tasks 4.2, 4.4, 6.1). |
| Test target lacks the FluidAudio product | Applied (D1, task 1.3). |
| `loadLocal` opens an unverified `CtcHead.mlmodelc` | Applied, confirmed (`AsrModels.swift` lines 417 to 420): fail before loading when it exists unlisted (D3 step 2, spec scenario, tasks 4.2, 4.4). |
| Apple reservations may belong to the app | Applied: D8, K5, open question 4, tasks 4.3 and 9.4(b) log the service's `reservedLocales`. |
| Sendable detail in `ServiceListenerDelegate` | Applied: store a `@Sendable () -> NSXPCInterface` factory (D1, task 2.3). |
| Synchronous compile blocks a pool thread | Applied, confirmed (`loadLocal` is `throws`, not `async`): dedicated `DispatchQueue` plus continuation (D3 step 3, task 4.2). |
| No injectable specs | Applied: `specs: [SpeechEngineID: ModelSpec]` with few-byte fake installs (D1, tasks 4.4, 4.5). |
| Apple backend seam and loader never declared; 3.1 does not compile fakes | Applied: `SpeechRecognizerBackend` and `ParakeetLoader` in task 3.1, whose verify now runs `make test`. |
| Dictation priority untested | Applied: fakes record `Task.currentPriority`; asserted in `AneSchedulerTests` and `SpeechServiceResponderTests`. |
| Re-warm during a hold untested end to end | Applied: timed case in `SpeechEngineTests` (task 4.4, D12). |
| 9.4(a) startup race | Applied: the trigger waits while any Parakeet engine is loading (D11, task 7.3), and 9.4(a) checks v2 `ready` first. |
| No check for the signposts | Applied: greps in tasks 2.4, 4.4, 4.5 and a `log show --signpost` count in 9.3. |
| Empty audio in an Apple session | Applied (D2, task 4.5, spec scenario wording). |
| "Model installed after launch" has no unit test | Applied (task 4.4). |
| Round trip does not assert `Transcript` fields | Applied (task 4.5). |
| 6.1 no-write check cannot see a modified file | Applied: re-run `ModelVerifier.verify` after the suite (task 6.1, D12). |
| Suites with blocking fakes have no time limit | Applied: `.timeLimit(.minutes(1))` (D12, tasks 2.4, 3.3, 4.4, 4.5). |
| Two verify greps easy to get past | Applied: broader `.info`/`.debug` grep (task 4.4); `SpeechServiceClientTests` serves through `ServiceListenerDelegate(responder:makeInterface:)` (task 2.4). |
