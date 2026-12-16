# Proposal: add-floating-bar

## Why

Dictation already publishes `DictationState`, and nothing on screen shows it. The menu bar item can say that Halo is listening, but the hourglass the design is built around does not. This change is synthesis row 8, narrowed by the owner on 2026-12-04: the bar is the thick ribbon, filling from the bottom while you speak, with one gold streak while Halo writes.

## What Changes

- An `NSPanel` that shows `DictationState` and does not take focus. Level `.statusBar`, `sharingType = .none`, and it joins all Spaces including full screen. It does not announce; `DictationController` already does.
- Listening fills the thick app-icon ribbon from the bottom. The height is the capture's smoothed loudness (15 ms attack, 120 ms release). The undrawn ribbon stays at 25 percent. The mask moves on the view's display link, which does not fire while the bar is hidden.
- Writing is an ink-3 hourglass. After 150 ms, one gold streak with a tapered tail loops the figure-eight centerline in about 1.4 s, linear, with no glow. It stops when the bar hides.
- Ready fills the lower lobe and turns the mark 180 degrees in 240 ms, once. Then the bar hides with the return to idle.
- Paused freezes the fill, fades it to ink-3 in 180 ms, and slides a pause badge onto the well's corner.
- Reduce Motion uses the still glyphs in `Design/Brand/Glyphs` and 120 ms opacity. Labels stay for VoiceOver, including when push-to-talk hides the visible word.
- Pause calls the dictation controller. Hide hides the bar until the next listening session.
- The bar sits at the bottom center of the pointer's screen, 12 pt above the Dock, clamped inside `visibleFrame`.

## Out of scope

- The notch island (`add-notch-island`).
- Hide for an hour, until next launch, and while presenting; drag; remembered position; sounds; screen-share detection; the full-screen Space spike.
- The onboarding plate's ribbon draw-on, and re-running `make snapshots`. The five bar windows are registered. This session does not launch Halo to capture them.
- Meeting recording on the bar. `DictationState` has no meeting case.
- A second loudness smoother. Capture already applies the 15 ms and 120 ms constants.

## Capabilities

### New Capabilities

- `floating-bar`: the panel, the hourglass states, VoiceOver labels, Reduce Motion, placement, Pause and Hide.

### Modified Capabilities

None. The bar reads `DictationState` and does not change the dictation contract.

## Impact

- `Packages/HaloUI`: `FloatingBar/` and `Resources/Glyphs/`. HaloUI does not import HaloPlatform.
- `App/FloatingBar/`: the panel and the snapshot fixtures. `AppDelegate` shows the bar only when live dictation exists, so a test host and a snapshot run do not.
- Docs: README.md, CLAUDE.md, `Packages/HaloUI/CLAUDE.md`, DESIGN.md and synthesis row 8.
