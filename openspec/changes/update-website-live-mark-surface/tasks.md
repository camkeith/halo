## 1. Surface

- [x] 1.1 Read the `--live-surface-*` tokens in `motionTokens()`. Verify: `astro check` passes and no number is repeated in TypeScript.
  - The ribbon the maximum is quoted on is read as `--bar-mark` (18px), beside the `--live-surface-*`
    properties, so no number is written in TypeScript.
- [x] 1.2 Add the pure sampler (design.md D1, D2). Verify: a level that holds gives equal heights in every keyframe, a jump gives a wave within the maximum, and every polygon has the same number of points.
  - `surfacePoints` went into `islands/lib/meter.ts`, the module that owns the level, rather than
    `live.tsx`, which is the mark's markup.
  - Checked off the browser against the token values read from `tokens.css`: a held level gives equal
    heights in every keyframe; a jump laps, and the greatest amplitude is 0.031 of the box, inside the
    maximum of 0.069; every polygon has 19 points; a level that only drifts never laps; the painted
    edge (the keyframes interpolated) is flat 80 ms after the last change, inside the app's 300 ms.
  - Committed as `website/tests/meter.test.mjs` (`node --test`, run by `make site-check`), which reads
    the numbers from `tokens.css`: held level, jump and settle, still segment, and one shape with flat
    ends over a demo script. Each of six deliberate breaks in `meter.ts` failed at least one test.
  - A sample and the scripted point it meets can land on the same instant; the later state wins there,
    so the keyframe times always rise and Motion never sees a repeated time.

## 2. Demos

- [x] 2.1 Use it for the Listening tracks of `BarNotch.tsx` and `Dictation.tsx`; leave the CSS stills alone. Verify: the first and last keyframes are flat.
  - `BarNotch.tsx` is gone (redesign-website); its bar and notch are in `Anywhere.tsx`, which carries
    the Listening track now. Its drain, hold and Ready keyframes are stills, so they stay flat.
- [x] 2.2 Review the demos in light and dark, at phone width, with Reduce Motion and without JavaScript. Verify: screenshots at fixed times show the wave only while the level changes.
  - Measured on the built page (Chromium 158, `astro preview`), 1440 light and 390 dark: the dictation
    plate draws 218 keyframes, 194 of them lapping, and the in-any-app notch 40, 34 lapping (read with
    `getKeyframes()`). The greatest sampled frame spreads 10.9 percent of the mark, 1.97 px on the
    18 px bar mark and 2.57 px on the notch's 25 px mark; the greatest keyframe spreads 11.22 percent
    (10.21 on the notch), all inside the maximum of 13.9 percent. No lap survives 300 ms of a held level, and
    the end frame of each demo is the CSS `inset(...)` still. With Reduce Motion and without JavaScript
    every Listening level is `inset(38% 0% 0%)` or `inset(100% 0% 0%)`, a straight edge.
  - The in-any-app scene's third view, the floating bar, runs the same track: 95 of 241 sampled frames
    lap, greatest spread 11.2 percent (its track has 186 keyframes, 165 lapping). So the bar, the notch and the dictation plate all have the edge.

## 3. Gates

- [x] 3.1 Run `make site-check`, `make infra-check`, `make lint` and `make docs-check`. Verify: all pass, and the features page stays within 110 KB gzip of JavaScript.
  - All four pass. The features page is 99,352 B gzip of JavaScript of the 112,640 B budget, 754 B more
    than before the change (98,598 B at 52ee18610): the keyframes are built at run time, so only the sampler is in the bundle.
- [x] 3.2 Update CLAUDE.md's website line. Verify: `make docs-check`.
- [ ] 3.3 Deploy with `make site-deploy` (lead only).
