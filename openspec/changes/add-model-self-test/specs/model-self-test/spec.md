# Spec Delta: model-self-test

## Purpose

Defines how Halo proves each downloaded, SHA-256 verified model runs on this Mac before Try it uses it: a fixed sample through the real model, timed, shown on the onboarding ledger and in Settings › Models, with plain failure words, Check Again, a route around a failed speech engine and a speech fallback (owner request 2026-12-07; synthesis row 6a; reports 09 and 16).

## ADDED Requirements

### Requirement: Speech models are checked with a fixed sample
For an installed Parakeet model whose engine the speech service reports ready, Halo SHALL open a `selfTest` session pinned to that engine in English, append the fixed sentence `ModelSelfTestSample.sentence` as 16 kHz mono PCM, finish the session, and record a pass only when `ModelSelfTestCheck.transcriptPasses` accepts the transcript (at least 70 percent of the expected words in order).

#### Scenario: A good transcript passes
- **WHEN** the service returns "This short sentence checks that speech recognition works on this computer."
- **THEN** the check records `passed` with the measured `finishSession` milliseconds and the engine

#### Scenario: A wrong transcript fails
- **WHEN** the service returns an empty transcript or one that shares fewer than 8 of the 11 expected words in order
- **THEN** the check records `failed(transcriptMismatch)` and no time is shown

#### Scenario: The engine never becomes ready
- **WHEN** a status read reports the engine `failed`, or it is still loading after 180 s
- **THEN** the check records `loadFailed` or `loadTimedOut`

### Requirement: Waiting for an engine never restarts its load
While a check waits for an engine, Halo SHALL call `prepare()` at most once per check and then read the service's status with the `status` request, which SHALL start no load. A failed load SHALL therefore stay visible as `failed` until Check Again.

#### Scenario: A failed load is seen at once
- **WHEN** Parakeet Ultra's load fails and the check reads the status
- **THEN** the status reports `failed`, the check records `loadFailed`, and the service starts no new load of Ultra

### Requirement: The cleanup model is checked with a fixed input
For an installed S1-mini that the speech service reports ready, Halo SHALL run `ModelSelfTestSample.cleanupInput` through `CleanupPipeline.run` on the model route twice through `SpeechServiceClient.cleanup`: an untimed warm-up with a 2,000 ms deadline, then a timed request with a 1,000 ms deadline. It SHALL record a pass only when the timed outcome's route is `model`. The check's model call SHALL NOT go through the app's gated `DictationCleaner`.

#### Scenario: The model answers and the guard accepts
- **WHEN** the model returns text that the output guard accepts on both requests
- **THEN** the check records `passed` with the second model call's measured milliseconds

#### Scenario: The model misses its deadline or trips the guard
- **WHEN** the outcome's route is `rules` with reason `deadline`, `guardTripped`, `modelFailed` or `modelNotReady`
- **THEN** the check records `failed(cleanupFailed)`

#### Scenario: Check Again after a failed cleanup check
- **WHEN** S1-mini's check failed and the user presses Check Again
- **THEN** the check's requests reach the service and a good answer records `passed`

### Requirement: The sample audio is synthesized on this Mac and never shipped
The speech sample SHALL be produced at run time by `SelfTestSpeechSample` with `AVSpeechSynthesizer` and an English system voice, into memory only, converted to 16 kHz mono Float32. Its buffer callback SHALL be correct on any thread. The app bundle SHALL contain no recorded speech sample, the check SHALL NOT use the microphone, and the sample SHALL be discarded after each check.

#### Scenario: No audio file in the bundle
- **WHEN** `find build/DerivedData/Build/Products/Debug/Halo.app \( -name '*.wav' -o -name '*.aiff' -o -name '*.caf' -o -name '*.m4a' \)` runs after `make build`
- **THEN** it prints nothing

#### Scenario: No English voice
- **WHEN** no system voice with an English language exists and the engine is ready
- **THEN** the check records `passed` with no time and begins no session, the row reads `ready` without a time, and the log line `selfTest sample=unavailable` is written

#### Scenario: Callback off the main thread
- **WHEN** the synthesizer delivers its buffers, and a second end-of-stream buffer, on a background thread
- **THEN** the sample is complete and the waiting call resumes exactly once

### Requirement: A separate session kind that never replaces another
`SpeechSessionKind` SHALL include `selfTest`. The speech service SHALL give it its own session slot and SHALL schedule its Core ML work on `AneJobKind.historyPass`, so a dictation final queued behind it runs first. `finishSession(kind: .selfTest)` SHALL NOT emit the `endOfSpeechToText` signpost.

#### Scenario: A retry and a check at once
- **WHEN** a `history` session and a `selfTest` session are open together
- **THEN** both stay open and each finishes with its own transcript

#### Scenario: A dictation final preempts the check
- **WHEN** a dictation final is queued while a self-test job runs on the scheduler
- **THEN** the final runs before any further self-test job

