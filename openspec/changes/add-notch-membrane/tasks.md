## 0. Proposal

- [x] 0.1 Write the proposal, design (M1 to M18, citing improve-notch-island D9, D10, D23 and the spike), the `notch-island`, `notch-presentation` and `notch-shape` deltas and these tasks. Verify: `openspec validate add-notch-membrane --strict` passes.
- [x] 0.2 Independent review of the proposal before implementation; record its decisions in design.md. Verify: design.md has a "Review decisions" section and every blocker is resolved or refuted there.

## 1. Before implementation

- [ ] 1.1 Merge the current `origin/develop` and re-read `App/Island/IslandHost.swift`, `NotchHitTester.swift`, `NotchPanel.swift`, `HoverGate.swift`, `SilhouettePath.swift`, `KeyframeSampler.swift` and `NotchHullLayer.swift` as merged; note in design.md "Context" anything that moved. Verify: `git merge-base --is-ancestor origin/develop HEAD` succeeds and design.md names the develop commit read.
- [ ] 1.2 Choose the approach window's alpha (M1): in a throwaway harness in a private `mktemp -d` folder (never committed), through `halo-slot.sh gui`, repeat the spike's two crossing lines at alpha 1/255, 2/255 and 0.01 and keep the lowest alpha that delivers 85 of 85 moves on both lines. At the chosen alpha, with the harness window ordered in over the band, also check what lies under it (design Risk 9): a Safari or Chrome window maximized so its tab strip sits under the band below the housing keeps the hover highlight and close button on the tab under the pointer; a text field under the band shows the I-beam; a status item within 72 pt of the housing shows its tooltip; `AXUIElementCopyElementAtPosition` over that status item and over the tab returns the other app's element, never the harness's window. Verify: the alpha, the counts and each of the four results are in design.md "Recorded results"; `IslandPanelSpec.approachAlpha` uses it; if any of the four fails, stop and apply Risk 9's fallback in the design before section 4 starts.

## 2. Tokens

- [ ] 2.1 Add `island.membrane` and `motion.springs.membrane` to `Design/System/tokens.json` with M17's values; add `membrane` to `Scripts/gen-design.py`'s spring list; run `make design`. Verify: `make lint` passes (generated files current) and `Tokens.swift` has `HaloTokens.Motion.membrane` and the twelve `HaloTokens.Island.membrane*` constants.
- [ ] 2.2 Extend `IslandTokenTests` with the new tokens and add `IslandSpring.membrane`. Verify: `nice -n 10 swift test --package-path Packages/HaloUI --filter IslandToken -j 4` passes.

## 3. Pure model (HaloUI)

