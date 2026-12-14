## Context

The live mark's Listening state fills the thick ribbon from the bottom with the capture's smoothed loudness (DESIGN.md "Live mark: the state is the animation"; `add-floating-bar`, "Listening fills from the bottom"). `HourglassMarkView` draws it: `goldWindow` holds the gold ribbon and is masked by `levelMask`, a plain `CALayer` rectangle whose height `setFill` sets from `FloatingBarReducer.fillFraction` (0 at -60 dBFS, 1 at 0 dBFS). `setFillFromLevel` runs in the view's `CADisplayLink` tick, which runs only while listening and not holding, and does not fire while the view is hidden or off a display. The same view draws the onboarding plate's 75 pt mark through `LiveMarkView` (`onboarding-live-mark`). The notch's leading wing hosts the same `HourglassMarkView` through `NotchWingMark` and `HourglassMark` (`improve-notch-island` D11), over a 45 percent ghost, and pauses its link after 300 ms below the capture gate.

The owner asked on 2026-12-13 for a liquid top edge. The lead's decision (common rules, "LIVE MARK WATER SURFACE") fixes the look and the constraints: amplitude follows the change in smoothed loudness; silence settles flat within about 300 ms; no idle wobble and no self-running loop; about 1 to 1.5 pt at bar size, scaled with the mark; one to two soft crests drifting slowly sideways; clipped by the ribbon so it narrows at the waist; crisp edge, same matte two-stop gold, no foam, highlight line, glow, shimmer or extra gradient; Reduce Motion flat as today; the existing `levelMask` becomes a shaped mask rebuilt in the existing display-link tick; bar and island; website parity in this change or the next. This design follows it and decides the numbers.

Sequencing: this change waited for #71 (toasts and notch v2) and #43 (onboarding shortcuts), which both edited `HourglassMarkView.swift`. Both are merged.

**Re-checked against develop on 2026-12-14.** What moved since the proposal:

- Notch v2 removed `MeterRibbon`, `IslandHost.tickMeter` and the waist-outward two-band meter (owner decision O4). The notch now fills from the bottom with the bar's own view, so it needs no second surface (D9).
- `HourglassMarkView` gained the notch's warmup draw-on (an animation on the mask's bounds), the rehearsal palette and `SilencePause`. D4 and D7 cover them.
- The capture hub steps the smoothed level once per audio cycle, not continuously. A frame-to-frame difference sees those steps as bursts, so D1 measures the rate over a short window.

## Goals and non-goals

Goals: a liquid edge that exists only while the voice changes; identical behaviour at every ribbon height; no new timer, no new idle work, no new color.

Non-goals: changing the loudness mapping, the capture smoother, any other state's motion, or the website in this change.

## Decisions

### D1. Amplitude follows the rate of change of the fill

One pure value type, `LiquidSurface` (HaloUI, `FloatingBar/LiquidSurface.swift`), holds the wave's height as a fraction of the maximum, the phase, a short follower of the fill and the last frame's time. Each display-link tick calls `step(fill:at:)`:

- `fill` is `FloatingBarReducer.fillFraction(reading)` for the tick's smoothed dBFS sample, the value `setFillFromLevel` already computes. The fill itself gets no second smoother (the capture's 15 ms attack and 120 ms release stay the only one).
- `dt` is the time since the previous tick from the link's timestamps, clamped to 1/240 s ... 1/30 s, so a dropped frame or a 60 Hz Low Power Mode link changes nothing but the step size. The first tick after a reset only records the fill (no rate).
- **Rate** `r` is how fast a 30 ms one-pole follower of the fill moves, in ribbon heights per second. The proposal compared one tick's fill with the next. Simulated with the hub's real cadence (one level per 512 or 1,024 frame audio cycle, sampled at 60 or 120 Hz), that version drew a wave for up to 24 percent of the time in plain room noise around -50 dBFS (3 dB standard deviation between cycles) and took up to 343 ms to settle, because a level step inside one frame reads as a burst. The follower makes the result the same at either cycle size and display rate, and its only output is the wave: it never delays the fill.
- Excitation `e = clamp((r - 1.4) / (4.0 - 1.4), 0, 1)`. Below 1.4 per second (a dead zone) nothing moves, so room noise and a held vowel never wobble the edge; 4.0 per second or faster is full height.
- The height rises toward `e` with a 30 ms time constant and falls with 45 ms, as exact exponentials of `dt`.
- The edge is drawn flat while the height is below one eighth of the maximum, and the height is set to 0 when `e` is below it too. At the bar that threshold is 0.16 pt (0.3 px at 2x), so the edge is either visibly moving or exactly flat.
- `amplitude(waterline:ribbonHeight:)` turns the fraction into points and limits it to `min(height, waterline, ribbonHeight - waterline)`, so an empty ribbon stays empty and a full one stays full.

