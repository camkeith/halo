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

### Requirement: Only models with a check are checked
Halo SHALL check Parakeet Ultra, Parakeet TDT v2, S1-mini and, as a fallback, Apple Speech. Any other installed registry model, such as the word-boosting model Parakeet CTC 110M, SHALL get no check, no `prepare()` and no stored result, and its Settings row SHALL show no check state.

#### Scenario: The word-boosting model is installed
- **WHEN** Parakeet CTC 110M finishes installing
- **THEN** no check is queued for it, nothing is stored under its id, and Check Again for its id does nothing

### Requirement: A result that says nothing lasting about the model is not stored
A check that ends with `connection` (the speech service stopped) or `loadTimedOut` (the wait outlasted 180 s), or a speech pass with no time because no sample could be made, SHALL be shown for this launch but SHALL NOT be stored, and any stored result for that model SHALL be removed, so the next launch checks it again.

#### Scenario: The service stops during a check
- **WHEN** a check ends with `connection` and Halo launches again with the same OS build
- **THEN** nothing was stored for that model and the check runs again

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

#### Scenario: The model trips the guard or fails
- **WHEN** the outcome's route is `rules` with reason `guardTripped`, `modelFailed` or `modelNotReady`
- **THEN** the check records `failed(cleanupFailed)`

#### Scenario: Check Again after a failed cleanup check
- **WHEN** S1-mini's check failed and the user presses Check Again
- **THEN** the check's requests reach the service and a good answer records `passed`

### Requirement: A missed cleanup deadline is tried again
A timed cleanup request that misses its deadline SHALL NOT fail the check. The check SHALL wait (5 s, doubling to at most 5 minutes) and run again, showing the queued state, storing nothing, keeping the cleanup model allowed and raising no attention.

#### Scenario: A busy Mac misses the deadline
- **WHEN** the timed request's outcome is `rules` with reason `deadline`, and the run after the wait answers in 150 ms
- **THEN** the row is queued between the runs with nothing stored and the cleanup model still allowed, then the check records `passed` with 150 ms

### Requirement: The sample audio is synthesized on this Mac and never shipped
The speech sample SHALL be produced at run time by `SelfTestSpeechSample` with `AVSpeechSynthesizer` and an English system voice, into memory only, converted to 16 kHz mono Float32. Its buffer callback SHALL be correct on any thread. The app bundle SHALL contain no recorded speech sample, the check SHALL NOT use the microphone, and the sample SHALL be discarded after each check.

#### Scenario: No audio file in the bundle
- **WHEN** `find build/DerivedData/Build/Products/Debug/Halo.app \( -name '*.wav' -o -name '*.aiff' -o -name '*.caf' -o -name '*.m4a' \)` runs after `make build`
- **THEN** it prints nothing

#### Scenario: No English voice
- **WHEN** no system voice with an English language exists and the engine is ready
- **THEN** the check passes with no time for this launch and begins no session, the row reads `ready` without a time, nothing is stored, and the log line `selfTest sample=unavailable` is written

#### Scenario: The sample keeps failing
- **WHEN** the engine is ready and the synthesizer times out or delivers no audio three times in a row
- **THEN** the row is queued between the attempts (5 s, then 10 s), and after the third failure the check passes with no time for this launch, begins no session, stores nothing, and writes `selfTest sample=unavailable`, so Try it does not wait on it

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
Sample runs SHALL go one at a time. A model SHALL join the run queue only when its engine reports ready. The engine that Try it and dictation route to SHALL run before any other queued model, and the rest SHALL follow the service's load order (Parakeet Ultra, Parakeet TDT v2, S1-mini).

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
- **WHEN** Parakeet TDT v2 is waiting while Parakeet Ultra's check runs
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

### Requirement: One latest speech status
The app SHALL keep one copy of the speech service's latest status, updated by every answer from the service whoever asked (the launch, a load being followed, Settings, Diagnostics, onboarding, a retry, a model check, and the request sent after the service was interrupted), and every reader SHALL use that copy.

#### Scenario: A relaunch with nothing to check
- **WHEN** Halo relaunches with every stored result still valid, so no check runs, and the launch reads the service's status
- **THEN** the route, the fallback button, the status menu and Settings use that status

