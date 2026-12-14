# Spec Delta: test-stability

## Purpose

Defines what makes the `make test` gate trustworthy: a test fails only when the code it covers is wrong, not because the Mac is busy, another app is in full screen or a callback arrives late.

## ADDED Requirements

### Requirement: Wall-clock upper bounds use the shared timing budget
Every comparison assertion in `HaloAppTests` and `HaloPlatformTests` that bounds elapsed wall-clock time from above (`<elapsed> < <limit>`) SHALL compare against `timingBudget(<limit>)`, which multiplies the limit by `HALO_TIMING_SLACK` (1 when unset). Lower bounds, ordering checks and loops that simulate a fixed duration SHALL NOT be scaled.

#### Scenario: Local run keeps the strict bound
- **WHEN** `make test` runs on the development Mac without `TEST_RUNNER_HALO_TIMING_SLACK`
- **THEN** `CaptureClientTests.finishRecordingEndsAtOnceWhenTheInputIsNotRunning` and `LegacyCadenceCaptureTests.finishWaitsTheOldTailThenEndsWithEverySample` fail if their finish takes 1 s or more

#### Scenario: CI keeps the "it happens" check only
- **WHEN** `make test` runs with `CI` set, so the runner receives `HALO_TIMING_SLACK=1000`
- **THEN** the same tests still require the recording to end and every sample to arrive, and allow up to 1000 s

#### Scenario: Slack reaches SwiftPM runs
- **WHEN** `HALO_TIMING_SLACK=1000 swift test --package-path Packages/HaloPlatform --filter 'CaptureClientTests|LegacyCadenceCaptureTests'` runs
- **THEN** it exits 0

#### Scenario: No unbudgeted bound remains
- **WHEN** the audit `grep -rnE "(elapsed|started|ContinuousClock\.now -[^)]*\)?|duration[^ ]*) *< *(\.seconds|\.milliseconds|[0-9_]+\b)" AppTests Packages/HaloPlatform/Tests | grep -v timingBudget` runs
- **THEN** it prints nothing

### Requirement: Test fakes survive late callbacks
A test fake whose closures are handed to a controller, session or sink that can outlive the test SHALL capture the fake weakly (`[weak self]`) and do nothing when it is gone. It SHALL NOT capture `[unowned self]`.

#### Scenario: A session settles after its test returned
- **WHEN** a dictation session's history sink reports `transcribed` or `settled` after the test that created the recorder has returned and freed it
- **THEN** the call does nothing and the test process keeps running

#### Scenario: No unowned capture in the dictation fakes
- **WHEN** `grep -n "unowned" Packages/HaloPlatform/Tests/HaloPlatformTests/DictationHistorySinkTests.swift Packages/HaloPlatform/Tests/HaloPlatformTests/DictationControllerTests.swift Packages/HaloPlatform/Tests/HaloPlatformTests/DictationFakes.swift` runs
- **THEN** it prints nothing

### Requirement: Capture tests do not race the stamped cycles
A capture hub test that stops a client and starts it again SHALL, before the restart, wait until the clock has passed the host times of the cycles it already stepped, so the restart instant never falls inside the old history. A restarted client SHALL report no first-buffer host time until a cycle stamped at or after its start has been drained, and that cycle's stamp SHALL then be its first-buffer host time. `CaptureHub` production behavior SHALL NOT change for this.

#### Scenario: Restart after a stop
- **WHEN** `firstBufferHostTimeIsTheFirstSampleSinceStart` steps two cycles stamped `base` and `base + period`, stops its client, waits until `mach_absolute_time()` is past `base + 2 * period`, and starts the client again
- **THEN** `firstBufferHostTime` is nil right after the restart, and equals the restart instant after one cycle stamped at that instant is stepped

#### Scenario: First buffer after a start
- **WHEN** a started client receives two cycles stamped `base` and `base + period`
- **THEN** its `firstBufferHostTime` equals `base`

### Requirement: Scheduler ordering tests wait on events
`AneSchedulerTests` that check the order of queued jobs SHALL wait until the scheduler reports each submitted job as queued (`queuedKinds`) instead of sleeping a fixed time. They SHALL NOT need a `.background` QoS thread to make progress (`minimumJobPriority` bound to `.medium` inside the test).

