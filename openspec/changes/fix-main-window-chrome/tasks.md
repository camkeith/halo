# Tasks: fix-main-window-chrome

Conventions for every task:
- Run commands from the repo root: `cd "$(git rev-parse --show-toplevel)"`. The branch is `feature/fix-main-window-chrome`. Never switch branches, push, rebase or stash, and never use `git add -A` or `git add .`. Commits happen only when the lead asks: stage explicit paths, use Conventional Commits, and end the message with `Co-Authored-By: Claude Opus 5.5 <noreply@anthropic.com>`. Never touch `.claude/settings.local.json`.
- Build, smoke and test only through `make`. Never call `xcodebuild` directly, and never use `swift build` or `swift test` for anything that imports MLX. DerivedData stays in `build/`. Run Python as `/usr/bin/python3 -I`.
- **References:** decisions D1 to D10, risks K1 to K8, open questions and Records R1 to R7 in `design.md`; requirements in `specs/app-shell/spec.md` and `specs/window-snapshots/spec.md`.
- **No network** in any task. No task changes a system setting (appearance, accent, accessibility) or asks for any permission; the snapshot tool sets the appearance on its own windows only.
- **Viewing images:** look at every PNG named in a verify step with the Read tool, and describe what it shows in the record.
- **Shell helpers.** Paste these into each shell that runs a task:
  ```sh
  APP=build/DerivedData/Build/Products/Debug/Halo.app
  SNAP=build/snapshots
  LOG() { /usr/bin/log show --start "$T0" --style compact --predicate 'subsystem == "io.github.camkeith.halo" AND process == "Halo"'; }
  SIZE() { sips -g pixelWidth -g pixelHeight "$1" | awk '/pixel/ {print $2}' | paste -sd x -; }
  QUIT() { osascript -e 'quit app id "io.github.camkeith.halo.dev"' 2>/dev/null || pkill -x Halo; sleep 2; }
  ```
  `LOG` calls `/usr/bin/log`, because zsh has a `log` builtin (R9). Before each app launch, set `T0=$(date '+%Y-%m-%d %H:%M:%S')`. After each check, run `QUIT`.
- **Capture needs an awake, unlocked GUI session** (design.md D7, K8). Before `make snapshots` or `make test`, make sure the display is awake and the session unlocked; for unattended runs, keep `caffeinate -d` running. If a capture still fails for that reason, record it and run with `TEST_RUNNER_HALO_SKIP_CAPTURE_TESTS=1`; never loosen a test.
- A `make test` verify counts as passing only if `xcrun xcresulttool get test-results summary --path build/Test.xcresult` shows `"result" : "Passed"` and `"failedTests" : 0`.
- Each task that records something in `design.md` adds one dated line under "Records", naming the task.
- No em dashes anywhere: code, comments, docs or commit messages.

## 1. Preflight

- [x] 1.1 Baseline. Verify:
  - `git branch --show-current` prints `feature/fix-main-window-chrome`.
  - `git status --short` lists nothing outside `openspec/changes/fix-main-window-chrome/`.
  - `make bootstrap && make build && make smoke` exits 0, the build log has a `signing:` line, and the smoke output has no `FAIL` line.
  - `system_profiler SPDisplaysDataType | grep -c Retina` prints at least `1`. If it prints `0`, every `2100x1360` below becomes the window size times the main display's backing scale; record the scale.
  - Record `sw_vers -buildVersion` and `xcodebuild -version | head -1` under "Records".

## 2. Window factory and snapshot tool

- [x] 2.1 Window factory (D4). In `App/MainWindowController.swift`, add `static func makeWindow() -> NSWindow`, holding today's steps:
  - the `NSHostingController(rootView: MainWindowView())` with `sceneBridgingOptions = .all`;
  - the `NSWindow` with the same style mask;
  - `contentViewController = hosting` and `isReleasedWhenClosed = false`;
  - `setContentSize` with the ideal tokens.

  Each existing comment moves with the line it explains. `init()` becomes `let window = Self.makeWindow()`, then `window.center()` and `window.setFrameAutosaveName("HaloMainWindow")`, in that order, then `self.window = window`, with their existing comments. Verify:
  - `grep -c 'static func makeWindow() -> NSWindow' App/MainWindowController.swift` prints `1`.
  - `awk '/static func makeWindow/,/^    }$/' App/MainWindowController.swift | grep -cE 'setFrameAutosaveName|center\(\)'` prints `0`.
  - `grep -c 'setFrameAutosaveName("HaloMainWindow")' App/MainWindowController.swift` prints `1`.
  - `awk '/init\(\)/,/^    }$/' App/MainWindowController.swift | grep -nE 'center\(\)|setFrameAutosaveName' | cut -d: -f2- | tr -d ' ' | paste -sd ' ' -` lists `window.center()` before `window.setFrameAutosaveName("HaloMainWindow")` (spec scenario "Window frame is remembered" from add-app-scaffold depends on this order, design.md D4).
  - `make build` exits 0.
  - **Saved-frame round trip.** Set `T0`, `open $APP`, `sleep 8`, `QUIT`, so a saved frame exists. Save it: `ORIG=$(defaults read io.github.camkeith.halo.dev "NSWindow Frame HaloMainWindow")`. Write a distinctive one that keeps the screen part: `defaults write io.github.camkeith.halo.dev "NSWindow Frame HaloMainWindow" "$(echo "$ORIG" | awk '{ $1 = 100; $2 = 120; print }') "`. Then `open $APP`, `sleep 8`, `QUIT`, and `defaults read io.github.camkeith.halo.dev "NSWindow Frame HaloMainWindow" | awk '{ print $1, $2 }'` prints `100 120` (if `center()` overrode the restored frame, the saved origin would change). Finally restore with `defaults write io.github.camkeith.halo.dev "NSWindow Frame HaloMainWindow" "$ORIG"`.
