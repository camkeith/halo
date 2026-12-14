# Design: fix-test-stability

## Context

Sources, cited by section. "Synthesis" is `docs/research/00-synthesis.md`; report names drop the `docs/research/` prefix and `.md`.

| Decision input | Source |
|---|---|
| Swift Testing for unit and integration tests; harness gates; model, GPU and latency gates belong to the nightly job, never pull-request CI | synthesis D21, D22; 08-build-ship section 5.1, 5.2; CLAUDE.md section 8 "Tests" |
| `xcodebuild` forwards only `TEST_RUNNER_`-prefixed variables; `-only-testing:`, `-test-iterations` and `xcresulttool get test-results summary` are the CLI tools for focused and repeated runs | 08-build-ship section 5.5 |
| `swift test --repeat-until` arrives with Swift 6.4; this toolchain is Swift 6.2 (Xcode 26.0.1), so repeated SwiftPM runs are a shell loop | 08-build-ship section 5.1; `.xcode-version` |
| Wall-clock upper bounds use `timingBudget()`; CI sets `HALO_TIMING_SLACK` to 1000 (`TEST_RUNNER_HALO_TIMING_SLACK`), so speed is checked locally and nightly | `AppTests/TimingBudget.swift`, `Packages/HaloPlatform/Tests/HaloPlatformTests/TimingBudget.swift`, Makefile `test`; lead shared rules |
| Heavy steps run in machine-wide slots: `halo-slot.sh test` (at most 3) and `halo-slot.sh gui` (one at a time) | lead shared rules "HEAVY STEPS" |
| The capture hub: one drain thread, `settle()` as the test barrier, no pre-roll (a reader starts at its client's start instant), `SyntheticInput` drives the hub with no CoreAudio | add-capture-hub D5, D6, D15; `Packages/HaloPlatform/Sources/HaloPlatform/Capture/CaptureHub.swift` |
| One Core ML job at a time, ordered by class; job priorities per kind (`.alwaysOnPost` at `.background`) | add-speech-service D7; add-dictation-history D9; `Packages/HaloML/Sources/HaloSpeechEngine/AneScheduler.swift` |
| Whole-window captures through ScreenCaptureKit's no-consent path for the app's own windows; capture tests skipped on CI (`HALO_SKIP_CAPTURE_TESTS`) | fix-main-window-chrome D5, D6, D8; `App/WindowSnapshot.swift` |
| At `.background`, 10 minutes of ASR took 7.6 s against 4.9 s at `.utility` on an idle M4 Max | add-meeting-capture task 6.8 (in flight, `feature/add-meeting-capture`) |

What exists today (read for this plan, `develop` at 8094181):

- `timingBudget(_:)` exists in `AppTests/TimingBudget.swift` and `HaloPlatformTests/TimingBudget.swift`: `limit * max(1, HALO_TIMING_SLACK ?? 1)`. Six wall-clock bounds do not use it yet: `AXReaderPolicyTests.swift:28`, `CaptureClientTests.swift:104`, `CaptureHubTests.swift:418` and `:449`, `MicrophoneCaptureTests.swift:92`, `LegacyCadenceCaptureTests.swift:38` (found with `grep -rnE "(elapsed|started|ContinuousClock\.now -...) *< *(\.seconds|\.milliseconds|[0-9_]+)" AppTests Packages/*/Tests | grep -v timingBudget`). The seventh hit, `HaloCoreTests/CleanupRulesTests.swift:285` (`< .milliseconds(5)`, fastest of five), is out of scope.
- `DictationControllerTests.HistoryTexts.sink` and `DictationRig` (`DictationFakes.swift`) already capture `[weak self]` on `develop` (since the add-personalization merge, 861aceddd). `DictationHistorySinkTests.HistoryRecorder.sink` still captures `[unowned self]` in seven closures. That is the remaining crash path.
- a35c9c8 (`feature/add-llm-service`) touches seven test files. Five of its hunks apply cleanly to `develop` (`git diff a35c9c8^ a35c9c8 -- <those five> | git apply --check` passes). The `DictationControllerTests` and `DictationFakes` hunks do not, because `develop` already has the weak captures with different fallbacks (`.notGranted`, `.denied`) and more closures.
- 784cea3 (`feature/onboarding-live-mark`): its `AppTests/LibraryAccessibilityTests.swift` diff applies cleanly to `develop`.
- `CaptureHub.stop(_:)` drops the client's demand under the lock and signals the drain. The input is released (`release`, then `stopInput`, which clears the history) on the drain's next pass, not in `stop`. `start(_:)` on a client with no demand sets `startInstant`, clears `firstBufferHostTime` and starts the input only if `!state.running`. `deliver` sets a demanding client's `firstBufferHostTime` as soon as the history holds a sample at or after `index(at: startInstant)`. Past the newest anchor, `index(at:)` extrapolates from that anchor with no clamp.
- `HubRig.step` delivers cycles synchronously and calls `settle()`, which waits (polling, 5 s guard) until a drain pass that began after the call has completed.
- `AneSchedulerTests` orders jobs with `Task.sleep(for: .milliseconds(50))` between `Task { scheduler.run(...) }` calls and has no way to see the queue. The suite runs under `.timeLimit(.minutes(1))`. Only the two tests that include `.alwaysOnPost` (`.background`) were reported over the limit.
- AX-tree readers on `develop`: only `LibraryAccessibilityTests` (`AXTree.read(windowIdentifier:)`). `AXReaderTests` uses `AXUIElementCreateSystemWide()` and a fake pid and reads no window (`grep -rln "AXWindows\|kAXWindowsAttribute\|accessibilityChildren\|isOnActiveSpace\|AXUIElementCreateApplication\|AXUIElementCopyAttributeValue" AppTests Packages/*/Tests`).
- ScreenCaptureKit call sites in tests: `WindowSnapshot.capture(_:)` from `MainWindowChromeTests.toolbarRegionMatchesDetail` and `.calendarReachesTheColumnBottom`, `OnboardingWindowTests.columnEdgesAreGround` and `SettingsWindowTests.groundUnderTheToolbar`. Each sleeps 1.5 s, captures once and treats a blank capture as a failure. `WindowSnapshot.capture` throws `SnapshotError.missingScreen`, `.missingWindow` and `.missingDisplay`, or an `SCStreamError` (`-3811` is `SCStreamErrorInternalError` in the macOS 26 SDK's `SCError.h`). `SnapshotError` and its error describer `describe(_:)` ("the error's type and case or code only; a description can embed a file path", line 392) are `private`, and the whole file is `#if DEBUG`. The blank branches differ per site: `MainWindowChromeTests` checks every sample transparent or black, `OnboardingWindowTests` two pixels, `SettingsWindowTests` one.

## Goals / Non-Goals

Goals: every listed failure is fixed at its cause. `make test` on an unchanged `develop` passes 20 runs in a row of each affected suite and one run under CPU stress. Every in-flight branch merges this change with no conflict or a trivial one.

Non-goals: product behavior changes, a local slack default, new CI jobs, and the deferred real-screen off-Space check.

## Decisions

### D1. Late callbacks capture weakly; reuse a35c9c8's exact text

Root cause: `DictationHistorySink` closures are stored by the controller and called from its session tasks. A session can settle after the test has its answer and returned, freeing the recorder. An `[unowned self]` read then traps (`signal 6`) and takes the whole test process down.

Decision: apply a35c9c8's hunks for `AXReaderPolicyTests`, `CaptureClientTests`, `CaptureHubTests`, `DictationHistorySinkTests` and `MicrophoneCaptureTests` with `git apply`, unchanged. Add a35c9c8's comment line `// Weak: a session can settle after its test returned and freed this log.` above `transcribed:` in `DictationControllerTests.HistoryTexts.sink`, so that region matches the branch byte for byte and `feature/add-llm-service`'s merge of `develop` resolves it without a conflict. Leave `DictationFakes.swift` as `develop` has it. Its weak captures already cover the crash, and its fallbacks (`.notGranted`, `.denied`) are the personalization merge's. Rejected: a cherry-pick of the whole commit, which conflicts on two files whose fix `develop` already has.

### D2. The first-buffer test waits for the release before it restarts

Root cause, in the test. Sequence: `client.start()`, then `step(2)` with host times `base` and `base + period` (`period` is 10.67 ms, and `base` is read just before the step, so the cycles run up to 21 ms ahead of the clock), then `client.stop()`, `client.start()`, `#expect(client.firstBufferHostTime == nil)`. `stop` only drops the demand and signals the drain. When `start` takes the lock first, the input is still running, so `start` clears `firstBufferHostTime` and does not restart. The drain pass that `stop` signalled then finds the client demanding, `anchorCount > 0` and the old history still there (no release, because demand is back). `index(at: newStartInstant)` extrapolates from the last anchor into samples the history already holds, because the synthetic stamps are in the future, so `deliver` sets `firstBufferHostTime`. The `#expect` fails when that pass lands between `start` and the check: intermittent, as seen.

Why this is not a product bug: real IO cycles carry the host time of their first frame and are handed over after their last frame is captured (`SyntheticInput`'s paced mode models this). The history can therefore cover a start instant only after a cycle captured at or after that instant has been drained. In that case `firstBufferHostTime` is that instant, which is correct. A restart while the input keeps running (a re-press while the last session finishes) keeping the history is add-capture-hub D6 behavior.

Decision: in the test, after `client.stop()`, add `await rig.hub.settle()` and `#expect(!rig.input.isRunning)`, then restart, then `await rig.hub.settle()` once more before `#expect(client.firstBufferHostTime == nil)`. The release clears the history (`stopInput`), so nothing can set `firstBufferHostTime` until a new cycle is drained. The second settle makes the nil check deterministic: a drain pass always runs between the restart and the check, so a wrong fix fails on every run instead of only when a pass happens to land in the microseconds between them. Without the first settle, that drain pass finds the restart instant inside the stamped-ahead history and sets the value whenever `start` wins the lock (the usual case right after `stop` on the main actor), which is how task 1.3 shows the race before the fix. No `CaptureHub` change. Rejected: stamping the cycles in the past, which breaks the `== base` check (the start instant would then fall inside the first cycle), and a production change to clamp `index(at:)` past the newest anchor, which would change real behavior to fix a fake.

### D3. Every remaining wall-clock upper bound uses `timingBudget()`

`LegacyCadenceCaptureTests.swift:38` becomes `#expect(elapsed < timingBudget(.seconds(1)) / .milliseconds(1))`. `Duration / Duration` is a `Double` in milliseconds, matching `elapsed`. The lower bound (`>= 100`) stays: it checks the legacy 100 ms tail, which only load can lengthen. With D1, the bound audit above has no hit left outside HaloCore.

### D4. Scheduler ordering tests wait on the queue and do not depend on `.background` QoS

Two root causes, both in the tests.

1. Arrival order is assumed after `Task.sleep(50 ms)`. An unstructured `Task { try await scheduler.run(...) }` may not have reached the actor by then under load. The order then differs, and the test fails with a mismatch.
2. `.alwaysOnPost` jobs run in `Task(priority: .background)`. On Apple silicon, background QoS threads get the lowest scheduling priority and are throttled to the efficiency cores. With dozens of test hosts saturating every core (load 140 to 770), the post job did not get a thread for a minute and the suite's 60 s time limit fired. Awaiting the outer task did not rescue it in practice. add-meeting-capture measured the same QoS costing 55% more time on an idle Mac (task 6.8). The ordering these tests check (`jobEnded`'s class order) does not depend on job priority. Their priority checks are separate tests (`jobsRunAtThePriorityOfTheirKind`, `alwaysOnLiveRunsAtUtility`, `historyPassRunsAtUtility`).

Decision, inside `// MARK: Test support` in `AneScheduler` (internal, no production caller):

```swift
/// The kinds waiting for the slot, in arrival order; tests wait on it instead of sleeping.
var queuedKinds: [AneJobKind] { waiting.map(\.kind) }

/// When set (tests only), no job runs below this priority, so an ordering test does not wait on `.background` QoS
/// under load. Nil in the app and the service.
@TaskLocal static var minimumJobPriority: TaskPriority?

/// The priority `run` gives a job of this kind: the kind's own, raised to `minimumJobPriority` when a test binds it.
static func jobPriority(for kind: AneJobKind) -> TaskPriority {
    minimumJobPriority.map { max($0, kind.priority) } ?? kind.priority
}
```

`run` creates its task with `Task(priority: Self.jobPriority(for: kind))`. `submitBackground` is unchanged. The task-local is read in the submitting task's context. An unstructured `Task {}` inherits task-locals, so a test binds it once with `try await AneScheduler.$minimumJobPriority.withValue(.medium) { ... }` around its body.

In `alwaysOnLiveWaitsBehindFinalAndRunsBeforePost` and `historyPassRunsAfterALaterFinalAndBeforePost`: `import HaloSpeechEngine` becomes `@testable import HaloSpeechEngine` (the target's other files already do this). Each `Task.sleep(for: .milliseconds(50))` after a submission becomes `await eventually("<kind> queued") { await scheduler.queuedKinds == [<kinds so far>] }`. The body runs inside `withValue(.medium)`. The "nothing else ran" check (`order == ["running"]`) runs right after the last enqueue wait: the blocker holds the slot, so queued jobs cannot have run. `eventually`'s 5 s guard is a hang guard on an event, not a timing assertion. The lead's note files `historyPassRunsAfterALaterFinalAndBeforePost` under `DictationRetryTests`. `AppTests/DictationRetryTests.swift` has no `.timeLimit` and no ordering test; its only wait is a log poll already bounded by `timingBudget(.seconds(5))`. It needs no change, and the D7 runs include it so that is proven.

The seam is proven without load, because no stress run on this Mac reproduces the starvation (R4). Each ordering test's post job also records `Task.currentPriority`, and the test checks it is at least `.medium` (the binding took effect for the `.background` kind). A new test, `minimumJobPriorityRaisesOnlyInsideItsBinding`, checks `jobPriority(for:)` directly: outside a binding `.alwaysOnPost` is `.background` and `.dictationFinal` is `.userInitiated` (production unchanged); inside `withValue(.medium)` `.alwaysOnPost` is `.medium` and `.dictationFinal` is still `.userInitiated` (the binding only raises). It runs no job, so it needs no thread of any QoS. Rejected: an init parameter for priorities (it conflicts with add-meeting-capture's new `postJobsBlocked:` init), changing `.alwaysOnPost`'s production priority (a product change, and add-always-on's decision), a longer `.timeLimit` (it hides the dependency without removing it), and `Task.escalatePriority` (the test cannot reach the inner task).

### D5. AX-tree checks: 784cea3 verbatim, no other reader to guard

Root cause: AppKit exposes to the AX API only the windows on the active Space. With another app in full screen, the test window opens on a Space that is not active, and `AXTree.read` finds no window ("0 elements"), whatever the load.

Decision: apply 784cea3's diff to `AppTests/LibraryAccessibilityTests.swift` unchanged (`withOffSpaceKnownIssue`, a private helper: `withKnownIssue("the window is not on the active Space", isIntermittent: true) { ... } when: { !window.isOnActiveSpace }`). On the active Space every expectation runs in full and a failure is a failure. The audit above finds no other AX-tree window reader on `develop`, so nothing else changes. The helper stays private and verbatim, so `feature/onboarding-live-mark` merges with no conflict.

### D6. One capture path for window pixel checks: retry once after an error or a blank image, then known issue only off-Space or for a missing display

Root causes: (a) a window off the active Space is not composited, so ScreenCaptureKit returns nothing usable (`missingWindow`, `missingDisplay` or a blank image). (b) On the active Space, under heavy GPU and WindowServer contention, `SCScreenshotManager.captureImage` intermittently fails with `-3811` (`SCStreamErrorInternalError`, "failed to start due to video/audio capture failure"), `SCShareableContent.currentProcess` can omit the display for one call, and a window not yet composited after the sites' fixed 1.5 s wait comes back as a transparent or black frame with no error. All three are transient, and a second request after a short wait succeeds.

Decision: new `AppTests/WindowCaptureCheck.swift`:

```swift
/// The window as `WindowSnapshot.capture` takes it, for a pixel check, retried once after an error or a blank image.
/// Nil (with a known issue recorded) when the window is off the active Space, or when the display is still missing
/// after the retry; any other capture error after the retry is thrown, and a second blank image is returned, so both
/// fail the test. Never used to excuse a pixel mismatch.
@MainActor func captureForCheck(
    _ window: NSWindow,
    onActiveSpace: @MainActor (NSWindow) -> Bool = { $0.isOnActiveSpace },
    capture: @MainActor (NSWindow) async throws -> CGImage = WindowSnapshot.capture
) async throws -> CGImage?
```

The full signature injects the two inputs the decision depends on, so every branch is testable without a screen: `captureForCheck(_ window: NSWindow, onActiveSpace: @MainActor (NSWindow) -> Bool = { $0.isOnActiveSpace }, capture: @MainActor (NSWindow) async throws -> CGImage = WindowSnapshot.capture)`. The call sites pass only the window.

Steps: if `!onActiveSpace(window)`, record a known issue and return nil without capturing. Otherwise `try await capture(window)`. If it throws, or it returns a blank image (every pixel of an evenly spaced 16 by 16 sample grid transparent or black), sleep 500 ms and capture once more. If the retry throws and either `onActiveSpace(window)` is now false or the error is `WindowSnapshot.SnapshotError.missingDisplay`, record a known issue and return nil. Otherwise rethrow. If the retry returns a blank image and the window has left the active Space, record a known issue and return nil; on the active Space return the blank image, so the site's own blank branch fails. A known issue is `withKnownIssue(Comment(rawValue: reason), isIntermittent: true) { Issue.record(Comment(rawValue: reason)) }`. The reason is `WindowSnapshot.describe(error)` (the error's type and case or code only, never a path), so the helper and the snapshot command share one format. The four call sites replace `let image = try await WindowSnapshot.capture(window)` with `guard let image = try await captureForCheck(window) else { return }`. Their blank-capture branches and every pixel comparison stay as they are, so a blank capture that survives the retry on the active Space and any color mismatch still fail. `App/WindowSnapshot.swift` changes `private enum SnapshotError` to `enum SnapshotError` and `private static func describe` to `static func describe` (Debug only, no behavior change; both lines are far from the registry lines sibling branches edit).