#### Scenario: History pass ordering under load
- **WHEN** `historyPassRunsAfterALaterFinalAndBeforePost` queues a post job, a history pass and a final behind a running job, each confirmed in `queuedKinds` before the next is submitted, and then releases the running job
- **THEN** the jobs run in the order running, final, history, post, and the post job runs at `.medium` or higher

### Requirement: The test priority floor never reaches production
`AneScheduler.minimumJobPriority` SHALL be nil outside tests, and the production job priorities and the scheduler's order SHALL be unchanged. A load-independent test SHALL check the priority `AneScheduler.jobPriority(for:)` gives inside and outside the binding.

#### Scenario: The binding only raises, and only inside it
- **WHEN** `minimumJobPriorityRaisesOnlyInsideItsBinding` reads `AneScheduler.jobPriority(for:)` outside and inside `AneScheduler.$minimumJobPriority.withValue(.medium)`
- **THEN** outside it `.alwaysOnPost` is `.background` and `.dictationFinal` is `.userInitiated`, and inside it `.alwaysOnPost` is `.medium` and `.dictationFinal` is still `.userInitiated`

#### Scenario: Production priority untouched
- **WHEN** `grep -rn "minimumJobPriority" Packages/HaloML/Sources Services App` runs
- **THEN** it finds only the declaration and its one read in `AneScheduler.jobPriority(for:)`

### Requirement: Accessibility tree checks hold only on the active Space
A test that reads a window through the AX API SHALL run its expectations in full when the window is on the active Space. While the window is off the active Space, it SHALL record those expectations as an intermittent known issue instead of a failure.

#### Scenario: Window on the active Space
- **WHEN** `LibraryAccessibilityTests` runs with no other app in full screen
- **THEN** every row and day-cell expectation is checked, and an unlabeled element fails the test

#### Scenario: Another app in full screen
- **WHEN** `LibraryAccessibilityTests` runs while its window is not on the active Space
- **THEN** the test records a known issue "the window is not on the active Space" and does not fail

### Requirement: Window captures retry once
A test that captures a window with ScreenCaptureKit for a pixel check SHALL capture through `captureForCheck(_:)`, which retries once after 500 ms when the capture throws or returns a blank image (every sampled pixel transparent or black). After the retry it SHALL fail on every error other than a missing display or a window that has left the active Space, and SHALL return a second blank image to the test, which fails on it while the window is on the active Space.

#### Scenario: Transient capture error
- **WHEN** the first capture of a window on the active Space throws `SCStreamErrorInternalError` (-3811) and the retry succeeds
- **THEN** the pixel check runs on the retried image and the test passes or fails on the pixels alone

#### Scenario: Persistent capture error on the active Space
- **WHEN** both captures of a window on the active Space throw an error other than `missingDisplay`
- **THEN** the test fails with that error

#### Scenario: Transient blank capture
- **WHEN** the first capture of a window on the active Space returns a blank image and the retry returns a composited one
- **THEN** the pixel check runs on the retried image

#### Scenario: Persistent blank capture on the active Space
- **WHEN** both captures of a window on the active Space return a blank image
- **THEN** the blank image reaches the test's blank branch and the test fails

### Requirement: Window capture known issues never excuse a mismatch
A window capture check SHALL record an intermittent known issue and skip its pixel check only when the window is off the active Space or the display is still missing after the retry. A blank capture that survives the retry on the active Space and any pixel mismatch SHALL fail the test.

#### Scenario: Window off the active Space
- **WHEN** a capture test's window is not on the active Space
- **THEN** the test records a known issue and skips its pixel check without capturing

#### Scenario: Missing display
- **WHEN** both captures throw `WindowSnapshot.SnapshotError.missingDisplay`
- **THEN** the test records an intermittent known issue and skips its pixel check

#### Scenario: Pixel mismatch
- **WHEN** a capture succeeds and a sampled pixel differs from the ground token beyond its tolerance
- **THEN** the test fails, whatever the Space or the load
