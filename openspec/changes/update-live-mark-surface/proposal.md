## Why

While you speak, the Listening fill rises and falls under a straight horizontal edge. The owner asked (2026-12-13) for that edge to read as liquid: the mark already "moves like liquid" in height, but its top is a ruler line. The lead decided the look (common rules, "LIVE MARK WATER SURFACE"): the fill's top edge becomes a liquid surface whose wave height follows the change in smoothed loudness, so speech makes it lap and silence settles it flat within about 300 ms, with no idle motion.

**The magic moment:** you start talking and the gold in the hourglass laps like something poured, then goes still the moment you do.

## What Changes

- The Listening fill's top edge becomes a soft wave of one to two crests that drift slowly sideways. Its height follows how fast the smoothed level is changing, not the level itself, and settles to a flat edge within 300 ms of the voice stopping. A steady level and room noise never move the edge.
- The wave's largest height is 1.25 pt on the bar's 18 pt ribbon and scales with the ribbon (5.2 pt on the onboarding plate's 75 pt ribbon). The ribbon clips the fill as today, so the wave narrows through the waist.
- Same crisp edge, same matte two-stop gold, same ghost. No foam, highlight line, glow, shimmer or extra gradient.
- `HourglassMarkView`'s rectangular `levelMask` becomes a shaped mask whose path is rebuilt in the existing display-link tick. No new timer; the link still stops when the mark is hidden, off a display or out of Listening.
- Every still is flat: Reduce Motion, the 150 ms release hold, Writing, Ready, Paused, snapshots and the first frame of a session.
- The notch gets the same surface with no code of its own: since notch v2 its leading wing draws the floating bar's `HourglassMarkView`. Before it pauses its link in silence it draws one flat frame.
- The surface constants become Touchstone motion tokens (`motion.live.surface` in `Design/System/tokens.json`), so the website's live-mark demo can match them.
- DESIGN.md's Listening bullet, its Motion "Live" and Reduce Motion lines and its decision log describe the surface.

## Capabilities

### Modified Capabilities

- `floating-bar`: "Listening fills from the bottom" gains the liquid surface, its settling, its size and its flat stills.
- `onboarding-live-mark`: "Any ribbon height with the same motion" scales the surface with the ribbon; "Reduce Motion at the plate's size" keeps the edge flat.
- `notch-presentation`: "The live mark in the leading wing" names the surface on the Listening fill.
- `notch-island`: "Meter timing and silence" gains the settling time and the flat frame before the meter stops redrawing.

## Out of scope

- The website's live-mark demo. Parity is the named follow-up change `update-website-live-mark-surface` (design.md D10), proposed with this one. The website requirement ("a gold level rising from the bottom while Listening") stays true and is not modified here.
- Any change to the loudness mapping (-60 dBFS empty, 0 dBFS full), the capture's 15 ms attack and 120 ms release, the Writing streak, Ready's turn or Paused.

## Impact

- Code: `Packages/HaloUI/Sources/HaloUI/FloatingBar/HourglassMarkView.swift`, the new pure `LiquidSurface.swift` beside it, `Design/System/tokens.json`, `Scripts/gen-design.py` and the files `make design` generates. Nothing in `App/`.
- Tests: the new `LiquidSurfaceTests` and `LiquidSurfaceMarkTests` in `HaloUITests`; `LiveMarkTests` and `FloatingBarTests` read the waterline from a property instead of the mask's bounds.
- Snapshots: every existing entry still renders a flat still; no new entry.
- Energy: one path per frame while the edge is a wave, nothing while it is flat (design.md D8).
- Docs: DESIGN.md, CLAUDE.md, README.md, `Packages/HaloUI/CLAUDE.md` and `Design/Brand/README.md`.