- [ ] 3.1 Move D10's sweep test from `HoverGate` into `SweepFilter` (M5) without changing `HoverGate`'s behaviour; add `SweepFilterTests`. Verify: `nice -n 10 swift test --package-path Packages/HaloUI --filter 'SweepFilter|HoverGate' -j 4` passes with `HoverGateTests` unchanged.
- [ ] 3.2 Add `NotchMembrane` (`Island/NotchMembrane.swift`): `closeness`, `target(pointer:metrics:sweeping:)`, the zero shape, `edgeSegments`, and the pure gate of M10; add `NotchMembraneTests` with M18's cases, including M3's worked values. Verify: `nice -n 10 swift test --package-path Packages/HaloUI --filter NotchMembrane -j 4` passes.
- [ ] 3.3 Add `tilt`, `swell` and `swellX` to `NotchShape` (zero defaults) and to `NotchShapeMovement` (seven axes, one spring, D9's no-crossing bound); extend `IslandMovementTests`. Verify: `nice -n 10 swift test --package-path Packages/HaloUI --filter 'IslandMovement|NotchLayout' -j 4` passes and no existing expectation changed.
- [ ] 3.4 Add `SilhouettePath.makeMembrane(shape:metrics:)` (48 elements, per-side clamps and snapping) and the one-family-per-transition rule in `KeyframeSampler.sampleTransition` and `NotchHullLayer.path`/`apply`; extend `SilhouettePathTests` (M18). Verify: `nice -n 10 swift test --package-path Packages/HaloUI --filter 'SilhouettePath|KeyframeSampler' -j 4` passes.
- [ ] 3.5 Add `IslandPanelSpec.approachRect(metrics:)` and `approachAlpha`, and `ApproachBandTests` (this Mac 699, 1013, 329 by 104; the Air 300 by 104; screens left of and above the main display; clipping to the frame). Verify: `nice -n 10 swift test --package-path Packages/HaloUI --filter ApproachBand -j 4` passes.

## 4. The app

- [ ] 4.1 Add `NotchApproachWindow` and its tracking view to `App/Island/NotchPanel.swift` (M1); give `LiveNotchCanvas` an `approachActive` beside `sensorActive`, and the `NotchCanvas` protocol and test fakes the same; keep M1's level-27 order (the approach window ordered below the hull panel or the sensor, never `orderFrontRegardless`; the sensor re-raised above the hull panel after a commit while `sensorActive`). Verify: `make build` passes and the hosted order assertion of 6.1 passes.
- [ ] 4.2 Wire `IslandHost`: the gate (M10) orders the approach window in and out; `dismissMembrane(cause:)` when the gate closes with a swell drawn (M10); `membraneSample(_:)` from the approach window, the sensor and the hit tester's monitors, with monitor moves never reaching `HoverGate` while only the membrane is drawn (M6 routing); arming, with exits the pointer caused keeping it armed (M6); coalesced retargets on the `membrane` spring with the `membraneStep` signpost (M4); the hand-off into and out of Aware and the dial (M7); no toast cue while only the swell is drawn (M10). Verify: `make build` passes and the hosted tests of 6.1 pass on the PR check.
- [ ] 4.3 Clicks (M8): `setShape` for the membrane shape with the housing rect and D6's covered bands computed with both gaps forced to 0 excluded; a `.leftDown` inside the swell opens the dial through `menuAllowsReveal`, and no other monitor event reaches `HoverGate` while only the membrane is drawn. Verify: hosted `NotchMembraneTests` click cases and `NotchHitTestTests` (including the stale cached gap case) pass.
- [ ] 4.4 The hotkey (M10): the wings preempt the swell in the same frame and the approach window is ordered out on the next main-queue turn after the first wing frame is flushed. Verify: `NotchFirstFrameTests` from a drawn swell passes (no gap read and no approach-window call before the first wing frame).
- [ ] 4.5 Menu guard (M9): the one off-main pop-up read per band entry, made at the first sample with c > 0 that is not a sweep; the held-button check; and the HIToolbox menu-tracking observer installed only while the pointer is in the band (added at band entry, removed when the pointer leaves and the swell settles, and when the gate closes). Verify: hosted cases with a fake pop-up read (counted once per entry, never on the main thread, none for a sweep), a posted fake notification, and the observer count (0 at rest and outside the band, 1 in the band) pass.
- [ ] 4.6 On device, through `halo-slot.sh gui` with the spike's driver: click a menu title beside the notch through the band and check that `beginMenuTrackingNotification` arrives and the swell relaxes. Verify: the result is in design.md "Recorded results"; if the notification does not arrive, the observer is removed and M9 says so.
- [ ] 4.7 Increase Contrast (M11): the swell's lower edge with opacity c. Verify: the `notch-membrane-contrast` snapshot shows the edge and the hosted case checks the layer's opacity at c 0 and 1.

## 5. Settings

- [ ] 5.1 Update `DictationSettingsViewState.openNotchFootnote` for On hover (M15) and its test. Verify: `nice -n 10 swift test --package-path Packages/HaloUI --filter DictationSettings -j 4` passes and the On-click footnote is unchanged.

## 6. Hosted tests

- [ ] 6.1 Add `AppTests/NotchMembraneTests.swift` with M18's hosted cases (including the window order, the gate closing over a drawn swell per cause, the same sensor sequence with and without a swell giving identical Aware and dial commit times, and the pointer-caused exit keeping the swell), using fakes for the pointer, the monitors, the pop-up read and the clock; no real cursor, no wall-clock upper bound without `timingBudget()`. Verify: green in the PR's `build-test` check, or a hosted run (`gh workflow run ci.yml --ref feature/add-notch-membrane`), never a local full `make test`.
- [ ] 6.2 Extend `NotchRestCostTests` (M14), `NotchHitTestTests` (housing excluded), `NotchFirstFrameTests` (4.4) and `NotchLivePathRenderTests` (a membrane frame). Verify: the same check passes.

## 7. Snapshots

- [ ] 7.1 Add the fixtures `membrane-near`, `membrane-close`, `membrane-side` and `membrane-contrast` to `App/Island/NotchFixtures.swift` (M18), with the fixture-only pointer glyph. Verify: `halo-slot.sh gui make snapshots ONLY=notch-membrane,settings-dictation-notch` finishes with every window key.
- [ ] 7.2 Review the PNGs in light and dark: the swell sits under the pointer, no gold, no glow, no stroke except the Increase Contrast edge, the lean reads toward the pointer, nothing truncated in the footnote. Verify: findings and fixes recorded in design.md "Recorded results".
- [ ] 7.3 Review the approach window's tint over a white menu bar and a white window (a Debug-only fixture that draws the approach fill over white at the chosen alpha). Verify: the measured darkening in 8-bit levels is in "Recorded results".

## 8. Energy and latency

- [ ] 8.1 Rest and pointer elsewhere: repeat the spike's 60 s measurement (proc_pid_rusage V4, 3 reps, synthetic 120 Hz motion far below the band) against the real Halo app with the membrane gate open and with it closed ("Open the notch: On click"), through `halo-slot.sh gui`; then a second 60 s loop, pointer still far from the notch, that opens and closes a context menu and a pop-up button in another app about 30 times a minute, gate open and closed. Verify: CPU time and wakeups are equal within the spike's noise (about 1 ms and 2 wakeups per minute) in both loops; numbers in "Recorded results".
- [ ] 8.2 Inside the band: on an `-O` build (`make build BUILD_SETTINGS='SWIFT_OPTIMIZATION_LEVEL=-O'`), drive the pointer slowly through the band for 60 s and, for comparison, 60 s outside it; measure Halo's total main-thread CPU (Time Profiler, or the main thread's `thread_info` CPU time before and after) as well as the `membraneStep` signposts (M14). Verify: in-band main-thread CPU minus the outside run is at most 1.5 ms per display frame, `membraneStep` p95 at most 0.5 ms, and no island monitor, observer, link or timer 0.5 s after leaving; numbers in "Recorded results". If the budget is missed, apply M14's step-down in order and record the step that shipped. If the Mac is too loaded for a fair number, record that and defer to the lead's idle-Mac run.
- [ ] 8.3 Dictation latency is unchanged: `notchFirstFrame` from a drawn swell stays within 2 display frames. Verify: the signpost figures in "Recorded results".

