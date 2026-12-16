# Proposal: fix-main-window-chrome

## Why

On 2026-12-02 the owner reported, with screenshots of the dark appearance on macOS 26.1: "make sure the final ui is clean, e.g. in this test screenshot the edge is against the menu on the left. we don't want this." In the main window, a separate grey toolbar band with a hairline divider sits above the detail column and holds the "Home" title. The band starts exactly at the floating sidebar's right edge, so the detail reads as a box butted against the sidebar, and the band's corner meets the sidebar's rounded top-right corner. Content does not flow under the Liquid Glass chrome the way it does in a native macOS 26 window.

This change is an owner-reported fix outside the synthesis section 10 list. It is inserted after `add-dev-signing` as row 2a and amends the main window from `add-app-scaffold`. It depends on `add-app-scaffold` and `add-dev-signing` (both merged) and has no owner gate.

The root cause was measured before this proposal (design.md D1, Records). The lead's first diagnosis does not hold:
- The detail's ground already extends under the sidebar and the toolbar. `.background(Color)` resolves to the `ShapeStyle` overload, which ignores safe areas by default.
- The hand-built `NSWindow` is not the cause either. A stock SwiftUI `WindowGroup` with the same `NavigationSplitView` shows the same band, pixel for pixel.
- The band is AppKit's titlebar background. AppKit places it over a split-view column that has no scroll view and draws it in the hard scroll-edge style, with a divider. `EmptyStateView` is a plain `VStack`, so the detail column gets that band. When the detail owns a scroll view, AppKit moves the scroll-edge pocket into that scroll view, the band and divider disappear, and the ground runs unbroken under the toolbar and around the sidebar.
- `titlebarSeparatorStyle = .none`, `toolbarStyle = .unified` and `.toolbarBackgroundVisibility(.hidden, for: .windowToolbar)` were each measured and change nothing.

Agents have no Screen Recording permission, so `screencapture` fails, and nobody but the owner could see the bug. Every later UI change needs a way to look at whole windows. The obvious offscreen route, `NSView.cacheDisplay` of the frame view, was measured and gives a misleading picture: glass comes out opaque white, the sidebar list is missing, and SwiftUI `ScrollView` content is not drawn at all. ScreenCaptureKit's `SCShareableContent.currentProcess` captures the app's own windows as the window server composites them, with no TCC consent (SDK header, and measured in this session without Screen Recording).

## What Changes

- **Main window fix (HaloUI).** `EmptyStateView` wraps its content in a `ScrollView` with `.scrollBounceBehavior(.basedOnSize)`, so a short empty state never rubber-bands. The `ground` color is applied with `.background(_:ignoresSafeAreaEdges: .all)` (explicit, no longer relying on overload resolution). The text stays inside the safe area, at the `contentInset` (20 pt) from the sidebar's trailing edge and below the toolbar, top-leading, with `readingMeasure` as its ideal width. The empty state's sentence "Dictation and meetings arrive in later builds." is roadmap copy in a user-visible window; it becomes "Dictations and meetings you record on this Mac appear here." The headline stays. Rule for later column views (recorded in `Packages/HaloUI/CLAUDE.md`): a detail or content column view owns a scroll view (`ScrollView`, `List`, `Table` or a TextKit 2 `NSScrollView`) that fills its column, and paints `ground` ignoring safe areas.
- **No window-level change.** The window keeps its system toolbar, its default scroll-edge effect and its native floating sidebar. No separator, toolbar-style, toolbar-background or `backgroundExtensionEffect` code is added, because none of it changes the result (design.md D2). The ban on band-hiding overrides covers the main window's construction and its detail views only; other windows and imagery in a later detail are not restricted by it.
- **Window factory (App).** `MainWindowController` gains an internal `static func makeWindow() -> NSWindow` that builds the hosting controller and window as today and applies the token ideal size. The controller still centers the window and sets the frame autosave name. The snapshot tool and the tests reuse the factory without touching the saved frame.
- **Debug window snapshot tool (App, Debug only).** A new `App/WindowSnapshot.swift`, compiled only in Debug:
  - Launched with `-HaloSnapshotWindows <absolute dir>`, Halo registers its fonts and starts nothing else: no status item, services or model store.
  - For each registered window it opens the window at its ideal size, once with the light (`aqua`) and once with the dark (`darkAqua`) appearance set on the window, not on the system. It waits for layout, captures the whole window as the window server composites it, writes `<dir>/<name>-light.png` and `<dir>/<name>-dark.png`, logs one line, and exits 0. Any failure exits 1.
  - Today the only registered window is `main-window`. Later UI changes add one entry each.
  - Capture uses ScreenCaptureKit: `SCShareableContent.currentProcess`, a display filter that includes only that window, and a `sourceRect` equal to the window frame at backing scale, in the sRGB color space. The result is the exact window at 2x, with no shadow and a transparent background outside its rounded corners, and its pixels compare directly with the sRGB tokens. Design.md D5 and D7 record what this rendering can and cannot show.
  - Each written file is logged and printed to standard output with the window's key state, so reviewers compare only key windows when judging glass and selection.