#### Scenario: The service is interrupted
- **WHEN** the speech service stops and the relaunched one answers that its models are loading
- **THEN** every reader sees them loading, and sees them ready once they are, without the user opening a window

### Requirement: One routing decision
The engine dictation uses SHALL follow from the dictation language, the user's engine choice, the service's latest status and the models' check results, through one decision that dictation, Try it, the fallback button, the status menu, Settings and Diagnostics share. A stored result SHALL count from launch, a stale one SHALL count as none, and a failed one SHALL stand while Check Again runs. Dictation SHALL NOT be refused while any engine can serve the language.

#### Scenario: Nothing replaces the failed engine
- **WHEN** Ultra is ready but failed its check, and no other engine can serve
- **THEN** dictation uses Ultra

#### Scenario: A first dictation before the service answers
- **WHEN** Ultra's stored result is a failure, Parakeet TDT v2's is a pass, and the user dictates in English before the service's first status
- **THEN** the preferred engine is Parakeet TDT v2, and a status that arrives later decides the next dictation

#### Scenario: Check Again is running
- **WHEN** Ultra failed, v2 passed, and Ultra's Check Again runs
- **THEN** dictation stays on Parakeet TDT v2 until Ultra passes

### Requirement: Stored dictations use dictation's engine
Launch recovery, Dictations' Transcribe, the failure notice's Retry and the transcript player's word timing pass SHALL use the engine dictation would use for the stored dictation's own language, the user's engine choice included. Launch recovery SHALL wait while the only engine that can serve is a failed one that dictation goes around and its replacement is still loading.

#### Scenario: A stored dictation after a crash
- **WHEN** Ultra is ready but failed its check, Parakeet TDT v2 passed, and Halo transcribes a recovered English dictation, or the user presses Transcribe or the failure notice's Retry
- **THEN** the pass asks for Parakeet TDT v2; a German dictation asks for Apple Speech when it has German, whatever the dictation language is now

#### Scenario: Word times for a stored dictation
- **WHEN** Ultra is ready but failed its check, Parakeet TDT v2 passed, and the transcript player asks for the word times of an English dictation
- **THEN** the timing pass asks for Parakeet TDT v2; with no failed check it asks for no engine and the service's table decides

#### Scenario: Recovery while the replacement loads
- **WHEN** a recovered dictation waits, the failed Ultra is ready and the passed Parakeet TDT v2 is still loading
- **THEN** recovery waits for Parakeet TDT v2 and stores no text from Ultra

### Requirement: A failed speech engine is routed around
With the engine choice on Automatic, when the engine the routing table uses for English, or one before it in routing order, failed its latest check, dictation and Try it SHALL use the first later engine (Parakeet TDT v2, then Apple Speech) that can serve and whose latest check passed, without writing any setting, and the failed row SHALL say which engine dictation uses. When the failed engine later passes, Automatic SHALL route to it again.

#### Scenario: Ultra failed and v2 passed
- **WHEN** Ultra's check failed, v2's check passed, the engine choice is Automatic, and the user dictates in English
- **THEN** the dictation session's preferred engine is Parakeet TDT v2 and Ultra's row reads "Parakeet Ultra didn't pass its check on this Mac, so dictation uses Parakeet TDT v2" with v2's time, the engine name never split across lines

#### Scenario: Ultra failed to load and a later engine passed
- **WHEN** Ultra's load failed (or outlasted the wait), so the service's routing table already skips it, and Parakeet TDT v2 or Apple Speech passed its check
- **THEN** the preferred engine is the one that passed, Try it is ready with it, Ultra's row and Complete name it, and the Settings engine line says Automatic uses it because Parakeet Ultra didn't pass its check

#### Scenario: Only Parakeet TDT v2 is installed and failed
- **WHEN** Parakeet Ultra is not on this Mac, v2 failed its check, Apple Speech passed, and Halo relaunches
- **THEN** English dictation uses Apple Speech

#### Scenario: The passed engine cannot serve
- **WHEN** Ultra failed, v2 passed but its load failed this time, and Apple Speech passed
- **THEN** dictation uses Apple Speech

#### Scenario: A later engine failed
- **WHEN** Ultra's check passed and Ultra is ready, v2's check failed, and Apple Speech's check passed
- **THEN** the next dictation's preferred engine is nil and Automatic stays on Ultra

