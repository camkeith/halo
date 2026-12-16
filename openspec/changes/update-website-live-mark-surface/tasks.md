## 1. Surface

- [ ] 1.1 Read the `--live-surface-*` tokens in `motionTokens()`. Verify: `astro check` passes and no number is repeated in TypeScript.
- [ ] 1.2 Add the pure sampler (design.md D1, D2). Verify: a level that holds gives equal heights in every keyframe, a jump gives a wave within the maximum, and every polygon has the same number of points.

## 2. Demos

- [ ] 2.1 Use it for the Listening tracks of `BarNotch.tsx` and `Dictation.tsx`; leave the CSS stills alone. Verify: the first and last keyframes are flat.
- [ ] 2.2 Review the demos in light and dark, at phone width, with Reduce Motion and without JavaScript. Verify: screenshots at fixed times show the wave only while the level changes.

## 3. Gates

- [ ] 3.1 Run `make site-check`, `make infra-check`, `make lint` and `make docs-check`. Verify: all pass, and the features page stays within 110 KB gzip of JavaScript.
- [ ] 3.2 Update CLAUDE.md's website line. Verify: `make docs-check`.
- [ ] 3.3 Deploy with `make site-deploy` (lead only).