Settling: after speech stops, the capture's 120 ms release keeps the fill falling, so the excitation tails off with it. The worst case over voices from 0 to -30 dBFS, silence from -50 to -100 dBFS, both cycle sizes and both display rates is 284 ms in simulation, inside the 300 ms bound, and `LiquidSurfaceTests` checks the whole grid. Room noise at -50 dBFS drew no wave in 20 s at either rate.

Why the rate and not the level: the level already sets the height. A wave tied to the level would ripple through a steady loud vowel, which is the idle wobble the lead ruled out. The rate gives "speech laps, silence settles".

### D2. Crests and drift

The edge is `y(x) = waterline + a * sin(2 * pi * 1.5 * x / W - phase)` across the mask width `W` (the ribbon box width, equal to `ribbonHeight`). 1.5 cycles across the box shows one or two crests at any phase; the ribbon's own outline clips the fill, so near the waist only part of one crest shows, and the wave narrows there with no extra code.

The phase advances by `2 * pi * 1.5 * 0.3 * dt` (about 2.83 rad/s) only while the drawn amplitude is above zero, and wraps at 2 pi. Crests travel rightward at 0.3 box widths per second (5.4 pt/s at the bar, about 3.3 s to cross). With a flat edge nothing advances, so there is no loop that runs on its own and a still frame is deterministic. Each listening session starts at phase 0.

One sine, not a sum: it is the simplest shape that gives one to two soft crests; a sum adds a second set of constants for no difference the owner asked for.

### D3. Amplitude scales with the ribbon

`1.25 pt * ribbonHeight / 18`. That is 1.25 pt on the bar's 18 pt ribbon (2.5 px at 2x), within the lead's 1 to 1.5 pt, and 5.2 pt on the plate's 75 pt ribbon, the same 7 percent of the mark. Rates, time constants, crest count and drift speed are in ribbon units or seconds, so the motion is identical at every size, as `onboarding-live-mark` already requires for the other timings. The notch's wing mark is 18 pt, so it is the bar's.

### D4. The mask path

`levelMask` becomes a `CAShapeLayer` (black fill, no stroke, actions disabled through the existing `CATransaction` block). Its bounds are the whole ribbon box, always, placed with the other layers in `layoutLayers`; the waterline lives in the path. This avoids depending on a mask drawing outside its own bounds when a crest rises above the mean waterline. The view exposes the mean waterline as `fillHeight`, which the tests read in place of `levelMask.bounds.height`.

- Flat edge: the path is the rectangle from the bottom of the box to the waterline, 1 pt past the box at the sides, the bottom and (when full) the top, so the ribbon alone clips the gold and antialiasing never shows a seam. An empty fill is an empty path.
- Wavy edge: one closed polygon whose top is 33 surface samples at `x = W * i / 32`. With 21 samples per wavelength, a straight segment departs from the sine by at most about 1.1 percent of the amplitude (0.06 pt at the plate), so lines are enough; no curves.
- Allocation: the points live in a buffer owned by the view, allocated once and overwritten each tick. The only per-frame allocation is the one path assigned to `levelMask.path`, and only on frames where the edge is a wave or the waterline changed. A flat, unchanged edge writes nothing to the layer.
- Geometry is a pure static function, `LiquidSurface.path(side:waterline:amplitude:phase:samples:)`, so tests check it without a view.
- Warming up animates the same mask. The draw-on moves from the mask's `bounds` to its `path`: from a 3 pt band at the waist to the whole box, with the same start, duration and fill mode. Both ends are rectangles, so the interpolation is the old one.

