# Proposal: add-notch-membrane

## Why

Today the notch notices the pointer only once it is inside the camera housing. Until then nothing happens, and then Aware leans out in one step. The owner asked for the notch to sense the pointer as it approaches (issue #206, owner decision 2026-12-14: "the membrane ships in v0.0.1"): its lower edge swells gently toward the pointer, with no flex, no wobble and no overshoot. Inside the housing, it hands off to today's Aware lean and dial unchanged. The owner approved the mockup and its starting numbers on 2026-12-14.

Two things stood in the way, and the spike of 2026-12-14 (`halo-notes/notch-membrane/spike.md`) settled both:

- **Cost.** At rest the island has one tracking area on the housing sensor and no mouse monitor, so it causes zero wakeups (improve-notch-island D23). A global `mouseMoved` monitor that returns at once outside the band still costs 2.2 to 2.8 percent of one core and 48 to 100 wakeups per second whenever the pointer moves anywhere on any display. A **click-through approach window with one tracking area** costs the same as no monitor at all (measured equal to the baseline in 3 reps) while the pointer is still or moves outside the band.
- **Clicks.** The approach area is larger than the housing, but the owner's rule is that clicks always pass through it. A level-27 panel with `ignoresMouseEvents = true` still receives its tracking area's motion events (85 of 85 moves) and lets a click through to the Apple menu. Halo takes clicks only inside the shape it is drawing, through the existing `NotchHitTester`.

**The magic moment:** you move toward the top of the screen to reach for Halo, and before you get there the notch has already noticed: its lower edge softens toward your pointer and leans a little your way. It does not jump, bounce or ask for anything. If you were only passing along the menu bar, it never moved.

- *It already knows:* it reads where you are heading from the pointer alone, with no setting to turn on.
- *It is instant:* the swell follows the pointer on a 0.24 s critically damped spring, and the hotkey still wins in the same frame.
- *It is forgiving:* every click in the approach band reaches the menu bar or the app underneath; only the black you can see takes a click.
- *It is calm:* nothing moves at rest, on a sweep along the menu bar, for a parked pointer, while you dictate, with Reduce Motion, or when the notch opens only on click.
- *It is honest:* it costs nothing while the pointer is still or elsewhere, and the proposal says what it costs inside the band.

## What Changes

- **An approach window.** One borderless, nonactivating panel at level 27 over the notched built-in screen, sized to the housing plus a 72 pt band on the left, right and bottom (329 by 104 pt on this Mac), with `ignoresMouseEvents = true` always, a near-transparent fill, one tracking area, `sharingType = .none`, no dragged types and the sensor's collection behaviour. It is ordered in only while the island is at rest and the membrane may show, and never takes a click.
- **The swell and the lean.** From the pointer's distance to the housing, a closeness between 0 (at the band's edge) and 1 (at the housing) shapes the notch: the lower edge bulges up to 7 pt as a Gaussian (sigma 26 pt) centred on the pointer's x, the near side leans out up to 4 pt and the far side 1 pt, and the ears and corners grow in with it. The silhouette gains a membrane form of its path with a sampled lower edge; with no swell and no lean it draws exactly today's outline.
- **One spring.** Every axis follows a new `membrane` spring (0.24 s, bounce 0), retargeted from its current position and velocity (improve-notch-island D9). No overshoot, no wobble.
- **Calm filters.** The sweep filter of D10 (a fast horizontal pass) flattens the swell; a parked pointer after a change it did not cause shows nothing until it moves; a pop-up menu or a held button blocks it.
- **Hand-off.** Inside the housing the sensor keeps Aware, the dwell, the click and the dial exactly as today; Aware takes over from the swell's current shape on its own `detent` spring.
- **Clicks.** The approach window never takes a click. While the swell is drawn, `NotchHitTester` lets Halo take a click only inside the drawn shape, outside the housing (still the sensor's) and outside the covered menu bar bands; a click on the swell opens the dial as a click on the housing does.
- **Where it does not show.** Not with "Open the notch: On click", in a full-screen app, when full-screen state is unknown or the menu bar hides itself (the click-only cases of D10); not with Reduce Motion; not while any other notch shape is drawn (capture wings, Ready, Aware, the dial, the hub, a notch notice, the Ask ring); not while Hide While Presenting is on, Halo is hidden, the screen is locked, or the island is not the surface.
- **Idle cost.** Rest and a pointer outside the approach window (the band's bounding box): one more click-through window with one tracking area; no display link, timer, poll or mouse monitor; 0 wakeups attributable to the island. Inside the band: one wake per pointer event plus spring frames until the swell settles. Because the cost outside the approach window is zero, there is no new Settings toggle; "Open the notch: On click" and Reduce Motion turn it off, and the Open the notch footnote says what On hover now does.
- **Tokens.** `island.membrane` (band, swell, sigma, near and far lean, ear and corner ramps, swell floor and ramp, centre clamp, taper) and `motion.springs.membrane` in `Design/System/tokens.json`, generated by `make design`; DESIGN.md's notch paragraph, motion line and Decisions Log.
- **Verification.** Pure tests in HaloUI (closeness, swell, lean, path family, sweep, gate, band geometry), hosted hit and rest-cost tests, snapshot entries in light and dark, an energy run against the spike's numbers, and on-device checks.

## Capabilities

### New Capabilities

None.

### Modified Capabilities

- `notch-island`: adds the membrane (approach sensing, swell and lean, spring, filters, hand-off, clicks, menu guard, where it does not show, idle cost, accessibility, Settings path).
- `notch-presentation`: "Nothing at rest" names the approach window as the one other thing that exists at rest, with the same zero-wakeup promise.
- `notch-shape`: "One silhouette family" gains the membrane form of the path; "What you see is what you hit" names the approach window and the swell's click area.

The `notch-presentation` and `notch-shape` deltas modify requirements that `improve-notch-island` adds, so the lead archives `improve-notch-island` before this change (tasks.md 11.2).

## Out of scope

- The global-monitor fallback and its Settings toggle. It is needed only if a future macOS stops delivering tracking events to click-through windows (design.md D16).
- A membrane on the floating bar, on external displays or on Macs without a notch (only the built-in notch has a housing to approach).
- Any change to Aware, the dial, the hub, compact hover acknowledgement, notices or capture wings.
- Automatic share detection, which stays out of scope as in improve-notch-island D8.

## Impact

- **Code:** `Packages/HaloUI/Sources/HaloUI/Island/` (new `NotchMembrane.swift` and `SweepFilter.swift`; `NotchShape` gains `tilt`, `swell` and `swellX` with zero defaults; `SilhouettePath`, `KeyframeSampler`, `NotchHullLayer`, `IslandPolicies` (`IslandPanelSpec.approachRect`), `HoverGate` reuses `SweepFilter`); `App/Island/` (`NotchApproachWindow` in `NotchPanel.swift`, `IslandHost`, `IslandLiveLink`, `NotchHitTester` bands, `NotchFixtures`); `Packages/HaloUI/Sources/HaloUI/Settings/DictationSettingsViewState.swift` (footnote, with Reduce Motion); `Design/System/tokens.json`, `Scripts/gen-design.py` (the `membrane` spring) and the files `make design` generates; `Scripts/design-contrast/check.py` and DESIGN.md's front matter (the Increase Contrast membrane edge).
- **Tests:** new `NotchMembraneTests`, `SweepFilterTests`, `ApproachBandTests` (HaloUI); `SilhouettePathTests`, `HoverGateTests`, `IslandTokenTests` extended; hosted `NotchMembraneTests` (AppTests), `NotchRestCostTests`, `NotchHitTestTests`, `NotchFirstFrameTests` and `NotchLivePathRenderTests` extended.
- **Snapshots:** four new `notch-membrane-*` entries, and `settings-dictation-notch` re-rendered for the footnote.
- **Energy:** zero at rest and outside the approach window; bounded inside it (design.md D14).
- **Docs:** DESIGN.md, CLAUDE.md (one line in section 2, the `membraneStep` signpost and the snapshot counts in section 8), README.md and `Packages/HaloUI/CLAUDE.md`.
- **Privacy:** no new data, storage or network. The approach window reads only pointer positions inside the band, keeps nothing, and logs nothing but codes.