## 9. Docs

- [ ] 9.1 DESIGN.md (M17): the Notch island paragraph, the springs line, Reduce Motion, the energy wording and a Decisions Log row. Verify: `make lint` (contrast check) and `make docs-check` pass.
- [ ] 9.2 CLAUDE.md: one line in section 2 for `add-notch-membrane`, and `membraneStep` in section 8's signpost list; README.md's notch paragraph; `Packages/HaloUI/CLAUDE.md` (`NotchMembrane`, `SweepFilter`, the membrane path, and the release-checklist line of M16). Verify: `make docs-check` passes.

## 10. On-device checks an agent can run

- [ ] 10.1 Tracking on a click-through window in Halo itself (a `.regular` app, active and inactive): crossing lines below and beside the housing deliver every move; a line below the band delivers none. Then, with the swell drawn (the pointer approaching from below), a line that crosses into the housing delivers the sensor's `mouseEntered` and `mouseMoved` (M1 window order) and Aware commits at the same time as with the membrane off. Verify: counts, the sensor's events and the Aware commit times in "Recorded results".
- [ ] 10.2 Click-through: through `halo-slot.sh gui`, click a menu title and a status item inside the band beside the notch, and a browser tab under the notch just outside the swell. Verify: each target receives the click and Halo logs no click; recorded in "Recorded results".
- [ ] 10.3 Full screen and Spaces: on a full-screen app's Space no approach window is ordered in and nothing swells, and a swell drawn when switching to it is removed at once (M10); on an ordinary second desktop (not full screen) the membrane works as on the first. Verify: recorded in "Recorded results".

## 11. Gates

- [ ] 11.1 Run the gate. Verify: `make lint`, `make build`, `make smoke` and `make docs-check` pass locally, and the PR's `build-test` check (or a hosted run on the same SHA) passes; at merge, the Xcode 27 canary on the exact head (common rules, CANARY BEFORE MERGE).
- [ ] 11.2 Archive order. Verify: `improve-notch-island` is archived before this change, so the `notch-presentation` and `notch-shape` MODIFIED deltas apply (`openspec archive` refuses them otherwise).

## 12. Owner checks after release

These never block the release (common rules, OWNER TESTING NEVER BLOCKS).

- [ ] 12.1 The feel of the swell and the lean on the real notch, and a macro photo with `-HaloNotchFixture membrane-near`.
- [ ] 12.2 The approach tint over a white menu bar and a white window, by eye.
- [ ] 12.3 External display, clamshell and an auto-hiding menu bar on real hardware.
- [ ] 12.4 Re-check the tracking (10.1) after the macOS 27 upgrade.
