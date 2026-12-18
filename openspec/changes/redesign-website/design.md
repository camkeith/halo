## Context

The site is Astro with React islands, prerendered, with no third-party requests (add-website, add-asr-benchmarks). This change keeps that base, its budgets and its Content Security Policy, and replaces what the page says and shows. Facts were checked against README.md, `docs/legal/privacy.md`, `LICENSE` and `LibrarySectionRegistry.shipping` before any copy was written.

## Decisions

### D1. One release channel decides the action

`website/src/site.ts` has one typed `channel`. Its record gives the button label, address, availability line and support line, and `Download.astro` is the only component that draws the action (nav, hero, closing band, footer).

- `soon` links to the repository, because GitHub's Watch control is there. The releases page is not linked: it can hold test builds.
- `dmg` needs an address under this repository's releases, a version and a SHA-256, which the page shows. `testflight` needs a public join link. `appstore` needs the store address and Apple's badge at `website/public/badge/mac-app-store.svg`, shown unmodified in the hero and the closing band, 40 px or taller, with the trademark line in the footer.
- `site.ts` throws at build time when a live channel has no address, because `site-deploy` does not run `site-check`.
- `site-check` reads the switch and allows exactly one store address, the live channel's. It fails on a missing or malformed address, on an address for a channel that is not live, on another channel's wording, and on a button that goes anywhere else. Thirteen cases run on every check, so the rules cannot rot.

Before changing the channel: (1) that build is public and installs on a clean Mac, (2) for `testflight` and `appstore`, the sandboxed build has been shown to take a global shortcut and insert text into another app, and (3) `docs/legal/` covers that build.

### D2. The order follows the visitor's doubts

Show it (stage), state it (four facts), explain it (dictation), then answer in turn: does my voice leave, how does it work, will it get names right, what if it crashes, what else do I get, is it in my way, is it accurate, what does it cost, and everything else. Only the dictation scene is sticky. The old height caps (8,100 and 11,500 px) fit six panels; measured heights are about 12,500 px at 1440 and 15,400 px at 390, so the caps become 13,500 and 16,500.

### D3. The nav belongs to the stage

On the features page the nav is Lydite in both schemes and links to five sections from 1024 px. Elsewhere it is unchanged.

### D4. The ribbon

One twisted band in hand-written WebGL 2 (`islands/lib/ribbon.ts`, no library). It works like a chart recorder: the voice is written at the key and travels to the far edge, so gold and movement exist only where speech was captured while the key was held. That keeps the one gold rule literal. At rest it is dark stone and no frame runs.

- Colors are uniforms read from `tokens.css`; the shader holds no color value.
- The frame loop is the one exception to "no `requestAnimationFrame`", because a band that follows a visitor's own timing cannot be a baked keyframe track. `site-check` fails if any other file calls it. The loop ends when the last gold leaves, off screen, or when the page is hidden.
- The server render, Reduce Motion, no JavaScript and no WebGL 2 all show the thick mark instead, in the app's stills: ink-3 at rest, gold while listening, the lower lobe gold once typed. Under Reduce Motion the key still works and changes stills. A lost WebGL context shows the mark until it is restored.
- The voice is scripted. The page says so and says it never uses the microphone.
- No stage shows a time from speech to text. The old hallmark said "0.38 s", a made-up figure that read as a speed claim; Halo publishes no such measurement yet. Writing lasts 380 ms so that it can be seen.
- The band's half width plus its displacement never passes 98 percent of the canvas, so it is never clipped, and its lane starts below the headline's descenders.
- Below 960 px the order is copy, button, typed line, key, ribbon, so a phone shows the cause and the result together. The script waits until both are in view.
- Space and Return act only while the key has focus, so they never take over page scrolling. A press under 450 ms, or a click from assistive technology, plays the scripted hold. Results are announced only when the visitor caused them.
- Alternative: an SVG or Motion track. Rejected, it can only replay, not respond.

### D5. Four facts

No account, works offline, encrypted, free for personal use. Each can be checked in the policy, the code or the license. No user counts, ratings, quotes or speed claims.

### D6. What leaves your Mac

A static table that repeats the Privacy Policy's list, plus the two ways out that are easy to forget: the app you dictate into, and text you copy. "Full list" is only honest if those are there. When the policy changes, this table changes in the same change; a build with update checks must update it too. It replaces the On this Mac demonstration, which previewed a model swap and an outbound tool that do not exist.

### D7. Where your voice goes

