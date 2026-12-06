# Spec Delta: capture-hub

## Purpose

Defines Halo's one shared microphone input (`CaptureHub`), its independent readers, its lifecycle, and the paired check that keeps dictation from getting slower when it moves onto the hub (synthesis D32, section 10 row 7a; report 15 "Capture and forgetting").

## ADDED Requirements

### Requirement: One shared microphone input
`Halo.app` SHALL open the microphone only through one `CaptureHub` instance, created once by `AppDelegate`. Dictation, onboarding's Microphone step and Try it, and the Settings microphone meter SHALL each use a `CaptureClient` from that hub (a `MicrophoneCapturing`) obtained with `client(role:)`: dictation with the `.dictation` role, every other consumer with `.standard`. No app source SHALL construct `MicrophoneCapture` except the Debug-only legacy path of the paired check.

#### Scenario: Two consumers share one input
- **WHEN** the Settings meter is running and a dictation starts
- **THEN** the process runs one input unit, both clients read from it, and the level the Settings meter shows comes from the same input

#### Scenario: No private engine in the app
- **WHEN** `grep -rn 'MicrophoneCapture()' App` runs on this change
- **THEN** the only match is inside an `#if DEBUG` block that the `-HaloLegacyCapture` launch argument selects

### Requirement: Realtime sink input
The hub's live input SHALL be the `AVAudioEngine` input node, pinned to the selected device with `kAudioOutputUnitProperty_CurrentDevice` before its format is read and validated, and connected to an `AVAudioSinkNode` at the input's hardware format, whose receiver block runs once per IO cycle.

#### Scenario: Pinned device
- **WHEN** the hub builds its input for a selected device that is not the system default
- **THEN** the unit is pinned before the format is read, the system default input does not change, and a format of 0 Hz or 0 channels throws `noInputDevice` before the sink is connected

#### Scenario: Device smoke on a non-default input
- **WHEN** `insbench capture --hub --nondefault` runs on a Mac with more than one input
- **THEN** every run reports a first sample and the line `{"defaultInputUnchanged":true}` is printed, without any device name or UID

### Requirement: No installTap
No Swift source other than `Packages/HaloPlatform/Sources/HaloPlatform/MicrophoneCapture.swift` SHALL call `installTap` or `installAudioTap`. `make lint` SHALL run guard 13 (`noInstallTap`), which fails on any other occurrence.

#### Scenario: A tap outside the legacy file
- **WHEN** a Swift file under `Packages/HaloPlatform/Sources/HaloPlatform/Capture/` contains `installTap(`
- **THEN** `make lint` fails naming guard 13 and the file

#### Scenario: Clean tree
- **WHEN** `make lint` runs on this change
- **THEN** it prints `ok noInstallTap`

