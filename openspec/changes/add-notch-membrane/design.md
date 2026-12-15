# Design: add-notch-membrane

## Context

**Owner request and decisions.** Issue #206 asks for the notch to sense the pointer before it reaches the camera housing and to swell gently toward it, with no wobble and no overshoot, keeping today's lean and dial inside the housing. Owner decisions of 2026-12-14 (binding): the membrane ships in v0.0.1; its lower edge swells toward the pointer with no flex, wobble or overshoot; inside the housing it hands off to today's Aware lean and dial unchanged; the approach area is larger than the housing but **clicks always pass through it**; Halo takes clicks only inside the shape it currently draws (the swell, Aware, the dial), reusing `App/Island/NotchHitTester.swift`. The owner approved the mockup (`notch-hover.html`, kept in the lead's scratchpad, not in the repository) with its starting numbers: band about 72 pt, swell up to 7 pt as a Gaussian with sigma 26 pt centred on the pointer's x, near side lean 4 pt, far side 1 pt, a critically damped 0.24 s spring, and the sweep filter flattening the swell. Every formula below is that mockup's script, restated in shape-local coordinates.

**The spike** (2026-12-14, `halo-notes/notch-membrane/spike.md`, Mac16,5, macOS 26.1) measured the two ways to see an approach, and is the source of D1 and D14:

| Variant, pointer moving elsewhere at 120 Hz, 60 s | CPU ms | Interrupt wakeups |
|---|---|---|
| No monitor (baseline), 3 reps | 0.8 to 1.6 | 5 to 7 |
| Global `mouseMoved` monitor with an early return | 1,636 to 1,707 | 3,043 to 6,017 |
| Click-through approach window with one tracking area | 1.6 to 2.3 | 6 to 7 |
| Listen-only `CGEventTap` | 293 to 321 | 3 to 5 |

At rest (pointer still) every variant equalled the baseline. A tracking area on a level-27 panel with `ignoresMouseEvents = true` received every move inside its rect (85 of 85 crossing the band below the housing, 85 of 85 crossing the menu bar beside it, 0 below the band) and no `mouseDown`; with a fully `.clear` background it received only 8 of about 85, so the window needs a non-zero alpha fill. A synthetic click through such a panel opened the Apple menu; the control panel with `ignoresMouseEvents = false` took the click instead. This tracking behaviour is observed, not documented by Apple.

**What exists (develop `b8a9bd04`, read 2026-12-14).** `improve-notch-island` is implemented and not yet archived. At rest the island draws nothing; `NotchSensorWindow` (N by H over the housing, alpha 0.01, level 27, one `.activeAlways` tracking area) is the only pointer source, shown while `NotchEnvironment.sensorOn` and nothing is committed (`IslandHost`, `canvas.sensorActive = env.sensorOn && committed == nil`). `HoverGate` (pure, HaloUI) turns sensor and monitor samples into Aware, the dwell and the rest commit, with the sweep filter and the menu guard (D10). `NotchHitTester` installs a global and a local monitor while any shape shows and flips the hull panel's `ignoresMouseEvents` by a point-in-path test against the presented hull minus the covered bands (D6). `NotchShapeMovement` springs four scalars (w, d, e, r) together (D9), `KeyframeSampler.sampleTransition` samples a transition once at its start into Core Animation keyframes, and `LiveNotchCanvas` runs a hull-frame display link only while the hull animates. `NotchRestCostTests` asserts the rest cost (no monitors, no display link, no timers). Notch notices are retired in favour of toasts (`add-app-notification-toasts`); a toast that posts while the notch draws a shape plays one cue on its outline.

In this file, **"D9", "D10", "D23" and so on without a change name mean improve-notch-island's decisions**; this change's own decisions are **M1 to M18**.

## Goals and non-goals

Goals: the owner's motion, exactly, on this Mac and on every notched built-in display; zero cost while the pointer is still or outside the band; no click ever lost to the band; no change to Aware, the dial, capture wings or the hotkey path.

Non-goals: a membrane anywhere but the built-in notch; any global mouse monitor at rest; a new Settings toggle (M15); retuning Aware or the dial.

## Decisions

### M1. Sense the approach with a click-through approach window (spike verdict)

