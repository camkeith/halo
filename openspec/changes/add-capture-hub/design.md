# Design: add-capture-hub

## Context

| Fact | Source |
|---|---|
| D32: "one `CaptureHub` (change 7a; sink node or AUHAL, never `installTap`) shared with dictation and meetings, on the dictation picker's device when it is not Bluetooth" | synthesis section 2, D32 |
| Row 7a: "shared microphone input and independent readers", depends on 7, gate "paired dictation regression check" | synthesis section 10 |
| "One microphone input would feed separate readers for dictation, background transcription and the microphone track of a meeting. Dictation has priority." Acceptance: "Compare dictation latency and first-phoneme recall with background capture on and off. Exercise input changes and sleep/wake." | report 15, "Capture and forgetting", "Delivery and verification" |
| Key-down starts "the prepared input unit (AUHAL prepared but not started at idle, so the orange indicator is off)" | synthesis section 2, hot path item 1 |
| Budgets: hotkey to audio at most 100 ms; end of speech to inserted p50 at most 300 ms, p95 at most 500 ms (M4 Max); idle CPU about 0 % | synthesis section 7 |
| Pre-roll ring buffer off by default (keeps the mic indicator on) | synthesis section 11 |
| `installTap` buffers: "Supported range is [100, 400] ms" (SDK header); on macOS anything under about 4,800 frames is ignored | add-notch-island design T9 and 12.3; report 07 section 7 (forum 797033) |
| Measured on this Mac: prepared engine keeps `isRunningInput` false; `start()` to first tap buffer host time p50 47.89 ms, p95 50.21 ms; the tap hands each buffer over about 108 ms after its host time (delivered p50 155.62 ms); 10 buffers per second; pinning posts one `AVAudioEngineConfigurationChange` | add-dictation design, Records 2026-12-03 task 5.4 |
| `DictationController` waits `captureTail` (default 100 ms) after a stop before `stop()` ends the recording; `transcribe` awaits the forwarding task, which ends only when the chunk stream ends | `Dictation/DictationController.swift` `stopCapture`, `finish`, `transcribe` |
| `AVAudioSinkNode`: "wraps a client provided block to receive input audio on the audio IO thread"; "restricted to be used in the input chain and does not support format conversion", so the connection format is the input node's output format; "The block will be called on the realtime thread"; "only supported when the engine is rendering to the audio device and not in manual rendering mode" | MacOSX26.0.sdk `AVFAudio/AVAudioSinkNode.h`, read 2026-12-06 |
| `kAudioHardwarePropertyServiceRestarted` ('srst'): "clients can be informed when the service has been reset ... any state the client has, such as cached data or added listeners, must be re-established" | MacOSX26.0.sdk `CoreAudio/AudioHardware.h` line 573, read 2026-12-06 |
| After long uptime with many sleep and wake cycles `coreaudiod` can wedge and `AudioOutputUnitStart` fails with `kAudioHardwareNotRunningError` | report 07 section 7 (VoiceInk commit, Oct 17 2026) [Low/Medium] |
| Realtime discipline: no blocking locks, no allocation-heavy work, no `await` in IO procs; copy into a preallocated ring | report 07 section 7 item 5; report 10 section 4 (lock-free ring) |
| Resilience for capture: rebuild on default-device, format and `coreaudiod` changes rather than ending the recording; a stall watchdog | report 03 "Two tracks, one clock" item 3 |
| Hex keeps a warm engine with a 1 s ring and 0.45 s pre-roll (opt-in, keeps the indicator on); VoiceInk prepares AUHAL without starting it | report 02 TL;DR 6, verification 5 |
| Consumers today: `DictationWiring` (`capture: MicrophoneCapture()`), onboarding (`makeCapture: { MicrophoneCapture() }`, Microphone step meter and Try it), Settings (`makeCapture`, Microphone meter); the island creates a `MeterSinkReceiver` that is never attached to an engine and reads the gate edge from the tap | `App/AppDelegate.swift`, `App/Dictation/DictationWiring.swift`, `App/Island/IslandHost.swift` |
| Try it calls `endRecording()` at once on release, so the audio the tap still holds (up to 100 ms) is lost | `App/Onboarding/TryItSession.swift` `endCapture` |
| Machine: M4 Max, macOS 26.1, Xcode 26.0.1 (Swift 6.2); input devices: the built-in microphone (default, 48 kHz, 1 channel) and two virtual inputs | `system_profiler SPAudioDataType`, 2026-12-06 |

Constraint from the lead for this change: real-device runs that drive the screen, and latency benchmarks on the real microphone, wait for the lead's idle-Mac window; an in-process measurement on a synthetic real-time input runs now and must show no regression.

## Goals and non-goals

Goals: one input for the whole app; readers that do not disturb each other; no idle cost; dictation at least as fast at both ends, measured in pairs; a seam that rows 16 and 16b plug readers into without touching dictation.

Non-goals: always-on, meetings, VAD, pre-roll, gap filling, AEC, the `make g0` harness (proposal "Out of scope").

## Decisions

### D1. One hub in HaloPlatform, one client per consumer

`CaptureHub` (`public final class ... Sendable`, `Packages/HaloPlatform/Sources/HaloPlatform/Capture/CaptureHub.swift`) owns the input, the staging ring, the drain thread, the history and the reader table. `AppDelegate` creates exactly one and passes it to `DictationWiring`, the onboarding model and the Settings window sources. Each consumer calls `hub.client(role:)` and gets a `CaptureClient` (`@MainActor public final class`, conforms to `MicrophoneCapturing`). `client(role:)` is itself `@MainActor` (every caller is on the main actor, and a nonisolated method cannot call the main-actor initializer under Swift 6). The protocol stays, so `DictationController`, `OnboardingModel`, `TryItSession` and `SettingsWindowController` keep their seams and their tests' fakes; only the factories change.

`CaptureRole` has two cases: `.dictation`, which `DictationWiring` passes, and `.standard` (the default), which onboarding, Try it and the Settings meter get. The role decides two things only: who owns the device selection (D8) and the drain's delivery order (D4). It is the seam rows 16 and 16b use for their lower-priority readers ("Dictation has priority", report 15), so it exists now rather than being retrofitted.

