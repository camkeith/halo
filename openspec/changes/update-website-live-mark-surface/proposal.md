## Why

In the app, the gold that fills the hourglass while you speak now has a liquid top edge (`update-live-mark-surface`). The website's bar and dictation demos draw the same mark with a straight edge, so the site shows a slightly older Halo than the one people install. The owner asked for the website's live mark to follow in the same change or the next one.

## What Changes

- The gold level in the bar, notch and dictation demos rises and falls under the app's liquid edge: it laps while the scripted level changes and is flat while the level holds.
- The shape and timing come from the `--live-surface-*` custom properties that `make design` already writes, so the app and the site share one set of numbers.
- Every still keeps a flat edge: without JavaScript, under Reduce Motion, before the first frame, paused, and in the state strip.

## Capabilities

### Modified Capabilities

- `website`: a new requirement, "The Listening level has the app's liquid edge".

## Out of scope

- Any change in the app, in the token values, or in the demos' scripts, copy and length.

## Impact

- Code: `website/src/islands/lib/meter.ts`, `Anywhere.tsx`, `Dictation.tsx`, the token reader in `lib/timeline.ts` and `website/tests/meter.test.mjs`, run by `make site-check`.
- Budget: the features page stays within 110 KB gzip of JavaScript. No new dependency, request or inline script.
- Deploy: lead only, with the next `make site-deploy`.
