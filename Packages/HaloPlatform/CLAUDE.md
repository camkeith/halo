# HaloPlatform

macOS integration for `Halo.app`: the permission regimes, control scope detection, System Settings deep links and requests, the health report, microphone capture and the microphone check (`add-permissions-onboarding` design.md D3 to D6, D10, D11), and the capture hub, the app's one shared microphone input (`openspec/changes/add-capture-hub/design.md` D1 to D15). The package also owns the hotkey listener, dictation session and text insertion. The repository guide is the root [CLAUDE.md](../../CLAUDE.md); decisions come from [docs/research/00-synthesis.md](../../docs/research/00-synthesis.md) and `openspec/changes/add-permissions-onboarding/design.md`.

## Manifest

- `Package.swift`: swift-tools 6.2, platform macOS 26.0, product `HaloPlatform`, targets `HaloPlatform` and `HaloPlatformTests`, plus the `insbench` executable target. Warnings are errors in all three targets.
- Dependencies are local `HaloCore` and KeyboardShortcuts 3.1.0.

`DictationSettings.speechPin` (`dictation.speechPin`) is nil for Automatic or a `SpeechEngineID`. `showHaloIn` (`dictation.showHaloIn`) is `automatic`, `notch` or `floatingBar`. `showLatency` (`dictation.showLatency`) and `showLastDictation` (`dictation.showLastDictation`) default on. `resetDictation()` restores the dictation defaults, including those three, and leaves the login item registration alone (`add-app-settings`, `add-notch-island`). `DictationController.cancelFromMenu()` feeds the same Escape path the dial's Cancel dictation uses.

### Cleanup (`add-dictation-cleanup`)