### Requirement: Never starts during dictation or Try it
A sample run or cleanup request SHALL NOT start while the dictation guard is held (from `keyDown` until 1 s after the matching `settled`) or while Try it is listening or transcribing.

#### Scenario: Try it is recording
- **WHEN** a model becomes ready while Try it is listening
- **THEN** the check waits and logs `selfTest deferred model=<id> reason=tryIt`

### Requirement: A key press stops or discards a running check
When the guard becomes held while a speech check's session is appending, Halo SHALL cancel that session on the main actor as soon as the change arrives, sending nothing that the hotkey path awaits. A result that overlapped the guard being held SHALL be dropped, and the check SHALL run again after the guard releases.

#### Scenario: Key pressed while the check appends
- **WHEN** the guard becomes held while the check has a session open and its finish is not sent
- **THEN** `cancelSession` is sent for that session, `selfTest cancelled model=<id> reason=keyDown` is logged, and the check runs again after the guard releases

#### Scenario: Key pressed during the finish
- **WHEN** the guard becomes held after the check sent `finishSession`
- **THEN** the check's result is dropped and the check runs again after the guard releases

### Requirement: When checks run
A check SHALL run once after an install of the model completes in this process (`ResourceCoordinator.installCompletions` increases), once at launch for an installed model with no stored result, once at launch when the stored stamp (OS build, app `CFBundleVersion`, model revision) differs from the current one, and on Check Again.

#### Scenario: After an OS update
- **WHEN** Halo launches and the stored stamp's OS build differs from `kern.osversion`
- **THEN** the check runs once, the in-between state shows while the engine compiles, and the new result is stored with the current stamp

### Requirement: Re-hashing never starts a check
The launch `refresh()` and Settings › Models Verify Now SHALL NOT start a check. A stored result with a matching stamp SHALL be shown at launch without running a check.

#### Scenario: An unchanged launch
- **WHEN** Halo launches with a stored passed result whose stamp matches, and `refresh()` moves the model through `verifying` to `ready`
- **THEN** no check runs and the row shows `ready` with the stored time

#### Scenario: Verify Now
- **WHEN** the user presses Verify Now for a model with a matching stored result
- **THEN** the files are hashed again and no check runs

### Requirement: Check order favors the routed speech engine
Sample runs SHALL go one at a time. A model SHALL join the run queue only when its engine reports ready. The engine that Try it and dictation route to SHALL run before any other queued model, and the rest SHALL follow the service's load order (Parakeet Ultra, Parakeet v2, S1-mini).

#### Scenario: S1-mini is ready first
- **WHEN** S1-mini's engine is ready and waiting for quiet, and Parakeet Ultra's engine becomes ready before S1-mini's run starts
- **THEN** Parakeet Ultra's sample run starts first

### Requirement: Results are stored without user data
Each result SHALL be stored in UserDefaults key `models.selfTest` as the model id, the stamp, and either a pass with milliseconds and engine or a failure code. No transcript, cleanup output, audio or voice name SHALL be stored or logged.

#### Scenario: Stored record contents
- **WHEN** a check passes
- **THEN** the stored JSON for that model holds only the id, the stamp fields, `milliseconds` and `engine`

### Requirement: The ledger shows the check
On the onboarding plate's ledger, a ready model SHALL show a still track while it waits its turn; while its own check runs it SHALL show, after 300 ms, a graphite segment travelling the 2 pt track and, from 3 s, the elapsed time in Martian Mono. When the check passed the row SHALL show `ready · <s> s` in Martian Mono with its SHA-256 hallmark. Under Reduce Motion the segment SHALL NOT move.

#### Scenario: Passed row
- **WHEN** Parakeet Ultra's check passed in 71 ms
- **THEN** the row's status reads `ready · 0.07 s`, the hallmark reads `on this Mac · SHA-256 <8 hex>`, and its help tag says it was checked on this Mac with a built-in sentence and nothing was recorded

#### Scenario: Checking row
- **WHEN** the check has run for 7 s
- **THEN** the status reads `0:07`, the track shows the travelling segment, and VoiceOver reads "Checking on this Mac"

#### Scenario: Queued row
- **WHEN** Parakeet v2 is waiting while Parakeet Ultra's check runs
- **THEN** v2's row shows the still track and no timer

### Requirement: A failed check is not a failed download
A ledger row whose check failed SHALL use a check-failed phase, distinct from a download failure, with the failure sentence and Check Again, and SHALL NOT offer Try Again (which downloads again).

#### Scenario: Failed row
- **WHEN** Parakeet Ultra's check failed with `transcriptMismatch` and no other engine has passed
- **THEN** the row reads "Parakeet Ultra didn't pass its check on this Mac." with Check Again and no Try Again

### Requirement: Settings › Models shows the same state
Settings › Models SHALL show, for each installed model, "Ready" with the measured time and "on this Mac" in Martian Mono, "Checking on this Mac" with the same track while a check runs, or the failure sentence with Check Again and, for a speech model, the fallback button when one is offered. The engine status line SHALL name the engine Automatic actually uses.

