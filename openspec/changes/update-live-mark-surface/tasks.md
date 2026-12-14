## 0. Proposal

- [x] 0.1 Write the proposal, design, spec deltas and tasks, and update DESIGN.md's Listening bullet, Motion "Live" and Reduce Motion lines and decision log. Verify: `openspec validate update-live-mark-surface --strict`, `make docs-check` and `make lint` pass.
- [x] 0.2 Lead decision on D9 (2026-12-14): only the upper lobe gets the liquid edge, the lower lobe keeps a flat edge. Verify: recorded in design.md D9 with what it means now that notch v2 fills from the bottom.

## 1. Before implementation

- [x] 1.1 Start only after #71 and #43 have merged into `develop`. Verify: both are ancestors of the develop merged here (#43 as `b49757c2`, #71 as `f1746380`).
- [x] 1.2 Re-read the renderers as merged and note in design.md what moved. Verify: design.md "Context" lists it; D4, D7 and D9 name the merged functions (`MeterRibbon` and `IslandHost.tickMeter` no longer exist).

## 2. Tokens

- [x] 2.1 Add `motion.live.surface` to `Design/System/tokens.json` with the D10 values, teach `Scripts/gen-design.py` to emit them into `HaloTokens.LiveSurface` and `website/src/styles/tokens.css`, and run `make design`. Verify: `make lint` passes (generated files current) and `Tokens.swift` has the nine constants.

## 3. Pure surface model

- [x] 3.1 Add `LiquidSurface` (HaloUI, `FloatingBar/LiquidSurface.swift`) with `step(fill:at:)`, `amplitude(waterline:ribbonHeight:)`, `reset()` and the static `path(side:waterline:amplitude:phase:samples:)`, reading the tokens. Verify: `swift build --package-path Packages/HaloUI`.
- [x] 3.2 Add `LiquidSurfaceTests` with every case in design.md "Tests". Verify: `swift test --package-path Packages/HaloUI --filter LiquidSurface` passes.

## 4. Floating bar, onboarding plate and notch

- [x] 4.1 Make `levelMask` a `CAShapeLayer` covering the whole ribbon box, keep the waterline as an internal `fillHeight`, build its path from a preallocated sample buffer, step the surface only in the display link's frame, skip layer writes when the edge is flat and unchanged, and draw it flat in every other frame (D4, D5, D7). Move the warmup draw-on to the path. Verify: `swift test --package-path Packages/HaloUI --filter 'LiquidSurface|LiveMarkTests|FloatingBarTests|NotchWingMark'` passes.
- [x] 4.2 Move `LiveMarkTests` and `FloatingBarTests` from the mask's bounds to `fillHeight` and add the whole-box, flat-still, stopped-meter and no-animation-key cases. Verify: the same filter passes and no assertion reads `levelMask.bounds.height`.
- [ ] 4.3 Energy. Recorded 2026-12-14: the app's own cost per display frame (`sampleMeterFrame`, optimized build, 20,000 frames, on a loaded Mac) is 0.5 µs while the fill moves under a flat edge, 1.1 µs with a wave at 18 pt and 0.9 µs at 75 pt, about 0.01 percent of a core at 120 Hz. That excludes Core Animation's own drawing. Remaining, needs an idle Mac and a person speaking: Halo's CPU while dictating 30 s of continuous speech into TextEdit, before and after, on an `-O` build at 120 Hz; the after figure within about 2 percent and within 0.5 percentage points of before (owner acceptance).

## 5. The notch and the motion review

- [x] 5.1 The notch draws the surface through the shared `HourglassMarkView` (D9) and draws one flat frame before its silence pause. Verify: `theNotchPausesOnAFlatEdge` and `NotchWingMarkTests` pass.
- [x] 5.2 Motion review from frame sequences rendered from the real view at fixed time steps: the bar (18 pt), the notch's 45 percent ghost and the plate (75 pt), speech, a pause, silence and Reduce Motion, in light and dark. Verify: recorded under "Motion review" below; constants inside D11.
- [ ] 5.3 See it live: the bar, the plate and the notch on a real display while speaking, stopping mid-word and going silent, and once with Reduce Motion (owner acceptance).

## 6. Snapshots, docs and gates

- [x] 6.1 Run the mark's snapshot entries. Verify: the listening entries are flat; no new entry is needed. Recorded 2026-12-14: `make snapshots ONLY=floating-bar-listening,floating-bar-ready,floating-bar-paused,live-mark,onboarding-microphone-good,onboarding-microphone-loud,notch-capture` finished with every window key. `live-mark-family` in light and dark, the bar, the plate and the notch's Listening and Warming were reviewed and show flat edges. They were not compared pixel by pixel with pre-change PNGs.
- [x] 6.2 Update CLAUDE.md section 2, README.md, `Packages/HaloUI/CLAUDE.md` and `Design/Brand/README.md`. Verify: `make docs-check` passes.
- [x] 6.3 Run the full gate. Verify: `make lint`, `make build`, `make smoke`, `make test` and `make docs-check` pass. Recorded 2026-12-14: lint, build, smoke (17 checks) and docs-check locally; the full suite in the pull request's `build-test` check at `618d864c` (run 49357842291). Later commits change docs only.
- [x] 6.4 Propose `update-website-live-mark-surface` for the website demo using the `motion.live.surface` tokens (D10). Verify: the change exists under `openspec/changes/` and passes `openspec validate --strict`.

## Motion review

Recorded 2026-12-14. Frames were rendered from `HourglassMarkView` itself, driven by synthetic speech (macOS `say`, generated locally and discarded) through the capture's smoother, one level per 512-frame audio cycle, one step per 120 Hz frame, every second frame kept for speech and every frame for silence.

- Speech: the edge laps on syllable onsets and falls, tilting between the two strands at 18 pt and showing a full crest and trough in the plate's solid lobes. A held vowel is a flat line. Peak 1.24 pt of the 1.25 pt maximum at the bar.
- Pause: the wave follows the fill down through the waist, where only part of a crest shows, and is flat before the fill stops falling.
- Silence: flat for good 0.2 s after the last word, while the fill is still easing down to the room's level.
- Reduce Motion (plate): the fill steps with the level under a straight edge in every frame.
- Tuned during the review, inside D11: the rate is measured over 30 ms, the dead zone is 1.4 (was 1.2) and the fall is 45 ms (was 60), because the proposal's constants rippled in room noise and could take 343 ms to settle.
- No glow, highlight or idle movement in any frame, in light, dark or on the notch's black.