`Sources/HaloPlatform/Cleanup/` holds the app side of dictation cleanup (design.md D5, D8 to D11). `CleanupSettings` (`@MainActor @Observable` over `UserDefaults`) stores `cleanup.enabled` (default on), `cleanup.style` (`CleanupStyle`, default `standard`), `cleanup.lists` (default on), `cleanup.matchContext` (default on), and the rules-only list as `cleanup.rulesOnlyAdded` and `cleanup.rulesOnlyRemoved` against `CleanupRouting.defaultRulesOnlyBundleIDs`, so a later default reaches users who changed the list, except for apps they removed. `effectiveRulesOnly` is the default list plus additions minus removals; `remove(_:)` is a no-op for a terminal, which is never stored as removed; `restoreDefaultRulesOnly()` and `resetCleanup()` (Reset Settings). `DictationCleaner` is the model host seam (`live(_:)` over `SpeechServiceClient.cleanup`, `.passThrough` answers `modelNotReady`). `DictationCleanup.run(text:language:bundleID:context:settings:cleaner:lowPower:clock:)` decides the route (`CleanupRouting`), builds the control line (style, lists, `[Context: email]` for `CleanupRouting.emailBundleIDs`), runs `CleanupPipeline.run` with the model call raced unstructured against the deadline plus 50 ms on the injected `InsertionClock` (a late reply gives `deadline`, a thrown call `serviceUnavailable`), then `CasingPass` (skipped for rules-only apps and when cleanup is off), inside a `cleanup` signpost interval. It returns `CleanedTranscript` (raw `transcript`, cleaned `text`, `route`, `reason`, `trip`, `modelID` set to `ModelRegistry.s1MiniQ4KM.id` only when the model's text was used, `milliseconds`), whose `historyFields` gives history's cleaned text, model ("rules" on the rules route) and milliseconds.

The caret context read: `AccessibilityClient.caretContext(token:)` reads, on the AX queue with a 100 ms per-element messaging timeout, `kAXSelectedTextRangeAttribute`, `kAXNumberOfCharactersAttribute`, then `kAXStringForRangeParameterizedAttribute` for each range from the pure `CaretContext.ranges(selection:length:)` (`Cleanup/CaretContextRanges.swift`): at most 16 UTF-16 units before the caret and 8 after it, nil for a non-empty selection or an invalid range; `CaretContext.beforeText(_:)` and `afterText(_:)` move an edge that splits a surrogate pair inward by one unit. Nil on any error. `DictationController` starts it at key-down after the target read, once per session, only when cleanup and Match the text around the cursor are on, typing is allowed, the field is not secure and the target is neither a terminal nor a rules-only app; it uses the context only when its element token equals the element the text is inserted into. The characters live in the session's memory only: never logged, stored or sent over XPC.

`DictationController.Dependencies` gains `cleaner`, `cleanupSettings` and `lowPower`; the existing `clock` times the cleanup deadline. `deliver` reads the insertion target, cleans, then keeps and inserts the cleaned text; a cancelled or held session is cleaned too, and `cancelKeepingTranscript` cleans before it keeps. A filler-only dictation whose cleaned text is empty inserts nothing and settles `failed(nothingHeard)`. `LastTranscript.text` is the cleaned text and `LastTranscript.rawText` the words as spoken (it defaults to `text`); `pasteLast(asSpoken:)` and `copyLast(asSpoken:)` use `rawText` when `asSpoken` is true (the status menu's Option alternates). The settled `DictationSignal` carries `cleanupModel`, the model id whose output was inserted (nil for rules or none), for the onboarding hallmark. The `dictation done` line ends with `cleanup=<route|none> cleanupReason=<code|none> cleanupTrip=<code|none> cleanupMs=<n|none>`, codes and numbers only. History's Retry and launch recovery (the App's `DictationRetryCleanup`) call `DictationCleanup.run` on the new words with no caret context, for the dictation's app, and store `historyFields` beside the raw text (D11). `AppClass.terminalBundleIDs` is `HaloCore`'s `CleanupRouting.terminalBundleIDs`, so the terminal class and the rules-only route use one list.

## Public types that exist today

| Type | File | Role |
|---|---|---|
| `PermissionRegime` | `Sources/HaloPlatform/PermissionRegime.swift` | `.accessibility` (26.x), `.deviceControl` (27.0 to 27.2), `.protectionOverride` (27.3 and later, and any major above 27); `init(osVersion:)`, `current`, `typingListName` (the list as macOS names it), `logCode` (D4) |
| `ControlScope` | `Sources/HaloPlatform/ControlPermission.swift` | `notGranted`, `chosenAppsOnly` (27.3 Choose Apps), `full` (D6) |
| `ControlPermission` | `Sources/HaloPlatform/ControlPermission.swift` | `targetKey` and `allApplications` (the 27.3 constants through `dlsym`, nil before 27.3), pure `scope(trusted:allAppsTrusted:)`, `liveScope()`, `allAppsTrusted()` (shared with `PermissionProbes.live`) |
| `SystemSettingsPane` | `Sources/HaloPlatform/SystemSettingsPane.swift` | `microphone`, `typing`, `inputMonitoring`, `keyboard`, `sound`: the deep link `url`, the Privacy & Security `root` fallback, `guideLines(regime:appName:)` (the D13 written path ending with "If Settings shows another page, close any open sheet."; empty for Sound), `allAppsGuideLines(appName:)`, `open()` (main actor) |
| `PermissionRequests` | `Sources/HaloPlatform/SystemSettingsPane.swift` | `@MainActor`: `microphone()` (`AVCaptureDevice.requestAccess`), `promptTyping()` (`AXIsProcessTrustedWithOptions` with prompt), `requestPostEvent()`, `requestListen()`; called only from the app's injected effects, never from a test |
| `Relaunch` | `Sources/HaloPlatform/SystemSettingsPane.swift` | `quitAndReopen()`: opens a new instance with `NSWorkspace.openApplication` (`createsNewApplicationInstance`) and terminates only after it launched (D5, K16) |
| `PermissionProbes` | `Sources/HaloPlatform/PermissionProbes.swift` | `Sendable` struct of `@MainActor` closures: microphone, input device, AX trusted, all-apps trusted, IOHID listen access, listen preflight, post preflight (launch-cached), Fn usage, secure input, pasteboard behavior; `.live`, and fakes in tests (D11) |
| `MicrophoneAccess`, `GlobeKeyAction`, `PasteboardAccess`, `SignatureKind` | `Sources/HaloPlatform/HealthReport.swift` | the health values: `granted`, `notDetermined`, `denied`, `restricted`; the Globe key action from `AppleFnUsageType` (absent is `systemDefault`); `NSPasteboard.AccessBehavior`; `certificate` or `adHoc` |
| `SystemFacts` | `Sources/HaloPlatform/HealthReport.swift` | OS version, regime and signature kind, `read()` once per process (`SecCodeCopySigningInformation`) |
| `HealthReport` | `Sources/HaloPlatform/HealthReport.swift` | `Sendable`, `Equatable`, `Codable`; `check(_:facts:)` (main actor) runs the probes once; `hotkeyReady(regime:scope:inputMonitoring:)` (the D5 rule); `logLine` (codes only: `health regime= mic= typing= hotkey= globe= secureInput= clipboard= signature=`) |
| `InputDevice` | `Sources/HaloPlatform/InputDevice.swift` | the default input's name and `isBluetooth` from CoreAudio; `current()` (nil without a device), `isBluetooth(transportType:)` (D10) |
| `MicrophoneCapturing` | `Sources/HaloPlatform/MicrophoneCapture.swift` | `@MainActor` protocol every capture conforms to (`CaptureClient`, the legacy `MicrophoneCapture`, test fakes): level, `meterReading`, gate hook, `events`, `firstBufferHostTime`, `select(deviceUID:)`, `prepare()`, `start()`, `stop()`, `pauseInput()`, `beginRecording()`, `endRecording()`, and `finishRecording(through:)`, which ends the stream once it holds the audio up to a host time and nothing after it (add-capture-hub D7) |
| `MicrophoneCapture`, `MicrophoneCaptureError`, `MicrophoneCaptureEvent` | `Sources/HaloPlatform/MicrophoneCapture.swift` | **Legacy paired baseline only** (add-capture-hub D11): the app uses it solely under the Debug `-HaloLegacyCapture YES` switch and `insbench capture --paired`; a follow-up removes it once the device paired run passes. Its `finishRecording(through:)` keeps the old 100 ms tail. `final class ... Sendable` with one `Mutex` state: `start()` (throws `noInputDevice`), `stop()`, the smoothed `level` in dBFS, `meterReading` (`CaptureMeterReading`: dual-band, gate edge, digital silence), `beginRecording()` (100 ms chunks of 16 kHz mono Float32, `chunkSize` 1,600) and `endRecording()`, `events` (`deviceChanged`, `noInputDevice`); pure helpers `validate(sampleRate:channelCount:)`, `rms`, `dBFS(rms:)`, `smooth`, `speechFormat`, `makeConverter(from:)`, `convert`, `flush` (D10) |
| `CaptureMeter`, `CaptureMeterReading`, `HotkeyFocusSnapshot`, `InsertionTiming`, `ProcessingEstimate`, `CaptureHideState`, `CaptureDotKind`, `WarmingFraction`, `MeterLinkWake`, `MeterSinkReceiver`, `AXReader`, `AXReaderPolicy`, `AXReadResult`, `AXMessaging`, `AXPreparedChain`, `FullScreenRead`, `AXReaderClock` | `Dictation/CaptureMeter.swift`, `Dictation/CaptureSurfaceInputs.swift`, `Dictation/MeterLinkWake.swift`, `Dictation/MeterSinkReceiver.swift`, `Dictation/AXReader.swift` | Dual-band meter; island surface inputs; Mach-semaphore meter wake; nonisolated sink receiver; dedicated-thread AX reader with a 0.1 s per-element timeout (add-notch-island D3, D14, 12.3). `MeterSinkReceiver` is unattached (no engine uses it; `IslandHost` only creates it): the hub's sink block is the live realtime receiver, and the island's gate wake comes from the dictation client's hook (add-capture-hub D10) |
| `MicrophoneCheck` | `Sources/HaloPlatform/MicrophoneCheck.swift` | pure proof: `update(level:at:)` gives `listening`, `heard` (above -40 dBFS for 300 ms, then held) or `noSound` (5 s without a level above -60 dBFS) |

### Capture hub (add-capture-hub)

| Type | Access | File | Role |
|---|---|---|---|
| `CaptureHub` | public | `Sources/HaloPlatform/Capture/CaptureHub.swift` | `final class ... Sendable`, one per app (`AppDelegate`): the input, staging ring, `halo.capture` drain thread, 30 s history and reader table; states Off, Prepared (built, input not running, indicator off), Running (a client demands input) and Asleep; `@MainActor client(role:)`, `systemWillSleep()`, `systemDidWake()`; clients prepare through `CaptureClient.prepare()` (D1, D4, D9) |
| `CaptureClient` | public | `Sources/HaloPlatform/Capture/CaptureClient.swift` | `@MainActor final class`, conforms to `MicrophoneCapturing`; one per consumer; level and `meterReading` per client while it holds a demand, the floor otherwise; its own reader, pause and `finishRecording(through:)` with the `captureClose` signpost (D1, D6, D7) |
| `CaptureRole` | public | `Sources/HaloPlatform/Capture/CaptureHub.swift` | `.dictation` (owns the device selection, delivered first) or `.standard` (meters, Try it; later readers) (D1, D8) |
| `CaptureInput`, `CaptureFormat`, `CaptureReceiver` | internal | `Sources/HaloPlatform/Capture/CaptureInput.swift` | the input seam (`build`, `start`, `stop`, `tearDown`, `onConfigurationChange`), the device format and the realtime receiver type; tests drive the hub through `SyntheticInput` (D2, D15) |
| `EngineInput` | internal | `Sources/HaloPlatform/Capture/EngineInput.swift` | the live input: `AVAudioEngine` input node pinned with `kAudioOutputUnitProperty_CurrentDevice`, into an `AVAudioSinkNode`; forwards configuration changes and `kAudioHardwarePropertyServiceRestarted` as rebuild requests (D2, D9) |
| `StagingRing`, `CaptureHistory`, `CaptureTiming`, `CaptureDevices` | internal | `Sources/HaloPlatform/Capture/` | lock-free 1 s mono ring written by the realtime block; 30 s 16 kHz history with host-time anchors; finish, stall and retry timings; device lookups (D3, D5, D9, D14) |
| `PairedVerdict` | package | `Sources/HaloPlatform/Capture/PairedVerdict.swift` | nearest-rank p50 and p95 and the "Dictation never gets slower" gate over per-path, per-condition samples, in synthetic, device and real-app modes; returns summaries and failed rule names (D12) |

### Dictation API for later changes

UI consumers render `DictationState`. `DictationOutcome` records how a session ended, including a `DictationFailure` when it failed. Subscribe to `DictationController.signals()` for `DictationSignal` events. Every keyDown has exactly one settled event for its session ID, including cancellation and discard. DictationGuard opens its protection interval at keyDown and closes it at settled. The controller's Announcer owns VoiceOver announcements. The bar and notch render state without announcing a second time.

Dictation history (add-dictation-history D3): `DictationController.Dependencies.history` is a `DictationHistorySink` of synchronous `@MainActor @Sendable` closures (`.none` does nothing): `willCapture` (top of `startCapture()`, before `capture.start()`, so playback stops before the microphone starts), `began`, `audio`, `transcribed`, `settled`, `untranscribed` and `discarded`. Every `began` gets exactly one terminal: `transcribed` then `settled`, or `untranscribed` (a failure after at least one journaled chunk), or `discarded` (early Esc, empty words, or a failure with no audio), including the late-Esc, holding and focus-change paths. The capture tee in `beginSession` hands each chunk to `audio` as it arrives, before `forward` waits for `transcriber.begin`, so the journal runs from the first chunk. No closure awaits or touches disk; the App queues the events. `DictationHistoryText` carries the `Transcript` (the trimmed raw words) plus `cleanedText`, `cleanupModel` and `cleanupMilliseconds`, which the controller fills from `CleanedTranscript.historyFields` (add-dictation-cleanup D11): `transcribed` is sent just after `DictationCleanup.run`, before insertion and every cancelled, holding or focus check, with the trimmed cleaned text (the raw words when a filler-only dictation cleans to nothing, so Dictations shows them and offers no Undo AI Edit), `s1-mini-q4km` or `rules` (nil with cleanup off) and the cleanup milliseconds. `DictationController.replaceLastTranscript(id:text:)` swaps `LastTranscript.text` when that session is still the last one (Undo AI Edit, Restore). `DictationHistorySettings` (`@MainActor @Observable` over `UserDefaults`): `history.keep` (`oneDay`, `sevenDays`, `thirtyDays` default, `forever`, `off`), `history.audio` (`untilTranscribed`, `oneDay`, `sevenDays`, `thirtyDays`, `sameAsDictations` default; `audioChoices` lists only those shorter than the keep window, and a shorter keep window resets a longer audio choice to Same as dictations), `history.showFineness` (default true), `effectiveAudioSeconds` (`min(audio, keep)`) and `reset()`.

The controller exposes mode, session state, level, `meterReading`, `hotkeyFocus`, `insertionTiming`, `processingEstimate`, `warming`, `hideState`, `captureDot` and outcomes. Meeting-pause events remain F1. Tests inject ShortcutLookup because the real KeyboardShortcuts names use UserDefaults.standard.

| Public API | Source under `Sources/HaloPlatform` |
|---|---|
| `ClamshellState` | `ClamshellState.swift` |
| `BackgroundDelivery`, `ListenerState`, `Announcer`, `MachTimebase`, `InputEnvironment`, `DictationController` | `Dictation/DictationController.swift` |
| `DictationSettings` | `Dictation/DictationSettings.swift` |
| `AlwaysOnAudioRetention`, `AlwaysOnSettings` | `AlwaysOn/AlwaysOnSettings.swift` |
| `DictationMode`, `InsertionVerification`, `CopyReason`, `HoldReason`, `DictationFailure`, `DictationState`, `DictationOutcome`, `DictationSignal` | `Dictation/DictationState.swift` |
| `DictationTranscriber` | `Dictation/DictationTranscriber.swift` |
| `CleanupSettings` | `Cleanup/CleanupSettings.swift` |
| `CaretContext.ranges(selection:length:)`, `beforeText(_:)`, `afterText(_:)` (extension of `HaloCore`'s `CaretContext`) | `Cleanup/CaretContextRanges.swift` |
| `DictationCleaner` | `Cleanup/DictationCleaner.swift` |
| `CleanedTranscript` | `Cleanup/CleanedTranscript.swift` |
| `DictationCleanup` | `Cleanup/DictationCleanup.swift` |
| `LastTranscript` | `Dictation/LastTranscript.swift` |
| `DictationHistorySink`, `DictationHistoryStart`, `DictationHistoryText` | `History/DictationHistorySink.swift` |
| `DictationKeep`, `DictationAudioKeep`, `DictationHistorySettings` | `History/DictationHistorySettings.swift` |
| `SessionHotkey`, `CarbonSessionHotkeys` | `Hotkeys/CarbonSessionHotkeys.swift` |
| `SessionNumber`, `DictationKeyBehavior`, `MachineInput`, `MachineEffect`, `MachineSignal`, `ActiveSession`, `MachineSnapshot`, `DictationMachine` | `Hotkeys/DictationMachine.swift` |
| `ShortcutAction`, `MenuKeyEquivalent`, `ShortcutLookup`, `DictationShortcuts`, `LiveShortcuts`, `ShortcutRecorder` | `Hotkeys/DictationShortcuts.swift` |
| `TapDisabledReason`, `KeyEvent`, `KeyEventSource` | `Hotkeys/KeyEvent.swift` |
| `KeyEventTapError`, `TapRecreateReason`, `KeyEventTap` | `Hotkeys/KeyEventTap.swift` |
| `DictationKey`, `KeyMapping`, `KeyMapper` | `Hotkeys/KeyMapper.swift` |
| `SessionKey`, `SessionKeys`, `HotkeyRegistering`, `SessionKeyRegistrar` | `Hotkeys/SessionKeys.swift` |
| `TapFilter` | `Hotkeys/TapFilter.swift` |
| `ElementToken`, `FocusedElement`, `FocusRead`, `TextState`, `AccessibilityClient`, `LiveAccessibilityClient` | `Insertion/AccessibilityClient.swift` |
| `AppClass` | `Insertion/AppClass.swift` |
| `ClipboardPolicy` | `Insertion/ClipboardPolicy.swift` |
| `InputSourceState` | `Insertion/InputSourceState.swift` |
| `InsertionPlanner` | `Insertion/InsertionPlanner.swift` |
| `FrontmostApp`, `InsertionTarget` | `Insertion/InsertionTarget.swift` |
| `KeyPoster` | `Insertion/KeyPoster.swift` |
| `PasteKeyResolver` | `Insertion/PasteKeyResolver.swift` |
| `PasteboardStore`, `ClipboardSnapshot`, `PasteboardWriting`, `PasteboardWriter`, `PendingSnapshot`, `ClipboardSnapshotting`, `ClipboardSnapshotter` | `Insertion/PasteboardClient.swift` |
| `TerminalText` | `Insertion/TerminalText.swift` |
| `InsertionClock`, `SystemInsertionClock`, `VerifyCode`, `RestoreCode`, `InsertionResult`, `TextInserter` | `Insertion/TextInserter.swift` |
| `UnicodeTyper` | `Insertion/UnicodeTyper.swift` |
| `MicrophoneSelection` | `MicrophoneSelection.swift` |
| `SecureInputHolder` | `SecureInputHolder.swift` |

Accessibility calls use the AX queue. Clipboard snapshot reads use the snapshotter queue, and the pasteboard promise never waits for AX. Never set AXManualAccessibility or query kAXFocusedApplicationAttribute.

Run `swift run --package-path Packages/HaloPlatform insbench layouts` to inspect paste-key mappings. The other commands are `fixture` (disposable native and web fields), `insert` (conformance), `keys` (hotkey delivery), and `capture` (audio timing: the legacy capture by default, `capture --hub` for the hub with `--pause`, `--builtin`, `--nondefault` or `--uid`, `capture --paired` for the legacy and hub paths alternated run by run with a device-mode `PairedVerdict` summary, and `capture --verdict-real-app <hub.log> <legacy.log>` for the real-app verdict from each path's `log show` output, and `capture --is-running-input --pid <n>` for one process's input state). Codes and timings only.

Tests (Swift Testing) in `Tests/HaloPlatformTests/`: `PermissionRegimeTests`, `ControlPermissionTests`, `SystemSettingsPaneTests`, `HealthReportTests`, `InputDeviceTests`, `MicrophoneCaptureTests`, `MicrophoneCheckTests`, `AlwaysOnSettingsTests`, `CaptureMeterTests`, `MeterLinkWakeTests`, `AXReaderPolicyTests`, `StagingRingTests`, `CaptureHistoryTests`, `SyntheticInputTests`, `CaptureHubTests`, `CaptureClientTests`, `LegacyCadenceCaptureTests`, `PairedVerdictTests`, `DictationHistorySinkTests` (one terminal event per session on every path, the capture tee), `DictationHistorySettingsTests`, `LastTranscriptTests`, `CleanupSettingsTests`, `CaretContextRangesTests`, `DictationCleanupTests` (with `FakeCleaner`), and the cleanup cases in `DictationControllerTests` (including the raw and cleaned text and the cleanup model the history sink receives on the model and rules routes). `PairedCaptureCheck` is opt-in (`HALO_PAIRED_CAPTURE=1`, output to `HALO_PAIRED_OUT`; never in CI): it pairs the old capture cadence and the hub through the real `DictationController` on a synthetic real-time input. Hub tests use `SyntheticInput` and never construct `EngineInput`. They use fake probes, synthetic buffers, temporary `UserDefaults` suites and fixed instants; none requests a permission, opens System Settings or starts the microphone.

## Rules

- Only `Halo.app` links `HaloPlatform` (`project.yml`); the services never import it. `HaloAppTests` imports it without linking it (`link: false`), like `HaloCore` and `HaloUI`.
- Lint guard 8 (`platformConfinement`, `Scripts/lint-guards.sh`, run by `make lint`): no `Packages/*/Package.swift` other than this package's names `HaloPlatform`, and no Swift file under `Services/` imports it.
- Nonisolated by default; API that must run on the main thread is marked `@MainActor`. `NSPasteboard.accessBehavior` and `NSWorkspace` calls run on the main thread only.
- The idle tap observes modifier changes only and is created with `.listenOnly`. Guard 9 is `storeConfinement` (the encrypted store). Guard 10 (`inputSafety`) rejects `.defaultTap`, HID-level event posting, `AXManualAccessibility`, `AXEnhancedUserInterface` and `tccutil`. Register session shortcuts synchronously through the Carbon adapter. Do not use KeyboardShortcuts.events(for:) for these keys. Guard 11 (`shortcutsConfinement`) confines KeyboardShortcuts imports to this library.
- Never use `CGPreflightPostEventAccess()` for a live check: macOS keeps its launch-time answer. It appears only in Diagnostics' Copy Report, labelled launch-cached (code review C12); typing capability comes from `ControlScope`.
- `MicrophoneCapture.validate(sampleRate:channelCount:)` runs before every `installTap` in the legacy path and before `EngineInput` attaches its sink (a 0 Hz or 0-channel format raises an exception Swift cannot catch).
- Lint guard 13 (`noInstallTap`, `Scripts/lint-guards.sh`): no `installTap(` or `installAudioTap(` in any Swift file except the legacy `MicrophoneCapture.swift`. New microphone readers are `CaptureHub` clients, never a new engine.
- The realtime sink block (D3) is formed in a `nonisolated static` function, takes no lock, allocates nothing and never logs: it mixes to mono into the preallocated `StagingRing`, records the cycle's host time, publishes with a releasing atomic store and calls `semaphore_signal` on a captured `semaphore_t` (never `MeterLinkWake.signal()`, which takes a `Mutex`). A cycle that does not fit is dropped whole and counted as an overrun.
- A reader never receives audio from before its own start instant (no pre-roll): the first recording after a client's `start()` starts at that call, any other recording at its `beginRecording()` call, and a `start()` on a client that already demands input moves the instant (a re-press, a Try it press, which starts its client every time). Pausing one reader releases only its own demand. The 30 s history is memory only and is zeroed whenever the input stops; the staging ring is zeroed before every dropped build. A failed start is retried once by the drain thread 250 ms later, never on the caller.
- Capture logs are four shapes with codes and numbers only (`capture state=`, `capture rebuild reason=`, `capture overrun cycles=`, `capture failed code=`); never a device name or UID.
- No `@unchecked Sendable`: shared mutable state lives in a `Mutex` (D3 "Swift 6 shapes").
- No test requests a permission, opens System Settings, starts the real microphone or uses the network.
- Neither logs nor insbench JSON lines carry user content, device names, paths, bundle ids, transcript text or audio.
- Never run or suggest `tccutil`; a stale grant is handled with Quit and Reopen (D5).

## Build and test

| Command | Use |
|---|---|
| `swift test --package-path Packages/HaloPlatform` | the package tests with SwiftPM; no Xcode project needed |
| `make test` | the full suite through `xcodebuild`, including `HaloPlatformTests` |
| `make lint` | swift-format lint and the source guards |
