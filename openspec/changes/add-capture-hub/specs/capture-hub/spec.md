# Spec Delta: capture-hub

## Purpose

Defines Halo's one shared microphone input (`CaptureHub`), its independent readers, its lifecycle, and the paired check that keeps dictation from getting slower when it moves onto the hub (synthesis D32, section 10 row 7a; report 15 "Capture and forgetting").

## ADDED Requirements

### Requirement: One shared microphone input
`Halo.app` SHALL open the microphone only through one `CaptureHub` instance, created once by `AppDelegate`. Dictation, onboarding's Microphone step and Try it, and the Settings microphone meter SHALL each use a `CaptureClient` from that hub (a `MicrophoneCapturing`) obtained with `client(role:)`: dictation with the `.dictation` role, every other consumer with `.standard`. No app source SHALL construct `MicrophoneCapture` except the Debug-only legacy path of the paired check.

#### Scenario: Two consumers share one input
- **WHEN** a `.standard` client (onboarding's meter during its step, or a later reader such as always-on) runs the input and a dictation starts
- **THEN** the process runs one input unit, both clients read from it, and the `.standard` client's level comes from the same input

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
- **WHEN** a dictation ends while a `.standard` client demands input
- **THEN** the input keeps running for that client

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
- **WHEN** the hub is Prepared and no client demands input for 1 s
- **THEN** the drain thread has not woken

#### Scenario: Hub released
- **WHEN** a test releases its last reference to a hub
- **THEN** the hub deinitializes and its drain thread exits

### Requirement: 30 s history in memory
The hub SHALL keep the last 30 s of converted audio (480,000 samples at 16 kHz) with one host-time anchor per IO cycle, whose history index is computed from the cumulative input frame count (input frames times 16,000 divided by the device rate), not from the converter's output count. The history SHALL live only in memory and SHALL be zeroed whenever the input stops.

#### Scenario: History cleared on stop
- **WHEN** the input stops after a dictation
- **THEN** every sample in the history reads 0 and a reader opened next receives no sample captured before the stop

### Requirement: Staging buffers zeroed
The staging ring SHALL be zeroed whenever the input stops and before a build is dropped (sleep, a lost device, a rebuild), and the drain's reused batch buffer SHALL be zeroed whenever the input stops.

#### Scenario: Staging ring cleared when a build is dropped
- **WHEN** the Mac sleeps, or a format change rebuilds the input, while it runs
- **THEN** every sample of the dropped build's staging ring reads 0

### Requirement: Independent readers start at their own instant
A client's recording SHALL be a reader with its own cursor that starts at its start instant (below). A reader SHALL NOT receive a sample captured before that instant; samples inside the IO cycle that contains the instant SHALL be trimmed at sample precision. When the input is already running for another reader, the new reader's first sample SHALL be the one captured at its start instant.

#### Scenario: Dictation joins a running input
- **WHEN** a `.standard` client runs the input and a dictation starts at host time T
- **THEN** the dictation's first sample was captured at T (within one 16 kHz sample), and `firstBufferHostTime` minus the key-down time is at most one IO cycle

#### Scenario: No pre-roll
- **WHEN** a synthetic input plays a tone that ends 200 ms before a reader starts
- **THEN** the reader receives none of the tone

### Requirement: Which instant a recording starts at
The first recording after a client's `start()` SHALL start at the host time that `start()` was called, and a resume after a pause SHALL move the open reader to the resume instant. Any other recording SHALL start at the host time its `beginRecording()` was called. A `start()` on a client that already demands input SHALL move the instant to the new call. Try it SHALL call `start()` on its client at each press before it records.

#### Scenario: A press on a client that already runs
- **WHEN** onboarding's Try it step started its client, the input captured a tone, and the user presses Try it twice in a row after the tone ended
- **THEN** neither recording receives any of the tone, and the second receives nothing of the first

#### Scenario: Re-press while the last dictation finishes
- **WHEN** a dictation is pressed again while the previous session's `finishRecording(through:)` still waits, so its client still demands input
- **THEN** the new recording starts at the new key-down and holds none of the previous utterance, and its `firstBufferHostTime` is not before the new key-down

#### Scenario: Two readers, two instants
- **WHEN** a `.standard` client and a `.dictation` client record from instants about 50 ms apart over one input
- **THEN** each stream starts at its own instant and the samples both streams hold are identical

#### Scenario: First phoneme kept
- **WHEN** a synthetic input starts a burst at the same instant a reader starts
- **THEN** the reader's first 10 ms holds the burst's onset above -20 dBFS

### Requirement: Pause belongs to one reader
`pauseInput()` on a client SHALL release that client's demand and suspend its reader, which drops the samples captured while it is paused and keeps its stream open; `start()` SHALL resume the same stream from the resume instant. Pausing one client SHALL NOT change what another client receives. When no other client demands input, the input SHALL stop while the client is paused.

#### Scenario: Paused dictation with another client running
- **WHEN** a hands-free dictation pauses for 2 s while a `.standard` client runs the input, then resumes
- **THEN** the dictation stream holds no sample from the paused 2 s, the other client's level kept updating, and the dictation stream did not end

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

#### Scenario: A second finish
- **WHEN** a reader's finish waits and a second `finishRecording(through:)` is called on the same reader
- **THEN** the first call returns at once and the second one replaces it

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
`kAudioHardwarePropertyServiceRestarted` SHALL rebuild the input. While running, after the current start's first IO cycle, no IO cycle for the stall timeout (500 ms) SHALL rebuild the input once. A second stall within the repeat window (2 s) of that rebuild, or a rebuilt input that delivers no cycle for the first-cycle timeout, SHALL stop the input and emit `noInputDevice`. These durations and the start retry's delay SHALL come from one internal timing value that tests can shorten.

#### Scenario: Stall
- **WHEN** a synthetic input stops delivering cycles for longer than the stall timeout while running
- **THEN** the hub rebuilds the input once and logs `capture rebuild reason=stalled`

#### Scenario: Stall persists
- **WHEN** the rebuilt input also delivers nothing for the stall timeout after its first cycle, or delivers no cycle for the first-cycle timeout
- **THEN** the input stops and every client receives `noInputDevice`; a recording dictation marks the session `captureLost`, ends as `microphoneUnavailable` if it captured no samples, and otherwise transcribes what it had

### Requirement: Slow start is not a stall
Until a start delivers its first IO cycle, only no cycle for the first-cycle timeout (2 s) SHALL count as a stall, so an input that is slow to start (a Bluetooth input) is never rebuilt for it.

#### Scenario: Slow first cycle
- **WHEN** a started input delivers its first cycle 700 ms after the start, with the standard timing
- **THEN** the hub does not rebuild, no client receives `noInputDevice`, and the recording receives audio

### Requirement: Start retry off the caller
A start that fails with any error other than `noInputDevice` SHALL be logged with its code, and the drain thread SHALL retry it once on a fresh build after 250 ms. The caller's `start()` SHALL return at once with its demand in place, so the hotkey path never waits. If the retry fails too, the input SHALL stop and every client SHALL receive `noInputDevice`.

#### Scenario: coreaudiod not running
- **WHEN** the first start fails (for example with `kAudioHardwareNotRunningError`) and the retry succeeds
- **THEN** the client's `start()` returns normally before the retry, the input runs after it, and the log holds one `capture failed code=<n>` line

#### Scenario: Retry fails
- **WHEN** the first start fails with an error other than `noInputDevice` and the retry fails too
- **THEN** the input is not running and every client receives `noInputDevice`

### Requirement: Meter per IO cycle
The hub SHALL compute `level` (the existing one-pole smoothing) and `meterReading` (`CaptureMeter`, dual band, gate edge, digital silence) from every IO cycle's hardware-rate samples on the drain thread. The hub SHALL call each demanding client's gate-opened hook once on each closed-to-open edge, after releasing its lock.

#### Scenario: Levels follow IO cycles
- **WHEN** a stepped synthetic input delivers 1 s of 512-frame cycles at 48 kHz
- **THEN** `meterReading` was updated at least 90 times

#### Scenario: Gate hook once per edge
- **WHEN** a stepped synthetic input delivers silence, then a burst, then more of the burst, to a demanding client whose hook reads that client's `meterReading`
- **THEN** the hook runs exactly once, and the read inside it returns without deadlock

### Requirement: Paired regression check
The change SHALL ship a paired check that alternates the old capture path and the hub (ABAB, the first path swapped every pair), in the three forms below. The metrics are `keyToAudioMs` (key-down, or start, to the first sample's host time), `keyToDeliveredMs` (key-down, or start, to the first chunk's arrival), `endToInsertMs` (stop to the inserter's result) and, for the hub, `finishMs` (the `finishRecording(through:)` call to the stream's end).

#### Scenario: Device harness
- **WHEN** `insbench capture --paired --runs 2` runs
- **THEN** it prints two run lines, one `legacy` and one `hub`, and one summary line with a `verdict` field

### Requirement: Metrics per form
Each form SHALL report and gate only the metrics it can measure: the synthetic check all four in the cold and warm conditions, the device run the three that need no inserter, and the real app the two numbers its log carries, both cold.

#### Scenario: Synthetic metrics
- **WHEN** `PairedCaptureCheck` (in process) summarizes its sessions
- **THEN** it gates `keyToAudioMs`, `keyToDeliveredMs`, `endToInsertMs` and the hub's `finishMs`, cold and warm

#### Scenario: Device metrics
- **WHEN** `insbench capture --paired` (the real device, no inserter) summarizes its runs
- **THEN** it gates `keyToAudioMs` (start to first sample), `keyToDeliveredMs` and the hub's `finishMs`, cold

#### Scenario: Real-app metrics
- **WHEN** `insbench capture --verdict-real-app <hub.log> <legacy.log>` reads the app's logs from launches without and with the Debug-only `-HaloLegacyCapture YES`
- **THEN** it gates `keyToAudioMs` and `endToInsertMs`, cold

#### Scenario: Real-app verdict from logs
- **WHEN** `insbench capture --verdict-real-app` reads two files of `log show` output, one per path
- **THEN** it prints one summary line from `PairedVerdict` in real-app mode with the `keyToAudioMs` of the `dictation audio` lines and the `endToInsertMs` of the `dictation done` lines, and exits 1 when the verdict is fail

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
Every form of the paired check SHALL pass only when, for each metric that form gates ("Metrics per form"), hub `endToInsertMs` p50 is at most the old path's p50, each latency's hub p95 is at most the old path's p95 plus 2 ms, and the start and delivery rules of "Start and delivery tolerances" hold. The real app SHALL also require hub `endToInsertMs` p50 at most 300 ms and p95 at most 500 ms.

#### Scenario: Regression
- **WHEN** a hub change makes `endToInsertMs` p50 exceed the old path's p50
- **THEN** the summary line reads `"verdict":"fail"` and `PairedCaptureCheck` fails

### Requirement: Start and delivery tolerances
Hub `keyToAudioMs` and `keyToDeliveredMs` p50 SHALL be at most the old path's p50 plus 0.5 ms in the synthetic check, and hub `keyToAudioMs` p50 at most the old p50 plus 2 ms in the real app (cold key-down to first audio is equal by construction, so a strict rule would pass or fail by scheduling noise). On the device, the hub's start p95 SHALL be at most the legacy p95 plus 3 ms and at most 100 ms, and its delivery p50 SHALL be below the legacy p50.

#### Scenario: Synthetic tolerance
- **WHEN** a cold hub `keyToAudioMs` p50 is 0.4 ms above the old path's in synthetic mode, then 0.6 ms above
- **THEN** the first verdict passes and the second fails

### Requirement: Warm and finish limits
With another client already running the input, hub `keyToAudioMs` p95 SHALL be at most 12 ms and hub `keyToDeliveredMs` p95 at most 122 ms (one 100 ms chunk plus two 10.67 ms IO cycles: the cycle that holds the chunk's last sample, and the next one when the converter's look-ahead still holds it). Hub `finishMs` p95 SHALL be at most 25 ms. The verdict SHALL be fail when any of these limits is exceeded.

#### Scenario: Warm limit exceeded
- **WHEN** warm hub `keyToAudioMs` p95 is 13 ms
- **THEN** the summary line reads `"verdict":"fail"`

### Requirement: Capture privacy and logging
Hub log lines SHALL carry codes and numbers only: `capture state=<off|prepared|running|asleep>`, `capture rebuild reason=<deviceChanged|formatChanged|serviceRestarted|stalled|selection>`, `capture overrun cycles=<n>` and `capture failed code=<OSStatus>`; never a device name, UID, sample value or audio. The `captureClose` signpost on `HaloLog.signposter` SHALL span `finishRecording(through:)`. No audio SHALL be written to disk by the hub.

#### Scenario: Log check
- **WHEN** a dictation runs on the hub and the log is read with the subsystem predicate
- **THEN** no capture line contains a device name or UID

### Requirement: Tests never open the microphone
Hub tests SHALL inject a synthetic `CaptureInput` that calls the same receiver path the sink block uses, and SHALL NOT start `AVAudioEngine`, touch the input node, or request Microphone access. Correctness tests SHALL step the synthetic input deterministically and pass shortened hub timing values; their timing assertions SHALL be ordering and lower bounds, with any upper bound at 1 s or more.

#### Scenario: Suite runs without a microphone
- **WHEN** `swift test --package-path Packages/HaloPlatform` runs on a Mac with no input device
- **THEN** every hub test passes

### Requirement: Real-time pacing is opt-in or named
Only `PairedCaptureCheck` SHALL count cycles per second. Only it, the synthetic input's paced-mode test and the hub's slow-start test SHALL pace the synthetic input in real time.

#### Scenario: A correctness test steps its input
- **WHEN** a hub correctness test other than the slow-start test feeds audio
- **THEN** it steps the synthetic input and asserts no cycle rate
