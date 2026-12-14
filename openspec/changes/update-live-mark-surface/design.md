## Context

The live mark's Listening state fills the thick ribbon from the bottom with the capture's smoothed loudness (DESIGN.md "Live mark: the state is the animation"; `add-floating-bar`, "Listening fills from the bottom"). `HourglassMarkView` draws it: `goldWindow` holds the gold ribbon and is masked by `levelMask`, a plain `CALayer` rectangle whose height `setFill` sets from `FloatingBarReducer.fillFraction` (0 at -60 dBFS, 1 at 0 dBFS). `setFillFromLevel` runs in the view's `CADisplayLink` tick, which runs only while listening and not holding, and does not fire while the view is hidden or off a display. The same view draws the onboarding plate's 75 pt mark through `LiveMarkView` (`onboarding-live-mark`). The notch island draws its own meter in `MeterRibbon` (waist outward, upper lobe from the low band, lower lobe from the high band, through two `MeterFollower`s in `IslandHost.tickMeter`).

The owner asked on 2026-12-13 for a liquid top edge. The lead's decision (common rules, "LIVE MARK WATER SURFACE") fixes the look and the constraints: amplitude follows the change in smoothed loudness; silence settles flat within about 300 ms; no idle wobble and no self-running loop; about 1 to 1.5 pt at bar size, scaled with the mark; one to two soft crests drifting slowly sideways; clipped by the ribbon so it narrows at the waist; crisp edge, same matte two-stop gold, no foam, highlight line, glow, shimmer or extra gradient; Reduce Motion flat as today; the existing `levelMask` becomes a shaped mask rebuilt in the existing display-link tick; bar and island; website parity in this change or the next. This design follows it and decides the numbers.

Sequencing: implementation starts only after #71 (toasts) and #43 (onboarding shortcuts) merge, because both edit `HourglassMarkView.swift`. This branch adds only the proposal and DESIGN.md.

## Goals and non-goals

Goals: a liquid edge that exists only while the voice changes; identical behaviour at every ribbon height; no new timer, no new idle work, no new color.

Non-goals: changing the loudness mapping, the capture smoother, any other state's motion, the island's processing chamber, or the website in this change.

## Decisions

### D1. Amplitude follows the rate of change of the fill

One pure value type, `LiquidSurface` (HaloUI, `FloatingBar/LiquidSurface.swift`), holds `amplitude` (points), `phase` (radians) and the previous fill. Each display-link tick calls `step(fill:dt:maxAmplitude:reduceMotion:)`:

- `fill` is `FloatingBarReducer.fillFraction(reading)` for the tick's smoothed dBFS sample, the value `setFillFromLevel` already computes. No second smoother (the capture's 15 ms attack and 120 ms release stay the only one).
- `dt` is the time since the previous tick from the link's timestamps, clamped to 1/240 s ... 1/30 s, so a dropped frame or a 60 Hz Low Power Mode link changes nothing but the step size. The first tick of a session only records the fill (no rate).
- Rate `r = |fill - previousFill| / dt`, in ribbon heights per second.
- Excitation `e = clamp((r - 1.2) / (4.0 - 1.2), 0, 1)`. Below 1.2 per second (a dead zone) nothing moves, so room-noise flutter and a held vowel never wobble the edge; 4.0 per second or faster is full height.
- Target `T = e * maxAmplitude`. Rising toward `T` uses a 30 ms time constant (`A += (T - A) * (1 - exp(-dt / 0.030))`); falling uses 60 ms (`A = T + (A - T) * exp(-dt / 0.060)`).
- Drawn amplitude is `A` when `A >= maxAmplitude / 8`, otherwise 0, and `A` itself is set to 0 when both `A` and `T` are below that threshold. At the bar that threshold is 0.16 pt (0.3 px at 2x), so the edge is either visibly moving or exactly flat.
- The drawn amplitude is then limited to `min(A, waterline, ribbonHeight - waterline)`, so an empty ribbon stays empty and a full one stays full.

Settling: from full height with a zero target the amplitude falls below the threshold in `0.060 * ln 8`, about 125 ms. After speech stops, the capture's 120 ms release keeps the fill falling, so the excitation itself tails off; in a simulation of 5 Hz syllables between -15 and -35 dBFS followed by silence at -50 or -70 dBFS, at 120 Hz and 60 Hz, the edge was flat 135 to 170 ms after the voice stopped, and random plus or minus 2 dB per-frame flutter around -50 dBFS never drew a wave. The requirement bound is 300 ms; the constants leave margin for the lead's tuning (D11).

Why the rate and not the level: the level already sets the height. A wave tied to the level would ripple through a steady loud vowel, which is the idle wobble the lead ruled out. The rate gives "speech laps, silence settles".

### D2. Crests and drift