#### Scenario: Settings after a pass
- **WHEN** S1-mini's timed (second) cleanup request took 190 ms
- **THEN** its row reads "Ready" followed by `0.19 s on this Mac`

### Requirement: A failed speech engine is routed around
With the dictation engine choice on Automatic, when the engine the routing table picks for English has a failed latest check, dictation and Try it SHALL pass the first later engine in routing order (Parakeet v2, then Apple Speech) whose latest check passed as the preferred engine, without writing any setting, and the failed row SHALL say which engine dictation uses. When the failed engine later passes, Automatic SHALL route to it again.

#### Scenario: Ultra failed and v2 passed
- **WHEN** Ultra's check failed, v2's check passed, the engine choice is Automatic, and the user dictates in English
- **THEN** the dictation session's preferred engine is Parakeet v2 and Ultra's row reads "Parakeet Ultra didn't pass its check on this Mac, so dictation uses Parakeet v2" with v2's time

#### Scenario: Ultra passes later
- **WHEN** Ultra's Check Again passes after the route-around
- **THEN** the next dictation's preferred engine is nil (Automatic routes to Ultra) and the engine choice setting was never changed

### Requirement: A pinned engine is honored
An engine the user chose in Settings › Models SHALL be used even when its check failed, and its row SHALL say that dictation still uses it because it is chosen in Settings.

#### Scenario: Ultra pinned and failed
- **WHEN** the engine choice is Parakeet Ultra and Ultra's check failed
- **THEN** the dictation session's preferred engine is Parakeet Ultra and the row says dictation still uses it

### Requirement: Speech fallback button
When a speech model's check failed and no later engine has passed, Halo SHALL offer "Use Parakeet v2" if v2 is installed and not yet checked, else "Use Apple Speech" if Apple's English is installed and has not failed, else no fallback. Choosing it SHALL check that engine first; on a pass the route-around SHALL use it.

#### Scenario: Fallback to Apple Speech
- **WHEN** Ultra failed, v2 is installed and failed, Apple has English, and the user presses "Use Apple Speech"
- **THEN** an Apple Speech check runs, the row shows "Checking Apple Speech" with the track, and on a pass the next dictation's preferred engine is Apple Speech

### Requirement: Try it uses what passed
Try it SHALL wait while the engine it would route to is being checked, SHALL name that engine in its waiting and failure copy, SHALL show its engine-failed state with the ledger's failure wording when that engine failed and nothing later passed, SHALL make the fallback button its primary action when one is offered, and SHALL record into an engine only after its check passed.

#### Scenario: Check still running
- **WHEN** the user reaches Try it while Ultra's check runs
- **THEN** Try it shows its waiting state and its key and button do not start a recording

#### Scenario: Waiting on Parakeet v2
- **WHEN** Try it routes to Parakeet v2 and v2's check runs
- **THEN** the waiting line reads "Parakeet v2 is starting on this Mac. The first start takes up to a minute."

### Requirement: A failed cleanup check keeps dictation on the rules
While S1-mini's latest check is failed, the app's `DictationCleaner` SHALL answer `modelNotReady` without an XPC call, so dictation, Try it and history's Retry use the rules.

#### Scenario: Dictation after a failed cleanup check
- **WHEN** S1-mini's check failed and the user dictates 12 English words with cleanup on
- **THEN** no cleanup request reaches the service and the dictation's cleanup reason is `modelNotReady`

### Requirement: Attention after onboarding
After onboarding is complete, a failed check of a selected model SHALL raise the status item's "Halo Needs Attention" item.

#### Scenario: Ultra failed after an OS update
- **WHEN** onboarding is complete and Ultra's re-run after an OS update failed
- **THEN** `needsAttention` is true and the item opens Settings › Models

### Requirement: Logs carry codes and milliseconds only
Every self-test log line SHALL be logged at `notice` level and SHALL be one of `selfTest start`, `selfTest load`, `selfTest result`, `selfTest deferred`, `selfTest cancelled` or `selfTest sample=unavailable`, carrying only model ids, engine ids, reason or failure codes and milliseconds.

#### Scenario: No text in the log
- **WHEN** a check runs and `log show --predicate 'subsystem == "io.github.camkeith.halo"'` is read
- **THEN** no line contains a word of the sample sentence or of the cleanup input

### Requirement: Debug probe for the real models
A Debug build launched with `-HaloSelfTestProbe <absolute file>` SHALL branch before the encrypted store, hotkeys and onboarding are created, check every installed model, append one JSON line per model with codes and milliseconds to that file, write nothing to `models.selfTest`, and quit. A Release build SHALL ignore the argument.

#### Scenario: Probe on this Mac
- **WHEN** Parakeet Ultra and S1-mini are installed and the probe runs
- **THEN** the file holds one line per installed model, each with `"ok":true` and an `ms` value, and `models.selfTest` is unchanged