Mapping of `MicrophoneCapturing` onto the hub:

| Client call | Hub behavior |
|---|---|
| `select(deviceUID:)` | `.dictation`: sets the hub's device (D8); `.standard`: moves the hub only while no `.dictation` client exists, otherwise ignored |
| `prepare()` | hub prepares if it is Off or on another device; no-op while Running |
| `start()` | adds this client's demand; starts the input if it was not running; records the call's host time as the client's start instant |
| `beginRecording()` | opens this client's reader at its start instant (D6); ends an earlier reader of this client |
| `pauseInput()` | removes the demand; suspends the reader (drops audio, keeps the stream) |
| `stop()` | ends the reader at once (flushes its partial chunk), removes the demand |
| `endRecording()` | ends the reader at once |
| `finishRecording(through:)` | D7 |
| `level`, `meterReading` | per client: the hub's values (D10) while this client holds a demand; the floor and the empty reading (both bands at the floor, gate closed, no digital silence) otherwise, exactly what the legacy `pauseInput()` and `stop()` leave behind |
| `setGateOpenedHook` | per client; the drain calls it on the hub's closed-to-open edge only while this client holds a demand, after the lock is released |
| `events` | per client; the hub broadcasts `deviceChanged` and `noInputDevice` to every client |
| `firstBufferHostTime` | host time of this client's first delivered sample since its last `start()` |

Why per-client level: a hands-free dictation paused while the Settings meter (or, from row 16b, an always-on reader) keeps the input running must not show a live level on the bar or the island, because gold and motion there mean Halo is listening for that dictation. `DictationController.level` forwards to its client, so the bar and the island read the floor while the dictation is paused, as they do today.

Why not a new protocol for the consumers: no consumer needs more than `MicrophoneCapturing` plus the role today; the readers of rows 16 and 16b extend the client with what they need (timestamps, gap reports) when they land (simplicity first).

### D2. Input: `AVAudioEngine` input node into `AVAudioSinkNode`; AUHAL only as fallback

`EngineInput` (`Capture/EngineInput.swift`) builds an `AVAudioEngine`, pins its input node's audio unit with `kAudioOutputUnitProperty_CurrentDevice` before reading the format, validates the format with the existing `MicrophoneCapture.pinnedFormat` and `validate` helpers, attaches an `AVAudioSinkNode` with the receiver block from D3, connects `inputNode` to it at the input's output format, and calls `prepare()`. It keeps the add-dictation D6 lifecycle and its measured numbers (prepared without running input, start to first frame about 48 ms) and its configuration-change handling, including the rule that the change posted by pinning itself does not rebuild.

Why the sink node over raw AUHAL: it is the smallest change from the measured, shipping engine path (same prepare, pin, start, stop, configuration notification), it delivers one call per IO cycle on the realtime thread (SDK header), and it needs no `AudioUnitRender`, stream-format negotiation or input-callback plumbing. AUHAL (`kAudioUnitSubType_HALOutput` with input enabled, bound by `kAudioOutputUnitProperty_CurrentDevice`, VoiceInk studied, GPL, not copied) is the fallback if the device smoke (task 5.10) finds any of: (a) `isRunningInput` true while Prepared, (b) start to first frame p95 above the legacy p95 plus 3 ms or above 100 ms, (c) no receiver call on a pinned non-default device. If the fallback triggers, the implementer stops and records it for the lead before writing AUHAL code; the rest of the design (D3 onward) is unchanged by the choice because `CaptureInput` hides it.

`CaptureInput` (`Capture/CaptureInput.swift`) is the seam: `build(deviceID:receiver:) throws -> CaptureFormat`, `start() throws`, `stop()`, `tearDown()`, and a configuration-change callback. `EngineInput` is the live one; tests use a synthetic input (D15). Two implementations exist from day one (live and test), so the protocol is not speculative.

`installTap` stays only in the legacy `MicrophoneCapture.swift` (D11). Lint guard 13 (`noInstallTap`) enforces it for every Swift file in the repository; `installAudioTap` (macOS 27 SDK) is rejected too, because its buffers have the same 100 to 400 ms range (report 07 verification item 3).

### D3. The realtime block

The receiver block is formed in a `nonisolated static` function (the `MeterSinkReceiver` pattern, add-notch-island 12.3, so Swift 6 never inserts a main-actor check on the audio thread). Per call it:

1. returns `noErr` at once for zero frames or a missing buffer;
2. mixes the cycle's channels to mono (sum of the deinterleaved channel buffers times `1 / channels`; one channel is a straight copy) directly into the staging ring's storage, wrapping at the end;
3. writes the cycle record (host time of the first frame from the `AudioTimeStamp` when `kAudioTimeStampHostTimeValid` is set, else `mach_absolute_time()`; frame count) into a fixed record ring;
4. publishes the new write index with `Atomic<Int>.store(_, ordering: .releasing)`;
5. calls `semaphore_signal` on the hub's `semaphore_t`, a `let` captured by value (D14), never through `MeterLinkWake.signal()`, which takes a `Mutex`.

If the samples do not fit (the drain is more than 1 s behind), it drops the whole cycle and increments `Atomic<Int>` `overruns`. Storage (one second of `Float` at the device rate; 256 cycle records) is allocated by `build` on the caller's thread and freed by `tearDown` after the engine has stopped, so the block never allocates. The ring object is a `final class ... Sendable` whose only mutable state is the atomics and the raw storage written by one producer and read by one consumer (D14 gives the shape that compiles).

Why mono in the block: every reader today and planned (dictation, VAD, the meeting mic track, always-on) wants one channel; mixing in the block keeps the ring at one channel whatever the device, and it is a few additions per sample. It matches today's converter, which mixes all channels down (`downmix = true`).

### D4. The drain thread

