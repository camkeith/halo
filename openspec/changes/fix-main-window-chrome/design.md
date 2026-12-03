# Design: fix-main-window-chrome

## Context

Sources, cited by section. "Synthesis" is `docs/research/00-synthesis.md`; report names drop the `docs/research/` prefix and `.md`.

| Decision input | Source |
|---|---|
| AppKit lifecycle and window chrome, SwiftUI views hosted in AppKit | synthesis D1; CLAUDE.md section 3 |
| Main window is a `NavigationSplitView`, first launch 1050 x 680 pt, minimum 720 x 480 (tokens) | synthesis section 2.9; DESIGN.md "Layout" |
| "The frame is stock; the character is in what the columns hold." Content inset 20; reading measure 680, leading-aligned, never centered | DESIGN.md "Layout" |
| Glass only on the sidebar, toolbar and inspector, "drawn by the system with zero custom code"; "If it scrolls, it is opaque stone" | DESIGN.md "Elevation & Depth"; synthesis D19 |
| "Keep `.scrollEdgeEffectStyle(.automatic, for: .top)` on reading views ... Do not stack custom blurs under the toolbar" | DESIGN.md "Elevation & Depth", "Scroll edges" |
| "Because the chrome is stock, all of [macOS 27's edge-to-edge sidebars] arrives automatically; nothing here depends on the Tahoe floating sidebar" | DESIGN.md "Elevation & Depth", "macOS 27" |
| Only the key window shows the active glass look; a non-key window renders the inactive, foggier style | 07-macos-integration section 11 |
| No Screen Recording permission | synthesis D18; CLAUDE.md section 8 "Privacy" |
| Swift Testing for unit and integration tests; CI on GitHub-hosted `macos-26` with no models or GPU | synthesis D21, D22 |
| The window construction (`NSWindow` with `.fullSizeContentView`, `contentViewController = hosting`, `sceneBridgingOptions = .all`), token sizes and the minimum frame on the split view | add-app-scaffold design.md D4, R17 |
| Debug launch arguments are read from `ProcessInfo.arguments` only, never `UserDefaults`; Release has none | add-model-store design.md D11; add-speech-service design.md D11 |
| Debug builds are signed with the local identity; the Debug bundle id is `io.github.camkeith.halo.dev` | add-dev-signing design.md D4, D5 |

What exists today (read for this plan):
- `App/MainWindowController.swift` builds the window by hand: `NSHostingController(rootView: MainWindowView())` with `sceneBridgingOptions = .all`, then an `NSWindow` with `[.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView]`, then `contentViewController`, `isReleasedWhenClosed = false`, `setContentSize(ideal tokens)`, `center()` and `setFrameAutosaveName("HaloMainWindow")`.
- `Packages/HaloUI/Sources/HaloUI/MainWindowView.swift` holds a `NavigationSplitView` with a `.sidebar` list (one Home row, column width from `HaloTokens.Layout.sidebar*`) and `EmptyStateView().navigationTitle("Home")` as the detail. The minimum size is set by `.frame(minWidth:minHeight:)` on the split view.
- `Packages/HaloUI/Sources/HaloUI/EmptyStateView.swift` is a plain `VStack` with `.padding(contentInset)`, `.frame(idealWidth: readingMeasure, maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)` and `.background(HaloTokens.Color.ground.color)`. There is no scroll view.
- `App/AppDelegate.swift` registers fonts, creates the status item and main window, pings the services, and in Debug reads `-HaloInstallOnboardingModels`, `-HaloInstallModel` and (through `SpeechDebugTrigger`) `-HaloTranscribeFile`.
- `AppTests/` holds `ServicePingTests` (Swift Testing, hosted by `Halo.app`). `HaloAppTests` sets `TEST_HOST` and `BUNDLE_LOADER` to the app (`project.yml`).
- The Makefile's `test` recipe runs `xcodebuild test`. Variables named `TEST_RUNNER_<NAME>` in xcodebuild's environment reach the test process as `<NAME>`, the pattern `TEST_RUNNER_HALO_MODEL_TESTS=1 make test` already uses.

## Goals / Non-Goals

**Goals**
- The real main window, in light and dark, shows the detail ground running unbroken under the toolbar and around the floating sidebar's rounded corners, with no band and no divider the system would not draw in a stock window whose detail scrolls. The text keeps its 20 pt inset from the sidebar and sits below the toolbar.
- A Debug-only command renders whole windows, frame and system glass included, to PNG in light and dark, with no Screen Recording permission. Agents and reviewers can look at every later UI change with it.
- A regression test fails on today's window and passes after the fix.

**Non-Goals** (owners in proposal.md "Out of scope"): new screens or toolbar items, DESIGN.md or token edits, golden-image diffing, snapshots of panels and menus, accessibility-setting variants, capture tests in CI.

## Decisions

### D1. Root cause (measured 2026-12-02, Records R1 to R3)

The lead's diagnosis was checked and does not hold:
- **The ground already extends under the sidebar and the toolbar.** `.background(HaloTokens.Color.ground.color)` resolves to `background(_:ignoresSafeAreaEdges:)`, the `ShapeStyle` overload, whose default is `.all`. The detail split item's view spans the whole window (frame 0, 0, 1050, 680) with safe-area insets top 52 and leading 228, and the ground fills all of it. The composited pixel in the 8 pt gutter left of the floating sidebar is the ground color.
- **The hand-built window is not the cause.** A stock SwiftUI `App` with `WindowGroup` and the same `NavigationSplitView` has the same view tree (same `NSToolbar` items, `toolbarStyle` automatic, `titlebarSeparatorStyle` automatic, `.fullSizeContentView`) and shows the same band in its composited capture (R2).
- **The band is AppKit's titlebar background for a column without a scroll view.** With a non-scrolling detail, AppKit inserts an `NSTitlebarBackgroundView` that holds an `NSScrollPocket` (the scroll-edge effect) at x 228 to 1050, y 0 to 52. It is drawn in the hard style with a divider at its bottom edge, because nothing scrolls beneath it. In the composited dark capture the band is #272828 over a #101412 detail (raw PNG bytes, R9; the proposal spike's #333535 over #151916 was a `colorAt` misreading, D7 "Measured cause"), with a lighter hairline at 52 pt. Its left edge is the sidebar's right edge, so the band's corner meets the sidebar's rounded top-right corner. This matches the owner's screenshot.
- **With a `ScrollView` as the detail, the pocket moves into the scroll view.** The SwiftUI `HostingScrollView` spans the whole window (0, 0, 1050, 680). The titlebar background view becomes full width and transparent over static content. The composited toolbar region then equals the detail ground in both appearances (R3), the hairline is gone, and the sidebar's rounded corners sit on ground on every side.