#### Scenario: Ultra passes later
- **WHEN** Ultra's Check Again passes after the route-around
- **THEN** the next dictation's preferred engine is nil (Automatic routes to Ultra) and the engine choice setting was never changed

### Requirement: Other languages route around Ultra to Apple Speech
When Ultra's latest check failed, in this launch or an earlier one, and the dictation language is one Ultra serves other than English, dictation and Try it SHALL prefer Apple Speech, unchecked, if it has that language and has not failed its own check. The failed row and the Settings engine line SHALL then name Apple Speech. After `loadTimedOut` or `connection` this SHALL hold only while the service's routing table does not answer Ultra.

#### Scenario: German with Ultra failed to load
- **WHEN** the dictation language is German, Ultra's load failed, and Apple Speech has German but no English
- **THEN** Try it is ready, records with Apple Speech as the preferred engine, and Ultra's row reads "Parakeet Ultra didn't pass its check on this Mac, so dictation uses Apple Speech" with no time

#### Scenario: German with a passed v2
- **WHEN** the dictation language is German, Ultra's check failed, Parakeet TDT v2 passed, and Apple Speech has German
- **THEN** the preferred engine is Apple Speech and no text says dictation uses Parakeet TDT v2

#### Scenario: German after a relaunch
- **WHEN** Ultra's stored result is a transcript mismatch, Apple Speech has German, and Halo relaunches with no check to run
- **THEN** every German dictation uses Apple Speech

#### Scenario: A slow load ends
- **WHEN** the dictation language is German, Ultra's load outlasted the wait, and any later status read, by a check or not, reports Ultra ready
- **THEN** the next dictation's preferred engine is nil (Automatic routes to Ultra)

#### Scenario: Only Ultra serves the language
- **WHEN** the dictation language is Polish, Ultra's check failed, and Apple Speech does not have Polish
- **THEN** Try it shows Ultra's failed state with Check Again and no fallback button

### Requirement: A pinned engine is honored
An engine the user chose in Settings › Models SHALL be used whenever it can serve the language, even when its check failed, and its row SHALL then say that dictation still uses it because it is chosen in Settings. While it cannot serve, the engine choice SHALL count as Automatic.

#### Scenario: Ultra pinned and failed
- **WHEN** the engine choice is Parakeet Ultra and Ultra's check failed
- **THEN** the dictation session's preferred engine is Parakeet Ultra and the row says dictation still uses it

#### Scenario: Ultra pinned and not able to load
- **WHEN** the engine choice is Parakeet Ultra, Ultra's load failed, and Parakeet TDT v2 passed its check
- **THEN** dictation uses Parakeet TDT v2 and Ultra's row says so

### Requirement: Speech fallback button
When the dictation language is English, a speech model's check failed and no later engine that can serve has passed, Halo SHALL offer "Use Parakeet TDT v2" if v2 is installed and not yet checked, else "Use Apple Speech" if Apple's English is installed and has not failed, else no fallback. Choosing it SHALL check that engine first; on a pass the route-around SHALL use it.

#### Scenario: Fallback to Apple Speech
- **WHEN** Ultra failed, v2 is installed and failed, Apple has English, and the user presses "Use Apple Speech"
- **THEN** an Apple Speech check runs, the row keeps its failure and adds "Checking Apple Speech instead." with the track, and on a pass the next dictation's preferred engine is Apple Speech

#### Scenario: The button after a relaunch
- **WHEN** only Ultra is installed, its stored result is a failure, Apple has English, and Halo relaunches
- **THEN** Settings › Models offers "Use Apple Speech" on Ultra's row

### Requirement: Try it uses what passed
Try it SHALL wait while the engine it routes to is being checked or is still loading, reading the service's status once a second meanwhile, and SHALL name that engine in its waiting and failure copy. It SHALL record into a downloaded engine only after its check passed, and SHALL wait while the service would hand the session to an engine that failed.

#### Scenario: Check still running
- **WHEN** the user reaches Try it while Ultra's check runs
- **THEN** Try it shows its waiting state and its key and button do not start a recording

### Requirement: Try it's failed engine state
When Try it's engine failed and nothing later passed, Try it SHALL show its engine-failed state with the ledger's wording and make the fallback button its primary action when one is offered, and the plate's row for that engine SHALL then show no buttons of its own.

