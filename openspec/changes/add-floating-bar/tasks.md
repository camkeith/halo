# Tasks: add-floating-bar

## 1. Spec

- [x] 1.1 Write the proposal, design, spec and this list for the owner hourglass (2026-12-04), and leave the notch, the three Hide durations, drag, sounds, screen-share detection, the full-screen spike and the plate draw-on out. Verify: `openspec validate add-floating-bar --strict`.

## 2. Hourglass and state

- [x] 2.1 Sample the thick MASTER ribbon and the figure-eight centerline into `HourglassSamples`, and measure lobe width, waist width and centerline length. Verify: `FloatingBarTests.ribbonIsAnHourglass`.
- [x] 2.2 Map loudness, the 150 ms writing delay, the ready lobe, the frozen pause, hide and placement in `FloatingBarReducer` and `FloatingBarFrame`. Verify: `swift test --package-path Packages/HaloUI --filter FloatingBarTests`.

## 3. Panel

- [x] 3.1 Draw the states in `HourglassMarkView` and `FloatingBarView`: bottom fill, ink-3 streak with no shadow, 240 ms half turn, pause badge, Reduce Motion glyphs, VoiceOver labels. Wire `FloatingBarController` to `DictationState` from `AppDelegate` only when live dictation exists.
- [x] 3.2 Register `floating-bar-listening`, `floating-bar-writing`, `floating-bar-ready`, `floating-bar-paused` and `floating-bar-notice` in `WindowSnapshot`. Do not run `make snapshots` in this session.
- [ ] 3.3 Verify floating-bar notice contrast in light and dark. Apply regular glass to the sized foreground and keep the solid plate for Reduce Transparency. Run both appearances of `FloatingBarSnapshotTests.longNoticeCopyIsVisible` on the base and candidate with the fixture visible and nonkey. Separately review the live nonactivating panel and its Reduce Transparency plate through a capture path that honors its sharing policy (issue #118).

## 4. Docs

- [x] 4.1 Name the bar in README.md, CLAUDE.md, `Packages/HaloUI/CLAUDE.md`, DESIGN.md and synthesis row 8. Verify: `make docs-check`.