### Requirement: Prepared at idle, running only on demand
The hub SHALL be Prepared (engine built, sink attached, `AVAudioEngine.prepare()` called, input not running) whenever Microphone is granted, a device exists, no client demands input and the Mac is awake. The input SHALL run while at least one client demands it (a client's `start()` until its `stop()` or `pauseInput()`). When the last demand ends, the hub SHALL stop the audio unit, zero its buffers and return to Prepared without blocking the main actor on the hotkey path.

#### Scenario: Idle indicator off
- **WHEN** the hub is Prepared and no client has started
- **THEN** the process's CoreAudio object reports `kAudioProcessPropertyIsRunningInput` as 0

#### Scenario: Last reader leaves
- **WHEN** a dictation ends while no other client demands input
- **THEN** the input stops, `kAudioProcessPropertyIsRunningInput` reads 0 within 500 ms, and the hub is Prepared again

#### Scenario: Another reader keeps the input
- **WHEN** a dictation ends while the Settings meter is running
- **THEN** the input keeps running for the meter

### Requirement: Realtime block discipline
The sink receiver block SHALL be created in a `nonisolated` static function and SHALL only mix the cycle's channels to mono into a preallocated single-producer single-consumer staging ring, store the cycle's host time and frame count, publish the write index atomically and signal the hub's Mach semaphore. It SHALL NOT take a lock, allocate, create a Swift array, call Objective-C, log, or await. On a full ring it SHALL drop the cycle and count an overrun atomically.

#### Scenario: Staging ring wrap
- **WHEN** a test writes 3.5 s of cycles through the receiver path into a 1 s staging ring while the drain consumes them
- **THEN** the drain reads every sample in order across the wrap and the overrun counter stays 0

#### Scenario: Drain falls behind
- **WHEN** a test writes 1.5 s of cycles while the drain is held
- **THEN** the cycles that do not fit are dropped whole, the overrun counter equals the dropped cycle count, and the samples already staged are intact

### Requirement: Staging ring without unchecked sendability
The staging ring SHALL be `Sendable` without `@unchecked Sendable` or `nonisolated(unsafe)`, and the hub SHALL create its Mach semaphore once as a value that the receiver block captures, so the block never reads it through a lock.

#### Scenario: No unchecked escape hatches
- **WHEN** `grep -rn -e '@unchecked Sendable' -e 'nonisolated(unsafe)' Packages/HaloPlatform/Sources/HaloPlatform/Capture` runs
- **THEN** it prints nothing

### Requirement: Drain thread
One drain thread named `halo.capture` at user-interactive QoS SHALL wake on the semaphore, update the meter from the new hardware-rate samples, convert them once to 16 kHz mono Float32 with one shared converter, append them to the history, and push the new samples to every open reader, `.dictation` readers before `.standard` readers. The shared converter SHALL be flushed only when the input stops or rebuilds.

#### Scenario: Two readers, one conversion
- **WHEN** two clients record while a stepped synthetic input delivers 1 s of cycles
- **THEN** both readers receive the same 16 kHz samples from their own start instants on

### Requirement: Drain thread lifetime
While the input is stopped the drain thread SHALL wait with no timeout. The thread SHALL hold its hub weakly and exit when the hub is released.

#### Scenario: Idle costs nothing
- **WHEN** the hub is Prepared for 60 s
- **THEN** the drain thread has not woken

#### Scenario: Hub released
- **WHEN** a test releases its last reference to a hub
- **THEN** the hub deinitializes and its drain thread exits

### Requirement: 30 s history in memory
The hub SHALL keep the last 30 s of converted audio (480,000 samples at 16 kHz) with one host-time anchor per IO cycle, whose history index is computed from the cumulative input frame count (input frames times 16,000 divided by the device rate), not from the converter's output count. The history SHALL live only in memory and SHALL be zeroed whenever the input stops.

#### Scenario: History cleared on stop
- **WHEN** the input stops after a dictation
- **THEN** every sample in the history reads 0 and a reader opened next receives no sample captured before the stop

### Requirement: Independent readers start at their own instant
A client's recording SHALL be a reader with its own cursor that starts at the host time its `start()` was called (or its resume after a pause). A reader SHALL NOT receive a sample captured before that instant; samples inside the IO cycle that contains the instant SHALL be trimmed at sample precision. When the input is already running for another reader, the new reader's first sample SHALL be the one captured at its start instant.

#### Scenario: Dictation joins a running input
- **WHEN** the Settings meter runs the input and a dictation starts at host time T
- **THEN** the dictation's first sample was captured at T (within one 16 kHz sample), and `firstBufferHostTime` minus the key-down time is at most one IO cycle

#### Scenario: No pre-roll
- **WHEN** a synthetic input plays a tone that ends 200 ms before a reader starts
- **THEN** the reader receives none of the tone

#### Scenario: First phoneme kept
- **WHEN** a synthetic input starts a burst at the same instant a reader starts
- **THEN** the reader's first 10 ms holds the burst's onset above -20 dBFS

### Requirement: Pause belongs to one reader
`pauseInput()` on a client SHALL release that client's demand and suspend its reader, which drops the samples captured while it is paused and keeps its stream open; `start()` SHALL resume the same stream from the resume instant. Pausing one client SHALL NOT change what another client receives. When no other client demands input, the input SHALL stop while the client is paused.

#### Scenario: Paused dictation with the meter running
- **WHEN** a hands-free dictation pauses for 2 s while the Settings meter runs the input, then resumes
- **THEN** the dictation stream holds no sample from the paused 2 s, the meter's level kept updating, and the dictation stream did not end

### Requirement: A client's level follows its own demand
A client SHALL expose the hub's `level` and `meterReading` only while it holds a demand. A client that holds no demand SHALL report the floor `level` and the empty `meterReading` (both bands at the floor, gate closed, no digital silence), as the legacy capture does after `pauseInput()` or `stop()`.

#### Scenario: Paused client reads the floor
- **WHEN** a dictation client pauses while a meter client keeps the input running with a tone
- **THEN** the paused client's `level` reads the floor and its `meterReading` is the empty reading on every read while paused, and the meter client's `level` keeps changing

#### Scenario: Paused dictation alone
- **WHEN** a hands-free dictation pauses and no other client runs
- **THEN** the input stops and `kAudioProcessPropertyIsRunningInput` reads 0 while paused

### Requirement: Finish through an instant
`MicrophoneCapturing` SHALL offer `finishRecording(through hostTime: UInt64) async`. The hub client SHALL end its stream once the drain has converted and delivered every sample captured up to `hostTime`, or after the finish deadline (50 ms) if the input delivers nothing, flushing the last partial chunk first and excluding samples captured after `hostTime`.

#### Scenario: Normal stop
- **WHEN** a stepped synthetic input runs 512-frame cycles at 48 kHz and a reader finishes through instant T
- **THEN** the stream ends after the cycle that covers T is drained and holds exactly the samples captured up to T

#### Scenario: Release at the end of a cycle
- **WHEN** a reader finishes through an instant that falls in the last 2 ms of an IO cycle
- **THEN** the stream holds every sample up to that instant, including those the converter had kept back, and none after it

#### Scenario: Stalled input at stop
- **WHEN** the input delivers no cycle after T
- **THEN** the stream ends no earlier than the finish deadline after the call, with the samples it had

### Requirement: Finish budget
The finish SHALL take at most 25 ms at p95 from the `finishRecording(through:)` call to the stream's end, measured by the paced synthetic paired run and the device paired run.

#### Scenario: Finish budget
- **WHEN** the paced synthetic paired run records `finishMs` for every hub session
- **THEN** its p95 is at most 25 ms

### Requirement: Finish at once when nothing can arrive
When the reader is paused or the input is not running, `finishRecording(through:)` SHALL end the stream at once with what the reader has, without waiting for the deadline.

#### Scenario: Paused at stop
- **WHEN** a paused hands-free reader finishes through instant T
- **THEN** the stream ends at once, without waiting for the deadline

### Requirement: No fixed capture tail
`DictationController` SHALL finish a stopped session's recording with `finishRecording(through:)` at the stop instant, and its `captureTail` dependency SHALL be removed. Try it SHALL end its recording the same way. The legacy `MicrophoneCapture` SHALL implement `finishRecording(through:)` as its previous behavior: wait 100 ms, then end the recording.

#### Scenario: Dictation stop
- **WHEN** a push-to-talk session is released
- **THEN** the controller calls `finishRecording(through:)` with the release instant and asks for the transcript only after the stream ended

#### Scenario: Try it keeps its last chunk
- **WHEN** Try it's key is released while audio is still pending in the capture
- **THEN** Try it calls `finishRecording(through:)` with a host time at or after the release, and the last pending chunk reaches the speech service

### Requirement: Device selection with dictation priority
The hub SHALL capture from one device and SHALL never change the system default input. A different selection made while any reader records SHALL take effect when the last recording reader finishes; otherwise the hub SHALL rebuild on the new device at once, keep running if it was running, and emit `deviceChanged` to every client.

#### Scenario: Picker change during a dictation
- **WHEN** the Settings microphone picker changes the device while a dictation records
- **THEN** the dictation keeps its device until it finishes, and the hub then rebuilds on the new device

### Requirement: Dictation owns the device
The `.dictation` client's `select(deviceUID:)`, called by `DictationController.prepareCapture()` with the dictation picker's resolution (`MicrophoneSelection.resolve`, unchanged), SHALL set the hub's device. A `.standard` client's `select` SHALL NOT change the device while a `.dictation` client exists. Selecting the device that is already selected SHALL be a no-op that emits nothing.

#### Scenario: A meter cannot move the dictation device
- **WHEN** a `.standard` client selects a different device while the hub is Prepared on the dictation client's device, and a dictation then starts
- **THEN** the hub does not rebuild, emits no `deviceChanged`, and the dictation records from the dictation client's device

#### Scenario: Same device selected again
- **WHEN** the dictation client selects the device that is already selected
- **THEN** the hub does not rebuild and no client receives `deviceChanged`

### Requirement: Sleep and wake
`systemWillSleep()` SHALL stop and tear down the input and keep readers open; `systemDidWake()` SHALL prepare the input again and restart it if a client still demands input. The app SHALL call both from its `NSWorkspace` sleep and wake observers.

#### Scenario: Wake with a meter open
- **WHEN** the Mac wakes while the Settings meter is visible
- **THEN** the hub prepares and restarts the input and the meter updates again

### Requirement: Device and format changes
An `AVAudioEngineConfigurationChange` that moves the device or its format SHALL rebuild the input on the new format, keep every reader's stream open and emit `deviceChanged` to every client. The change that pinning the unit posts by itself SHALL NOT rebuild. A rebuild that finds no device SHALL stop the input and emit `noInputDevice`.

#### Scenario: Format change mid-dictation
- **WHEN** a synthetic input switches from 48 kHz to 24 kHz while a reader records
- **THEN** the reader's stream stays open, its samples remain 16 kHz, and every client receives `deviceChanged`

### Requirement: Service restarts and stalls
`kAudioHardwarePropertyServiceRestarted` SHALL rebuild the input. While running, no IO cycle for the stall timeout (500 ms) SHALL rebuild the input once; a second stall within the repeat window (2 s) of that rebuild SHALL stop the input and emit `noInputDevice`. A start that fails with any error other than `noInputDevice` SHALL be logged with its code and retried once after 250 ms before the error is thrown. These durations SHALL come from one internal timing value that tests can shorten.

#### Scenario: Stall
- **WHEN** a synthetic input stops delivering cycles for longer than the stall timeout while running
- **THEN** the hub rebuilds the input once and logs `capture rebuild reason=stalled`

#### Scenario: Stall persists
- **WHEN** the rebuilt input also delivers nothing for the stall timeout
- **THEN** the input stops and every client receives `noInputDevice`; a recording dictation marks the session `captureLost`, ends as `microphoneUnavailable` if it captured no samples, and otherwise transcribes what it had

#### Scenario: coreaudiod not running
- **WHEN** the first start fails (for example with `kAudioHardwareNotRunningError`) and the retry succeeds
- **THEN** the client's `start()` returns normally and the log holds one `capture failed code=<n>` line

### Requirement: Meter per IO cycle
The hub SHALL compute `level` (the existing one-pole smoothing) and `meterReading` (`CaptureMeter`, dual band, gate edge, digital silence) from every IO cycle's hardware-rate samples on the drain thread. The hub SHALL call each demanding client's gate-opened hook once on each closed-to-open edge, after releasing its lock.

#### Scenario: Levels follow IO cycles
- **WHEN** a stepped synthetic input delivers 1 s of 512-frame cycles at 48 kHz
- **THEN** `meterReading` was updated at least 90 times

#### Scenario: Gate hook once per edge
- **WHEN** a stepped synthetic input delivers silence, then a burst, then more of the burst, to a demanding client whose hook reads that client's `meterReading`
- **THEN** the hook runs exactly once, and the read inside it returns without deadlock

### Requirement: Paired regression check
The change SHALL ship a paired check that alternates the old capture path and the hub (ABAB, the first path swapped every pair) and reports per run `keyToAudioMs` (key-down to the first sample's host time), `keyToDeliveredMs` (key-down to the first chunk's arrival), `endToInsertMs` (stop to the inserter's result) and, for the hub, `finishMs`. It SHALL come in three forms: `PairedCaptureCheck`, `insbench capture --paired`, and the Debug-only `-HaloLegacyCapture YES` app argument.

#### Scenario: Device harness
- **WHEN** `insbench capture --paired --runs 2` runs
- **THEN** it prints two run lines, one `legacy` and one `hub`, and one summary line with a `verdict` field

### Requirement: One verdict function
The percentiles and the verdict of every form of the paired check SHALL be computed by one pure function, `PairedVerdict`, shared by `PairedCaptureCheck` and `insbench`, and tested in the normal suite with fixed sample sets.

#### Scenario: Verdict on fixed samples
- **WHEN** `PairedVerdictTests` feed fixed sample sets to `PairedVerdict`
- **THEN** a hub `endToInsertMs` p50 above the old p50 gives fail, a warm hub `keyToAudioMs` p95 of 13 ms gives fail, a hub p95 within the old p95 plus 2 ms gives pass, and the device start rule allows plus 3 ms

### Requirement: Synthetic paired check
`PairedCaptureCheck` SHALL drive the real `DictationController` with fake keys, a transcriber that answers at once and the test inserter, over a synthetic input (48 kHz, 512-frame cycles, 48 ms simulated start), with the old path modelled by the measured tap cadence (4,800-frame buffers) and its 100 ms tail, for 40 pairs cold and 40 pairs with another client running the input. It SHALL run only when `HALO_PAIRED_CAPTURE=1`, never in CI.

#### Scenario: Synthetic paired run
- **WHEN** `HALO_PAIRED_CAPTURE=1 HALO_PAIRED_OUT=<file> swift test --package-path Packages/HaloPlatform --filter PairedCaptureCheck` runs
- **THEN** it writes one JSON line per session and a summary line with `"verdict":"pass"`, and the test passes

#### Scenario: Not in CI
- **WHEN** `make test` runs without `HALO_PAIRED_CAPTURE`
- **THEN** `PairedCaptureCheck` is skipped

### Requirement: Recall in the paired check
Each session of `PairedCaptureCheck` SHALL record whether its first and its last tone burst reached the stream, and the check SHALL fail unless every hub session kept both (first-phoneme and last-word recall, report 15).

#### Scenario: Recall recorded
- **WHEN** the synthetic paired run finishes
- **THEN** every session line carries `firstBurst` and `lastBurst`, and the summary line carries `"recall":"pass"` only when both are true on every hub session

### Requirement: Dictation never gets slower
Every form of the paired check SHALL pass only when hub `endToInsertMs` p50 is at most the old path's p50, hub `keyToAudioMs` and `keyToDeliveredMs` p50 are at most the old path's p50 plus 0.5 ms in the synthetic check and plus 2 ms in the real app (cold key-down to first audio is equal by construction, so a strict rule would pass or fail by scheduling noise), and for each latency hub p95 is at most the old path's p95 plus 2 ms (plus 3 ms for the real device's start, add-dictation task 5.4).

#### Scenario: Regression
- **WHEN** a hub change makes `endToInsertMs` p50 exceed the old path's p50
- **THEN** the summary line reads `"verdict":"fail"` and `PairedCaptureCheck` fails

### Requirement: Warm and finish limits
With another client already running the input, hub `keyToAudioMs` p95 SHALL be at most 12 ms and hub `keyToDeliveredMs` p95 at most 112 ms (one 100 ms chunk plus 12 ms). Hub `finishMs` p95 SHALL be at most 25 ms. The verdict SHALL be fail when any of these limits is exceeded.

#### Scenario: Warm limit exceeded
- **WHEN** warm hub `keyToAudioMs` p95 is 13 ms
- **THEN** the summary line reads `"verdict":"fail"`

### Requirement: Capture privacy and logging
Hub log lines SHALL carry codes and numbers only: `capture state=<off|prepared|running|asleep>`, `capture rebuild reason=<deviceChanged|formatChanged|serviceRestarted|stalled|selection>`, `capture overrun cycles=<n>` and `capture failed code=<OSStatus>`; never a device name, UID, sample value or audio. The `captureClose` signpost on `HaloLog.signposter` SHALL span `finishRecording(through:)`. No audio SHALL be written to disk by the hub.

#### Scenario: Log check
- **WHEN** a dictation runs on the hub and the log is read with the subsystem predicate
- **THEN** no capture line contains a device name or UID

### Requirement: Tests never open the microphone
Hub tests SHALL inject a synthetic `CaptureInput` that calls the same receiver path the sink block uses, and SHALL NOT start `AVAudioEngine`, touch the input node, or request Microphone access. Correctness tests SHALL step the synthetic input deterministically and pass shortened hub timing values; their timing assertions SHALL be ordering and lower bounds, with any upper bound at 1 s or more. Only `PairedCaptureCheck` paces the input in real time or counts cycles per second.

#### Scenario: Suite runs without a microphone
- **WHEN** `swift test --package-path Packages/HaloPlatform` runs on a Mac with no input device
- **THEN** every hub test passes
