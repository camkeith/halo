## 0. Proposal (this branch)

- [x] 0.1 Write the proposal, design, spec deltas and tasks, and update DESIGN.md's Listening bullet, Motion "Live" and Reduce Motion lines and decision log. Verify: `openspec validate update-live-mark-surface --strict`, `make docs-check` and `make lint` pass.
- [ ] 0.2 Lead review of the proposal and D9's open question (island lower lobe). Verify: the decision is recorded in design.md D9.

## 1. Before implementation

- [ ] 1.1 Start only after #71 and #43 have merged into `develop`; cut `feature/update-live-mark-surface` again from that `develop` (or rebase this branch onto it). Verify: `git log develop` contains both merges and `git diff develop -- Packages/HaloUI/Sources/HaloUI/FloatingBar/HourglassMarkView.swift` is empty before the first code commit.
- [ ] 1.2 Re-read `HourglassMarkView.swift`, `LiveMarkView.swift`, `MeterRibbon.swift` and `IslandHost.tickMeter` as merged, and note in design.md any seam that moved. Verify: design.md D4 and D9 name the merged functions.

## 2. Tokens

- [ ] 2.1 Add `motion.live.surface` to `Design/System/tokens.json` with the D10 values, teach `Scripts/gen-design.py` to emit them into `HaloTokens.Motion` and `website/src/styles/tokens.css`, and run `make design`. Verify: `make lint` passes (generated files current) and `Tokens.swift` has the eight constants.

## 3. Pure surface model

- [ ] 3.1 Add `LiquidSurface` (HaloUI, `FloatingBar/LiquidSurface.swift`) with `step(fill:dt:maxAmplitude:reduceMotion:)`, `maxAmplitude(ribbonHeight:)`, `reset()` and the static `path(width:boxHeight:waterline:amplitude:phase:into:)`, reading the tokens. Verify: `swift build --package-path Packages/HaloUI`.
- [ ] 3.2 Add `LiquidSurfaceTests` with every amplitude, settling, flutter, Reduce Motion, clamp, scaling and path case in design.md "Tests". Verify: `swift test --package-path Packages/HaloUI --filter LiquidSurfaceTests` passes.

## 4. Floating bar and onboarding plate

- [ ] 4.1 Make `levelMask` a `CAShapeLayer` covering the whole ribbon box, keep the waterline as an internal `fillHeight`, build its path through `LiquidSurface.path` from a preallocated sample buffer, step the surface in `tick`, skip layer writes when the edge is flat and unchanged, and draw it flat on hold, writing, ready, paused, leaving the window and Reduce Motion (D4, D5, D7). Verify: `swift test --package-path Packages/HaloUI --filter 'LiveMarkTests|FloatingBarTests'` passes.
- [ ] 4.2 Move `LiveMarkTests` from `levelMask.bounds.height` to `fillHeight` and add the whole-box bounds, flat-after-state-change and no-animation-key cases. Verify: the same filter passes and no assertion reads `levelMask.bounds.height`.
- [ ] 4.3 Measure energy: Halo's CPU while dictating 30 s of continuous speech into TextEdit, before and after, on an `-O` build at 120 Hz. Verify: the after figure is within the DESIGN.md budget (about 1 to 2 percent) and within 0.5 percentage points of before; record both in this task.

## 5. Notch island

- [ ] 5.1 Give `MeterRibbon.image` an upper and lower surface (default flat), draw each lobe's leading edge as the polygon from the waist (D9), step two `LiquidSurface`s in `IslandHost.tickMeter`, redraw while either is not flat, and draw one flat frame before the silence pause. Verify: new `MeterRibbon` path tests and the island test suite pass under `make test`, and the island energy tests still pass.
- [ ] 5.2 Lead motion review: a short screen recording of the bar, the onboarding plate and the island while speaking, stopping mid-word and going silent, in light and dark, plus one with Reduce Motion. Verify: the lead accepts it or records tuned constants within design.md D11, and the D9 question is closed.

## 6. Snapshots, docs and gates

- [ ] 6.1 Run `make snapshots`. Verify: `floating-bar-listening`, the onboarding listening entries, `live-mark-family` and the island entries are flat and match their pre-change PNGs; no new entry is needed.
- [ ] 6.2 Update CLAUDE.md section 2 (the floating bar and notch island lines) and README.md for the liquid surface, and `Packages/HaloUI/CLAUDE.md` for `LiquidSurface`. Verify: `make docs-check` passes.
- [ ] 6.3 Run the full gate. Verify: `make lint`, `make build`, `make smoke`, `make test` and `make docs-check` pass.
- [ ] 6.4 Propose `update-website-live-mark-surface` for the website demo using the `motion.live.surface` tokens (D10). Verify: the change exists under `openspec/changes/` and passes `openspec validate --strict`.