One `Thread` named `halo.capture` at `.userInteractive` QoS, started with the hub. It holds the hub weakly (as `MeterLinkWake.start` does) and exits when the hub is gone: the hub's `deinit` signals the semaphore and destroys it (a waiter then returns `KERN_TERMINATED`), so the many hubs the test suites create do not leave threads and buffers behind. Loop: wait on the semaphore (no timeout while the input is stopped; `semaphore_timedwait` with the stall timeout, 500 ms, while running, which is the stall watchdog of D9); read everything published since the last read; then, under the hub's `Mutex`:

1. meter: `CaptureMeter.process` and the one-pole `level` from `MicrophoneCapture.smooth` over the new hardware-rate samples, cycle by cycle; the gate-opened hooks of the demanding clients are called after the lock is released, as today;
2. convert once from the device rate to 16 kHz with one `AVAudioConverter` built from `AVAudioFormat(standardFormatWithSampleRate: rate, channels: 1)` (the staging ring is already mono, D3; rebuilt when the format changes) using the existing `MicrophoneCapture.convert` helper. The shared converter is flushed (`MicrophoneCapture.flush`) only when the input stops or rebuilds, never for one reader;
3. append to the history (D5) with one anchor per cycle (history sample index computed from the input frame count, host time, device rate);
4. deliver: for each open reader, `.dictation` readers first, append the newly converted samples to its pending buffer and yield every full 1,600-sample chunk (the chunk size the speech service gets today, `MicrophoneCapture.chunkSize`), then complete pending finish requests (D7).

Delivery is push: each reader gets the new samples on every drain pass, so a reader cannot fall behind the history. The history is read only to place a reader's first sample when `beginRecording()` runs after `start()` (D6). Each reader's `AsyncStream` buffers what its consumer has not taken yet, as the legacy stream does.

The `AVAudioConverter` and `CaptureMeter` are touched only by the drain thread and inside the `Mutex`, as `MicrophoneCapture` does today. Converting once on the drain rather than per reader keeps one converter state and one resampling cost however many readers exist.

### D5. The 30 s history

`CaptureHistory` (`Capture/CaptureHistory.swift`, internal): 480,000 Float32 samples at 16 kHz (30 s, 1.92 MB) as a ring with a monotonically increasing sample index, plus up to 4,096 anchors (about 43 s of 512-frame cycles at 48 kHz, more than the ring covers). The 30 s size is the lead's directive for this change ("one input, 30 s ring buffer"); report 15 does not size it. It covers the always-on sliding window hop (9 s, D32) and lets a reader whose `beginRecording()` runs slightly after its start instant read its first samples from the ring instead of losing them. In this change the history is read only for that (D4 delivers by push).

An anchor's history index is the cumulative input frame count times 16,000 / rate (rounded), not the converter's output count, which lags by the few samples the converter keeps until more input arrives. The converted count catches up on the next cycle or at the flush when the input stops (D7 uses this).

Privacy: the history and the staging ring are zeroed (`update(repeating: 0)`) and the indexes reset whenever the input stops (last demand released, sleep, rebuild after a failure). Nothing is written to disk. Audio from before a reader's start instant never reaches that reader (D6), so the history cannot become pre-roll for dictation.

### D6. Reader start instant, no pre-roll

A client records `startInstant = mach_absolute_time()` when `start()` is called (and again at each resume). `beginRecording()` opens a reader whose first sample index is computed from the anchors: the anchor of the cycle that contains `startInstant`, plus `round((startInstant - anchor.hostTime) seconds * 16,000)`, clamped to that cycle. When the input starts cold, the first cycle begins after `startInstant`, so the reader starts at the first sample. When another reader already runs the input, the reader starts at its own instant and its first sample is at most one cycle old when delivered, so key-down to first audio drops from about 48 ms (engine start) to at most one IO cycle. This is the "background capture on" condition of report 15's acceptance, measured in the paired check's warm condition.

`firstBufferHostTime` for the client is the host time of its first delivered sample (anchor time plus offset), the same clock `DictationController.firstAudio` uses today (add-dictation D6), so `keyToAudioMs` keeps its meaning.

### D7. Finish through an instant replaces the fixed tail

`MicrophoneCapturing.finishRecording(through hostTime: UInt64) async` is new. The hub client registers a finish request with the drain. The request completes when the converted sample count has reached the history index of `hostTime` (D5: the anchor of the cycle containing it plus the in-cycle offset, in input-frame terms). Because the converter keeps a few samples, a release in the last milliseconds of a cycle can need the next cycle; that stays well under the deadline. The drain then trims the reader's pending samples at that index, yields them, finishes the stream and resumes the caller. A finish deadline of 50 ms (raced against the request) ends the stream with what it has if no cycle arrives, which covers a stall or an unplugged device. When the reader is suspended (paused) or the input is not running, the finish completes at once with what the reader has, so a paused hands-free session never waits the deadline. Budget: finish p95 at most 25 ms (typical: the rest of the current IO cycle plus the drain hop, about 11 ms at 512 frames and 48 kHz, sometimes one more cycle). The same 25 ms budget is used by the spec, the paired synthetic run (task 9.4, which records `finishMs`) and the device run (task 9.6).

The finish deadline, the stall timeout and its repeat window, and the start-retry delay come from an internal `CaptureTiming` value passed to the hub's internal initializer (standard values: 50 ms, 500 ms, 2 s, 250 ms). Tests pass short values and assert order and lower bounds only (K9).

`DictationController.stopCapture(_:tail:)` with `tail: true` calls `await capture.finishRecording(through: insertionTiming.keyReleaseHostTime)` (the instant `finish` already records) and then `releaseCapture()`. The `captureTail` dependency and its default of 100 ms are removed; the test rig's `captureTail: .zero` argument (`DictationFakes.swift`) goes with it, and `FakeMicrophone.finishRecording` ends the stream at once. `TryItSession.endCapture` calls `finishRecording(through: mach_absolute_time())` instead of `endRecording()` and keeps its stopwatch where it is, so Try it's measured time now includes the short finish and its last word.

The legacy `MicrophoneCapture.finishRecording(through:)` sleeps 100 ms and then calls `endRecording()`: exactly the controller's old behavior, moved into the old path so the paired check (D12) compares the old and new behavior through the same new controller code.