#### Scenario: Ultra failed with Apple Speech offered
- **WHEN** Try it waits on Parakeet Ultra, whose check failed, and "Use Apple Speech" is offered
- **THEN** the headline reads "The speech model needs another try.", the footer's primary is "Use Apple Speech" with Check Again beside it, and Ultra's plate row keeps its sentence with no buttons

### Requirement: Try it routes by what is on this Mac
Try it SHALL route to the pin or the route-around engine when set, else to Parakeet Ultra for its languages when Ultra is on this Mac or on its way, else to Parakeet TDT v2 for English on the same terms, else to the engine dictation uses now. A download that failed or was paused SHALL NOT count as on its way. Apple Speech, which is no download, SHALL serve without a check unless its check failed.

#### Scenario: Waiting on Parakeet TDT v2
- **WHEN** only Parakeet TDT v2 is installed and v2's check runs
- **THEN** the waiting line reads "Parakeet TDT v2 is starting on this Mac. The first start takes up to a minute." and Try it becomes ready once v2 passes

#### Scenario: No download and Apple's English
- **WHEN** the user chose Download later and Apple Speech has English
- **THEN** Try it is ready with Apple Speech

#### Scenario: Ultra's download failed and another engine serves
- **WHEN** the engine choice is Automatic, Ultra's download failed or is paused, and Parakeet TDT v2 passed or Apple Speech has English
- **THEN** Try it is ready with that engine; with no engine that serves, it says the speech model didn't download and offers Try Again

#### Scenario: The loading caption
- **WHEN** Try it shows a result
- **THEN** it says "Parakeet Ultra is still loading, so <Engine> wrote this." only when Try it routes to Ultra, Ultra was loading as the recording began, and another engine wrote the words

#### Scenario: A relaunch into Try it while Ultra loads
- **WHEN** Halo relaunches at Try it with Ultra's passed result stored and the first status read reports Ultra loading
- **THEN** Try it waits, and becomes ready once a later read reports Ultra ready, without leaving the step

### Requirement: A failed cleanup check keeps dictation on the rules
While S1-mini's latest check ended in a lasting failure (one that is stored: not `connection` or `loadTimedOut`), the app's `DictationCleaner` SHALL answer `modelNotReady` without an XPC call, so dictation, Try it and history's Retry use the rules.

#### Scenario: Dictation after a failed cleanup check
- **WHEN** S1-mini's check failed and the user dictates 12 English words with cleanup on
- **THEN** no cleanup request reaches the service and the dictation's cleanup reason is `modelNotReady`

#### Scenario: A failure that says nothing lasting
- **WHEN** the speech service stopped during S1-mini's check, or its load outlasted the 180 s wait
- **THEN** cleanup requests still reach the service, so dictation is cleaned by S1-mini as soon as the service has it ready

### Requirement: Attention after onboarding
After onboarding is complete, a check of a selected model that ends in a stored failure SHALL show one in-app toast with a Settings action that opens Settings › Models; Halo SHALL NOT notify through a status menu row. The failed check SHALL also keep the status item's "Halo Needs Attention" item as the lasting state.

#### Scenario: Ultra failed after an OS update
- **WHEN** onboarding is complete and Ultra's re-run after an OS update failed with a transcript mismatch
- **THEN** a toast reads "Parakeet Ultra didn't pass its check on this Mac." with Settings, which opens Settings › Models, and `needsAttention` is true

#### Scenario: A transient failure shows no toast
- **WHEN** a check ends with `connection` (the speech service stopped, a session lost with it included) or `loadTimedOut`
- **THEN** no toast shows, and the next launch checks again

### Requirement: Settings keeps a failed model honestly
When Parakeet Ultra's or S1-mini's check failed, its Settings › Models row SHALL say Halo keeps it so Check Again can try it, rather than that dictation needs it.

#### Scenario: Ultra failed and v2 is in use
- **WHEN** Ultra's check failed and Automatic routes English to Parakeet TDT v2
- **THEN** Ultra's row reads "Halo keeps Parakeet Ultra so Check Again can try it." and v2 reads In use