### D2. The fix: the detail view owns its scroll view; no window-level code

`EmptyStateView` becomes:

```swift
ScrollView {
    VStack(alignment: .leading, spacing: HaloTokens.Spacing.sm) { /* headline and sentence as today */ }
        .padding(HaloTokens.Layout.contentInset)
        .frame(idealWidth: HaloTokens.Layout.readingMeasure, maxWidth: .infinity, alignment: .topLeading)
}
.scrollBounceBehavior(.basedOnSize)
.background(HaloTokens.Color.ground.color, ignoresSafeAreaEdges: .all)
```

- The `ScrollView` applies the safe area to its content, so the text is laid out exactly as before: 20 pt from the sidebar's trailing edge and 20 pt below the toolbar (R3: same text position as today). The ground ignores every safe area. Spelling out `ignoresSafeAreaEdges: .all` removes the dependence on overload resolution that add-app-scaffold D4 relied on silently.
- `maxHeight: .infinity` is dropped: inside a scroll view it has no meaning. The scroll view fills the column, and its content is top-leading.
- `.scrollBounceBehavior(.basedOnSize)` stops a short empty state from rubber-banding. Content taller than the column scrolls normally.
- The default scroll-edge style (`.automatic`) is kept, as DESIGN.md asks. It is not set explicitly, because the default is already right.
- **Not added, because each was measured and changes nothing (R4):** `window.titlebarSeparatorStyle = .none`, `window.toolbarStyle = .unified`, and `.toolbarBackgroundVisibility(.hidden, for: .windowToolbar)` on a non-scrolling detail. Each leaves the band and the hairline in place. Adding them would be dead code, and it would fight the stock chrome that DESIGN.md asks for.
- **`.backgroundExtensionEffect()` is not used here.** It mirrors and blurs a view into the safe-area regions beside it, which is meant for imagery under a floating sidebar. On a flat ground it adds nothing visible in the composited capture and does not remove the band, and it adds a mirrored layer in the strip under the sidebar (R4). It is not banned: when a later change puts imagery in a detail, it can adopt the effect for that image.
- **Scope of the ban.** The spec forbids titlebar-separator, toolbar-style and toolbar-background overrides only in the main window's construction and its detail views (`App/MainWindowController.swift`, `MainWindowView.swift`, `EmptyStateView.swift`), where they were measured to hide nothing. A later window (Settings, onboarding) may set a toolbar style for its own reasons; it is reviewed with the snapshot tool like any other window.
- **Copy.** The sentence "Dictation and meetings arrive in later builds." is roadmap copy, which the owner quality bar forbids in a user-visible window. Since this change edits the view and makes its PNGs the review reference, the sentence becomes "Dictations and meetings you record on this Mac appear here." (a fact about where things will show, promising no build). The headline "Nothing here yet" and both type styles stay. The missing DESIGN.md action remains the known add-app-scaffold D4 deviation; `add-library-views` replaces this empty state with the real Home surface (proposal.md "Out of scope").
- `MainWindowView` and the window are unchanged, apart from the factory (D4).

### D3. Rule for every later column view

A detail (or content) column view owns one scroll view that fills the column: SwiftUI `ScrollView`, `List`, `Table`, or a TextKit 2 `NSTextView` in its `NSScrollView` (synthesis D1). It paints `ground` with `ignoresSafeAreaEdges: .all`, and it keeps text and controls inside the safe area with the DESIGN.md content inset. It never wraps another view's scroll view in a second scroll view. The rule goes into `Packages/HaloUI/CLAUDE.md`.

The spec states this per column, not for today's two-column layout: the column next to the floating sidebar paints ground under the sidebar to the window's leading edge, and every column that is not a floating glass column (sidebar, later the inspector) paints ground under the toolbar to the top edge. In `add-library-views` (sidebar, content list, detail, inspector; DESIGN.md "Layout"), the content list runs under the sidebar and both the list and the detail run under the toolbar; the structural test (D8) keeps holding without a MODIFIED delta. The snapshot tool (D6) and the tests catch a violation for the main window. Later changes register their windows with the tool.

### D4. Window factory