Blank captures: the sites wait a fixed 1.5 s and capture once. Under WindowServer contention a window on the active Space may not be composited yet, and `SCScreenshotManager` then returns a transparent or black frame with no error. That is the same transient as `-3811` in another form, so it gets the same single retry. The helper's whole-image grid is stricter than any site's own check (a frame with any coloured pixel is not blank to the helper), so it never retries an image a site would accept, and it never excuses one: a second blank on the active Space fails.

`AppTests/WindowCaptureCheckTests.swift` (Swift Testing, `@MainActor`, an unshown `NSWindow`, tiny `CGImage`s drawn in a `CGContext`) covers: (a) `-3811` (`NSError(domain: SCStreamErrorDomain, code: -3811)`) then an image: the image comes back and the capture ran twice; (b) `-3811` twice: the error is rethrown; (c) `missingDisplay` twice: nil, and the capture ran twice (the helper's own `withKnownIssue` keeps the test green); (d) off the active Space: nil, and the capture never ran; (e) blank then an image: the image comes back after two captures; (f) blank twice on the active Space: the blank image comes back. Six cases, about 3 s of retry sleeps.

Rejected: matching the error by its description (fragile), retrying more than once (the lead's rule is one retry), a known issue on `-3811` after the retry (that would hide a real capture regression on the active Space), a known issue for a blank capture on the active Space (same reason), and a second error-format helper (it would duplicate `describe`).

### D7. Proof: 20 runs in a row and one stress run per affected suite, in slots

Package suites (`HaloPlatformTests` with SwiftPM, `HaloSpeechEngineTests` through `make test`) run inside `halo-slot.sh test`. Window and AX suites run inside `halo-slot.sh gui`. Repetition: a shell loop of 20 `swift test --filter` runs, or `xcodebuild`'s `-test-iterations 20` through `BUILD_SETTINGS`. The xcresult summary counts unique tests, so it cannot show whether iterations ran; instead the make output is saved to a log and `grep -c "Test case '<one case>' passed"` on it must be at least 20. Below 20, the tasks fall back to a loop of 20 `make test` runs. One extra HaloPlatform run sets `HALO_TIMING_SLACK=1000`, which `swift test` passes straight through, so CI's slack arithmetic (including `timingBudget(.seconds(1)) / .milliseconds(1)`) is checked before CI. Stress: 12 `yes > /dev/null` processes for the duration of one run, killed by a `trap` on exit. The local slack stays 1, so every bound is checked at its strict value. Each result line is recorded under its task in tasks.md and committed with the section's commit. The stress run is a regression check, not proof of D4: this Mac has 16 cores (12 performance, 4 efficiency), and 12 default-QoS `yes` processes mostly take the performance cores, leaving the efficiency cores where background QoS runs. D4 is proven by its deterministic priority checks. The requirement that each fixed suite passes 20 in a row and one stress run is this change's merge gate (tasks section 7), not a lasting spec requirement.

### D8. Docs

CLAUDE.md section 5 gains one rule line covering `timingBudget()` for every wall-clock upper bound, the active-Space known issue for AX and capture checks, `captureForCheck`, and the `AneScheduler` test hooks. README.md's testing paragraph gains one sentence on the off-Space known issue. `Packages/HaloPlatform/CLAUDE.md` names `TimingBudget.swift` in its test notes. `Packages/HaloML/CLAUDE.md` names `queuedKinds`, `minimumJobPriority` and `jobPriority(for:)` as test support in the `AneScheduler` row and its rules.

## Dependencies

None added or changed. `withKnownIssue(_:isIntermittent:_:when:)` and `Issue.record` are Swift Testing in the pinned Xcode 26.0.1 toolchain (Swift 6.2). 784cea3 already uses that exact signature. `@TaskLocal` and `TaskPriority` are in the Swift standard library.

## Integration with in-flight changes

| Branch | Overlap | Expected merge of `develop` |
|---|---|---|
| `feature/add-llm-service` | a35c9c8's five applied hunks are identical; `DictationControllerTests` matches after D1's comment line | clean for those files; `DictationFakes.swift` conflicts as before this change (personalization's version wins) |
| `feature/onboarding-live-mark` | `LibraryAccessibilityTests.swift` identical (784cea3); `OnboardingWindowTests.swift` changes a count at line 51, this change line 78 | clean |
| `feature/add-meeting-capture` | rewrites `AneScheduler.swift` (`postJobsBlocked`, `currentJob`, `startNext`) and adds ordering tests that still sleep 50 ms; touches `SettingsWindowTests.swift` | one conflict on the `let task = Task(priority: ...)` line in `run`. Resolution: `Task(priority: Self.jobPriority(for: kind)) { try await Self.$currentJob.withValue(kind) { try await job() } }`. Its new ordering tests should adopt `queuedKinds` waits. |
| `feature/add-model-self-test` | adds one `AneSchedulerTests` ordering test with 50 ms sleeps; edits `TryItSessionTests` | clean; the new test should adopt `queuedKinds` |
| `feature/improve-timeline` | adds `TimelineRailWindowTests` with `WindowSnapshot.capture` and `AXTree.read` | clean; that branch should route its captures through `captureForCheck` and guard its AX reads like D5 |
| `feature/add-notes-editor`, `add-license`, `upgrade-mlx-engine`, `fix-secure-field-history` | add `WindowSnapshot.swift` registry lines near the top | clean (this change edits only the `SnapshotError` and `describe` lines) |

## Risks

- R1. Under extreme load the drain's `settle()` 5 s guard can still return silently, turning starvation into a value mismatch. Mitigation: slots keep the load far below the observed 770. If a capture test fails again after D2, the next step is to make `settle()` report its timeout (not done here: no evidence yet).
- R2. `minimumJobPriority` could be bound by mistake in production code. Mitigation: it is internal, documented as test support, and the HaloML guide's rules forbid binding it outside `HaloSpeechEngineTests`. Verify: `grep -rn minimumJobPriority Packages/HaloML/Sources Services App` finds only its declaration and its one read in `jobPriority(for:)`.
- R3. A known issue can hide a real failure. Mitigation: the known issue is limited to a window off the active Space (checked at run time) and a missing display after a retry. Every mismatch, every other error and a blank capture that survives the retry on the active Space still fail; `WindowCaptureCheckTests` pins each branch. On the dev Mac with no app in full screen and on CI's single Space, the expectations run in full.
- R4. The stress run cannot reproduce load 770, and 12 `yes` processes on 16 cores never starve the background band, so the unfixed `AneSchedulerTests` would likely pass it too. Mitigation: the stress run is stated as a regression check only. D2 and D4 remove the dependency on timing rather than tune for one load level, D2's second settle makes its check deterministic, and D4's seam is proven by `minimumJobPriorityRaisesOnlyInsideItsBinding` and the post jobs' priority checks, which need no load. Review measured the starvation directly at load 500 to 545: a `.background` task made no progress for about 10 minutes while the same task bound through the `@TaskLocal` ran at once at `.medium`.
- R5. `-test-iterations` may not repeat Swift Testing tests in this Xcode. Mitigation: D7's per-case pass count in the saved log and its fallback loop.
- R6. Four `AneSchedulerTests` still depend on low-QoS threads and never await their job: `jobsRunAtThePriorityOfTheirKind`, `alwaysOnLiveRunsAtUtility` and `historyPassRunsAtUtility` submit from `Task.detached(priority: .low)` (`.utility`) and wait with `eventually`'s 5 s guard, and `finalRunsNextAndSecondBackgroundIsDropped` waits on a `submitBackground` job at `.utility`. Each checks a priority, so `minimumJobPriority` cannot apply. At extreme load they stay exposed to utility-QoS starvation. Mitigation: `halo-slot.sh` bounds machine-wide load; none was reported flaky, so they stay unchanged.

### Proof (2026-12-07)

Machine load came from sibling worktrees (load average about 320 falling to 60 over the runs); every run held its `halo-slot.sh` slot.

- 7.1: the first two loops each failed one run on a capture finish bound (`aFinishWithNoFurtherCyclesEndsAtTheDeadline` 1.149 s and 1.805 s, `finishWaitsTheOldTailThenEndsWithEverySample` 1,023 ms, against 1 s). A probe over 12 runs showed the hub ending the stream 100.4 to 106.3 ms after the finish began every time, while the clock read back on the main actor gave 114 to 257 ms: the about 150 `@MainActor` tests of the filtered run share that queue, so the bound measured it rather than the capture. Fix, test only (commit `test: time capture finishes where the stream ends, off main`): `Recording` in `HubRig.swift` keeps `endedAt`, the instant its own task saw the stream end, and both tests measure to it with the same strict budgets. The legacy model still ends its stream on the main actor after its 100 ms tail, as the old path did. After the fix: `platform 20 of 20 passed` (load average 110 to 94). CI slack: `✔ Test run with 15 tests in 2 suites passed after 0.125 seconds.`
- 7.2: `✔ Test run with 147 tests in 7 suites passed after 3.704 seconds.` with 12 `yes` processes; none left afterwards.
- 7.3: `-test-iterations 20` repeats Swift Testing suites: "Test run with 160 tests in 20 suites passed after 433.112 seconds" (`AneSchedulerTests`) and "Test run with 220 tests in 20 suites passed after 6.532 seconds" (`DictationRetryTests`); `✔ Test twoFinalsNeverOverlap() passed` 20 times (Swift Testing does not print XCTest's `Test case '...' passed`); summary Passed, 19 unique, failed 0.
- 7.4: `** TEST SUCCEEDED **` under stress; 8 and 11 tests passed; summary Passed, failed 0, expected failures 0.

### Proof (2026-12-13)

On the rebased tree (`w1-stability`), held in `halo-slot.sh` slots, at load average 44 to 155 from sibling worktrees:

- HaloPlatform suites (7.1's filter): "Test run with 148 tests in 7 suites passed after 3.241 seconds".
- `AneSchedulerTests` and `WindowCaptureCheckTests`: `** TEST SUCCEEDED **`; 11 tests, and 6 tests with the 2 intended known issues.
- 7.6's command plus `FloatingBarSnapshotTests`, with 12 `yes` processes: `** TEST SUCCEEDED **`, "26 tests in 5 suites passed after 75.218 seconds with 30 known issues"; summary Passed, failed 0, expected failures 7, skipped 1. Brave Browser was in full screen, so every window was off the active Space and every known issue reads "the window is not on the active Space". That is the 5.4 proof (the AX and capture suites pass with known issues off-Space, and no off-Space window is captured). The on-Space stress run 7.6 asks for still needs a Mac with no app in full screen.
- 7.5 (2026-12-07) found SwiftUI's `precondition failure: exhausted data space` after about 600 main windows in one hosted process (`-test-iterations 20`). One `make test` never builds that many, so this is noted for the lead and not changed here.

### Rebase onto develop (2026-12-13)

The branch was meant to land first; `develop` moved 145 commits on and absorbed part of it through separate test PRs. The branch was rebased onto `origin/develop` at 23fbcae8 (wave 1, worktree `halo-worktrees/w1-stability`). What happened to each part:

| Part | On `develop` at 23fbcae8 | Kept here |
|---|---|---|
| D1, a35c9c8's hunks (`AXReaderPolicyTests`, `CaptureClientTests`, `CaptureHubTests`, `DictationHistorySinkTests`, `MicrophoneCaptureTests`) and the `DictationControllerTests` comment | identical, through `feature/add-llm-service` (a35c9c87, c59a843e) | nothing; the rebased commit holds only the ledger |
| D2, the first-buffer restart race | fixed differently by a1ef773c (`test: make capture restart timestamps deterministic`): the test waits until the clock passes the stamped cycles before it restarts, and then steps one more cycle and checks its stamp | `develop`'s version; D2's two `settle()` calls are dropped |
| D3, `LegacyCadenceCaptureTests` bound | still `elapsed < 1_000` | `timingBudget()` |
| 7.1's fix, `Recording.endedAt` | `aFinishWithNoFurtherCyclesEndsAtTheDeadline` and `finishWaitsTheOldTailThenEndsWithEverySample` still read the clock after the hop back to the main actor | kept |
| D4, `AneScheduler` seam | `cbf35a0f` moved the three priority tests to `atLowPriority`, but `alwaysOnLiveWaitsBehindFinalAndRunsBeforePost` and `historyPassRunsAfterALaterFinalAndBeforePost` still order by `Task.sleep(50 ms)` and still run `.alwaysOnPost` at `.background` | kept (justification below) |
| D5, `LibraryAccessibilityTests` | absent; `feature/onboarding-live-mark` (#40, open) carries the identical 784cea31 | kept verbatim, so whichever merges second has no conflict |
| D6, `captureForCheck` | absent; `develop` added one more pixel check, `FloatingBarSnapshotTests.longNoticeCopyIsVisible` | kept, and that check now captures through it |

Decisions:

- R-1. The clone head 3e7492bb named by the inventory is gone: `.gstack/codex-worktrees/` no longer exists, the object is not in the repository (`git cat-file` fails) and no dangling commit matches. The handoff note says its extra commits were an independent review, an AX policy probe and recorded native runs, with the original dirty proof edits preserved; those edits survive as `archive/wip/fix-test-stability` (160261fb), which is applied here as `docs: record the platform and scheduler proof runs`. Nothing else is reconstructed: invented proof would be worse than a missing one.
- R-2. Keep the `AneScheduler` seam. The two ordering tests are the ones reported over the suite's 1 minute limit, and on `develop` they still depend on a 50 ms sleep for arrival order and on a `.background` thread under load. The seam is three internal members and one changed line in `run`; `minimumJobPriority` is nil unless a test binds it, so production priorities are unchanged (`minimumJobPriorityRaisesOnlyInsideItsBinding` pins both sides), and it is never bound outside `HaloSpeechEngineTests` (R2's grep).
- R-3. Keep `captureForCheck`. CI skips the pixel captures (`TEST_RUNNER_HALO_SKIP_CAPTURE_TESTS=1` under `CI`), so the local `make test`, which CLAUDE.md section 5 makes the done gate, is where `-3811`, a late composite and an off-Space window fail, and that run shares the Mac with other worktrees. The helper never excuses a mismatch, and `WindowCaptureCheckTests` (no screen needed) runs on CI.
- R-4. Route `FloatingBarSnapshotTests` through `captureForCheck`: it is a whole-window pixel check like the four D6 sites. The opt-in `SettingsWindowTests.mountedModelsChecklistTracksOffline` (enabled only with `HALO_SKIP_CAPTURE_TESTS=0`) reads the AX tree of its own key window after it takes the foreground and fails with a report when it cannot; it is left as is, since an explicit opt-in run is a request for the real check.

## Open questions

- Q1 (for add-meeting-capture and add-always-on): `run` keeps the slot until the job returns, so a `.background` job starved by load delays a queued dictation final by as long as the starvation lasts. Should the scheduler escalate the running job (Swift 6.2 `Task.escalatePriority(_:to:)`, SE-0462) when a final queues, or keep `.alwaysOnPost` at `.utility` like `meetingRepass`? Not changed here: no production caller on `develop`.
- Q2 (lead): should local runs inside `halo-slot.sh` set a small slack (for example 3) by default? This change keeps 1 (strict) and relies on slots.

## Review decisions

Plan review (2026-12-07), applied:

- Blank captures (raised three times): D6 now treats a blank image (every sampled pixel transparent or black) like a thrown error, with the same single 500 ms retry; a second blank on the active Space is returned so the site's blank branch fails. Chosen over dropping "blank captures" from the Why, because nothing showed that every blank was off-Space, and the fixed 1.5 s wait under contention is a plausible active-Space cause.
- The `.background` starvation seam had no load-independent check: added `jobPriority(for:)`, `minimumJobPriorityRaisesOnlyInsideItsBinding` and the post jobs' `Task.currentPriority >= .medium` checks (D4); task 4.2's counts updated.
- `WindowSnapshot.describe(_:)` becomes internal and the helper uses it; task 6.1's numstat is `2 2`.
- The "Stability is proven before merge" requirement moved out of the spec delta into D7 and tasks section 7; it is a one-time gate, not lasting behavior.
- R6 names the four utility-priority tests still exposed to QoS starvation; they stay unchanged.
- The stress run is stated as a regression check in D7, R4 and the spec scenario; D4's proof rests on the deterministic checks.
- The change folder is committed with the proposal, and every section commit includes tasks.md, so the ledger survives a retried run (task 1.4 and each section's commit).
- `captureForCheck` injects its Space check and capture; `WindowCaptureCheckTests` covers six branches (D6, task 6.4).
- D2 adds a second `settle()` after the restart, so the nil check is deterministic; task 1.3 runs the unfixed variant as a scratch edit and expects failures.
- The timing audit nit: of its two options, the spec text is narrowed to comparison assertions, and the two implicit bounds are listed as audited and out of scope in proposal.md. Budgeting `AXReaderTests.swift:67` was rejected: its 140 ms is the length of a simulated hover, and CI's slack of 1000 would loop it for 140 s. `MeterLinkWakeTests.swift:16` counts iterations, so load lengthens its wait.
- The `-test-iterations` fallback now triggers on a concrete per-case pass count in a saved log (D7, tasks 7.3 and 7.5).
- Task 7.1 adds one HaloPlatform run at `HALO_TIMING_SLACK=1000`.

Implementation note (2026-12-07): task 6.5 first asked for a `project.pbxproj` grep for the two new test files. `project.yml` includes `AppTests` as a `syncedFolder`, so no test file is named there (existing ones such as `TimingBudget.swift` print 0 too); the task now relies on the suite actually running. It also first expected six passed tests; xcresult counts a test that records a known issue as an expected failure, so the missing display and off-Space cases show as two expected failures and four passed, which is the intended D6 behavior.

Rejected: none.