### Requirement: Logs carry codes and milliseconds only
Every self-test log line SHALL be logged at `notice` level and SHALL be one of `selfTest start`, `selfTest load`, `selfTest result`, `selfTest deferred` (reason `dictating`, `tryIt` or `slow`), `selfTest cancelled` or `selfTest sample=unavailable` from the app, or the speech client's `selfTest ms= engine=`, carrying only model ids, engine ids, reason or failure codes and milliseconds.

#### Scenario: No text in the log
- **WHEN** a check runs and `log show --predicate 'subsystem == "io.github.camkeith.halo"'` is read
- **THEN** no line contains a word of the sample sentence or of the cleanup input

### Requirement: Debug probe for the real models
A Debug build launched with `-HaloSelfTestProbe <absolute file>` SHALL branch before the encrypted store, hotkeys and onboarding are created, check every installed model that has a supported self-test, append one JSON line per checked model with codes and milliseconds to that file, write nothing to `models.selfTest`, and quit. A Release build SHALL ignore the argument.

#### Scenario: Probe on this Mac
- **WHEN** Parakeet Ultra and S1-mini are installed and the probe runs
- **THEN** the file holds one line per installed model with a supported self-test, each with `"ok":true` and an `ms` value, and `models.selfTest` is unchanged

#### Scenario: Only the word-boosting model is installed
- **WHEN** Parakeet CTC 110M is the only installed model and the probe runs
- **THEN** the probe quits without waiting for a check or writing a result line

### Requirement: Writing says why after a macOS update
While the engine dictation normally uses is recompiling after a macOS update, a dictation Writing for 1 s SHALL show "Getting ready after the macOS update" on the bar and in the island's dial and VoiceOver value, announced once. The words SHALL NOT show otherwise, including after an app update or once that engine is ready.

#### Scenario: Dictating during the recompile
- **WHEN** macOS was updated, Parakeet Ultra's check is waiting for its engine to load, and the user dictates
- **THEN** the service routes the dictation to the next ready engine, and after 1 s of Writing the bar reads "Getting ready after the macOS update" and VoiceOver hears it once

#### Scenario: A normal slow dictation
- **WHEN** no recompile is running and a dictation is Writing for 3 s
- **THEN** the bar shows only the Writing motion and its label stays "Writing"

#### Scenario: The recompile ends
- **WHEN** Parakeet Ultra reports ready
- **THEN** the next dictation's Writing state carries no words

### Requirement: The island's hallmark names the engine
The island's dial hallmark SHALL name the engine that typed the last dictation.

#### Scenario: Apple Speech typed it
- **WHEN** the last dictation went through Apple Speech
- **THEN** the dial's hallmark reads "on this Mac · Apple Speech" with its time

### Requirement: A damaged model is repaired only when the user asks
A model whose files fail their SHA-256 at launch SHALL NOT be downloaded again without an explicit user action. The launch resume of the saved checklist SHALL leave it out, and one toast SHALL name the model, the download size and huggingface.co with Repair and Not Now. Repair SHALL install the model through the store; under Offline the toast SHALL offer no Repair and say to turn off Offline.

#### Scenario: Parakeet Ultra is damaged at launch
- **WHEN** Parakeet Ultra's files fail their SHA-256 at launch and onboarding consent was given
- **THEN** no download starts, and the toast reads "Parakeet Ultra is damaged." with "Repair: 632.2 MB from huggingface.co", Repair and Not Now

#### Scenario: Repair
- **WHEN** the user chooses Repair
- **THEN** the store installs Parakeet Ultra again and its check runs when the install completes

#### Scenario: Offline
- **WHEN** Offline is on and a model is damaged at launch
- **THEN** the toast reads "Parakeet Ultra is damaged." and "Turn off Offline to repair it." with no Repair

### Requirement: One notice speaks for a damaged model
While the repair toast speaks for a model damaged at launch, the download failure notice ("Halo discarded it.") SHALL NOT also show for that model. It SHALL show when a later download of that model fails its check.

#### Scenario: Damage found at launch
- **WHEN** Parakeet Ultra's files fail their SHA-256 at launch
- **THEN** only the repair toast shows

#### Scenario: A repair download fails its check
- **WHEN** the user chose Repair and the new download fails its SHA-256
- **THEN** the download failure notice shows