`NotchApproachWindow` (App, in `NotchPanel.swift` beside `NotchSensorWindow`) is a borderless, nonactivating `NSPanel`:

- `ignoresMouseEvents = true`, set at init and never changed (a test asserts it after every gate change). `canBecomeKey` and `canBecomeMain` false, `hidesOnDeactivate` false, not movable, `constrainFrameRect` returns the frame unchanged, no shadow, `animationBehavior = .none`, `isReleasedWhenClosed = false`.
- Level `IslandPanelSpec.level` (27), the sensor's `collectionBehavior` (`.canJoinAllSpaces, .stationary, .fullScreenAuxiliary, .ignoresCycle`), `sharingType = .none` (best effort only, as D5 says), `unregisterDraggedTypes()`, and its content view is ignored by accessibility, so VoiceOver never lands on it.
- Background `island-hull` at `IslandPanelSpec.approachAlpha`. The spike shows a `.clear` window loses most events and 0.01 tracks every move. Task 1.2 tries 1/255 first and keeps the lowest alpha that still delivers every move of the spike's two crossing lines (85 of 85); 0.01 is the ceiling. At 0.01 the fill darkens what lies under the band by about 1 percent (2 to 3 levels of 255 on white); task 7.3 reviews it over a white menu bar and a white window.
- One `NSTrackingArea` with `[.activeAlways, .mouseMoved, .mouseEnteredAndExited, .inVisibleRect]`. `mouseMoved` delivers a sample (M6); `mouseEntered` and `mouseExited` mark band entry and exit but are never treated as motion; there is no `mouseDown` handler, because no click can arrive.

It is ordered in by `IslandHost` exactly while the membrane gate (M10) is open and the island is at rest or drawing the membrane, and ordered out otherwise. A global monitor and a listen-only event tap are rejected (spike: 2.2 to 2.8 percent of a core and 48 to 100 wakeups per second, or 0.5 percent of a core plus Input Monitoring and the hotkey-path rules of lint guard 10).

### M2. The approach band per display and notch size

Shape-local coordinates as D2: origin on the notch axis at the screen's top edge, x right, y down; the housing is [-N/2, N/2] by [0, H]. B = `island.membrane.band` (72 pt), the same on every notched Mac.

- **The band** is every point whose distance to the housing rectangle is below B: dist = hypot(max(|x| - N/2, 0), max(y - H, 0)). Its outline is the housing grown by B with round corners of radius B.
- **The window** is the band's bounding box, `IslandPanelSpec.approachRect(metrics:)`: global (cx - N/2 - B, top - H - B, N + 2B, H + B), intersected with the screen's frame. This Mac (N 185, H 32, cx 863.5, top 1117): (699, 1013, 329, 104). The 13-inch Air fixture of `NotchMetricsTests` (N 156): 300 by 104. Points of the window outside the band give closeness 0.
- **Per display:** one approach window, on the one screen where the island is allowed (D3: built in, both auxiliary areas, N > 0, H >= 20, not a system-island Mac). External displays, clamshell, mirroring and Macs without a notch have none; a tracking area sees nothing on other displays, so their pointer motion costs nothing. Its frame is set from `NotchMetrics` when the metrics change (screen parameters, wake, Space change; D4), never per frame.

### M3. Closeness, swell and lean (the mockup's math)

For a pointer sample p = (x, y) in shape-local points, BASE = N/2 + `island.overdraw` (1), and `smoothstep(e) = e^2 (3 - 2e)` with e clamped to [0, 1]:

- **Closeness** c = smoothstep(max(0, 1 - dist / B)), forced to 0 when the sweep filter fires (M5) or the gate blocks (M9, M10).
- **Below factor** b = smoothstep((y - `rampStart` H) / (`rampSpan` H)), with `rampStart` 0.4 and `rampSpan` 0.8: the swell is weaker while the pointer is still level with the housing and full from 1.2 H down.
- **Swell amplitude** A = `swell` (7) * c * (`swellFloor` (0.35) + (1 - `swellFloor`) * b). A <= 7 pt.
- **Swell centre** X = clamp(x, -L, L), L = BASE - `centreInset` (10) - `centreSigma` (0.6) * sigma, so the bulge never runs into a bottom corner (67.9 pt on this Mac, 53.4 pt on the Air).
- **Lean:** the near side is the pointer's side (x >= 0 is right). w_near = BASE + `leanNear` (4) * c, w_far = BASE + `leanFar` (1) * c. In `NotchShape` terms: w = BASE + (leanNear + leanFar) / 2 * c and `tilt` = +-(leanNear - leanFar) / 2 * c, with the right wall at w + tilt and the left at w - tilt.
- **Ears and corners grow in:** e = `ear` (5) * c and r = `cornerFrom` (8) + (`wingRadius` - `cornerFrom`) * c. At c = 0 the membrane shape is the housing plus the 1 pt overdraw, with no ears, so ordering the hull in at the start of an approach shows nothing new. (Today's rest target has 5 pt ears because it is never drawn; the membrane starts from its own zero shape.)
- **Depth** d = H. The swell is the only part below the housing.
- **The lower edge** between a = -(w - tilt) + r and b' = (w + tilt) - r is y(x) = d + A * t(x) * exp(-((x - X) / sigma)^2), with sigma = `sigma` (26) and the taper t(x) = smoothstep(min(x - a, b' - x) / `taper` (18)), so the edge meets the corners flat.

Worked values on this Mac (A in points): pointer 36 pt straight below the housing, c 0.5, A 3.5, right wall +2 pt, left wall +0.5 pt; pointer 6 pt below the housing at x = 30, c 0.98, A 6.86; pointer in the menu bar 36 pt right of the housing at y = 15, c 0.5, A 1.27 centred at X = 67.9; pointer 72 pt or more from the housing, nothing.

`NotchMembrane` (HaloUI, pure) owns this: `target(pointer:metrics:sweeping:) -> NotchShape`, `closeness(pointer:metrics:)` and the constants from tokens. Tested in `NotchMembraneTests` (task 3.2).

### M4. One spring, no overshoot (extends D9)

The membrane adds three scalars to `NotchShape`, each 0 by default so every existing state is unchanged: `tilt`, `swell` (A) and `swellX` (X). `NotchShapeMovement` springs all seven together, retargeted from the current position and velocity with D9's no-crossing bound.

- Every membrane retarget uses the new `membrane` spring: `motion.springs.membrane` 0.24 s, bounce 0 (stiffness (2 pi / 0.24)^2, damping ratio 1). From rest it reaches 95 percent in 181 ms, 99.5 percent in 284 ms, and is within half a device pixel of a 7 pt swell in 197 ms.
- `swellX` springs too, so the bulge glides with the pointer instead of jumping.
- **Coalescing:** a sample retargets at once unless the last retarget was less than one display frame ago (8.3 ms at 120 Hz); then it only updates the pending target, which the hull-frame display link that already runs while the hull animates applies on its next frame. So keyframes are sampled at most once per frame. Each retarget is one `membraneStep` signpost (category `latency`).
- Keyframes go through `KeyframeSampler` and Core Animation as every other hull change does (D5, D9), so the swell keeps moving through a busy main thread.

### M5. The sweep filter flattens the swell (D10)

D10's sweep test (within the last 50 ms, |vx| > 2 |vy| and speed > 150 pt/s, `island.gate.sweep*`) moves out of `HoverGate` into a pure `SweepFilter` that both use, with no behaviour change for `HoverGate` (its tests pass unchanged). The membrane keeps its own recent-move buffer from its own samples. While a sample is a sweep, c = 0 and the swell relaxes on the membrane spring. When a sweep ends with the pointer parked in the band, nothing grows back until the pointer moves again: there is no timer to re-check it (M14).

### M6. Samples, arming and the parked pointer (D10's arming rule)

- **Sources:** every pointer sample comes from the approach window's `mouseMoved`, the sensor's motion, or (while the swell is drawn) `NotchHitTester`'s monitors. All of them call one `IslandHost.membraneSample(_:)`; the target is a function of the latest location only, so a move seen by two sources is harmless.
- **Arming:** as in D10, only a motion sample that arrives after the latest shape or state change not caused by the pointer can draw a swell. A change the pointer did not cause (the hotkey, Esc, a notice, Ready landing, the dial closing by key, the island returning to rest, the approach window being ordered in) disarms the membrane until the next motion sample. So a pointer parked in the band when a dictation ends shows nothing until it moves; a `mouseEntered` from a window ordered in under the pointer is not motion.
- **Leaving:** `mouseExited` from the approach window, or a sample with c = 0, retargets to the zero shape; when the hull settles there, the panel orders out as at rest today.