The trim at `hostTime` means a stop never includes audio after the stop instant, which also matches what the user expects of push-to-talk.

### D8. Device selection and dictation priority

The hub has one selected device (nil for the system default input; the system default never changes), and it has one owner: the `.dictation` client, whose `select(deviceUID:)` is called only by `DictationController.prepareCapture()` with the picker's resolution. That matches D32 ("on the dictation picker's device"). A `.standard` client's `select` is ignored while a `.dictation` client exists, so a meter that resolves from an older environment snapshot can never move the device under the next dictation; it moves the hub only when no `.dictation` client exists (the Debug `-HaloLegacyCapture` path, and tests). Every picker change already reaches the controller: onboarding's and Settings' pickers write `settings.microphone`, which `DictationWiring.observeMicrophoneSetting` turns into `prepareCapture()`, and device and lid changes call it too. A meter then gets `deviceChanged`, restarts its client and follows the hub.

Selecting the device that is already selected is a no-op that emits nothing, so a `prepareCapture()` on the same device never sets off the Settings meter's restart-on-`deviceChanged` cycle. A different selection while any reader records is stored and applied when the last recording reader finishes ("Dictation has priority", report 15); otherwise it rebuilds at once, restarts if running and emits `deviceChanged`. The key-down check that rebuilds when the default input changed (`preparedDefaultUID`, add-dictation D6) stays in the controller and works unchanged through `select` and `prepare()`.

The drain delivers to `.dictation` readers before `.standard` readers. With one drain loop that ordering is worth microseconds today; it is kept because it costs nothing and is the rule rows 16 and 16b inherit. Bluetooth refusal for always-on is row 16b's rule and is not implemented here.

### D9. Lifecycle

| Event | Detection | Action |
|---|---|---|
| Sleep | `NSWorkspace.willSleepNotification`, observed by `DictationWiring`, which calls `hub.systemWillSleep()` after `controller.systemWillSleep()` | stop and tear down, zero buffers, state Asleep; readers stay open (dictation already ends on sleep) |
| Wake | `NSWorkspace.didWakeNotification` → `hub.systemDidWake()` before `controller.prepareCapture()` | prepare; start again if a client demands input |
| Device or format change | `AVAudioEngineConfigurationChange` on the engine; `EngineInput` forwards it | unchanged-device rule from add-dictation 5.4; otherwise tear down, rebuild on the new format, restart if running, rebuild the converter, keep readers, emit `deviceChanged`, log `capture rebuild reason=deviceChanged|formatChanged` |
| Device gone | rebuild throws `noInputDevice` | stop, emit `noInputDevice` (dictation maps it to `captureLost`, as today) |
| `coreaudiod` restart | property listener on `kAudioObjectSystemObject` for `kAudioHardwarePropertyServiceRestarted` (installed with `AudioObjectAddPropertyListenerBlock` on a private serial queue) | rebuild, log `reason=serviceRestarted`; listeners are re-added after the restart, as the header requires |
| Stall | drain's timed wait expires (500 ms) while Running | rebuild once (`reason=stalled`); a second stall within 2 s stops the input and emits `noInputDevice` |
| Start failure | `start()` throws anything other than `noInputDevice` | log `capture failed code=<n>` with the observed code, wait 250 ms, rebuild and start once more; if that fails too, throw |

A rebuild in the middle of a recording leaves a gap in the reader's samples (the time the device was gone). For dictation that is the behavior today (`MicrophoneCapture.configurationChanged` clears pending samples and continues); filling gaps with silence for aligned tracks is row 16's.

When a recording dictation's client receives `noInputDevice` (device gone or a persistent stall), the controller does what it does today: it marks the session `captureLost`; the session ends as `microphoneUnavailable` only if it captured no samples, and otherwise transcribes what it had (`DictationController.transcribe`).

Why retry on any start failure: the evidence for the wedged-`coreaudiod` case (report 07 section 7) is `AudioOutputUnitStart` returning `kAudioHardwareNotRunningError` in a raw AUHAL client. Whether `AVAudioEngine.start()` surfaces that code as its `NSError` code, as an underlying error or as an AVFAudio code is not verified, so matching the exact code could leave the retry dead in the real app while the synthetic test passed. One 250 ms retry on any failure other than `noInputDevice` is cheap and covers every mapping; the log line records the code so the mapping can be learned (Records).

### D10. Meters

Onboarding's Microphone step, Try it and the Settings meter are hub clients that demand input but do not record, except Try it. `level` and `meterReading` are computed per IO cycle (D4) and exposed per client while it holds a demand (D1), so the floating bar and the notch island, which read `DictationController.level` and `meterReading` through their display links, now see a new value about every 10.7 ms instead of every 100 ms while the dictation listens, and the floor while it is paused or idle. This is what add-notch-island 12.3 asked of a realtime block; the island's gate-open wake comes from the dictation client's hook (unchanged API, `dictation.setGateOpenedHook`).

`MeterSinkReceiver` (`Dictation/MeterSinkReceiver.swift`, created by `IslandHost` but never attached to an engine, and whose block takes a `Mutex` in `MeterSinkState.consume`) is not removed here, to keep this change off the island's files. The hub's sink is the live realtime receiver; `Packages/HaloPlatform/CLAUDE.md` says so (task 10.3), and its removal is part of the legacy-capture follow-up (open question 1).

### D11. The legacy path is the paired baseline only

`MicrophoneCapture` keeps its code and tests, gains `finishRecording(through:)` (D7), and is no longer constructed by app code except under `#if DEBUG` when the `-HaloLegacyCapture YES` argument is set (`DictationWiring` then passes `MicrophoneCapture()` instead of `hub.client(role: .dictation)`, and logs `capture path=legacy` once). `insbench capture --paired` uses it as the "old path". Removing it, together with the Debug argument, is a follow-up once the lead's device paired run has passed (open question 1). Release builds never contain the switch.

### D12. The paired regression check