### D5. Reduce Motion

With Reduce Motion on (the system setting or the model's flag), the view never calls `step`, so the surface stays flat and its phase at 0. At the bar's 18 pt the bar shows its glyph stills as today. At other heights listening steps with the level, as today, with a flat edge.

### D6. Increase Contrast

The surface is a shape, not a color. Increase Contrast keeps the wave and uses whatever gold set it uses today; no keyline, highlight or new token is added at the edge. The ribbon outline, not the surface, carries the shape's contrast against the ghost.

### D7. Every still is flat

The edge is flat in every frame the link does not drive: a new session's first frame, the 150 ms release hold (`holdingFill`), Writing, Ready, Paused, notices, warming up, any state after the view leaves its window, the notch's silence pause, Reduce Motion, and every snapshot. `stopLink()` and `setFill(_:)` both reset the surface and redraw the flat rectangle at the same waterline, so no state has its own rule. The jump is at most 1.25 pt at the bar and lands on a frame where the state is already changing, so it reads as part of that change. A frozen mid-wave edge in Paused or in a snapshot would read as a rendering fault.

Two frames the link does drive also need care. A layout pass while listening redraws the fill without stepping the surface, so a resize never adds a step. And a meter that stops while the link still runs (`stop()` assigns the floor, and the view keeps the last fill) still steps the surface on the held fill, so a wave never freezes there.

Rehearsal (the onboarding demo and practice) draws the same surface in graphite: it is the same motion in another palette, as `add-onboarding-shortcuts` D6 decided.

### D8. Energy

No new timer, link or animation. The existing link still runs only while listening, and stops when hidden, off a display, holding or out of Listening. Per tick: two exponentials, and, only while the edge is a wave, 33 sines and one path. The budget stays the DESIGN.md live-mark budget (about 1 to 2 percent CPU at 120 Hz) and the notch's 2 percent of a core while voiced. Task 4.3 records the app's own cost per frame; the whole-process figure while dictating needs an idle Mac.

### D9. The notch has one surface, on top

**Lead decision (2026-12-14): only the upper lobe gets the liquid edge; the lower lobe keeps a flat edge.**

The question came from the v1 island, whose meter grew from the waist in both directions, so its lower lobe had a leading edge pointing down. A wave there would be a liquid surface hanging upside down. Notch v2 removed that renderer before this change was implemented: the notch draws the bar's `HourglassMarkView`, whose fill has one edge, its top, and rises through the lower lobe into the upper one.

So the decision holds as follows, on the bar, the plate and the notch alike:

- The one liquid edge is the fill's upper edge. No downward-facing edge exists, and none may be added: the bottom of the fill is the ribbon's own outline.
- The edge stays liquid while quiet speech keeps it below the waist. Read literally against the new renderer, "the lower lobe keeps a flat edge" would switch the wave off and on as the same surface crosses the waist, would make the notch differ from the bar (against NOTCH PARITY), and would leave quiet speech with the ruler line the owner asked to replace. The owner's rule also asks for a wave that "narrows at the waist", which needs it on both sides.
- Ready, the state that fills exactly the lower lobe, is a still and has a flat edge.

Before the notch pauses its link (300 ms below the gate) the view draws one flat frame and resets the surface, and waking starts from a flat edge. The surface has normally settled by then, so that frame is identical and writes nothing. Reduce Motion in the notch shows the bar's glyph stills, which are flat.

### D10. Website parity is the next change

The website's live-mark demo (`Design/Brand/Glyphs/halo-live.json`, a React island animated by Motion with a scripted level) is a different stack with its own checks (`make site-check`, the 110 KB JavaScript budget, the CSP hash file) and a lead-only deploy. Mixing it into this change would put a native motion review and a website review into one pull request. Parity is the named follow-up `update-website-live-mark-surface`, proposed on this branch. To keep the two from drifting, this change adds the surface constants to `Design/System/tokens.json` under `motion.live.surface` (`maxAmplitude` 1.25 pt at 18 pt, `rateWindowMs` 30, `deadRate` 1.4, `fullRate` 4.0, `attackMs` 30, `decayMs` 45, `flatRatio` 0.125, `cycles` 1.5, `driftWidthsPerSecond` 0.3), generated by `make design` into `HaloTokens.LiveSurface` and `tokens.css` (`--live-surface-*`), and `LiquidSurface` reads them. The website requirement ("a gold level rising from the bottom while Listening") stays true until then and is not modified here.

### D11. Tuning bounds

The constants were tuned once, against the simulation and the rendered frame sequences (task 5.2). The lead may tune them again within these bounds without a new proposal: bar maximum 1.0 to 1.5 pt; flat within 300 ms of the level settling; crests one to two; drift no faster than 0.5 box widths per second; no wave on a steady level. Any value outside them is a spec change.

## Tests

- `LiquidSurfaceTests` (pure, no view and no display link). A `Feed` drives the surface the way the app does: one raw level per audio cycle, the capture's one-pole smoother, one `step` per display frame.
  - a constant fill for 2 s at 120 Hz and 60 Hz stays flat and never advances the phase;
  - a jump from 0.3 to 0.6 draws a wave on the next tick, never above the maximum; 4 Hz syllables lap for more than half the frames at both rates;
  - every voice (0 to -30 dBFS) to every silence (-50 to -100 dBFS), at both rates and both cycle sizes, is flat within 300 ms;
  - 20 s of room noise around -50 dBFS (3 dB standard deviation, fixed seed) never draws a wave;
  - a frame time outside 1/240 ... 1/30 s is clamped; the wave is 0 on an empty and a full ribbon; it scales by 75/18 at the plate on every frame.
- Path geometry: the flat path is the rectangle up to the waterline, an empty fill is empty, and the wavy path has 33 surface samples within the amplitude of the waterline with two crests at phase 0 that drift rightward.
- `LiquidSurfaceMarkTests` (the view): the mask covers the whole box at 18, 24 and 75 pt; the release hold, Writing, Ready, Paused, a notice, hiding, Reduce Motion, a new session, a stopped meter and the notch's silence pause are all flat; a settled edge writes no path; the warmup draws on from the waist.
- `LiveMarkTests` and `FloatingBarTests` read `fillHeight` instead of the mask's bounds.
- Snapshots: no new entry. The listening entries hold a constant level, so they render flat.
- Motion: frame sequences rendered from the real view at fixed time steps (task 5.2). No automated test judges the look.

## Risks

- **It looks like a gimmick.** A visible wave on a calm mark can read as decoration, against DESIGN.md's "Motion explains state and never decorates". Mitigation: amplitude exists only while the level changes, is small, and settles fast; the rendered sequences were reviewed (task 5.2), and D11 bounds let the lead turn it down without a new proposal.
- **Shape-layer mask cost at 120 Hz.** A path change re-rasterises the mask. The mask is at most 75 pt square and changes only while the voice moves; task 4.3 measures it, and if it exceeds the budget the fallback is to rebuild the path at most every other tick while keeping the link rate.
- **Archive order.** The deltas modify requirements in `add-floating-bar`, `onboarding-live-mark`, `add-notch-island` and `improve-notch-island`, which are not archived yet. This change archives after them.
- **Website drift until the follow-up lands.** The site shows a flat edge for one change; the shared tokens keep the numbers in one place.