The edge is `y(x) = waterline + a * sin(2 * pi * 1.5 * x / W - phase)` across the mask width `W` (the ribbon box width, equal to `ribbonHeight`). 1.5 cycles across the box shows one or two crests at any phase; the ribbon's own outline clips the fill, so near the waist only part of one crest shows, and the wave narrows there with no extra code.

The phase advances by `2 * pi * 1.5 * 0.3 * dt` (about 2.83 rad/s) only while the drawn amplitude is above zero, and wraps at 2 pi. Crests travel rightward at 0.3 box widths per second (5.4 pt/s at the bar, about 3.3 s to cross). With a flat edge nothing advances, so there is no loop that runs on its own and a still frame is deterministic. Each listening session starts at phase 0.

One sine, not a sum: it is the simplest shape that gives one to two soft crests; a sum adds a second set of constants for no difference the owner asked for.

### D3. Amplitude scales with the ribbon

`maxAmplitude = 1.25 pt * ribbonHeight / 18`. That is 1.25 pt on the bar's 18 pt ribbon (2.5 px at 2x), within the lead's 1 to 1.5 pt, and 5.2 pt on the plate's 75 pt ribbon, the same 7 percent of the mark. Rate, time constants, crest count and drift speed are in ribbon units or seconds, so the motion is identical at every size, as `onboarding-live-mark` already requires for the other timings. The island uses 1.25 pt in its 18 pt meter box.

### D4. The mask path

`levelMask` becomes a `CAShapeLayer` (black fill, no stroke, `fillRule .nonZero`, actions disabled through the existing `CATransaction` block). Its bounds become the whole ribbon box, always; the waterline lives in the path. This avoids depending on a mask drawing outside its own bounds when a crest rises above the mean waterline. The view keeps the mean waterline as an internal `fillHeight` that `LiveMarkTests` reads in place of `levelMask.bounds.height`.

- Flat edge: the path is the rectangle from the bottom of the box to the waterline, padded 1 pt outside the box at the sides and bottom so antialiasing never shows a seam at the ribbon's edge.
- Wavy edge: one closed polygon: bottom-left, up to the first surface sample, 33 surface samples at `x = W * i / 32` (`i = 0 ... 32`), down to bottom-right, close. With 21 samples per wavelength, a straight segment departs from the sine by at most about 1.1 percent of the amplitude (0.06 pt at the plate), so lines are enough; no curves.
- Allocation: the 33 sample points live in a buffer owned by the view, allocated once and overwritten each tick. The only per-frame allocation is the one `CGMutablePath` assigned to `levelMask.path`, and only on frames where the drawn amplitude is above zero or the waterline changed. A flat, unchanged edge writes nothing to the layer.
- Geometry is a pure static function `LiquidSurface.path(width:boxHeight:waterline:amplitude:phase:into:)` so tests check it without a view.

### D5. Reduce Motion