- **`make snapshots`** builds Debug and runs the tool into `build/snapshots/`.
- **Regression tests (`AppTests/MainWindowChromeTests.swift`).**
  - A structural test runs everywhere, CI included. The main window has a toolbar and a full-size content view; some `NSScrollView` outside the sidebar starts at the window's leading edge under the sidebar and reaches its top and bottom edges; and every top-level scroll view outside the sidebar reaches the top edge under the toolbar. It fails on today's code. The rule is stated per column, so it still holds when `add-library-views` adds a content list and an inspector.
  - A capture test runs in light and dark through the same `WindowSnapshot` capture. Pixels in a column through the toolbar, along a row across the toolbar region, and in a block beside the sidebar's top-right corner must match the detail body within a small tolerance (no band, no hairline, no dark rectangle behind the corner), and the body must be the `ground` token. It fails on today's code. A blank capture (locked screen, asleep display) fails with its own message. The Makefile skips it in CI (`TEST_RUNNER_HALO_SKIP_CAPTURE_TESTS=1` when `CI` is set), because capture on GitHub-hosted runners is unverified (design.md D8, open question 1); a developer can set the same variable locally.
  - The test target gains a build-only `HaloUI` dependency (`link: false`, the add-app-scaffold B2 pattern) so the tests can read the layout and color tokens.
- **Synthesis:** a row 2a, `fix-main-window-chrome`, is added to the section 10 table.
- **add-app-scaffold human check 13.2** is amended to describe the macOS 26 floating sidebar and the new sentence, so the owner checks against one list.
- **Docs:**
  - README.md gets a "Window snapshots" paragraph and `make snapshots` in its targets table.
  - CLAUDE.md gets the status line, the make target, and a design convention: UI changes review whole-window snapshots in light and dark.
  - `Packages/HaloUI/CLAUDE.md` gets the detail-view rule and the snapshot pointer.

## Out of scope

- Any new screen, sidebar section, toolbar item, inspector or content list (`add-library-views`), and onboarding windows (`add-permissions-onboarding`). Each of those changes registers its own windows with the snapshot tool.
- Replacing the Home empty state with the real Home surface (Timeline, recent items, open action items) and giving the empty state its DESIGN.md action. Owner: `add-library-views` (synthesis row 15, section 2.9 Home), with the Dictations history from `add-dictation-history`. Until then the empty state has no action, the known deviation add-app-scaffold D4 recorded.
- Changing DESIGN.md or `tokens.json`. The fix follows the existing rules ("The frame is stock", "Glass appears only on the sidebar, toolbar and inspector, drawn by the system", "Scroll edges: keep `.scrollEdgeEffectStyle(.automatic, for: .top)` on reading views", "Content inset 20"). Whether DESIGN.md should state the detail-view scroll rule is open question 2, for the design-system owner.
- Pixel-diff golden images or a snapshot-comparison framework. The tool writes PNGs for review, and the regression test checks only the measured defect.
- Snapshots of the floating bar, menus, popovers, sheets or the menu bar item.
- Snapshots under Reduce Transparency, Increase Contrast or a non-default accent. These are system settings that the tool does not change; they are human checks.
- Enabling the capture test in CI (open question 1).
- Release builds: they contain neither the snapshot argument nor ScreenCaptureKit.

## Impact

- **Code:**
  - `Packages/HaloUI/Sources/HaloUI/EmptyStateView.swift` (fix).
  - `App/MainWindowController.swift` (factory).
  - `App/WindowSnapshot.swift` (new, Debug only).
  - `App/AppDelegate.swift` (Debug snapshot branch at launch).
  - `AppTests/MainWindowChromeTests.swift` (new).
  - `Makefile` (`snapshots` target, CI skip variable on `test`).
  - `project.yml` (build-only `HaloUI` dependency of `HaloAppTests`).
- **Docs:** `README.md`, `CLAUDE.md`, `Packages/HaloUI/CLAUDE.md`, `docs/research/00-synthesis.md` (row 2a) and `openspec/changes/add-app-scaffold/tasks.md` (human check 13.2).
- **Dependencies:** none new. ScreenCaptureKit is a system framework, linked by the Debug app only.
- **Privacy:**
  - ScreenCaptureKit is used only in Debug and only on Halo's own windows, through the documented no-consent `currentProcess` path. It never prompts for Screen Recording, never captures other apps, makes no network call, and is compiled out of Release.
  - The CLAUDE.md privacy rule "no Screen Recording" is kept.
- **Behavior:** in the real window, the detail ground now runs unbroken under the toolbar and around the floating sidebar, with no band and no divider. The text position is unchanged; the empty state's sentence changes.