One line runs from speech to words to a cursor inside a frame labelled "This Mac". It is wiped on with a CSS view timeline (clip-path) where the browser supports it and motion is allowed, and stands complete everywhere else. This is the only scroll-linked motion. The voice is the mark's twisted, milled ribbon seen from the side, not a waveform, which DESIGN.md forbids. The timeline is set with longhands, because the CSS minifier folds a named timeline into the `animation` shorthand, where browsers drop the whole declaration. It needs no script, so the no-scroll-listener rule holds; `site-check` limits every keyframe to properties that never cause layout.

### D8. Names without a number

The section shows what was heard and what is written. Halo's term-recall results are in README.md but not in `docs/benchmarks/results.json`, the only source the site may quote, so no figure appears. Both examples were run through the app's own matching: a saved Joaquín, Siobhan and pgvector correct exactly what the page shows. A word that sounds alike but is spelled far off, such as Shivon, needs a correction or an alias first, and the page says so.

### D9. Crash-safe history

The loss windows are stated plainly: about a second if Halo quits, about ten if the Mac loses power. The two wordings switch with a radio pair and `:has()`, with no script.

### D10. The library, and what is planned

Meetings, Notes and Ask ship, so they are described as features, not previews. The islands show what the build does: two tracks, captions, a transcript and replay; links, backlinks and versions; numbered citations that open a passage. Summaries, speaker separation, meeting export, People and the graph are listed under "Planned, not here yet". The three islands play once and rest; three loops side by side would be noise.

The cells have no card border; only the demonstrations have a plate, so the section is not a grid of boxes in boxes. Ask and Planned take a full row each.

Above them stands the real library window. Both pictures come from the app's snapshot run (`library-rail-kinds`, light and dark, key window) and are encoded as WebP, 2100 by 1120, about 64 KB each. That entry uses fixture content with no third-party name. To refresh one: `make snapshots ONLY=library-rail-kinds` in an unlocked session, crop the lower edge, and `cwebp -near_lossless 40`. It also says "Hold to dictate in any app", which is the app's own label; the page's copy does not repeat it.

### D11. Questions

Static `details` elements. "When can I get it?" shows only while the channel is `soon`. Answers use the policy, the license and measured figures with `data-measured`. No structured data: it would need an inline script and a new policy hash.

### D12. Price and license

Free for personal use, the two small-business limits as written in LICENSE, and source-available. No commercial price exists, so none is hinted at.

### D13. The closing band

The hero's button again, over the ribbon's lines at rest. Neutral, because nothing is listening.

### D14. Checks changed in `site-check`

None is weaker for a reader; each closes a gap a review found.

| Rule | Change | Why |
|---|---|---|
| Hallmark latency must match `data-latency-ms`, and be no faster than the published p50 | replaced by: no duration in a demonstration, or in text outside Benchmarks | the old rules let an invented figure stand if it matched its own attribute (D4) |
| Frame loop only in `ribbon.ts` | scroll and wheel listeners are now refused there too | the exception was for frames only |
| Repository links | `/releases` is refused unless the channel is `dmg` | that page holds test builds (D1) |
| Channel wording | "TestFlight", "App Store" and "Download Halo" are refused while `soon`, in labels and alternative text too | D1 |
| Store badge | the credit line is required, and CSS may not resize it | Apple's guidelines |
| Built CSS | keyframes, and named timelines in the shorthand, are checked after minifying | the source was valid while the build was not (D7) |

`check_own_rules()` proves the new patterns on every run.

### D15. Paper is light

Dark values and the `.lydite` scope apply to screens only, in the generated `tokens.css` and in `site.css`, so a printed page has dark text on light whatever the reader's setting. Before printing, every demonstration jumps to its end frame. Browsers drop backgrounds by default, and light text on no background cannot be read.

### D16. Share image

`website/public/og.png` is a 1200 by 630 capture of the hero while held, with the nav links, copy column and deck hidden. It replaces the banner image.

### D17. Cleanup examples are real

The sentence about the pricing review and the counted agenda were run through S1-mini, the model Halo uses, and give exactly what the page shows. "Thursday no scratch that Friday" drops the start of the sentence, so the example uses "no wait", which works. Two counted items are not made a list, so the copy says three or more.

## Risks

- **The page must follow the app.** The Planned list, the table in D6 and the FAQ go stale when features ship. CLAUDE.md says to update them in the same change.
- **GPU cost.** The band is one draw call of about 8,600 triangles at up to 2x pixel density, and only while it moves.
- **Unarchived deltas.** `add-asr-benchmarks` and `add-license` also modify "One features page", "Honest content" or the footer. Archive them before this change.

## Open questions

- The owner chooses the first public channel and supplies its address.
- A custom domain.