With Reduce Motion on (the system setting or the model's flag), `step` returns a drawn amplitude of 0 and does not advance the phase. At the bar's 18 pt the bar shows its glyph stills as today. At other heights listening steps with the level, as today, with a flat edge.

### D6. Increase Contrast

The surface is a shape, not a color. Increase Contrast keeps the wave and uses whatever gold set it uses today; no keyline, highlight or new token is added at the edge. The ribbon outline, not the surface, carries the shape's contrast against the ghost.

### D7. Every still is flat

The edge is flat in every frame the link does not drive: a new session's first frame, the 150 ms release hold (`holdingFill`), Writing, Ready, Paused, any state after the view leaves its window, Reduce Motion, and every snapshot. Entering any of them draws the flat rectangle at the same waterline and resets the amplitude and phase. The jump is at most `maxAmplitude` and lands on a frame where the state is already changing, so it reads as part of that change. A frozen mid-wave edge in Paused or in a snapshot would read as a rendering fault.

### D8. Energy

No new timer, link or animation. The existing link still runs only while listening, and stops when hidden, off a display, holding or out of Listening. Per tick: one rate, two exponentials, and, only while the drawn amplitude is above zero, 33 sines and one path. The budget stays the DESIGN.md live-mark budget (at or below the measured `CALayer` baseline, about 1 to 2 percent CPU at 120 Hz); task 4.3 measures it against the pre-change build.

### D9. The notch island

The island keeps its own renderer and its design (waist outward; upper lobe from the low band, lower lobe from the high band). Each lobe gets its own `LiquidSurface`, stepped in `IslandHost.tickMeter` with that lobe's follower value and the frame's `dt`. The leading edge of each lobe (the upper lobe's top edge, the lower lobe's bottom edge) is the wave; the clip in `MeterRibbon.drawLobe` becomes the same polygon, measured from the waist, with the amplitude limited by the lobe's reach and the span left. `MeterRibbon.image` gains the two surfaces as parameters (defaulting flat), so the island fixtures and the live-mark family snapshot still render flat.

Redraw: the island already redraws only while input is above the gate, and a follower change below 0.5 percent is skipped. It now also redraws while either drawn amplitude is above zero. Before the meter stops redrawing on silence (300 ms below the gate), it draws one frame with both edges flat; because the amplitude settles within about 170 ms of the levels settling, that frame is usually identical and costs one image. Reduce Motion keeps the island meter live and flat. Low Power Mode's 60 Hz cap only changes `dt`.

Open question for the lead: a downward-growing lower lobe with a wavy leading edge is a liquid analogy only loosely. The alternative is a wave on the upper lobe only. This design applies it to both so the two lobes stay one family; the lead's motion review (task 5.2) decides.

### D10. Website parity is the next change

The website's live-mark demo (`Design/Brand/Glyphs/halo-live.json`, a React island animated by Motion with a scripted level) is a different stack with its own checks (`make site-check`, the 110 KB JavaScript budget, the CSP hash file) and a lead-only deploy. Mixing it into this change would put a native motion review and a website review into one pull request. Parity is the named follow-up `update-website-live-mark-surface`, proposed right after this change merges. To keep the two from drifting, this change adds the surface constants to `Design/System/tokens.json` under `motion.live.surface` (`maxAmplitudeRatio` 1.25 / 18, `deadRate` 1.2, `fullRate` 4.0, `attackMs` 30, `decayMs` 60, `flatRatio` 0.125, `cycles` 1.5, `driftWidthsPerSecond` 0.3), generated by `make design` into `HaloTokens.Motion` and `tokens.css`, and `LiquidSurface` reads them. The website requirement ("a gold level rising from the bottom while Listening") stays true until then and is not modified here.

### D11. Tuning bounds

The constants are the starting point. The lead may tune them after the motion review within these bounds without a new proposal: bar maximum 1.0 to 1.5 pt; flat within 300 ms of the level settling; crests one to two; drift no faster than 0.5 box widths per second; no wave on a steady level. Any value outside them is a spec change.

## Tests

- Pure Swift Testing suite `LiquidSurfaceTests` in `HaloUITests`, no view and no display link:
  - a constant fill for 2 s at 120 Hz and 60 Hz draws amplitude 0 and never advances the phase;
  - a step from fill 0.3 to 0.6 draws an amplitude above zero on the next tick and never above `maxAmplitude`;
  - a synthetic one-pole fall (120 ms) from -20 dBFS toward -50 dBFS and toward -70 dBFS draws 0 within 300 ms, at 120 Hz and at 60 Hz;
  - random flutter of plus or minus 2 dB around -50 dBFS (fixed seed) draws 0 on every tick;
  - Reduce Motion draws 0 and keeps the phase for any input;
  - `dt` outside 1/240 ... 1/30 s is clamped;
  - the drawn amplitude is 0 at waterline 0 and at waterline equal to the ribbon height;
  - `maxAmplitude` is 1.25 pt at 18 pt and 1.25 * 75 / 18 pt at 75 pt.
- Path geometry: a flat path's bounding box is the padded rectangle up to the waterline; a wavy path has 33 surface samples, all within `amplitude` of the waterline, at least one within 1 percent of `waterline + amplitude` for phase 0, and x from 0 to W; the island lobe polygon mirrors for the lower lobe.
- `LiveMarkTests`: existing assertions read `fillHeight` instead of `levelMask.bounds.height`; new cases: the mask's bounds are the whole box at every height; after hold, Paused, Writing and Ready the mask path is the flat rectangle; no animation keys on the mask.
- Snapshots: no new entry. `make snapshots` must render `floating-bar-listening`, the onboarding listening entries, the live-mark family and the island entries flat, identical to their pre-change PNGs.
- Motion: the lead records a short screen recording of the bar, the plate and the island while speaking, pausing mid-word and going silent, in light and dark, and reviews it (task 5.2). No automated test judges the look.

## Risks

- **It looks like a gimmick.** A visible wave on a calm mark can read as decoration, against DESIGN.md's "Motion explains state and never decorates". Mitigation: amplitude exists only while the level changes, is small, and settles fast; the lead's recording review gates the merge, and D11 bounds let the lead turn it down without a new proposal.
- **Shape-layer mask cost at 120 Hz.** A path change re-rasterises the mask. The mask is at most 75 pt square and changes only while the voice moves; task 4.3 measures it, and if it exceeds the budget the fallback is to rebuild the path at most every other tick while keeping the link rate.
- **Conflicts with #71 and #43.** Both edit `HourglassMarkView.swift`. Implementation starts after both merge, on a fresh branch from `develop`.
- **Archive order.** The deltas modify requirements in `add-floating-bar`, `onboarding-live-mark` and `add-notch-island`, which are not archived yet. This change archives after them.
- **Island lower-lobe analogy.** D9's open question.
- **Website drift until the follow-up lands.** The site shows a flat edge for one change; the shared tokens keep the numbers in one place.