### M7. Hand-off into Aware, unchanged (D10)

- The housing stays the sensor's. Aware, the dwell, the rest commit, the click and the dial are armed and decided by `HoverGate` exactly as today; the membrane never arms them, and the swell is not a hover target (a sample in the swell maps to `.keepZone` for `HoverGate`).
- While the pointer is in the housing and Aware has not committed (40 to 120 ms), the membrane's target uses c = 1 (dist = 0) with b from y, which is a small swell (2.45 pt at the housing's top edge).
- When Aware commits, the hull retargets from the membrane's current shape and velocity to Aware's shape (`tilt`, `swell` to 0) on Aware's own `detent` spring (0.16 s), as D9 retargets any shape.
- When Aware exits (100 ms after the pointer leaves its keep zone) and the pointer is in the band, the hull retracts on `detent` to the membrane target for the current pointer rather than to rest, then follows the membrane spring. When the dial closes by pointer, the retract lands on the membrane target in the same way.
- **One path family per transition.** `SilhouettePath.makeMembrane(shape:metrics:)` builds the membrane form: D2's nine elements with the bottom edge replaced by `NotchMembrane.edgeSegments` (40) line segments, 48 elements in all. With `swell` 0 and `tilt` 0 it draws exactly the nine-element outline (tested by sampling both). `KeyframeSampler` chooses one family per transition: the membrane form when the start or the target has a non-zero `swell` or `tilt`, otherwise the nine-element form, so Core Animation never interpolates between paths of different element counts; the layer's final model value uses the target's family, which draws the same outline as the last keyframe.

### M8. Clicks pass through the band; only the drawn shape takes one (owner rule, D6)

- The approach window never takes a click (M1).
- While the swell is drawn, `IslandHost` calls `NotchHitTester.setShape` with the membrane shape, so its monitors and point-in-path test run as for any shape (D6). The excluded rects are the housing (shape-local [-N/2, N/2] by [0, H], which stays the sensor's, so the housing's click and the dial are unchanged) plus the covered bands of D6 for the membrane shape (every |x| > N/2 + g with y <= T, g the cached measured gap, unknown counting as 0). The lean over the menu bar is therefore click-through, and with both gaps unknown (the designed default) the swell's click area is the black below the housing. The cached gaps are read as they are today; the membrane adds no gap read.
- A click inside the swell opens the dial as a click on the housing does, through the same `menuAllowsReveal` check. A click anywhere else in the band reaches the menu bar, status item or window underneath.
- The swell can reach up to 7 pt below the housing, which is up to 5 pt below the menu bar on this Mac (H 32, M 34), over the top of the app beneath. That black is drawn and takes the click, as the owner's rule says; it exists only while the pointer is right there and approaching. Task 10.2 checks it over a browser's tab strip.
- The hit tester's monitors run only while the swell is drawn, that is while the pointer is in the band and until the swell has settled after it leaves, never at rest (D23).

### M9. Menu guard (D10, spike risk 4)

- On band entry (the first motion sample after `mouseEntered`), `IslandHost` reads `popUpMenuOnScreen` once, **off the main thread**, never per move (it costs 15 to 26 ms, D6). The membrane draws nothing until the answer arrives. A pop-up on screen, or a mouse button down in the sample (`pressedMouseButtons`), disarms the membrane until the pointer leaves the band and enters again.
- While the approach window is ordered in, `IslandHost` observes the system's menu-tracking notifications (`com.apple.HIToolbox.beginMenuTrackingNotification` and `endMenuTrackingNotification` on `DistributedNotificationCenter`). Beginning tracking relaxes the swell at once and disarms until a fresh band entry after tracking ends. This costs one wake per menu opened or closed in any app, never at rest. These notifications are not documented API: task 4.6 checks on device that they arrive when a menu title beside the notch is clicked through the band; if they do not, the observer is removed and the recorded behaviour is that the swell relaxes on the next sample after the menu closes.
- During another app's menu tracking, tracking events may stop arriving. With the notification above, or the next sample, the membrane never holds a stale swell beside an open menu for longer than the menu stays open.

