## Why

The owner wants to advertise Halo with the website: it should feel modern and technical, and it should give people a reason to install the app. The current page reads like a tour of six equal panels. It opens with a small demo beside the copy, its button says "View on GitHub", it has no answers to the questions people ask before installing a dictation app, and it previews things the app does not do (meeting summaries, a graph, note edits by Ask) while leaving out things it does (crash recovery, names, what leaves the Mac).

## What Changes

- **A stage instead of a panel.** The hero is a full-width dark band with Halo's live mark at full size, driven by the visitor: hold right Option anywhere on the page, or the button. It fills with gold while the key is held; release types a clean sentence and stamps its hallmark.
- **A page that answers objections in order:** four facts, how dictation works, the second brain, everyday features, names, what leaves your Mac, where your voice goes, the bar and notch, the measurements, the price, the questions, and the same button again.
- **One release switch.** `channel` in `website/src/site.ts` (`soon`, `dmg`, `testflight`, `appstore`) decides every button, support line and description. It ships as `soon` with "Follow the release on GitHub".
- **Copy that matches the build.** Meetings end in a transcript and Ask changes nothing. What a standard build does not have yet carries "Coming next" where it is shown, from one switch per feature.
- **A second brain story.** A note, a call, the people and the map behind it, and a question that cites all of them, with the same people and project throughout.

Rules changed on purpose, each with its reason in design.md:

| Rule | Was | Now | Decision |
|---|---|---|---|
| The action | "View on GitHub", always | decided by the release channel | D1 |
| Link destinations | the repository only | plus one exact TestFlight or App Store address, only while that channel is live | D1 |
| Store badge | never | only in the `appstore` channel, 40 px or taller, with Apple's credit line | D1 |
| `requestAnimationFrame` | never | only in `islands/lib/hourglass.ts`, stopped at rest, off screen, hidden and under Reduce Motion | D4 |
| Scroll-linked motion | none | CSS only, limited to transform, opacity, clip-path and stroke-dashoffset | D7 |
| FAQ and price | not allowed | a static FAQ and a plain price section | D11, D12 |
| Page height | 8,100 and 11,500 px | 13,500 and 16,500 px | D2 |
| Example latency in hallmarks | "0.38 s", tied to the demo's timing | no duration outside Benchmarks | D4, D14 |
| Product pictures | none, drawings only | pictures of the app's own windows | D10 |
| Previews | Meetings, Notes and Ask framed as previews | shipped features described as they are, the others labelled "Coming next" | D20 |
| Benchmarks on the features page | a table, and the score after cleanup | one figure; both scores and the reason on How Halo is measured | D14 |

## Capabilities

### Modified Capabilities

- `website`: the page's structure, action, hero, demonstrations, motion and honesty rules.

## Out of scope

- Publishing a build, changing the channel, any change to `docs/legal/`, a custom domain, and `make site-deploy` (lead only).
- The App Store badge artwork, which is added with the `appstore` channel.

## Impact

- Code: `website/src/`, `website/public/og.png`, `Scripts/site-check.py`, `Scripts/gen-design.py` (dark values for screens only, D15). No new dependency, request, cookie or inline script; the Content Security Policy is unchanged.
- Docs: README.md, CLAUDE.md and DESIGN.md's website notes.
- `update-website-live-mark-surface` (not started) touches `live.tsx`, `BarNotch.tsx` and `Dictation.tsx`, which this change keeps, so it still applies.