- [x] 2.2 Add `App/WindowSnapshot.swift` (D5, D6). Requirements:
  - **File layout.** The first line is `#if DEBUG` and the last non-empty line is `#endif`. It imports `AppKit`, `HaloCore` (for `HaloLog`) and `ScreenCaptureKit`.
  - **`enum WindowSnapshot`** is `@MainActor` and holds:
    - **Registry.** `static let windows: [(name: String, make: @MainActor () -> NSWindow)] = [("main-window", MainWindowController.makeWindow)]`, with a one-line comment saying later UI changes add their windows here.
    - **`static func capture(_ window: NSWindow) async throws -> CGImage`** (main actor) only gathers Sendable values from the window, then awaits the nonisolated helper below (D5 "Concurrency structure", R7):
      - `CGWindowID(window.windowNumber)`;
      - the display id from `window.screen`'s `deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")]`, as `CGDirectDisplayID`;
      - `sourceRect` = the window frame in that display's top-left coordinates (x = frame.minX - screen.frame.minX, y = screen.frame.maxY - frame.maxY, the frame's width and height);
      - `backingScaleFactor`.
    - **`nonisolated private static func grab(windowID:displayID:sourceRect:scale:) async throws -> CGImage`** takes only those values and does all ScreenCaptureKit work:
      - `SCShareableContent.currentProcess`;
      - the `SCWindow` whose `windowID` matches and the `SCDisplay` whose `displayID` matches;
      - `SCContentFilter(display:including: [scWindow])`;
      - `SCStreamConfiguration` with `sourceRect`, `width` and `height` = the rect size times `scale`, `showsCursor = false`, `backgroundColor = .clear` and `colorSpaceName = CGColorSpace.sRGB`;
      - `SCScreenshotManager.captureImage(contentFilter:configuration:)`.

      A missing window, screen or display throws a small private error enum, with cases named for what is missing.
    - **`static func runIfRequested() -> Bool`** reads `-HaloSnapshotWindows <dir>` from `ProcessInfo.processInfo.arguments` only. It returns `false` when the argument is absent. Otherwise it starts a `Task` running the D6 sequence and returns `true`:
      - A path that does not start with `/` fails.
      - Create the folder with intermediate directories.
      - For each registry entry, light then dark: make the window, set the appearance, `center()`, `makeKeyAndOrderFront(nil)`, `NSApp.activate()`, `contentView?.layoutSubtreeIfNeeded()`, `displayIfNeeded()`, `try await Task.sleep(for: .seconds(1.5))`, capture, write the PNG (`NSBitmapImageRep(cgImage:)`, PNG representation; the image is sRGB, so the PNG carries its sRGB profile), then log `snapshot wrote <name>-<appearance>.png key=<isKeyWindow> size=<w>x<h>` (`.public`) with `HaloLog.ui.notice` and `print` the same line to standard output. Then `close()`.
      - Finish with `exit(0)`. On any error, `HaloLog.ui.error("snapshot failed: ...")` with the error's type and case (the `SpeechDebugTrigger.caseName` approach; never `String(describing: error)`, which embeds a `CocoaError`'s path), then `exit(1)`.
  - **Concurrency.** Swift 6 strict concurrency with warnings as errors. No ScreenCaptureKit object crosses an isolation boundary; only `CGWindowID`, `CGDirectDisplayID`, `CGRect`, `CGFloat` and the returned `CGImage` do. Awaiting `SCShareableContent.currentProcess` from the main actor is a known compile error (R7). Only if the prescribed shape fails on the real target, use `@preconcurrency import ScreenCaptureKit` and record the error under "Records".

  Verify:
  - `head -1 App/WindowSnapshot.swift` prints `#if DEBUG`, and `grep -v '^[[:space:]]*$' App/WindowSnapshot.swift | tail -1` prints `#endif`.
  - `grep -rln 'ScreenCaptureKit' App Packages Services --include='*.swift'` prints only `App/WindowSnapshot.swift`.
  - `grep -c 'UserDefaults' App/WindowSnapshot.swift` prints `0`.
  - `grep -c 'nonisolated' App/WindowSnapshot.swift` prints at least `1`, and `grep -c 'colorSpaceName = CGColorSpace.sRGB' App/WindowSnapshot.swift` prints `1`.
  - `grep -c 'String(describing' App/WindowSnapshot.swift` prints `0`.
  - `make build` and `make lint` exit 0.
