# Design: support-macos-27-3

Measured on 2026-12-18 on macOS 27.3 (26C62), Xcode 27.3 (27C47), with small AppKit and SwiftUI probes (not committed) and the app's own tests.

## Decisions

### D1. Notch tracking areas are added at creation

macOS 27.3 calls `updateTrackingAreas()` only once the pointer is in the window. A window shown elsewhere has no area until then, so `NotchRestCostTests` counted 0 instead of 1. Hover itself still worked in the probes: with click-through panels tiled over the screen and the pointer moved by hand, every panel crossed in the runs with a control got its call and its `mouseEntered`, the same as panels whose area was added at creation. One earlier run without a control missed most crossings, unexplained.

The two notch views now add one `.inVisibleRect` area in `init`, which is simpler and makes "one tracking area at rest" true wherever the pointer is.

The other users stay as they are: `CalendarTimeGridView`, `GraphCanvasView`, `AskWash`, `SpeedControl`, `TranscriptPlayerView` and `WaveformView` add their area on the call, which comes before the first entry. `FloatingBarController` adds its area itself and corrects a stale rect on the same call (probed: a resized view is right on entry). `LedgerSelection` already adds its area once.

### D2. The toolbar band in a window that is not key is the system's

On macOS 27.3 a window with a unified toolbar that is not key draws a lighter toolbar region and a hairline below it. A plain SwiftUI `NavigationSplitView` window does the same. The same window has neither while it is key: 84 of 84 captures of Halo's window while key had no band, and 14 of 14 while another window was key had it. Being main is not enough: while a panel holds the keyboard, the window keeps its colored traffic lights and shows the band (3 of 3). `MainWindowChromeTests` captured windows that were not key.

| Tried in a probe window that was not key | Band | Hairline |
|---|---|---|
| `.scrollEdgeEffectStyle(.soft)`, `.scrollEdgeEffectHidden`, `List`, an `NSScrollView`, `titlebarSeparatorStyle = .none` | stays | stays |
| `ground` painted under the toolbar | covered | stays |
| `titlebarAppearsTransparent` | gone | gone |

Home, Dictations' list and the library's List passed only because the Lens bar paints opaque `ground` up through the toolbar.

Halo keeps the system's look. DESIGN.md takes macOS 27's chrome as it comes, and fix-main-window-chrome D2 rules out window-level overrides. On macOS 27 the test captures the key window, as `make snapshots` already requires; on macOS 26 it still captures one that is not key. Checking for key only before the wait was not enough: 3 of 6 repeat runs failed with the band. The band also outlasts the moment a window becomes key. The test now accepts a capture only if the window stayed key from before the wait until after the capture, tries three times, and then fails. A mismatch in a key window always fails. The cost: no test covers the look of a window that is not key on macOS 27.

### D3. Clicks before the first layout

In a window that has not been laid out, SwiftUI's scroll container is not in the view tree yet, so a click reaches only the hosting view: 0 of 12 probe clicks worked, against 12 of 12 after `layoutSubtreeIfNeeded()`. AX lists the rows before that. A person cannot click a window that was never drawn, so `CalendarDayLedgerTests` and `CalendarMonthYearViewTests` lay out first and Halo does not change.

### D4. The Year month title is focusable

With Keyboard navigation off, the macOS default, a plain SwiftUI button on macOS 27.3 cannot take focus, and an accessibility client that sets `AXFocused` gets success with no effect. The calendar spec has Return and Space open the month from the focused title. The title now uses `.focusable(interactions: .edit)`, as Month pills do, and handles both keys. The cost: Tab stops at the twelve titles with the setting off.

### D5. The date picker follows its field

When the day changes while the picker is open, the field's label grows ("Today" becomes a date), its center moves 11.75 pt and macOS 27.3 moves the popover 12 pt with it. The size does not change. The test now compares the size and the bottom edge exactly, and lets the popover move sideways only as far as its field did. The second display plays no part: both windows were on the main one.

### D6. Hosted runners

The `macos-26` image has only Xcode 26.0.1 to 26.6. The `xcode-27` image (20261216.0451, macOS 27.0.1) has Xcode 27.3, build 27C47, at `/Applications/Xcode_27.3.app`. It is listed as a release candidate, and actions/runner-images #15551 asks to remove it. So `ci.yml` warns and uses 27.2 when 27.3 is missing. `release.yml` has no fallback: a release is built with the pinned Xcode or not at all. Its promotion job builds nothing and stays on `macos-26`.

### D7. Two fixtures that failed for other reasons

- `NotchPresentingTests` split the main display in half and expected the panel centered exactly on a half. With the 1314 pt wide second display as the main one, a half was 657 pt and its center fell on a half point, while panels sit on whole points. The fixture now makes even halves; the assertions are unchanged.
- `RetrievalMigrationTests` listed migrations only up to v25, and the store is at v36. It failed on the base commit too. The list is complete again.

### D8. macOS 26 tests what Xcode 27.3 built

`xcode-27-canary.yml` (named macOS 26) built and tested with Xcode 26.6. The pinned mlx-swift-lm no longer compiles there (`ChatSession.swift`: "pattern that the region-based isolation checker does not understand"), and the image has no newer Xcode. Now a job on `xcode-27` builds the app and the tests, and a job on `macos-26` runs the smoke check and the tests on those products. That is also closer to a release, which Xcode 27.3 builds and macOS 26 runs.

- Test bundles for the Mac contain no test framework; they load the one of the Xcode that runs them. 26.6's Testing lacks `Testing.__SourceBounds`, which 27.3's macros call, so no bundle loaded. 27.3's Testing framework (minimum macOS 14) now lies beside the tests, where dyld looks first. XCTest is still 26.6's.
- The framework goes to the second job through the Actions cache, not an artifact: anyone signed in can download the artifacts of a public repository.
- The smoke check runs on a plain `make build` app. Building the tests puts their bundle, with its own fonts, into `Halo.app`, and check 8 rejects that.
- `Scripts/launch-check.sh` starts the app as a user would and reads its log: both services answer the ping and the library opens, with no permission granted. Every run does this with the Debug app, last, because it leaves a library behind. Started with a `tag`, the workflow does it with the DMG of that published release, after `stapler`, `codesign` and Gatekeeper's assessment. A draft is invisible to a read-only token.
- Not used: patching mlx-swift-lm for this workflow (`mlx_sources.py` refuses changed sources, and the tests would cover other code than the release), and a compiler setting (26.6 lists none that turns off only this check).

## Risks

- The test run uses Debug products. The signed release gets only the launch check, and only once it is published.
- The `xcode-27` image runs macOS 27.0.1, not 27.3.