### M10. Where the membrane does not show

The membrane gate (pure, `NotchMembrane.gate(_:)`, tested) is open only when all of these hold; otherwise the approach window is out and nothing swells:

- The island is the surface and `NotchEnvironment.sensorOn` (not presenting, not hidden by the user, not locked; D3, D7, D8).
- Nothing else is committed: no capture wings (warming, listening, paused, writing, Ready), no Aware or compact hover acknowledgement, no dial or hub, no notch notice, no Ask ring wing. The membrane is a reaction of the resting notch, and the drawn states already have their own hover behaviour (D10's acknowledgement). M7 covers the transitions into and out of Aware and the dial.
- Not click-only (D10): no full-screen app, full-screen state known, the menu bar not auto-hiding (M > 0), and "Open the notch" is On hover. With an auto-hiding menu bar, moving toward the top edge reveals the menu bar, and a swell would compete with it.
- Reduce Motion is off (M12).

**While dictating.** No membrane during capture, and the hotkey path is unchanged: when the hotkey arrives while the swell is drawn, the wings spring out from the swell's current shape in the same frame (D9's preemption; the transition is in the membrane family, so the swell flattens as the wings grow), and the approach window is ordered out on the next main-queue turn after the first wing frame is flushed, never before it (`notchFirstFrame` stays within 2 display frames; task 6.4).

**Toasts.** A toast that posts while only the membrane is drawn plays no outline cue: the cue marks a drawn state, and the membrane is a passing pointer reaction (`add-app-notification-toasts` D9 is unchanged for every other shape).

### M11. Increase Contrast

Under Increase Contrast the swell carries the same 1 pt `border-hc-dark` lower edge that Aware carries (D10, report 17 section 6.1), along the drawn lower edge below H, with its opacity scaled by c so it never appears as a line at the housing's edge while c is near 0. No new color or contrast pair: `border-hc-dark` on `island-hull` is already in `contrastTests`.

### M12. Reduce Motion: no membrane

With Reduce Motion on, the membrane does not exist: no approach window, no swell, nothing to cross-fade. The swell is continuous motion that follows the pointer; a static state would have to appear and disappear at the band's edge, which is a flash, not a calmer motion, and would add nothing that Aware's cross-fade (D10) does not already say once the pointer reaches the housing. This also makes Reduce Motion a zero-cost path.

### M13. Accessibility

Pointer-only reveals are not announced (notch-presentation "Accessibility of the island"); the membrane posts no announcement and changes no accessibility value. The approach window is not an accessibility element. Keyboard users reach the dial through Show Halo Controls as today; nothing new is reachable only by pointer.

### M14. Idle cost (amends D23; spike)

The promise, word for word in DESIGN.md and the spec: **"Rest and pointer outside the approach band: one more click-through window with one tracking area; no display link, timer, poll or mouse monitor; 0 wakeups attributable to the island."**

- **Rest, pointer still:** equal to today. **Pointer moving outside the band, on any display:** equal to today (spike: approach window 1.6 to 2.3 ms CPU and 6 to 7 wakeups per minute against a 0.8 to 1.6 ms, 5 to 7 baseline, measured in the same minutes). The membrane adds no timer of its own: there is no sweep re-check timer (M5), no settle timer (the existing hull-frame link stops when the hull settles), and the menu-tracking observer (M9) wakes only when a menu opens or closes.
- **Inside the band:** one wake per pointer event (up to the pointer rate, 120 Hz on this Mac) plus hull frames until the swell settles (about 0.2 s after the pointer stops or leaves), plus `NotchHitTester`'s monitors while the swell is drawn (D6). Budget for the implementation, measured in task 8.2 on an `-O` build: at most 0.5 ms of main-thread time per sample (`membraneStep` signposts), and back to the rest numbers within 0.5 s of the pointer leaving the band.
- `NotchRestCostTests` gains the approach window: at rest with the gate open, exactly one approach window and one tracking area, zero event monitors, no display link, zero scheduled timers.

### M15. Settings: no new toggle; the existing row says what it does