- [x] 2.3 Hook it into launch (D6). In `App/AppDelegate.swift`, `applicationDidFinishLaunching`, directly after the font registration `do`/`catch`, add:
  ```swift
  #if DEBUG
      // Debug snapshot mode: renders the registered windows to PNG and exits; nothing else starts (fix-main-window-chrome D6).
      if WindowSnapshot.runIfRequested() { return }
  #endif
  ```
  Verify:
  - `grep -n 'WindowSnapshot.runIfRequested' App/AppDelegate.swift` prints one line whose number is lower than the line of `statusItemController = StatusItemController`.
  - `make build` exits 0.
- [x] 2.4 Makefile (D6, D8).
  - **`snapshots` target.** Add `snapshots` to `.PHONY`, with a one-line comment naming fix-main-window-chrome D6, and this recipe:
    ```make
    snapshots:
    	@if [ "$(CONFIG)" != Debug ]; then echo "error: snapshots are Debug only (CONFIG=$(CONFIG))" >&2; exit 2; fi
    	@$(MAKE) --no-print-directory build
    	rm -rf build/snapshots
    	$(APP)/Contents/MacOS/Halo -HaloSnapshotWindows "$(CURDIR)/build/snapshots"
    	ls -1 build/snapshots
    ```
  - **CI skip.** In the `test` recipe, prefix the `xcodebuild test` command with `$(if $(CI),TEST_RUNNER_HALO_SKIP_CAPTURE_TESTS=1 )`, and add one comment line: the capture tests are skipped on CI runners (fix-main-window-chrome D8).

  Verify:
  - `make snapshots CONFIG=Release; echo "exit=$?"` prints the error line and `exit=2`, and no `xcodebuild` line.
  - `make -n test CI=true | grep -c 'TEST_RUNNER_HALO_SKIP_CAPTURE_TESTS=1 xcodebuild test'` prints `1`.
  - `make -n test | grep -c 'TEST_RUNNER_HALO_SKIP_CAPTURE_TESTS'` prints `0`.