`MainWindowController` gains `static func makeWindow() -> NSWindow` (internal, `@MainActor` through the class's isolation). It does today's steps 1 to 4: the hosting controller with `sceneBridgingOptions = .all`, the `NSWindow` with the same style mask, `contentViewController`, `isReleasedWhenClosed = false`, and `setContentSize` with the ideal tokens. `init()` calls it, then runs `center()` and `setFrameAutosaveName("HaloMainWindow")` exactly as today. The snapshot tool and the tests use the factory and never set an autosave name, so they neither read nor overwrite the user's saved frame (window-snapshots spec "Snapshot and test windows leave the saved frame alone"). The order in `init()` matters: `setFrameAutosaveName` restores the saved frame, so `center()` must run before it or it would override the restored frame on every launch; task 2.1 checks the order and a saved-frame round trip. The comments explaining why the window is built before the hosting controller is assigned, and why the size is set after the content, stay with the code they explain.

### D5. Capture method: ScreenCaptureKit, own windows, no consent

Four methods were measured on this Mac (R5, R6):

| Method | Result | Decision |
|---|---|---|
| `NSView.cacheDisplay(in:to:)` on `window.contentView?.superview` | Glass sidebar drawn opaque white with no list rows. Toolbar band drawn (#262626 dark), but titlebar materials are approximations. SwiftUI `ScrollView` content and its background not drawn at all (the whole detail transparent). | Rejected: it would hide exactly the class of bug this change fixes, and it would show the fixed window as broken. |
| `CGWindowListCreateImage` with `.optionIncludingWindow` | Correct composited image of the window. The SDK marks it obsoleted in macOS 15 ("Please use ScreenCaptureKit instead", a compile error); it is reachable only through `dlsym`. | Rejected: obsoleted API. |
| ScreenCaptureKit, `SCContentFilter(desktopIndependentWindow:)` | Correct composited image, but it includes the window shadow and scales the window down inside the requested size. | Rejected. |
| ScreenCaptureKit, `SCContentFilter(display:including: [window])` with `sourceRect` = the window frame | The exact window at backing scale (2100 x 1360 px for 1050 x 680 pt): real Liquid Glass sidebar, list rows, selection, traffic lights, toolbar items, rounded corners. The window shadow is drawn inside `sourceRect` unless `ignoreShadowsDisplay` is set (R15); with it, outside the corners is transparent. | **Chosen**, with `ignoreShadowsDisplay = true`. |

- The windows come from `SCShareableContent.currentProcess` (macOS 14.4). The SDK header says it returns the windows "available to capture by current process without user consent via TCC". Measured: it works in this session, which has no Screen Recording permission, and shows no prompt.
- The display is the `SCDisplay` whose `displayID` equals the window's `screen`'s `NSScreenNumber`.
- `sourceRect` is the window frame converted to that display's top-left coordinates: x = frame.minX - screen.frame.minX, y = screen.frame.maxY - frame.maxY, with the frame's width and height.
- `width` and `height` are the frame size times `backingScaleFactor`. `showsCursor = false`, `backgroundColor = .clear`, `ignoreShadowsDisplay = true` (macOS 14.0), and `colorSpaceName = CGColorSpace.sRGB`, so pixels compare directly with the sRGB tokens (D7 "Colors"). One call to `SCScreenshotManager.captureImage(contentFilter:configuration:)` (macOS 14.0) returns a `CGImage`.
- **Concurrency structure (R7).** `SCShareableContent` is not `Sendable` and its async `currentProcess` getter is nonisolated, so awaiting it from a `@MainActor` function is a Swift 6 error. The capture is therefore split: `static func capture(_ window: NSWindow) async throws -> CGImage` stays `@MainActor` and only reads Sendable values from the window (`CGWindowID(window.windowNumber)`, the screen's `CGDirectDisplayID`, the `sourceRect` in display coordinates and `backingScaleFactor`), then awaits a `nonisolated static func` that takes only those values, finds the `SCWindow` and `SCDisplay` itself, builds the filter and configuration, and returns the `CGImage`. No ScreenCaptureKit object crosses an isolation boundary. The recorded fallback, only if that shape fails on the real target, is `@preconcurrency import ScreenCaptureKit`, recorded under "Records".
- `capture` is used by both the command (D6) and the capture test (D8).

### D6. The snapshot command

- **File:** `App/WindowSnapshot.swift`, whole file inside `#if DEBUG`, `import ScreenCaptureKit`.
- **Registry:** `static let windows: [(name: String, make: @MainActor () -> NSWindow)] = [("main-window", MainWindowController.makeWindow)]`. A later UI change adds one line per window. Names are lowercase and hyphenated.
- **Trigger:** `-HaloSnapshotWindows <dir>`, from `ProcessInfo.processInfo.arguments` only, the same pattern as `SpeechDebugTrigger`. `AppDelegate.applicationDidFinishLaunching` checks it first in Debug, after font registration. When it is present, the delegate returns without creating the status item or the main window, pinging the services, or touching the model store. `applicationShouldHandleReopen` does nothing while a snapshot runs, because `mainWindowController` is nil.
- **Sequence:** for each registered window, first light (`NSAppearance(named: .aqua)`), then dark (`.darkAqua`):
  1. `make()`, then set `window.appearance`, `center()`, `makeKeyAndOrderFront(nil)` and `NSApp.activate()`.
  2. Wait: `contentView?.layoutSubtreeIfNeeded()`, `displayIfNeeded()`, then 1.5 s for the glass and toolbar to settle. The spike waited 2 s from launch; 1.5 s after ordering front is the measured lower bound to confirm in task 2.5.
  3. `capture`, then write `<dir>/<name>-<light|dark>.png` with `NSBitmapImageRep(cgImage:)` as PNG.
  4. `close()` the window.
- **Output:** the folder is created with intermediate directories. A path that is not absolute is refused, because `open` launches with `/` as the working directory.
- **Logging:** one `HaloLog.ui` notice per file, `snapshot wrote <file name> key=<true|false> size=<w>x<h>`, and the same line printed to standard output, so `make snapshots` shows the key state next to the file list. Only the file name is logged or printed, never the folder. `key=` records whether the window was key when captured (D7); reviewers judge glass and selection color only on `key=true` images. After the last file it prints `snapshot done`; a failure prints `snapshot failed: <error type and case>` as well as logging it.
- **Exit:** after the last file, `exit(0)`. A run still going after 120 s fails with the reason `timeout`, so a stuck ScreenCaptureKit call never hangs the caller. Any error logs `snapshot failed: <error type and case>` and calls `exit(1)`. The error is described by its type and case name only (the `SpeechDebugTrigger.caseName` approach), never `String(describing:)`, because a `CocoaError`'s description embeds the file path. The process never keeps running.
- **`make snapshots`:** depends on `build`, removes `build/snapshots` and `build/snapshots.log`, then launches through LaunchServices, `open -W -n $(APP) --stdout "$(CURDIR)/build/snapshots.log" --args -HaloSnapshotWindows "$(CURDIR)/build/snapshots"`, so the app is activated and its windows are key (R15). Run from a shell, the executable cannot take focus under cooperative activation, so every image was the inactive look (R9, R13). `open` hides the exit status, so the recipe prints the log, fails unless it holds the line `snapshot done`, and fails on any `key=false` line, telling the developer to run again without switching apps. Then it lists the PNGs. It runs for `CONFIG=Debug` only and refuses Release with a message. The bare executable launch still exits 0 or 1 and is what tasks 2.5 and 2.6 used.

### D7. What a snapshot can and cannot show

It shows the window exactly as the window server composites it at that moment:
- the frame and rounded corners, traffic lights and toolbar (title, sidebar toggle, items);
- system Liquid Glass with its real blur of the window's own content;
- vibrancy, the sidebar list and its selection fill, the app's graphite `AccentColor`, SF and bundled fonts;
- scroll-edge effects, the window's own appearance, and Retina scale.

It cannot show, or shows only one state of:
- **Key state.** Glass and selection look different in a non-key window (07-macos-integration section 11). The command tries to make the window key. If another app holds focus (cooperative activation, for example a bare executable launch from a shell), the window is captured inactive, and the log says `key=false`. `make snapshots` launches through LaunchServices, which activates the app, and fails on `key=false`, so the PNGs it leaves show the key look (R15).
- **The desktop behind the window.** Outside the window it is transparent. No shadow (`ignoreShadowsDisplay`, R15). The macOS 26 glass is in-window, so it does not depend on the wallpaper; the floating bar's behind-window glass (`add-floating-bar`) would need its own approach.
- **System settings.** Reduce Transparency, Increase Contrast, the system accent and highlight colors (where Halo does not override them), text size, and the menu bar.
- **Interaction.** Hover, pressed and focus-ring states, cursor, animation, scrolling, and the sidebar collapsed or resizing.
- **Colors.** The proposal spike captured without a color space and read dark `ground` #101412 back as about #151916 and light #e9edeb as about #eef0ef. That spike attributed the offset to color-space conversion, but this is unproven: sRGB and Display P3 share the D65 white point and transfer curve, so near-neutral greys should barely move, and add-app-scaffold human check 13.4 expects Digital Color Meter ("Display in sRGB") to read the exact token values. The capture therefore sets `colorSpaceName` to sRGB, the PNG carries an sRGB profile, and task 2.5 records the body pixel next to the token. The capture test asserts that the body is the `ground` token within 2/255, so a regression that paints the detail with `windowBackgroundColor` or a material instead of `ground` fails even when the toolbar region and body match each other. If the offset remains after the sRGB capture, it is a real overlay, not conversion: task 2.5 finds its source (for example by capturing a reference window with a known flat sRGB fill), records it here, and reports it to the lead; the tolerance is not widened without a recorded cause.
  - **Measured cause (task 2.5, R9).** The capture is exact: the PNG bytes of the dark and light body are #101412 and #e9edeb, the token values. The offset came from the reader. `NSBitmapImageRep.colorAt(x:y:)` returns an `NSColor` in Generic RGB (gamma 1.8), taken from the rep's `colorSpaceName` (`NSCalibratedRGBColorSpace`), even when the rep's `colorSpace` is sRGB; `usingColorSpace(.sRGB)` then converts Generic RGB to sRGB and lifts every midtone (#101412 reads #141a17, #e9edeb reads #edf1ef, #808080 reads #929292; black and white stay exact). A scratch window of flat sRGB `CALayer` fills, captured the same way, read back identically, so nothing in Halo overlays the detail. Any reader of a snapshot (task 3.1's capture test included) takes the components exactly as `colorAt(x:y:)` returns them, without `usingColorSpace`, or reads the bytes with `getPixel(_:atX:y:)`; both are the image's sRGB values. The 2/255 ground tolerance stands.
- **Session.** It needs a logged-in GUI session with a display that is awake and unlocked. Over SSH without a display, the capture throws and the command exits 1. With the screen locked or the display asleep, ScreenCaptureKit may throw or return a blank (transparent or black) frame; this was not measured. Unattended runs keep the display awake (`caffeinate -d`). The capture test fails with an explicit "capture is blank" message instead of a pixel mismatch (D8), and a developer whose session cannot be unlocked runs `TEST_RUNNER_HALO_SKIP_CAPTURE_TESTS=1 make test` and records it, never loosening the test.

### D8. Regression tests

`AppTests/MainWindowChromeTests.swift` is a Swift Testing suite, `@MainActor`, with `@testable import Halo` and `import HaloUI`. It is hosted by the Debug app, where `WindowSnapshot` exists.

- **`HaloUI` in the test target.** `HaloAppTests` today depends on target `Halo` and on `package: HaloCore` with `link: false`; nothing declares `HaloUI`. add-app-scaffold B2 explains that a package module reaches the hosted test bundle through an explicit build-only dependency, and that linking it a second time duplicates the static library. So `project.yml` gains `- package: HaloUI` with `link: false` under `HaloAppTests` (never a linked dependency), with the same comment as the HaloCore line. Smoke check 11 and a `find` for any `HaloUI*.framework` in `Halo.app` confirm nothing was linked twice. The tests need `HaloUI` for `HaloTokens.Layout.contentInset` and `HaloTokens.Color.ground` (whose `value(for:)` gives the token's sRGB value, so no literal color appears).
- **Sidebar identification.** The sidebar's scroll views are the descendants of the first arranged subview of the first `NSSplitView` under the content view (`NSSplitView.arrangedSubviews`, `isDescendant(of:)`; public API only, never private class names). The split view was found (R11), so the planned fallback by inset and width was removed as dead code; without a split view the tests find no sidebar and fail. The sidebar's trailing edge, `sidebarMaxX`, is the maximum `maxX` of the sidebar scroll views in window coordinates (measured as 228 pt: the glass at 8, 8, 220, 664). Nothing hard-codes the sidebar width.
- **`detailScrollViewSpansWindow`** (structural, runs everywhere, CI included):
  - Make the window with `MainWindowController.makeWindow()`, `orderFront(nil)`, call `layoutSubtreeIfNeeded()`, and let the run loop turn once.
  - Assert `window.toolbar != nil`, that the style mask contains `.fullSizeContentView`, and that `window.frameAutosaveName` is empty.
  - Collect the non-sidebar `NSScrollView`s that are not nested inside another `NSScrollView`, with their rects converted to window coordinates (bottom-left origin; the top edge is `contentView.bounds.maxY`).
  - Assert that some of them has `minX` within 0.5 pt of 0 (under the sidebar) and `minY` and `maxY` within 0.5 pt of the content view's bottom and top edges.
  - Assert that every one of them has `maxY` within 0.5 pt of the top edge (under the toolbar).
  - It does not require any scroll view to equal the full bounds, so a content list plus a detail plus an inspector (`add-library-views`) still passes when each column follows D3.
  - Today the only scroll view is the sidebar list, so the first assertion fails; after D2 the detail's `HostingScrollView` (0, 0, 1050, 680) satisfies both.
- **`toolbarRegionMatchesDetail`** (capture), parameterized over light and dark:
  - Make the window, set its appearance, order it front, wait 1.5 s, and `WindowSnapshot.capture` it. With s = `backingScaleFactor`, W and H the frame size in points, toolbar height T = `frame.height - contentLayoutRect.height`, inset = `HaloTokens.Layout.contentInset`, and `sidebarMaxX` from the view tree:
    - `NSBitmapImageRep.colorAt(x:y:)` uses a top-left origin: y is measured down from the window's top edge. Points times s give pixels, and every pixel in each range is sampled (no stride).
    - **Blank check first:** if every sampled pixel has alpha 0, or every one is pure black, or R is pure black, record "capture is blank; the GUI session must be awake and unlocked" and stop.
    - **reference pixel R** at (W - 2 x inset, T + 120) points;
    - **ground check:** R is within 2/255 per channel of `HaloTokens.Color.ground.value(for:)` for the window's appearance (`.aqua` or `.darkAqua`), in sRGB;
    - **column check:** every pixel at x = W - 2 x inset, for y from 6 pt to T + 24 pt (about 150 pixel rows at 2x, so a half-point hairline cannot fall between samples);
    - **row check:** every pixel at y = 6 pt, for x from `sidebarMaxX` + 2 pt to W - 2 x inset;
    - **corner block:** every pixel with x from `sidebarMaxX` + 2 pt to `sidebarMaxX` + 6 pt, and y from 6 pt to 14 pt and from T - 4 pt to T + 24 pt. This is where the owner saw the darker rectangle behind the sidebar's rounded top-right corner and the detail's edge against the sidebar.
  - Each red, green and blue channel must be within 6/255 of R.
  - Today the band (#333535 against #151916 in dark) and its hairline at T fail the column, row and corner checks. After D2 all pass.
  - **Why the samples miss the title and toolbar items.** The title "Home" was measured at about x 236 to 276 pt and y 20 to 30 pt, vertically centered in the 52 pt toolbar. The row at y = 6 pt and the corner block's upper part (y 6 to 14 pt) are above the glyphs; the corner block's lower part (y from T - 4) is below them; the corner block's x range (230 to 234 pt) ends before the title starts. The row's x range does overlap the title's x range: it is y that keeps it clear, not x. A change that moves a sample down, makes the title taller, or adds toolbar items (DESIGN.md "Layout" plans trailing Search and Inspector items in `add-library-views`, which the column at W - 2 x inset would cross) must re-measure those rects and move the samples clear of them (K3). If the system draws an edge shadow on the floating sidebar's glass that reaches 2 pt past `sidebarMaxX`, the implementer measures the smallest clear offset in the stock reference app and records it.
  - y = 6 pt is below the frame's top highlight, and the ranges stay clear of the window's corner radius.
- **CI and local skip:** the capture test is disabled when `HALO_SKIP_CAPTURE_TESTS` is `1` (`.disabled(if:)`). The Makefile's `test` recipe prefixes xcodebuild with `TEST_RUNNER_HALO_SKIP_CAPTURE_TESTS=1` only when `CI` is set (`$(if $(CI),...)`, the same switch the recipe already uses for the index store). Whether ScreenCaptureKit works on GitHub-hosted runners is unverified, and this change cannot push to find out (open question 1). The structural test guards CI. Locally, `TEST_RUNNER_HALO_SKIP_CAPTURE_TESTS=1 make test` skips it for a session that cannot be awake and unlocked (D7, K8); README.md and CLAUDE.md document this next to `TEST_RUNNER_HALO_MODEL_TESTS`.
- No test sets an autosave name, and each closes its windows.

### D9. Privacy and Release

- ScreenCaptureKit appears only in `App/WindowSnapshot.swift`, inside `#if DEBUG`, so Release neither links nor calls it. Task 7.2 checks a Release build with `otool -L` (no ScreenCaptureKit) and `strings` (no `HaloSnapshotWindows`).
- It captures only Halo's own windows, through the documented no-consent path, writes only to the folder given on the command line, and makes no network call.
- The synthesis D18 and CLAUDE.md rule "no Screen Recording" still holds: Halo never asks for, and never needs, the Screen Recording permission.

### D10. Synthesis row

Row 2a is added after row 2 in section 10, keeping the other row numbers that later rows cite as dependencies. Text: `| 2a | fix-main-window-chrome | owner-reported fix (2026-12-02), amends the add-app-scaffold main window: detail ground runs under the floating sidebar and the toolbar with no band or divider (the detail owns its scroll view); Debug-only whole-window snapshot command (-HaloSnapshotWindows, make snapshots) reused by every later UI change | 0, 2 | none |`.

## Dependency pins

- **No new package or tool dependency.** `Package.resolved` and the package manifests are unchanged. `project.yml` changes in one place: `HaloAppTests` gains `- package: HaloUI` with `link: false`, a build-only edge to a package the app already uses (D8, add-app-scaffold B2).
- **ScreenCaptureKit** is a system framework from the macOS 26.0 SDK in Xcode 26.0.1 (`.xcode-version`), under Apple's SDK license. Availability was checked in the SDK headers on this Mac on 2026-12-02:
  - `SCShareableContent.currentProcess` (`getCurrentProcessShareableContentWithCompletionHandler:`): macOS 14.4;
  - `SCScreenshotManager.captureImage(contentFilter:configuration:)`: macOS 14.0;
  - `SCContentFilter(display:including:)` and `SCStreamConfiguration.sourceRect`: macOS 12.3.

  All of these are below the macOS 26.0 deployment target, so there is no `#available` check.
- **No upstream release to re-check**, since nothing is downloaded. `upgrade-toolchain-xcode-27` re-runs task 2.5 on Xcode 27.2 (K3).

## Risks / Trade-offs

| # | Risk | Mitigation |
|---|---|---|
| K1 | Apple changes the no-consent `currentProcess` path, or a macOS update starts prompting | Debug-only; the command exits 1 with the error, and the structural test still guards the fix; record it and revisit the method table (D5) |
| K2 | Capture timing: the glass or toolbar has not settled after 1.5 s, so a PNG or the capture test sees a transitional frame | Task 2.5 measures the settle time and raises the wait if needed. The test's tolerance is 6/255, and the measured defect differs by about 30/255 |
| K3 | A future Xcode or macOS (27's edge-to-edge sidebar) changes geometry, or a later change adds toolbar items or a taller title, so the fixed sample positions miss or hit glyphs | Positions derive from the view tree (`sidebarMaxX`), tokens and the window's `contentLayoutRect`; the samples clear the title by y, not x (D8). `add-library-views` must move the column away from its trailing toolbar items (Search, Inspector) and re-measure the title; `upgrade-toolchain-xcode-27` re-runs the snapshot and tests |
| K4 | The capture test opens real windows during `make test` and is skipped in CI, so CI does not see a pixel regression | The structural test runs in CI; the capture test runs in every local `make test`, which is the done gate; open question 1 |
| K5 | A scroll view around a one-screen empty state is unusual | `.scrollBounceBehavior(.basedOnSize)`; it is also the D3 pattern every real detail view (lists, transcripts) needs anyway |
| K6 | Another engineer "fixes" a later band with window-level code (separator or toolbar style) | D2 records the measured no-effect; the D3 rule and the snapshot review are in `Packages/HaloUI/CLAUDE.md` |
| K7 | `@testable import Halo` might not compile if testability is off in Debug | Xcode's Debug default is `ENABLE_TESTABILITY = YES`; task 3.1 verifies, and if it fails, sets `ENABLE_TESTABILITY: YES` for the Halo Debug configuration in `project.yml` and records it |
| K8 | A local or unattended `make test` (the done gate) runs with the screen locked, the display asleep, or no GUI session, so the capture throws or returns a blank frame | The test reports a blank capture explicitly instead of a pixel mismatch, and the ground check fails a black R, so it is never falsely green; unattended runs use `caffeinate -d` and an unlocked session; if a capture error still occurs, record it and run with `TEST_RUNNER_HALO_SKIP_CAPTURE_TESTS=1`, never loosening the test; documented in README.md, CLAUDE.md and `Packages/HaloUI/CLAUDE.md` |

## Open questions

1. Can the capture test run on GitHub-hosted `macos-26` runners? A reviewer can find out on the pull request by removing the CI skip in a throwaway commit. If ScreenCaptureKit works there, drop the skip in a follow-up. Default: skipped in CI.
2. Should DESIGN.md "Layout" state the D3 rule (a detail column owns its scroll view and its ground runs under the chrome)? That is for the design-system owner. This change records the rule in `Packages/HaloUI/CLAUDE.md` only.
3. Should `make snapshots` also render the sidebar collapsed and the window at its minimum size? Not needed for this fix. A later change can add more registry entries, for example `main-window-min`, if review needs them.

## Review decisions

Independent plan review, 2026-12-02 (lenses: scope, platform, verification, product). Every finding was checked against the repository and applied; none was rejected.

- **Chrome-override ban app-wide (important, scope): applied.** The requirement and its grep now cover only the main window's construction and detail views, `backgroundExtensionEffect` is no longer banned (D2 allows it for imagery), and the CLAUDE.md bullet says "to hide a band".
- **Requirement and structural test tied to the two-column layout (important, scope): applied.** The requirement is per column (D3), the structural test asserts a scroll view at the leading edge and every top-level non-sidebar scroll view at the top edge, not equality with the bounds (D8). K3 records that `add-library-views` must move the capture column away from its trailing toolbar items.
- **Window factory requirement in app-shell (nit, scope): applied.** The "no autosave name" scenario moved to window-snapshots; the factory wording and the duplicate "Normal launch" scenario (add-app-scaffold "Window frame is remembered") were dropped from app-shell. Task 2.1 still verifies the restore with a round trip.
- **"Short content does not bounce" unverified (nit and important, three reviewers): applied.** Task 4.1 greps for `scrollBounceBehavior(.basedOnSize)`, and HC2 adds a hard two-finger scroll in both appearances. The optional elasticity assertion was not added: whether SwiftUI maps `basedOnSize` onto `NSScrollView` elasticity is unmeasured, and the human check covers the behavior.
- **D8 title rationale wrong (two nits): applied.** D8 now says y keeps the samples clear of the title, not x, with the measured title rect.
- **Main-actor capture does not compile (important, platform): applied, re-verified.** Type-checking the main-actor shape with `swiftc -swift-version 6 -default-isolation MainActor -warnings-as-errors` (Xcode 26.0.1, macOS 26.0 SDK) reproduced the error; the nonisolated helper shape, including `colorSpaceName = CGColorSpace.sRGB`, type-checks cleanly (R7). D5 and task 2.2 prescribe the helper; `@preconcurrency import` is the recorded fallback.
- **`import HaloUI` without a declared dependency (important, platform and verification): applied with option "declare it".** Removing the import would also remove the ground-token assertion (product finding), so `project.yml` gains `- package: HaloUI` with `link: false` (B2 pattern), with checks that smoke check 11 passes and no `HaloUI*.framework` lands in `Halo.app`. Task 7.3 accepts the `project.yml` diff. The sidebar's trailing edge comes from the view tree, not `sidebarIdeal`.
- **"Every pixel" versus strided sampling (nit): applied.** Every pixel in each range is sampled; the spec wording matches.
- **Locked screen or asleep display (nit and important): applied.** D7, K8, a blank-capture message in the test, a "Blank capture" scenario, `caffeinate -d`, and the local skip documented in all three docs.
- **No automated sample beside the sidebar's corner (important, verification): applied, adjusted.** The suggested block (x to `sidebarMaxX` + 12 pt, y 6 pt to T + 24 pt) would cross the title glyphs (x from about 236 pt, y 20 to 30 pt). The block is x `sidebarMaxX` + 2 to + 6 pt, y 6 to 14 pt and T - 4 to T + 24 pt, and the row now starts at `sidebarMaxX` + 2 pt. Spec "Sidebar corners sit on ground" names the automated block; task 4.3(b) stays as the visual check.
- **"Normal launch" not verified (important, verification): applied.** Task 2.1 writes a distinctive saved frame, launches, quits and requires the origin unchanged, checks that `center()` precedes `setFrameAutosaveName` in `init()`, and restores the original value; the structural test asserts an empty `frameAutosaveName`.
- **Log path checks are eye checks (nit): applied.** Tasks 2.5 and 2.6 grep the log for the folder path and the probe path.
- **colorAt origin unstated (nit): applied** in D8 and task 3.1.
- **`make test CI=true` rebuilds (nit): applied.** Task 4.2 uses `TEST_RUNNER_HALO_SKIP_CAPTURE_TESTS=1 make test` (same build settings); task 2.4's `make -n` checks cover the CI wiring.
- **Snapshot colors are not the token colors (important, product): applied.** sRGB capture, sRGB profile in the PNG, the body-versus-token record in task 2.5, and a 2/255 ground assertion through `ColorToken.value(for:)`; D7's unproven conversion explanation is replaced (D7 "Colors").
- **Placeholder copy and no action (important, product): applied.** The sentence is replaced (D2 "Copy"), and proposal.md "Out of scope" names `add-library-views` as the owner of the real Home surface and its action.
- **Scaffold human check 13.2 contradicts the floating sidebar (important, product): applied as a task.** Task 6.4 amends add-app-scaffold tasks.md 13.2 to the floating sidebar and the new sentence; the commit for this proposal touches only this change folder, so the edit happens during apply.
- **Reviewers cannot see the key state in the PNG (nit): applied** as a standard-output line per file (spec "Snapshot log line") and a README sentence; an `index.txt` was not added, because the printed line next to `make snapshots`' file list carries the same information with less code.
- **No VoiceOver check for the scroll container (nit): applied** in HC4.
- **Window shadow in every snapshot (important, correctness): applied.** `ignoreShadowsDisplay = true`, an alpha-0 corner assertion in the capture test, R6 corrected (R15).
- **`make snapshots` always captured the inactive window (important, product): applied.** The target launches through `open -W -n`, checks the `snapshot done` line and fails on `key=false` (D6, R15).
- **No timeout (nit): applied.** The run fails after 120 s with `timeout`, and the capture test has a one-minute time limit.
- **Dead sidebar fallback in the tests, stale band colors in D1, wrong task in D9, task 3.1's color conversion, the zsh `LOG` helper, a no-user-data rule for the registry (nits): applied.**
- **Not applied (nits):** `CI=false` still counts as CI (the recipe's existing `$(if $(CI),...)` switch); no lint guard for ScreenCaptureKit in Release (task 7.2 checks it); no automated "Text keeps its inset" or bounce test (HC1, HC2 and R13 (c) cover them); one registry state (open question 3); the empty-state copy (D2 "Copy", reviewed in the proposal); the dark key sidebar being close to `ground` (system glass, HC5 compares it with stock apps); `ignoresSafeAreaEdges: .all` stays explicit (D2 says it is the default and is spelled out only to avoid relying on overload resolution).

## Records

Tasks add one dated line here each when they record a measurement.

- R1, 2026-12-02, proposal spike (scratch app built with `swiftc` from Xcode 26.0.1 on macOS 26.1 25B78, Apple M4 Max; the same `NavigationSplitView`, ground #e9edeb / #101412, sidebar 200/220/280, window 1050 x 680; not committed). View tree of today's construction, dark:
  - the detail `_NSSplitViewItemViewWrapper` has frame (0, 0, 1050, 680) and safe area top 52, left 228;
  - the sidebar's `NSContainerConcentricGlassEffectView` has frame (8, 8, 220, 664);
  - an `NSTitlebarBackgroundView` with an `NSScrollPocket` sits at (228, 0, 822, 52);
  - toolbar items: flexible space, the `navigationSplitView.toggleSidebar` item and the `splitViewSeparator-0` item;
  - `toolbarStyle` automatic (0), `titlebarSeparatorStyle` automatic (0), background `windowBackgroundColor`.

  Composited capture, dark: the detail body is #151916, the toolbar band at 26 pt is #333535 with a hairline at 52 pt, the gutter left of the sidebar is ground, and the glass sidebar is #1c1f1c. Light: the body is #eef0ef and the band is #fdfdfd.
- R2, 2026-12-02: a stock SwiftUI `App` / `WindowGroup` with the same root view has the identical view tree, toolbar items, styles and safe areas, and the same band in its composited capture (dark toolbar #313231 over #151916).
- R3, 2026-12-02: with the detail as `ScrollView { content }.background(ground)`:
  - a `HostingScrollView` spans (0, 0, 1050, 680), and its `NSScrollPocket` (0, 0, 1050, 52) lives inside it;
  - the titlebar background view becomes full width;
  - the composited toolbar region at 26 pt equals the body in both appearances (dark #151916, light #eef0ef), with no hairline;
  - the sidebar's rounded corners sit on ground; the text is at the same position as before;
  - the stock `WindowGroup` behaves the same.
- R4, 2026-12-02: on the non-scrolling detail, `titlebarSeparatorStyle = .none`, `toolbarStyle = .unified` and `.toolbarBackgroundVisibility(.hidden, for: .windowToolbar)` each leave the band (dark #333535) and the hairline. `.background { ground.ignoresSafeArea() }` and `.background(ground, ignoresSafeAreaEdges: .all)` give the same pixels as today's `.background(ground)`. `.backgroundExtensionEffect()` on the ground leaves the band too.
- R5, 2026-12-02: `cacheDisplay` of the frame view renders the glass sidebar as opaque white (#fffeff) with no list rows, and the toolbar band as #262626 dark / #fdfdfd light. For the `ScrollView` detail it renders the entire detail and toolbar transparent (alpha 0). `CGWindowListCreateImage` fails to compile ("unavailable in macOS: Please use ScreenCaptureKit instead"); called through `dlsym`, it returns a correct composited image.
- R6, 2026-12-02 (shadow claim corrected by R15): `SCShareableContent.currentProcess` listed the scratch app's window with no Screen Recording permission and no prompt.
  - `SCContentFilter(desktopIndependentWindow:)` produced the window with its shadow, scaled down inside 2100 x 1360.
  - `SCContentFilter(display:including: [window])` with `sourceRect` = the window frame (display top-left coordinates) and 2100 x 1360 output produced the exact window with real glass, no shadow, and transparent corners.
- R7, 2026-12-02, plan review: `xcrun swiftc -typecheck -swift-version 6 -default-isolation MainActor -warnings-as-errors -target arm64-apple-macos26.0` (Xcode 26.0.1) on a `@MainActor enum` that awaits `SCShareableContent.currentProcess` fails with "non-Sendable type 'SCShareableContent' of nonisolated class property 'currentProcess' cannot be sent to main actor-isolated context" and "add '@preconcurrency' to treat 'Sendable'-related errors from module 'ScreenCaptureKit' as warnings". The D5 shape (a `@MainActor` caller passing `CGWindowID`, `CGDirectDisplayID`, `CGRect` and the scale to a `nonisolated static func` that does all ScreenCaptureKit work and sets `colorSpaceName = CGColorSpace.sRGB`) type-checks with no diagnostics.
- R8, 2026-12-02, task 1.1 baseline: branch `feature/fix-main-window-chrome`, clean tree; `make bootstrap && make build && make smoke` exit 0, build log `signing: 3293AC94B9D1A31F10F0257B73BADD07DB18E19B`, smoke checks 1 to 13 ok with no `FAIL`; `system_profiler SPDisplaysDataType | grep -c Retina` prints 2 (2x backing scale, so `2100x1360` stands); macOS build 25B78 (26.1), Xcode 26.0.1.
- R9, 2026-12-02, task 2.5 (unfixed window, `make snapshots`, three runs): exit 0, `main-window-light.png` and `main-window-dark.png`, each 2100x1360 with an sRGB IEC61966-2.1 profile; system appearance unchanged (Dark before and after); two `snapshot wrote` log lines with no folder path, no ping or model lines, no `Halo` process left.
  - `key=false` for both files in all three runs: launched from a shell, the app cannot take focus under cooperative activation, so the traffic lights are grey and the Home selection is grey, not graphite.
  - Stability: the second and third runs are byte-identical to the first (`cmp`), so the 1.5 s wait stands. The first run's files are kept in `build/snapshots-red/`.
  - Body pixel at (W - 40, T + 120) pt, raw PNG bytes: dark #101412, light #e9edeb, equal to `ground`. Read through `colorAt(x:y:)` plus `usingColorSpace(.sRGB)` they come out #141a17 and #edf1ef; cause in D7 "Measured cause", reported to the lead before task 3.1.
  - Band, raw bytes at x = 1010 pt: dark #272828 at 26 pt and a #3c3d3d hairline 2 px tall at 51 pt, ground from 52 pt; light #fdfdfd at 26 pt and a #e4e4e4 hairline, ground from 52 pt.
  - What the PNGs show: a toolbar band holding the title "Home" that starts at the sidebar's right edge (x about 228 pt) and spans to the window's trailing edge, with a hairline at its bottom (R1); the detail body in ground below it with "Nothing here yet" and the old sentence; the sidebar as a floating rounded glass panel with the sidebar toggle and the Home row, not a white panel; in dark, a darker strip of window background above and beside the sidebar's top corners.
  - The task's `LOG` helper fails in zsh (`log: too many arguments`) because zsh has a `log` builtin; the checks used `/usr/bin/log`.
- R10, 2026-12-02, task 2.6: a relative folder exits 1, creates nothing and logs `snapshot failed: SnapshotError.relativeFolder`; `/System/HaloSnapshotProbe` exits 1 and logs `snapshot failed: NSError NSCocoaErrorDomain 513` with no path; a stored `HaloSnapshotWindows` preference starts a normal launch (two `ping ok`, no snapshot lines, one window, no `build/pref`). Task 2.1's saved-frame round trip read back `100 120` and the original frame was restored.
- R11, 2026-12-02, task 3.1: `HaloAppTests` gains `- package: HaloUI` with `link: false`; `make generate`, `make lint`, `make build` and `make smoke` (checks 1 to 13 ok, no `FAIL`) pass, and `Halo.app` holds no `HaloUI*.framework`. `@testable import Halo` compiles with Xcode's Debug default, so K7's `ENABLE_TESTABILITY` setting was not needed. The sidebar is identified through the split view (the first arranged subview of the first `NSSplitView` under the content view); the fallback was not used. Its one scroll view is at (8, 8, 220, 664) in window coordinates, so `sidebarMaxX` is 228 pt. The capture test reads each pixel's components exactly as `colorAt(x:y:)` returns them, without `usingColorSpace(.sRGB)`, per D7 "Measured cause" (R9), which supersedes the task text's "converted to `.sRGB`".
- R12, 2026-12-02, task 3.2 (unfixed window, `make test` under `caffeinate -d`): exit 2; the summary shows `"failedTests" : 3` at device level (test cases) and 2 at the top level (tests), 118 passed, 7 skipped (the opt-in network and real-model tests). The failing cases are `detailScrollViewSpansWindow` and both `toolbarRegionMatchesDetail` cases; nothing else fails. Messages:
  - structural: "no detail scroll view; scroll views (sidebar by split view): [sidebar {{8, 8}, {220, 664}}], bounds {{0, 0}, {1050, 680}}" and "no detail scroll view runs under the sidebar at full height" with the same list (the every-rect check passes vacuously on an empty list; the non-empty check covers it);
  - capture, dark: "column check failed (dark) at 2020, 12 px: #272828, body #101412"; light: "column check failed (light) at 2020, 12 px: #fdfdfd, body #e9edeb". The band pixels match R9's raw bytes (the task's "about #333535" was the colorAt plus usingColorSpace reading, D7). The ground check passed in both appearances (no ground message), so the body is already the token.
- R13, 2026-12-02, task 4.3 (fixed window, `make snapshots`): exit 0, both files 2100x1360, `key=false` for light and dark (launched from a shell, as in R9, so the traffic lights and the Home row selection are grey, not graphite); system appearance unchanged; no `Halo` process left; `cmp` against `build/snapshots-red/` shows both files differ. Task 4.2 before it: `make test` passed (0 failed, 121 test cases passed, 7 skipped; `detailScrollViewSpansWindow` and both `toolbarRegionMatchesDetail` cases passed), and `TEST_RUNNER_HALO_SKIP_CAPTURE_TESTS=1 make test` passed with `toolbarRegionMatchesDetail` skipped and `detailScrollViewSpansWindow` passed. Findings, both appearances, from the full PNGs, the 440 x 320 px corner crops and raw PNG bytes:
  - (a) the toolbar region over the detail is ground with no band and no hairline: at x = 2020 px the bytes at y 52, 102, 104, 106 and 344 px are all #101412 dark and #e9edeb light, the token values;
  - (b) ground surrounds the sidebar's rounded corners, the top-right one included: x 457 to 460 px at y 12, 60 and 104 px is ground, and the crops show no darker rectangle;
  - (c) the headline's first ink is at x 498 px, 42 px right of the sidebar's edge at 456 px (20 pt inset plus the glyph's side bearing), and its top at y 156 px, below the 104 px toolbar plus the 40 px inset (the rest is the type style's line height); both match the unfixed snapshots exactly, so the text did not move; the sentence reads "Dictations and meetings you record on this Mac appear here.";
  - (d) the toolbar shows the title "Home" over the detail and the sidebar toggle on the sidebar's glass;
  - (e) the sidebar is a floating rounded glass panel with the Home row selected (grey, since `key=false`);
  - (f) nothing is gold: a scan of every second pixel finds no warm pixel (R minus B above 40 and G minus B above 20).
- R14, 2026-12-02, tasks 7.1 to 7.3 (under `caffeinate -d`): `make lint`, `make build`, `make smoke` (checks 1 to 13 ok, no `FAIL`), `make test` (`"result" : "Passed"`, 0 failed, 121 test cases passed, 7 skipped, the opt-in network and real-model tests; `detailScrollViewSpansWindow` and both `toolbarRegionMatchesDetail` cases passed) and `make docs-check` exit 0, then `make build && make smoke` again exit 0. `make build CONFIG=Release` exits 0; the Release `Halo` executable has 0 ScreenCaptureKit load commands and 0 `HaloSnapshotWindows` strings, while the Debug `Halo.debug.dylib` links ScreenCaptureKit once. `openspec validate fix-main-window-chrome --strict` passes, no em dashes in the checked paths, the branch diff against `develop` holds only the proposal "Impact" paths plus this change's folder (`project.yml` only the HaloUI `link: false` entry), no PNG tracked or untracked, no `Halo` process left.
- R15, 2026-12-02, review fixes (task 8.1 to 8.3): the review decoded `build/snapshots/main-window-dark.png` from R13 and found the window shadow outside the rounded corners, alpha 7, 12, 19 and 11 of 255 at (0, 0), (5, 5), (10, 10) and (2095, 4) px, so R6's "no shadow" was wrong: a display filter draws shadows inside `sourceRect`. With `configuration.ignoreShadowsDisplay = true` those pixels and both bottom corners are (0, 0, 0, 0) in light and dark, and the body bytes are still #101412 and #e9edeb; the capture test now asserts alpha 0 at (0, 0) px. `make snapshots` launched through `open -W -n` printed `key=true` for both files and `snapshot done`, exit 0: the traffic lights are coloured, the light Home row is the graphite selection, and the toolbar region and the area beside the sidebar's top-right corner are ground (dark x 458 px, y 12 px #101312, light #e5e9e7, within the 6/255 tolerance).
- R16, 2026-12-02, task 8.4 (under `caffeinate -d`): `make lint`, `make build`, `make smoke` (no `FAIL`), `make test` (`"result" : "Passed"`, 0 failed, 121 test cases passed, 7 skipped; `detailScrollViewSpansWindow` and both `toolbarRegionMatchesDetail` cases passed, the new alpha check included) and `make docs-check` exit 0; `openspec validate fix-main-window-chrome --strict` passes after the run-outcome text moved into its own requirement. A bare launch with a relative folder prints `snapshot failed: SnapshotError.relativeFolder` and exits 1; a second `make snapshots` printed `key=true` twice and `snapshot done`, exit 0, no `Halo` process left.