The issue asks for a Settings toggle if the cost is above zero. The cost outside the band is zero (M14), so there is none. The membrane is part of "Open the notch: On hover", the default; "On click" turns it off (M10), as does Reduce Motion. CLAUDE.md's rule (a feature ships its Settings rows) is met by the existing row, whose On-hover footnote gains one sentence: "Point at the notch, or press ⌃⇧⌘N, for Paste, Copy and more. As you approach, the notch leans toward the pointer. Full-screen apps and an auto-hiding menu bar always open on click." (`DictationSettingsViewState.openNotchFootnote`; the On-click footnote is unchanged.)

### M16. Fallback, not built

If a future macOS stops delivering tracking events to a click-through window, the membrane simply never appears (no wrong state, no lost click). The fallback, not built in this change, is the global `mouseMoved` monitor alone (no local monitor, which the spike measured at about 8 percent more for nothing) with the early return outside the band, behind its own Settings toggle and a Diagnostics line, because its cost is then above zero. `Packages/HaloUI/CLAUDE.md`'s release checklist gains a line: re-check the approach window's tracking (task 10.1) on every macOS upgrade, macOS 27 first.

### M17. Tokens and DESIGN.md

`Design/System/tokens.json`:

- `island.membrane`: `band` 72, `swell` 7, `sigma` 26, `leanNear` 4, `leanFar` 1, `cornerFrom` 8, `swellFloor` 0.35, `rampStart` 0.4, `rampSpan` 0.8, `centreInset` 10, `centreSigma` 0.6, `taper` 18. `gen-design.py` already flattens one level of nesting under `island`, so these become `HaloTokens.Island.membraneBand` and so on.
- `motion.springs.membrane`: duration 0.24, bounce 0. `gen-design.py`'s spring list (`detent`, `retract`, `unfold`) gains `membrane`, generating `HaloTokens.Motion.membrane`; `IslandSpring.membrane` reads it.
- No new color. The approach alpha stays a code constant beside `sensorAlpha` (`IslandPanelSpec.approachAlpha`), because it is a window-server threshold, not a design value.

DESIGN.md: the Notch island paragraph describes the membrane and the click rule; the Motion springs line adds `membrane` 0.24 s; the Reduce Motion line says there is no membrane; the energy wording of M14; a Decisions Log row ("Notch membrane: band 72, swell 7, sigma 26, lean 4 and 1, `membrane` 0.24 s, bounce 0; owner-approved mockup 2026-12-14").

### M18. Verification

