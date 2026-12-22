## Context

The demos animate `.lv-level` with one Web Animations track of `clip-path: inset(...)` per demo, created once from a scripted list of levels (`add-website` D10, D31, D42). There is no frame loop, and the motions may use only transform, opacity, stroke-dashoffset and clip-path. The app's surface is a frame-by-frame filter (`LiquidSurface`, `update-live-mark-surface` D1 to D4).

## Decisions

### D1. Sample the surface into keyframes once

A pure function turns a demo's scripted level track into `clip-path: polygon(...)` keyframes: it evaluates the scripted level at 60 steps per second, runs the app's surface rule over it (rate over `--live-surface-rate-window`, dead and full rates, attack and decay, flat ratio, drift), and emits one polygon per step while the edge is a wave and one per scripted point while it is flat. The browser then plays an ordinary track, so "no frame loop" and the allowed property list still hold.

The alternative, a `requestAnimationFrame` filter, would add the first frame loop to the site for one edge. An SVG or CSS wave on its own loop is ruled out: the surface never moves on a steady level.

### D2. One polygon shape

Every keyframe uses the same number of points (17 across the top and the two bottom corners), because `polygon()` only interpolates between equal point counts. The flat edge is the same polygon with equal heights. 17 points over 1.5 cycles keep a segment within 5 percent of the amplitude of the sine, under a tenth of a pixel at the demos' mark sizes.

### D3. Stills do not change

The CSS stills keep `inset(...)`: they are flat, and they are what shows without JavaScript and under Reduce Motion. The track's first and last keyframes are flat, so hydration does not jump. A still segment inside a track (the release drain, Ready) carries no curve of its own, so it keeps the timeline's ease-out.

### D4. Numbers from the tokens

`motionTokens()` reads the `--live-surface-*` properties with the durations it reads today. Nothing is copied into TypeScript.

## Risks

- **Keyframe count.** The 2.94 s dictation track has 218 keyframes of 19 points: one for each 60 Hz sample that laps, plus the scripted points. If the features page's main-thread time grows measurably, sample at 30 steps per second; the interpolation hides the difference at these sizes.
- **Minified units.** The CSS minifier rewrites `30ms` as `.03s`; the existing unit-aware reader handles it.