The gate of row 7a. Metrics, from the controller's own measurements where they exist so they mean what the app logs: `keyToAudioMs` (key-down machine time to the first delivered sample's host time, add-dictation D6), `keyToDeliveredMs` (key-down to the arrival of the first chunk in the controller's forwarding task, which measures the delivery delay that `keyToAudioMs` cannot see once another reader runs the input), `endToInsertMs` (stop to the inserter's result, add-dictation D15), and, for hub sessions, `finishMs` (the `finishRecording(through:)` call to the stream's end). Pairs alternate ABAB with the first path swapped each pair, so drift and thermal state fall evenly on both.

**One verdict function.** The percentiles (nearest rank) and the gate live in one pure function, `PairedVerdict` (`package` access, `Packages/HaloPlatform/Sources/HaloPlatform/Capture/PairedVerdict.swift`), used by both `PairedCaptureCheck` and `insbench capture --paired`, and unit-tested with fixed sample sets in the normal suite (`PairedVerdictTests`), so a wrong index, swapped paths or a verdict that always passes is caught without running the paired check.

**The gate** (the spec's "Dictation never gets slower"):

- `endToInsertMs`: hub p50 at most old p50 (strict; the hub is expected to be about 90 ms faster) and hub p95 at most old p95 plus 2 ms.
- `keyToAudioMs` and `keyToDeliveredMs`: hub p50 at most old p50 plus a tolerance, 0.5 ms synthetic and 2 ms in the real app, and hub p95 at most old p95 plus 2 ms (plus 3 ms for the real device's start, whose run-to-run spread is about 3 ms, add-dictation task 5.4). Cold key-down to first audio is equal by construction (the same simulated start on both paths), so a strict p50 rule there would pass or fail by scheduling noise; the tolerance is far below anything a user can notice and far below the regression the check exists to catch (tens of milliseconds).
- Warm: hub `keyToAudioMs` p95 at most 12 ms (a correctness check of the start-instant trim) and hub `keyToDeliveredMs` p95 at most 112 ms (one 1,600-sample chunk is 100 ms of audio, plus 12 ms of delivery).
- Hub `finishMs` p95 at most 25 ms (D7).

1. **Synthetic, in process, runs now: `PairedCaptureCheck`** (Swift Testing, `Packages/HaloPlatform/Tests/HaloPlatformTests/PairedCaptureCheck.swift`, enabled only by `HALO_PAIRED_CAPTURE=1`, writes JSON lines to `HALO_PAIRED_OUT`). It runs the real `DictationController` with the test rig's fake key source, a fake transcriber whose `finish` returns at once, the rig's `TextInserter` with fake AX and pasteboard, and a real clock (`SystemInsertionClock`). Input: `SyntheticInput` (D15) paced in real time with `mach_wait_until`, 48 kHz mono, 512-frame cycles, a 2 s utterance of tone bursts, and a simulated cold start of 48 ms (the S2 p50) for both paths. Paths: **hub** is the real `CaptureHub` and a `.dictation` `CaptureClient` over `SyntheticInput`; **old** is `LegacyCadenceCapture` (test target), a `MicrophoneCapturing` that receives the same cycles, groups them into 4,800-frame buffers handed over when full (the measured tap cadence), converts and chunks them with the real `MicrophoneCapture.convert`, `flush` and `chunkSize`, and implements `finishRecording` as the old 100 ms wait. Conditions: cold (no other client) and warm (a `.standard` client already runs the input; the old path keeps its own cold start, because today every consumer has its own engine). 40 pairs per condition. Each session also records whether its first and last tone bursts reached the stream (first-phoneme and last-word recall, report 15's acceptance), and the verdict requires both on every hub session. Summary line: p50 and p95 per path, condition and metric, and `verdict` from `PairedVerdict`. Expected by construction: end of speech to inserted about 85 to 95 ms lower on the hub; key-down to first audio equal cold and about 45 ms lower warm. The old path is a model of the tap's measured delivery, not the tap itself; that limit is why the device runs below exist.
2. **Device, deferred: `insbench capture --paired --runs 40 [--uid <uid>]`**, real `MicrophoneCapture` against the real hub on the input device, no screen and no keys: start to first sample host time, start to first delivery, finish through to stream end, and `kAudioProcessPropertyIsRunningInput` prepared (false), running (true), paused alone (false) and after release (false). Gate: hub start p95 at most legacy p95 plus 3 ms and at most 100 ms; hub delivery p50 below legacy; hub finish p95 at most 25 ms; every indicator read as expected. This is also the D2 spike. A two-run correctness pass of the same command (no timing gate) runs in this change (task 9.5).
3. **Real app, deferred:** `Halo.app` Debug built with `-O`, 20 dictations of the same sentence into TextEdit per path and per condition (cold, and warm with Settings › Dictation open so its meter runs the input), alternating launches with and without `-HaloLegacyCapture YES`; the agent reads `dictation audio keyToAudioMs` and `dictation done ... endToInsertMs` from the log and compares the first and the last word of every insertion between paths (first-phoneme and last-word recall). Gate as above, plus the headline budget (p50 at most 300 ms, p95 at most 500 ms).
4. **Real app lifecycle, deferred:** with the Settings meter open, switch the input in the Settings picker and then through the system default input, run one sleep and wake cycle, then dictate; the meter follows each change, the dictation lands, and the indicator reads as expected (report 15: "Exercise input changes and sleep/wake").

Runs 2 to 4 use the real microphone or drive the screen and run while the lead's idle-Mac window is open (the lead's rule for this wave: real-device latency and screen-driving runs wait for an idle Mac); their tasks carry the Deferred line and do not block review. A real `coreaudiod` restart is not exercised on purpose (it needs `sudo killall coreaudiod`, which disturbs every app); the synthetic service-restart test covers the hub's side.

### D13. Logging and signposts

Codes and numbers only (spec "Capture privacy and logging"). One `.notice` line per state change (`capture state=`), per rebuild, per overrun burst (at most once per second) and per failure. A new signpost interval `captureClose` on `HaloLog.signposter` (category `latency`) spans `finishRecording(through:)` in the hub client; CLAUDE.md section 8's list of signpost names gains it. The realtime block never logs; the drain logs after releasing its lock.

### D14. Swift 6 shapes

- Hub control state (selection, demand set, state, readers, history, meter) in one `Mutex`, as `MicrophoneCapture` does; the `AVAudioEngine` lives inside `EngineInput`, which is held in the `Mutex` and handed out with `sending` for teardown outside the lock (the existing pattern, because `removeTap` and `stop` can wait for the audio thread).
- The staging ring uses `Atomic<Int>` (Synchronization, macOS 15+) for the write and read indexes and the overrun count; its raw storage is written only by the realtime block and read only by the drain, ordered by the release store and acquire load. It is a `final class ... Sendable` with no `@unchecked`. `UnsafeMutablePointer` is not `Sendable`, so a `let` pointer property (or a `~Copyable` wrapper, or capturing the pointer in the `@Sendable` receiver) is a Swift 6 error. The ring therefore stores each allocation's address as `let address: Int` (`Int(bitPattern:)`) and rebuilds the pointer with `UnsafeMutablePointer<Float>(bitPattern:)` inside the block and the drain; `deinit` deallocates it. This shape typechecks with `swiftc -swift-version 6` on Swift 6.2 (checked 2026-12-06, Records).
- `CaptureClient` is `@MainActor` (like the protocol), and so is `CaptureHub.client(role:)`; `finishRecording` suspends without blocking the main actor.
- The hub creates its Mach `semaphore_t` (a `UInt32`, `Sendable`) once in `init` as a `let`, destroys it in `deinit`, and the receiver block captures that value and calls `semaphore_signal` directly. It does not reuse `MeterLinkWake.signal()`, which reads the semaphore through a `Mutex`.

### D15. Tests

- `SyntheticInput` (test target, `Packages/HaloPlatform/Tests/HaloPlatformTests/SyntheticInput.swift`): a `CaptureInput` that never touches CoreAudio. Stepped mode: `deliver(cycles:)` calls the receiver block synchronously with generated samples and given host times, then waits for the drain to process them (a test-only drain counter), so correctness tests are deterministic. Paced mode (paired check only): a thread emits cycles at real time. It can change its format and post a configuration change, stall, and fail a start with a given error.
- Suites (Swift Testing): `StagingRingTests` (wrap, overrun, mono mix of 1, 2 and 8 channels), `CaptureHistoryTests` (anchors, trim at an instant, 30 s wrap, zeroing), `CaptureHubTests` (demand and state transitions, indicator-relevant start and stop calls on the input, two readers independent, pause of one and its level, no pre-roll, first phoneme, finish through with and without cycles and in the last 2 ms of a cycle, selection ownership and deferral, sleep and wake, format change, service restart, stall once and twice, start retry, idle drain does not wake, meter updates per cycle, gate hook once per edge outside the lock), `PairedVerdictTests` (fixed sample sets), `PairedCaptureCheck` (opt-in), and updated `DictationControllerTests` (finish through the stop instant replaces the tail; the fake ends at once; a `noInputDevice` during recording) and `MicrophoneCaptureTests` (legacy `finishRecording` waits at least 100 ms then ends).
- App tests: `OnboardingModelTests`, `TryItSessionTests` and the Settings tests keep their fake captures; the fakes gain `finishRecording`, which records the host time it was given and then ends the stream as `endRecording()` does.
- Time in tests: the hub's waits come from `CaptureTiming` (D7), so suites pass short values; timing assertions are ordering plus lower bounds, with any upper bound at 1 s or more. No normal-suite test counts paced cycles per second.
- `make test-tsan` runs the hub suites under ThreadSanitizer with the stepped synthetic input.
- No test starts `AVAudioEngine`, reads the input node, requests Microphone access, or uses the network.

## Dependency pins

No new dependency. Checked 2026-12-06 against the repository: `Packages/HaloPlatform/Package.swift` keeps `HaloCore` (local) and KeyboardShortcuts `exact: "3.1.0"` (MIT, https://github.com/sindresorhus/KeyboardShortcuts, pinned by add-dictation) unchanged; `project.yml` and `Package.resolved` do not change. Apple frameworks used, all in the macOS 26.0 SDK this repository builds against (Xcode 26.0.1): AVFAudio (`AVAudioEngine`, `AVAudioSinkNode`, macOS 10.15+), CoreAudio and AudioToolbox (`kAudioOutputUnitProperty_CurrentDevice`, `kAudioHardwarePropertyServiceRestarted`, `kAudioProcessPropertyIsRunningInput`, `AudioObjectAddPropertyListenerBlock`), Synchronization (`Mutex`, `Atomic`, macOS 15+), Darwin Mach semaphores. Nothing is copied from VoiceInk (GPL-3.0) or Hex (MIT, archived); both were studied through reports 02 and 07 only.

## Risks

| # | Risk | Mitigation |
|---|---|---|
| K1 | The sink node on the engine's system aggregate input does not receive cycles on a pinned non-default device, or keeps the input running while prepared, or pinning changes the system default input | Device smoke (task 5.10) checks all three before the app moves, including a run pinned to a non-default input and a default-unchanged check; AUHAL fallback recorded for the lead (D2) |
| K2 | Swift ARC retain and release inside the realtime block (capturing the ring object) | The block captures one `let` reference and touches only atomics and raw storage; retain and release are atomic increments, not locks; TSan run; review checks the block line by line against D3 |
| K3 | `semaphore_signal` on the realtime thread | Already used by add-notch-island's meter wake (T9, judged [M]); it does not block; the alternative (polling) would cost idle CPU |
| K4 | The drain thread is delayed under heavy load (MLX prefill later), so finish through waits longer | User-interactive QoS; finish deadline 50 ms; staging ring holds 1 s; G0 (`make g0`, row 11) measures dictation under load when that harness exists |
| K5 | Two consumers want different devices (Settings picker during a dictation) | D8 defers the change until recording ends; consumers resolve the same setting |
| K6 | The synthetic paired check models the old tap rather than running it | Stated in D12; the device run (D12 item 2) and the real-app run (item 3) pair the real old path; the review counts only those for the gate's device half |
| K7 | Format change mid-session (Bluetooth HFP switch) yields a gap and a converter reset | Same behavior as today's rebuild; readers stay open; test covers 48 to 24 kHz |
| K8 | Removing `captureTail` cuts audio if the stop instant is earlier than the user's last syllable | The stop instant is the release itself, the same instant the old tail started from; the old path delivered up to 100 ms after release, which the trim now excludes; the synthetic paired run checks the last burst on every hub session, and the real-app run (D12 item 3) compares first and last words for every dictation per path and condition and records any difference |
| K9 | Timing-based tests flake on a loaded CI runner or under ThreadSanitizer | Correctness tests are stepped, not timed; the hub's waits are injected through `CaptureTiming` with short test values; timing assertions are ordering and lower bounds, any upper bound at least 1 s; only the opt-in `PairedCaptureCheck` paces in real time or counts cycles per second, and it never runs in CI |
| K10 | Meter values arrive 10 times as often and change the island's visual rhythm | The display links already smooth with `dt`-based followers at their own frame rate; snapshots use fixed readings and do not change |
| K11 | Memory at high device rates | Staging is 1 s at the device rate (768 KB at 192 kHz); history is fixed at 16 kHz |

## Open questions

1. When the device paired run passes, remove `MicrophoneCapture`, its tests, the `insbench` legacy half and `-HaloLegacyCapture` in a follow-up chore, or keep the legacy path until row 16b lands? Default: remove in a `chore: remove legacy microphone capture` change after the lead records the device run; the same change removes the unattached `MeterSinkReceiver` and `MeterSinkState` (D10) with the island's `IslandMeterLink` seam.
2. Stall threshold 500 ms and finish deadline 50 ms are judgment values; the device run may tune them (recorded in Records if changed).
3. Should Diagnostics show the hub's state (Prepared or Running and which consumers demand input)? Not in this change (no UI); a candidate for row 16b, where the visible recording state is a requirement.

## Review decisions

Plan review, 2026-12-06. Applied: per-client level, reading and gate hook (D1, D10); one owner of the device selection, the `.dictation` role, and a same-device select that emits nothing (D1, D8); `CaptureRole` for the drain order (D1, D4); report 15's acceptance in the gate (first and last word, warm real-app condition, a deferred lifecycle run; D12 items 1, 3, 4); the 30 s size credited to the lead and the "falls behind" rule removed (D4, D5); `MeterSinkReceiver` documented and queued for removal (D10, open question 1); a staging-ring shape that compiles (D14); injected timing and lower-bound assertions (D7, D15, K9); input-frame anchor indexes, a mono converter flushed only on stop or rebuild, and a last-2-ms finish test (D4, D5, D7); retry on any start failure with the code logged (D9); the semaphore held directly (D3, D14); `@MainActor client(role:)` (D1, D14); a drain thread that exits with its hub (D4); an immediate finish when paused or stopped (D7); `keyToDeliveredMs` (D12); p50 tolerance for key-down to audio (D12); one `PairedVerdict` function with its own tests (D12); a non-default device and default-unchanged smoke (task 5.10); the stall scenario matched to the controller (D9); one 25 ms finish budget (D7, D12); a gate-hook test (task 5.1); Try it and sleep and wake wiring checks (tasks 4.1, 7.2, 7.3); task text fixes (the old task 9.4's reference, and the 5.7 grep); a two-run `insbench capture --paired` correctness pass (task 9.5). Section 9 of tasks.md was renumbered: `PairedVerdict` is the new 9.1, the old 9.1 to 9.7 are now 9.2 to 9.8, and the lifecycle run is the new 9.9.

Rejected in part:

- "Small task text errors", second half: the finding says `grep captureTail Packages/HaloPlatform/Tests` finds nothing and that the rig keeps the 100 ms default. That is wrong for this tree: `Packages/HaloPlatform/Tests/HaloPlatformTests/DictationFakes.swift` line 435 passes `captureTail: .zero`. Task 6.1 and D7 keep "drop `captureTail: .zero`"; only the reference in the old task 9.4 (now 9.5) is fixed, from 3.4 to 5.9.
Applied with a chosen value:

- Warm gate on `keyToDeliveredMs`: the finding asks to gate the warm condition on it without a bound. The first chunk carries 1,600 samples (100 ms of audio), so the first chunk cannot arrive under 100 ms after key-down on any path; the warm bound is 112 ms (one chunk plus 12 ms), and the cross-path p50 and p95 comparison carries the regression check. The 12 ms `keyToAudioMs` limit stays as a correctness check of the start-instant trim.

## Records

- 2026-12-06 (plan review): the staging-ring shape of D14 (`let address: Int`, pointer rebuilt with `UnsafeMutablePointer<Float>(bitPattern:)`, `Atomic<Int>` indexes, used from a `@Sendable` closure) typechecks with `xcrun swiftc -swift-version 6` (Swift 6.2, Xcode 26.0.1); a `let UnsafeMutablePointer<Float>` property in a `Sendable` final class fails with "has non-Sendable type".
- 2026-12-06 (plan review): the error that `AVAudioEngine.start()` throws when `coreaudiod` is wedged is unverified (report 07 saw `kAudioHardwareNotRunningError` from `AudioOutputUnitStart` in a raw AUHAL client); D9 retries on any start failure other than `noInputDevice` and logs the code, to be recorded here when the case is first seen.
- 2026-12-06 (task 1.1): baseline before any code change, `swift test --package-path Packages/HaloPlatform`: 258 Swift Testing tests in 29 suites passed, 0 failures (XCTest: 0 tests).
- 2026-12-06 (task 1.2): consumers confirmed; `MicrophoneCapture()` in `App/AppDelegate.swift` (2, lines 218 and 301), `App/Dictation/DictationWiring.swift` (1, line 63), `Packages/HaloPlatform/Sources/insbench/Capture.swift` (1, line 33); `captureTail` only in `Dictation/DictationController.swift`. No other match.
- 2026-12-06 (task 2.1): `StagingRing` added; `StagingRingTests` 6 tests pass (1, 2 and 8 channel mix, 3.5 s wrap in order with 0 overruns, a held drain keeping 100 of 150 480-frame cycles with `overruns` 50, `reset()` zeroing). Cycle records carry each cycle's monotonic start sample, so the write index (cycles published) is the single publication point; interleaved buffers are mixed by stride as well as deinterleaved ones.
- 2026-12-06 (task 2.2): `CaptureHistory` added; `CaptureHistoryTests` 6 tests pass. An instant after the newest anchor extrapolates from it (not clamped), because the converter lags the input-frame index and the hub recomputes the index each cycle (D7); with no anchors the index is the next sample to come. Package suite: 270 tests in 31 suites passed (258 baseline plus 12).
- 2026-12-06 (tasks 3.1 to 3.3): `CaptureInput` is `AnyObject, Sendable`, so the hub can hold its input outside its `Mutex` and call `stop` and `tearDown` without it; `EngineInput` keeps the engine in its own `Mutex` (the sink block never takes it) and tears down outside that lock, which is the D14 rule moved into the input. `EngineInput.stop()` stops the IO and calls `prepare()` again, so the hub returns to Prepared without a rebuild. A pinned device that is no longer alive (`kAudioDevicePropertyDeviceIsAlive`) counts as changed for the add-dictation 5.4 unchanged-device rule, the equivalent of the legacy UID lookup failing. The receiver factory is `StagingRing.receiver(writingInto:signalling:)`. `SyntheticInput.deliver` drops cycles while stopped or stalled, as hardware would; a stall lasts until the next `build`. Package suite: 274 tests in 32 suites passed (270 plus 4).
- 2026-12-06 (task 4.1): `MicrophoneCapturing.finishRecording(through:)` added; the legacy `MicrophoneCapture` implements it as a nonisolated async method (100 ms sleep, then `endRecording()`), which satisfies the `@MainActor` requirement. `FakeMicrophone` records each instant in `finishedThrough: [UInt64]` and ends at once; `FakeCapture` records the last one in `finishedThrough: UInt64?`. `MicrophoneCaptureTests` 9 tests pass (the legacy finish took 106 ms); package suite 275 tests in 32 suites passed (274 plus 1). Section check: `make lint`, `make build` and `make smoke` (16 checks) pass; `make test` passed 876 of 884 (8 skipped, 0 failed) on a rerun, after a first run failed only `MainWindowChromeTests` with ScreenCaptureKit `SCStreamErrorDomain` -3811 while another session drove the screen.
- 2026-12-06 (tasks 5.1 to 5.7): `CaptureHub` and `CaptureClient` added; `CaptureHubTests` 29 and `CaptureClientTests` 12 pass, plus `DictationControllerTests.aStalledMicrophoneDuringAHoldEndsLikeALostOne` (0 and 3 chunks). `CaptureInput.build` takes a receiver factory called with the validated format, so the staging ring is sized for the device before the sink is attached. Device lookups go through an internal `CaptureDevices` value (live CoreAudio in the app, fixed answers in tests). A reader's start instant is placed once a drained cycle covers it (`lastCycleEnd` past the instant), so a gap before the next cycle cannot shift it. The finish deadline starts only after the finish is registered, so it can never expire first. A wake rebuilds only a hub that was built before the sleep or that a client demands, so a wake never opens the microphone before the app asked for it. A failed start's 250 ms retry runs on the caller (rare error path). The four log shapes of D13 are the only log lines in `Capture/`, all codes and numbers with `privacy: .public`. Package suite: 317 tests in 34 suites passed.
- 2026-12-06 (task 5.8): `swift test --sanitize=thread` cannot run here through SwiftPM's XCTest helper (dyld: "Sanitizer load violates platform policy" for the toolchain's TSan dylib); with `--disable-xctest` (all these suites are Swift Testing) `StagingRingTests`, `CaptureHistoryTests`, `CaptureHubTests` and `CaptureClientTests` ran 53 tests, passed, with no ThreadSanitizer report.
- 2026-12-06 (task 5.9): `insbench capture --hub --runs <n> [--uid <uid> | --builtin | --nondefault] [--pause]` added; the release build of `insbench` succeeds.
- 2026-12-06 (task 5.10, spike K1, correctness only): `build/capture-hub/smoke.jsonl`. Default input, 5 runs with `--pause`: prepared `isRunningInput` false; `firstSampleMs` 32.70 to 48.31, `deliveredMs` 44.43 to 59.99, `finishMs` 4.63 to 10.94; `pausedRunningInput` false, `pauseJoined` true; `releasedRunningInput` false; `defaultInputUnchanged` true. `--builtin`, 3 runs: every run has a first sample (33.14 to 34.15 ms), released false, default unchanged true. `--nondefault` (a virtual input), 3 runs: first sample 12.81 to 15.36 ms, released false, default unchanged true. None of the D2 fallback triggers fired; the sink node stays.
- 2026-12-06 (section 5 check): `make lint`, `make build` and `make smoke` (16 checks) pass; `make test` passed 918 of 926 (8 skipped, 0 failed).
- 2026-12-06 (task 6.1): `Dependencies.captureTail` and its stored property removed; `stopCapture(_:tail: true)` reads the release instant (`insertionTiming.keyReleaseHostTime`, or now) synchronously, awaits `capture.finishRecording(through:)`, then releases the capture only if no later session took it over. `FakeMicrophone` can hold a finish (`holdFinish`, `releaseFinish()`); `DictationControllerTests.finishEndsTheRecordingThroughTheReleaseInstantBeforeTheTranscript` checks the instant passed, that no `finish` reaches the speech fake and no `stop()` happens while the stream is open, and that both follow its end. `DictationControllerTests` 34 tests pass.
- 2026-12-06 (task 6.2): package suite 318 tests in 34 suites passed (258 baseline plus 60 new).
- 2026-12-06 (section 6 check): `make lint`, `make build`, `make smoke` (16 checks) and `make docs-check` pass; `make test` passed 919 of 927 (8 skipped, 0 failed).