- [x] 2.5 Snapshot the unfixed window: the expected-red evidence and a stability check. Run `A0=$(defaults read -g AppleInterfaceStyle 2>/dev/null || echo Light); T0=$(date '+%Y-%m-%d %H:%M:%S'); make snapshots`. Verify:
  - `[ "$(defaults read -g AppleInterfaceStyle 2>/dev/null || echo Light)" = "$A0" ]` succeeds: the system appearance is unchanged (spec "System appearance untouched").
  - It exits 0, and `ls $SNAP` prints exactly `main-window-dark.png` and `main-window-light.png`.
  - `SIZE $SNAP/main-window-light.png` and `SIZE $SNAP/main-window-dark.png` each print `2100x1360`.
  - `LOG | grep -c 'snapshot wrote'` prints `2`; `LOG | grep -c "$PWD/build/snapshots"` prints `0`; `LOG | grep -cE 'ping (ok|failed)|models'` prints `0`; `pgrep -x Halo` prints nothing.
  - The `make snapshots` output shows both `snapshot wrote ... key=` lines before the file list.
  - `sips -g profile $SNAP/main-window-dark.png` and the light file each name an sRGB profile.
  - **Colors.** Read the body pixel at (W - 40, T + 120) points of each PNG (for example with a short `/usr/bin/python3 -I` script that runs `sips -s format bmp` to a temp file and reads the pixel, or with `NSBitmapImageRep` in a scratch Swift script) and record it next to the `ground` token (#101412 dark, #e9edeb light). Each channel must be within 2/255. If it is not, the offset is not color-space conversion: find its source (for example capture a scratch window filled with a known flat sRGB color), record it in design.md D7, and report it to the lead before task 3.1; do not widen the tolerance without a recorded cause.
  - **Reading the PNGs.** In the dark PNG, a grey band with a hairline at its bottom edge sits above the detail, holds the title, and starts at the sidebar's right edge (the bug, R1); the light PNG shows the lighter band. The sidebar shows real glass with the Home row, not a white panel.
  - **Stability.** Copy the PNGs to `build/snapshots-red/`, run `make snapshots` twice more, and compare with `cmp`. If the files differ, look at both; the differences must be limited to anti-aliasing invisible at 100 percent. Otherwise raise the wait in 2.2 to 2.5 s and repeat.
  - Record the `key=` values, the stability result, the body pixels against the token, and what the PNGs show. If `key=false`, record it; the capture test does not depend on key state.
- [x] 2.6 Failure paths (spec "Relative folder refused", "Unwritable folder", "Stored preference with the same name"). Verify:
  - `T0=...; "$APP/Contents/MacOS/Halo" -HaloSnapshotWindows build/rel; echo "exit=$?"` prints `exit=1`; `test ! -e build/rel` succeeds; `LOG | grep -c 'snapshot failed'` prints `1`.
  - `T0=...; "$APP/Contents/MacOS/Halo" -HaloSnapshotWindows /System/HaloSnapshotProbe; echo "exit=$?"` prints `exit=1`; `LOG | grep 'snapshot failed'` names an error type; and `LOG | grep 'snapshot failed' | grep -c HaloSnapshotProbe` prints `0`.
  - Run `defaults write io.github.camkeith.halo.dev HaloSnapshotWindows -string "$PWD/build/pref"`, then `T0=...; open $APP; sleep 8`. `test ! -e build/pref` succeeds, `LOG | grep -c 'ping ok'` prints at least `2`, and the main window is open (`osascript -e 'tell application "System Events" to count windows of process "Halo"'` prints at least `1`; if System Events is not permitted, record that and rely on the ping lines). Then `QUIT` and `defaults delete io.github.camkeith.halo.dev HaloSnapshotWindows`.

## 3. Regression tests, red first

- [x] 3.1 Add `AppTests/MainWindowChromeTests.swift` (D8): a Swift Testing `@Suite @MainActor struct MainWindowChromeTests` with `@testable import Halo`, `import AppKit`, `import HaloUI` and `import Testing`.
  - **Test target dependency (D8, add-app-scaffold B2).** In `project.yml`, under `HaloAppTests` `dependencies`, add `- package: HaloUI` with `link: false` directly after the HaloCore entry, sharing its comment (built and importable, not linked; symbols come from the Halo test host). Never add it as a linked dependency. Run `make generate`.
  - **Shared helpers** (private, in the file):
    - `sidebarScrollViews(in:)`: the `NSScrollView`s under the first arranged subview of the first `NSSplitView` under `window.contentView` (`arrangedSubviews`, `isDescendant(of:)`). Record that the split view was found under "Records" (R11; the planned fallback was removed in task 8.2 as dead code).
    - `sidebarMaxX`: the largest `maxX` of those scroll views' rects in window coordinates (`convert(bounds, to: nil)`).
  - **`@Test func detailScrollViewSpansWindow() async throws`:**
    - `let window = MainWindowController.makeWindow()`, `window.orderFront(nil)`, `window.contentView?.layoutSubtreeIfNeeded()`, `try await Task.sleep(for: .milliseconds(200))`.
    - `#expect(window.toolbar != nil)`, `#expect(window.styleMask.contains(.fullSizeContentView))` and `#expect(window.frameAutosaveName.isEmpty)`.
    - Collect every `NSScrollView` under `window.contentView` (recursive walk over `subviews`) that is not a sidebar scroll view and has no `NSScrollView` ancestor. Convert each one's `bounds` to window coordinates (bottom-left origin; let `B = window.contentView!.bounds`).
    - `#expect` that one of them has `minX` within 0.5 pt of `B.minX`, `minY` within 0.5 pt of `B.minY` and `maxY` within 0.5 pt of `B.maxY` (under the sidebar, full height).
    - `#expect` that every one of them has `maxY` within 0.5 pt of `B.maxY` (under the toolbar), and that the collection is not empty.
    - Failure messages list all scroll view rects found, sidebar ones marked.
    - `window.close()`.
  - **`@Test(.disabled(if: ProcessInfo.processInfo.environment["HALO_SKIP_CAPTURE_TESTS"] == "1"), arguments: ["light", "dark"]) func toolbarRegionMatchesDetail(appearance: String) async throws`:**
    - Make the window, set `window.appearance` (`.aqua` or `.darkAqua`), `center()`, `orderFront(nil)`, sleep 1.5 s, then `let image = try await WindowSnapshot.capture(window)`.
    - Sample as D8 describes, with `NSBitmapImageRep(cgImage:)` and `colorAt(x:y:)`, its components read as they are, never through `usingColorSpace` (D7 "Measured cause", R11). `colorAt(x:y:)` uses a top-left origin: y is measured down from the window's top edge. Points are multiplied by `backingScaleFactor`, and every pixel in each range is sampled (no stride):
      - blank check first: if all sampled pixels have alpha 0, or all are pure black, or R is pure black, `Issue.record("capture is blank; the GUI session must be awake and unlocked")` and stop;
      - reference R at (W - 2 x inset, T + 120);
      - ground: each channel of R within 2/255 of `HaloTokens.Color.ground.value(for: .aqua or .darkAqua)` (an sRGB `0xrrggbb` value, so no literal color appears);
      - the column at x = W - 2 x inset, y from 6 to T + 24;
      - the row at y = 6, x from `sidebarMaxX` + 2 to W - 2 x inset;
      - the corner block, x from `sidebarMaxX` + 2 to `sidebarMaxX` + 6, y from 6 to 14 and from T - 4 to T + 24.
    - Each channel must be within 6/255 of R. On the first failing pixel, `Issue.record` which check failed, its point, its color and R's color as hex, then stop.
    - `window.close()`.
  - **Rules.** No window gets an autosave name, and no literal color appears. Tests are not scanned by lint guard 3; colors come only from the image and from `ColorToken.value(for:)`.

  Verify:
  - `awk '/^  HaloAppTests:/,/^schemes:/' project.yml | grep -A1 'package: HaloUI' | grep -c 'link: false'` prints `1`.
  - `make build && make smoke` exits 0 with no `FAIL` line (smoke check 11), and `find $APP -name 'HaloUI*.framework' | wc -l` prints `0`.
  - `make lint` exits 0.
  - If `@testable import Halo` does not compile, set `ENABLE_TESTABILITY: YES` under the Halo target's Debug settings in `project.yml`, run `make generate`, and record it (K7).
- [x] 3.2 Run the tests against the unfixed window. Run `make test; echo "exit=$?"`. Verify:
  - It prints a non-zero exit.
  - `xcrun xcresulttool get test-results summary --path build/Test.xcresult` shows `"failedTests"` equal to the number of failing test cases. Those cases are `detailScrollViewSpansWindow` and both `toolbarRegionMatchesDetail` cases (check with `xcrun xcresulttool get test-results tests --path build/Test.xcresult | grep -B2 -A6 -E 'detailScrollViewSpansWindow|toolbarRegionMatchesDetail'`), and no other test fails.
  - The failure messages show only the sidebar's list scroll view (about 220 pt wide, marked as sidebar) for the structural test. For the capture test they show a pixel in the band, with a color far from R (about #333535 against the dark ground), and the ground check passes (the body is already ground). Record the messages.

## 4. The fix

- [x] 4.1 Change `Packages/HaloUI/Sources/HaloUI/EmptyStateView.swift` to the D2 body:
  - Wrap the `VStack` in a `ScrollView`.
  - Keep the padding and `.frame(idealWidth: HaloTokens.Layout.readingMeasure, maxWidth: .infinity, alignment: .topLeading)` on the `VStack`, and drop `maxHeight`.
  - Add `.scrollBounceBehavior(.basedOnSize)` and `.background(HaloTokens.Color.ground.color, ignoresSafeAreaEdges: .all)` on the `ScrollView`.
  - Replace the sentence "Dictation and meetings arrive in later builds." with "Dictations and meetings you record on this Mac appear here." (D2 "Copy"). The headline and both type styles stay.
  - Update the doc comment: a scrolling, top-leading detail whose ground runs under the sidebar and the toolbar.
  - Change nothing else: `MainWindowView` and the window stay as they are (D2).

  Verify:
  - `grep -c 'ScrollView {' Packages/HaloUI/Sources/HaloUI/EmptyStateView.swift` prints `1`.
  - `grep -c 'ignoresSafeAreaEdges: .all' Packages/HaloUI/Sources/HaloUI/EmptyStateView.swift` prints `1`.
  - `grep -c 'maxHeight' Packages/HaloUI/Sources/HaloUI/EmptyStateView.swift` prints `0`.
  - `grep -c 'scrollBounceBehavior(.basedOnSize)' Packages/HaloUI/Sources/HaloUI/EmptyStateView.swift` prints `1`.
  - `grep -c 'later builds' Packages/HaloUI/Sources/HaloUI/EmptyStateView.swift` prints `0`, and `grep -c 'Dictations and meetings you record on this Mac appear here.' Packages/HaloUI/Sources/HaloUI/EmptyStateView.swift` prints `1`.
  - `git diff --quiet Packages/HaloUI/Sources/HaloUI/MainWindowView.swift` succeeds.
  - `grep -nE 'titlebarSeparatorStyle|toolbarStyle|toolbarBackgroundVisibility' App/MainWindowController.swift Packages/HaloUI/Sources/HaloUI/MainWindowView.swift Packages/HaloUI/Sources/HaloUI/EmptyStateView.swift` prints nothing (spec "No band-hiding overrides in the main window").
  - `make lint && make build` exits 0.
- [x] 4.2 Run the tests after the fix. Verify:
  - `make test` passes per the conventions, and the three new test cases are listed as passed.
  - `TEST_RUNNER_HALO_SKIP_CAPTURE_TESTS=1 make test` passes (same build settings as `make test`, so no rebuild; the CI wiring is covered by the `make -n` checks in 2.4), `toolbarRegionMatchesDetail` is reported as skipped (`xcrun xcresulttool get test-results tests --path build/Test.xcresult | grep -A6 toolbarRegionMatchesDetail` shows `Skipped`), and `detailScrollViewSpansWindow` passed.
- [x] 4.3 Review the fixed window (spec "No band under the toolbar", "Text keeps its inset"). Run `T0=...; make snapshots`, then `sips -c 320 440 --cropOffset 0 360 $SNAP/main-window-dark.png --out build/snapshots-corner-dark.png` and the same for light. Read all four images. Verify, in both appearances:
  - (a) the toolbar region over the detail is the same ground as the body, with no band and no hairline;
  - (b) ground surrounds the sidebar's rounded corners, the top-right one included (crops), with no darker rectangle;
  - (c) the headline starts about 40 px (20 pt) right of the sidebar's edge and 40 px below the toolbar, top-leading, and the sentence reads "Dictations and meetings you record on this Mac appear here.";
  - (d) the toolbar shows the title "Home" and the sidebar toggle;
  - (e) the sidebar is system glass with the Home row selected (graphite when `key=true`);
  - (f) nothing is gold.

  Then `cmp` against `build/snapshots-red/` shows that both files differ. Record the findings and the `key=` values.
- [x] 4.4 Check that a normal launch is unaffected. Run `make build`, then `T0=...; open $APP; sleep 8`. Verify:
  - `LOG | grep -c 'ping ok'` prints at least `2`, and `LOG | grep -c 'snapshot'` prints `0`.
  - Then `QUIT`, and repeat the 2.1 saved-frame round trip: the origin reads back as `100 120`, and the original value is restored afterwards.

## 5. Synthesis row

- [x] 5.1 In `docs/research/00-synthesis.md` section 10, insert directly after the row `| 2 | \`add-dev-signing\` | ...` this row:
  ```
  | 2a | `fix-main-window-chrome` | owner-reported fix (2026-12-02), amends the add-app-scaffold main window: the detail ground runs under the floating sidebar and the toolbar with no band or divider (the detail view owns its scroll view); Debug-only whole-window snapshot command (`-HaloSnapshotWindows`, `make snapshots`) reused by every later UI change | 0, 2 | none |
  ```
  Verify:
  - `grep -c '^| 2a | `fix-main-window-chrome`' docs/research/00-synthesis.md` prints `1`.
  - `grep -nE '^\| (2|2a|3) \|' docs/research/00-synthesis.md` prints three consecutive line numbers in the order 2, 2a, 3.

## 6. Documentation

- [x] 6.1 Update `README.md`:
  - **"Build from source".** Before "Other targets:", add a short "Window snapshots (Debug)" paragraph. It says that `make snapshots` builds Debug and writes `build/snapshots/<window>-light.png` and `-dark.png` for every registered window (today `main-window`), rendered as macOS composites them, glass included. It also says that:
    - it captures only Halo's own windows and needs no Screen Recording permission;
    - each appearance is set on the window, not the system;
    - it shows one key state and none of the system accessibility settings, hover states or the desktop;
    - the underlying argument is `-HaloSnapshotWindows <absolute folder>`;
    - each file's `key=` state is printed; judge glass and selection color only on `key=true` images;
    - pixels are sRGB, so they compare directly with the tokens;
    - capture needs an awake, unlocked GUI session; the chrome capture test in `make test` needs the same, and `TEST_RUNNER_HALO_SKIP_CAPTURE_TESTS=1 make test` skips it locally (next to the existing `TEST_RUNNER_HALO_MODEL_TESTS` note);
    - Release builds have none of it.
  - **"Other targets".** Add the table row `| \`make snapshots\` | render every registered window in light and dark to \`build/snapshots/\` (Debug only) |`.

  Verify:
  - `grep -c 'make snapshots' README.md` prints at least `2`.
  - `grep -c 'HaloSnapshotWindows' README.md` prints at least `1`.
  - `grep -c 'TEST_RUNNER_HALO_SKIP_CAPTURE_TESTS' README.md` prints at least `1`.
- [x] 6.2 Update `CLAUDE.md`:
  - **Section 2.** After the dev signing line, add `- **Exists:** main window chrome fix (\`openspec/changes/fix-main-window-chrome\`): the detail ground runs under the floating sidebar and the toolbar (the detail view owns its scroll view); Debug-only whole-window snapshots (\`make snapshots\`, \`-HaloSnapshotWindows\`) and the main-window chrome tests.`
  - **Section 5 table.** Add `| \`make snapshots\` | Debug only: render every registered window in light and dark to \`build/snapshots/\` for review |`.
  - **Section 8.** Add a bullet after **Design:**: `- **UI review:** every UI change registers its new windows in \`App/WindowSnapshot.swift\`, runs \`make snapshots\`, and reviews the whole-window PNGs in light and dark (frame, toolbar and sidebar included, not only the SwiftUI view). Column views own a scroll view that fills the column and paint \`ground\` under the sidebar and toolbar; in the main window, never use titlebar-separator, toolbar-style, toolbar-background or custom blur code to hide a band (fix-main-window-chrome D2, D3). Capture needs an awake, unlocked GUI session; \`TEST_RUNNER_HALO_SKIP_CAPTURE_TESTS=1 make test\` skips the chrome capture test locally when it cannot have one.`

  Verify:
  - `grep -c 'fix-main-window-chrome' CLAUDE.md` prints at least `2`.
  - `grep -c 'make snapshots' CLAUDE.md` prints at least `2`.
  - `grep -c 'TEST_RUNNER_HALO_SKIP_CAPTURE_TESTS' CLAUDE.md` prints at least `1`.
- [x] 6.3 Update `Packages/HaloUI/CLAUDE.md`:
  - **Types table.** The `EmptyStateView` role becomes "top-leading empty detail column in a scroll view; `ground` runs under the sidebar and the toolbar".
  - **Rules.** Add the D3 rule as one bullet, plus a bullet: "Review UI changes as whole windows with `make snapshots` (light and dark PNGs in `build/snapshots/`); register new windows in `App/WindowSnapshot.swift`."
  - **Tests line.** Add that the main-window chrome tests live in `AppTests/MainWindowChromeTests.swift` (hosted by `Halo.app`, `HaloUI` a build-only `link: false` dependency of the test target; capture test needs an awake, unlocked GUI session, skipped on CI and locally with `TEST_RUNNER_HALO_SKIP_CAPTURE_TESTS=1`).

  Verify:
  - `grep -c 'make snapshots' Packages/HaloUI/CLAUDE.md` prints at least `1`.
  - `grep -c 'MainWindowChromeTests' Packages/HaloUI/CLAUDE.md` prints `1`.
- [x] 6.4 Amend `openspec/changes/add-app-scaffold/tasks.md` human check 13.2 (unticked) to match the macOS 26 floating sidebar this change documents (R1): replace "the traffic lights sit on the sidebar's glass and the sidebar runs up to the window's top edge; the detail's stone ground continues under the toolbar with no separate title-bar band or divider line" with "the sidebar is a floating glass panel, and the detail's stone ground surrounds all four of its rounded corners and continues under the toolbar with no band or divider line (amended by fix-main-window-chrome)", and replace the sentence "Dictation and meetings arrive in later builds." with "Dictations and meetings you record on this Mac appear here.". Keep the type checks and the item number. Verify:
  - `grep -c 'fix-main-window-chrome' openspec/changes/add-app-scaffold/tasks.md` prints `1`.
  - `grep -c 'later builds' openspec/changes/add-app-scaffold/tasks.md` prints `1` (task 3.5, the shipped record, is not rewritten).
  - `grep -n '^- \[ \] 13.2' openspec/changes/add-app-scaffold/tasks.md` prints one line, still unticked.
  - `openspec validate add-app-scaffold --strict` exits 0.
- [x] 6.5 Docs guard. Verify that `make docs-check` prints `ok docs-check` and exits 0.

## 7. Final checks

- [x] 7.1 Verify that `make lint && make build && make smoke && make test && make docs-check` exits 0, with:
  - no `FAIL` in the smoke output;
  - `make test` passing per the conventions, the three new test cases passed.

  Then run `make build && make smoke` again, so the plain product is current.
- [x] 7.2 Release contains no snapshot tool (spec "Release binary"; this compiles MLX in Release and takes several minutes). Run `make build CONFIG=Release`. Verify:
  - It exits 0.
  - `otool -L build/DerivedData/Build/Products/Release/Halo.app/Contents/MacOS/Halo | grep -c ScreenCaptureKit` prints `0`.
  - `strings build/DerivedData/Build/Products/Release/Halo.app/Contents/MacOS/Halo | grep -c HaloSnapshotWindows` prints `0`.
  - The Debug counterpart `otool -L $APP/Contents/MacOS/Halo.debug.dylib | grep -c ScreenCaptureKit` prints `1` (the check is meaningful). If the Debug app has no `Halo.debug.dylib`, use the executable and record it.
- [x] 7.3 Repository hygiene. Verify:
  - `openspec validate fix-main-window-chrome --strict` exits 0.
  - `grep -rn "$(printf '\342\200\224')" openspec/changes/fix-main-window-chrome App AppTests Packages/HaloUI Makefile README.md CLAUDE.md docs/research/00-synthesis.md | wc -l` prints `0`.
  - `git status --short` lists only the paths in proposal.md "Impact" (including `project.yml` for the build-only HaloUI dependency and `openspec/changes/add-app-scaffold/tasks.md`) plus `openspec/changes/fix-main-window-chrome/`. `git diff project.yml` shows only the HaloUI `link: false` entry (and the K7 testability setting only if task 3.1 needed it, recorded).
  - `git status --short | grep -c '\.png'` prints `0`.
  - `pgrep -x Halo` prints nothing.
- [x] 7.4 Records. Verify that design.md "Records" has dated lines for tasks 1.1, 2.5, 3.2 and 4.3.

## 8. Review fixes

- [x] 8.1 Snapshot without the window shadow (spec "No shadow"). In `grab()`, set `configuration.ignoreShadowsDisplay = true`. Verify: after `make snapshots`, the pixels at (0, 0), (5, 5), (10, 10), (2095, 4), (0, 1359) and (2099, 1359) px of both PNGs are (0, 0, 0, 0), and the body is still the `ground` token; record it (R15).
- [x] 8.2 Capture test: assert alpha 0 at (0, 0) px, add `.timeLimit(.minutes(1))`, and remove the unused sidebar fallback and its `method` plumbing. Verify: `make test` passes with both capture cases run.
- [x] 8.3 `make snapshots` through LaunchServices (spec "Make target for snapshots", "Window not key"): `open -W -n $(APP) --stdout "$(CURDIR)/build/snapshots.log" --args ...`, print the log, fail unless it has the line `snapshot done`, fail on `key=false`. The app prints `snapshot done` after the last file, prints `snapshot failed: <reason>` on failure, and fails with `timeout` after 120 s. Verify: `make snapshots` exits 0 and prints `key=true` for both files; README.md, CLAUDE.md and design.md D6, D7 match; record it (R15).
- [x] 8.4 Run `make lint`, `make build`, `make smoke`, `make test` and `make docs-check`, and `openspec validate fix-main-window-chrome --strict`. Verify: all exit 0; record it (R16).

## Human checks (owner, not ticked by agents)

- HC1. Run `make run`. With the system in dark mode, then in light mode, look at the main window: the detail ground runs under the toolbar and around the floating sidebar, with no band, no divider and no dark rectangle behind the sidebar's top-right corner. The text has generous space from the sidebar.
- HC2. Hide and show the sidebar from the View menu and the toolbar button; resize the window to its minimum and back. No seams appear. Then, in both appearances, two-finger scroll up and down hard with the trackpad over the Home empty state: the text and the ground do not move, and no scroll-edge blur appears under the toolbar.
- HC3. Enter and leave full screen.
- HC4. Turn on Reduce Transparency, then Increase Contrast (System Settings, Accessibility, Display), and look again; turn them off afterwards. Then turn on VoiceOver and step through the detail: it reads the Home title, then "Nothing here yet", then the sentence, with no empty or unlabeled element and no extra stop on the scroll area; turn VoiceOver off afterwards.
- HC5. Compare the window side by side with a stock macOS 26 app that has a sidebar and a scrolling detail (for example Notes or Reminders): the chrome should look the same.

## Workflow follow-up

- **Commit and merge:** the lead commits with explicit paths (suggested: `fix: let the main window detail run under the sidebar and toolbar`, then `feat: add debug whole-window snapshots`), opens a pull request into `develop` after an independent review, and archives the change after merge. On the pull request, the reviewer may test open question 1 (capture on GitHub runners) in a throwaway commit.
- **Archive order:** archive after `add-app-scaffold`, because this change ADDs a requirement to its `app-shell` capability.
- **Later UI changes** (`add-permissions-onboarding`, `add-floating-bar`, `add-library-views` and onward) register their windows in `App/WindowSnapshot.swift`, attach the light and dark PNGs to their review, and follow the D3 detail-view rule.
- **`upgrade-toolchain-xcode-27`:** re-runs tasks 2.5, 4.2 and 4.3 on Xcode 27.2 and macOS 27 (K3).

## Flow review (2026-12-23)

- [x] Return focus to the open command palette on repeated Command-K without clearing its query.