- **Pure (HaloUI, `nice -n 10 swift test --package-path Packages/HaloUI --filter ... -j 4`):** `NotchMembraneTests` (closeness 0 at and beyond the band, 1 at the housing, monotonic in distance; b and A bounds, A <= 7; the worked values of M3 within 0.01 pt; lean sides by sign of x, including x = 0; the centre clamp on this Mac and the Air; the taper is 0 at the corners; the zero shape equals the housing plus overdraw with no ears; the gate table of M10, each clause alone), `SweepFilterTests` (D10's cases, moved), `HoverGateTests` (unchanged and passing), `ApproachBandTests` (the window rect on this Mac, the Air, a screen left of the main display, a screen above it, clamping to the frame), `SilhouettePathTests` (membrane form: 48 elements; equal to the nine-element outline with no swell or tilt; housing inside; no backwards segment; no point above y = 0; every lower-edge point at or below d; the deepest point under X), `IslandMovementTests` (seven axes, no overshoot from rest, velocity continuous across retargets at 50, 120 and 250 ms, no frame narrower than the housing on either side), `KeyframeSampler` family choice, `IslandTokenTests` (the new tokens). Every pure suite uses the injected clock.
- **Hosted (AppTests, through the PR check or a hosted run, never a local full `make test`):** `NotchMembraneTests` with fakes for the pointer, the monitors and the pop-up read: the approach window's configuration (level, `ignoresMouseEvents` always true, alpha > 0, `sharingType`, no dragged types, collection behaviour, not an accessibility element); its frame from metrics; ordered in and out with the gate (capture, Aware, dial, presenting, hidden, locked, click-only, Reduce Motion, surface change); a click sample in the band outside the swell leaves the hull panel ignoring events; inside the swell flips it; the housing stays the sensor's; a covered band stays click-through; parked pointer after a state change shows nothing until a move; a sweep shows nothing; band entry reads the pop-up guard once and off the main thread; a menu-tracking notification relaxes the swell; hand-off to Aware and back. `NotchRestCostTests` (M14), `NotchFirstFrameTests` (from a drawn swell, no gap read and no approach-window work before the first wing frame), `NotchLivePathRenderTests` (a membrane frame: the black run under X reaches H + A within one device pixel; content never leaves the black), `NotchHitTestTests` (the excluded housing rect).
- **Snapshots** (`App/Island/NotchFixtures.swift`, registered through `App/WindowSnapshot.swift`, light and dark backdrops): `notch-membrane-near` (pointer 36 pt below the housing centre: c 0.5, A 3.5), `notch-membrane-close` (pointer at (-40, 50): c 0.84, A 5.9), `notch-membrane-side` (pointer in the menu bar at (128.5, 15): A 1.27, lean right), `notch-membrane-contrast` (Increase Contrast, as near). Each fixture draws a small neutral pointer glyph at the sample point so the review can see the relation; the glyph is fixture-only. `settings-dictation-notch` is re-rendered for M15's footnote. Debug `-HaloNotchFixture membrane-near` (existing mechanism) holds a fixture on an eligible built-in display for the macro photo.
- **Energy and latency:** task 8 repeats the spike's measurement against the real app.
- **On device:** task 10 (agent runs in the `gui` slot where they can be scripted, the rest listed as owner checks after release, per "OWNER TESTING NEVER BLOCKS").

## Integration with in-flight changes

- **`add-notes-editor` (PR #156)** edits `App/Island/IslandHost.swift` (about 40 lines), `App/Island/IslandFixtures.swift`, `HaloUI/Island/IslandDial.swift`, `Design/System/tokens.json` and `Scripts/gen-design.py` (adds `validate_note_fills`). Seams here are additive: a new `membrane` block in `island`, a new spring name in the spring list, new functions in `IslandHost`. Whoever merges second resolves by keeping both.
- **`add-calendar` (PR #52) and `meeting-capture` (PR #49)** edit other parts of `tokens.json` (layout, settings window width); no overlap beyond the file.
- **`update-live-mark-surface`** (merged) uses the meter display link in the capture wing; the membrane never shows during capture, so they never run together.
- **`improve-notch-island`** must be archived before this change, because two deltas here modify requirements it adds (tasks.md 11.2).

## Risks

1. **Undocumented tracking on a click-through window** (spike risk 1). It could stop on macOS 27 or later. Then nothing breaks: the membrane just does not appear (M16). Task 10.1 and the release checklist line re-check it on every OS upgrade.
2. **The approach fill tints 72 pt below and beside the housing** by about 1 percent at alpha 0.01. Task 1.2 lowers it as far as tracking allows; task 7.3 reviews it on white.
3. **Click-through beside the notch was proven on the Apple menu, not on status items beside the housing** (spike risk 3). Task 10.2 clicks a menu title and a status item through the band.
4. **The swell covers up to 5 pt of app content below the menu bar** and takes clicks there while it is drawn (M8). Task 10.2 checks a browser's tab strip directly under the notch; if the owner finds it intrusive after release, `swell` or the floor shrinks in tokens.
5. **Menu tracking** may silence tracking events and the HIToolbox notifications are undocumented (M9). Worst case the swell stays while the menu is open and relaxes on the next sample.
6. **In-band cost on Halo's real main thread** is higher than in the spike's bare process (Core Animation commits, SwiftUI observers). Bounded to time in the band; measured in task 8.2 with a budget.
7. **Window list readers.** Halo's own `MenuBarGaps` counts layer-25 windows in the menu bar strip and is not affected by a layer-27 window; other apps that enumerate windows will see one more small, nearly transparent Halo window at the top of the screen.
8. **Approach window over the sensor.** Whether the approach window keeps getting events where it overlaps the sensor is untested (spike risk 5). M6 does not depend on it: inside the housing the sensor's own samples feed the membrane.

## Open questions

None for the lead. Owner checks after release are listed in tasks.md section 12.

## Recorded results

(Filled in during implementation: the approach alpha chosen in task 1.2, the energy and latency numbers of task 8, the menu-tracking notification result of task 4.6.)
