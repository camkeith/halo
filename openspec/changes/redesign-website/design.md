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

### D2. The order

Show it (the stage), state it (four facts), explain it (dictation), then the second reason to want Halo: the second brain (D21). After that, the small things people find out late (D22), names, and the doubts in turn: does my voice leave, how does it work, is it in my way, is it accurate, what does it cost, and everything else. The first version put the library near the end as four tiles; the owner asked for it to be a main part of the page. Only the dictation scene is sticky.

To make room the crash section, the strip of bar states, the benchmark table, six of fifteen questions and the closing band's lines went. The questions that went are answered in the sections themselves. The old height caps (8,100 and 11,500 px) fit six panels. Measured now: about 12,700 px at 1440 and 16,100 px at 390, so the caps are 13,500 and 16,500.

### D3. The nav belongs to the stage

On the features page the nav is Lydite in both schemes and links to five sections from 1024 px. Elsewhere it is unchanged.

### D4. The hourglass

The hero is Halo's own live mark at full size, not an abstract picture of sound. The first version was a twisted gold ribbon that scrolled sideways like a chart recorder; the owner found it odd, and it looked like nothing the app shows. The mark does what the app's bar does, large enough to see it work:

- **Listening.** The thick hourglass fills with gold from the bottom, as high as the voice is loud. The surface is liquid. Its level is a spring and its waves are three damped standing waves pushed by changes in the level, so speech laps, a steady sound lies flat, and the waves are never taller than `motion.live.surface` allows for the mark. Attack and release are the app's tokens.
- **Writing.** The fill holds for 150 ms, then the body is stone and one tapered gold streak traces the figure eight, over and under itself, along the centerlines in `halo-live.json`.
- **Ready.** The lower lobe is full and the glass turns half a turn while the gold's surface stays level, as a liquid would. The sentence and its hallmark land as it starts to turn. In the app the turn takes 240 ms at 18 pt; at 560 px that is a jolt, so here it takes 620 ms.
- It is drawn on a 2D canvas from the mark's own file (`islands/lib/hourglass.ts`, no library), so there is no shader and no second drawing of the logo to keep in step. No glow, no shimmer and no pulse.
- The mark is not point-symmetric, so it stays turned until the next hold and then fades upright in 160 ms. Cross-fading during the turn showed two marks at once.
- The frame loop is the one exception to "no `requestAnimationFrame`". `site-check` fails if any other file calls it. The loop ends when the surface is flat, off screen, or when the page is hidden.
- The server render, Reduce Motion and no JavaScript show the app's stills. Under Reduce Motion the key still works and changes stills.
- No stage shows a time from speech to text. The old hallmark said "0.38 s", a made-up figure that read as a speed claim; Halo publishes no such measurement yet. Writing lasts 1.3 s, long enough for the streak to finish its eight.
- Below 960 px the order is headline, mark, spoken and typed lines, key, then the action, so a phone shows the cause and the result together. The script waits until the mark and the typed line are both in view.
- A press under 450 ms, or a click from assistive technology, plays the whole sentence. Results are announced only when the visitor caused them.

### D5. Four facts

No account, works offline, encrypted, free for personal use. Each can be checked in the policy, the code or the license. No user counts, ratings, quotes or speed claims.

### D6. What leaves your Mac

A static table that repeats the Privacy Policy's list, plus the two ways out that are easy to forget: the app you dictate into, and text you copy. "Full list" is only honest if those are there. When the policy changes, this table changes in the same change; a build with update checks must update it too. It replaces the On this Mac demonstration, which previewed a model swap and an outbound tool that do not exist.

### D7. Where your voice goes

One line runs from speech to words to a cursor inside a frame labelled "This Mac". It is wiped on with a CSS view timeline (clip-path) where the browser supports it and motion is allowed, and stands complete everywhere else. This is the only scroll-linked motion. The voice is the mark's twisted, milled ribbon seen from the side, not a waveform, which DESIGN.md forbids. The timeline is set with longhands, because the CSS minifier folds a named timeline into the `animation` shorthand, where browsers drop the whole declaration. It needs no script, so the no-scroll-listener rule holds; `site-check` limits every keyframe to properties that never cause layout.

### D8. Names without a number

The section shows what was heard and what is written. Halo's term-recall results are in README.md but not in `docs/benchmarks/results.json`, the only source the site may quote, so no figure appears. The example was run through the app's own matching, with the Mac's spell checker as the app uses it: a saved Zoë, José and GitHub turn "Ask Zoe and Jose about the Git Hub release." into exactly what the page shows. Another spelling of the same sound, such as Caitlin for Kaitlyn, is left alone until it is corrected or given a "sounds like", and the page says so.

### D9. Crash-safe history

It is one line among the everyday features now (D22). It says "all but the last moment", because a crash loses about a second.

### D10. The app's own pictures

Two pictures come from the app's snapshot run, light and dark, with fixture content and no third-party name:

| Picture | Snapshot entry | Encoding |
|---|---|---|
| Library window, 2100 by 1120 | `library-rail-kinds` | lower edge cropped, `cwebp -near_lossless 40`, about 64 KB |
| Quick Ask panel, 1280 by 1054 | `quick-ask-after-first-send` | `cwebp -q 86 -sharp_yuv`, about 38 KB |

Refresh them with `make snapshots ONLY=<entry>` in an unlocked session. The library picture also says "Hold to dictate in any app", which is the app's own label; the page's copy does not repeat it. The Quick Ask picture is left out on a phone, where its text would be too small and the demonstration above it shows the same thing. The app has no snapshot entry for People or Graph, so those are drawn (D21).

### D11. Questions

Static `details` elements. "When can I get it?" shows only while the channel is `soon`. Answers use the policy and the license. No structured data: it would need an inline script and a new policy hash.

### D12. Price and license

Free for personal use, the two small-business limits as written in LICENSE, and source-available. No commercial price exists, so none is hinted at.

### D13. The closing band

The hero's words and the hero's button again, and nothing else.

### D14. Checks changed in `site-check`

None is weaker for a reader; each closes a gap a review found.

| Rule | Change | Why |
|---|---|---|
| Hallmark latency must match `data-latency-ms`, and be no faster than the published p50 | replaced by: no duration in a demonstration, or in text outside Benchmarks | the old rules let an invented figure stand if it matched its own attribute (D4) |
| Frame loop only in `hourglass.ts` | scroll and wheel listeners are now refused there too | the exception was for frames only |
| Repository links | `/releases` is refused unless the channel is `dmg` | that page holds test builds (D1) |
| Channel wording | "TestFlight", "App Store" and "Download Halo" are refused while `soon`, in labels and alternative text too | D1 |
| Store badge | the credit line is required, and CSS may not resize it | Apple's guidelines |
| Built CSS | keyframes, and named timelines in the shorthand, are checked after minifying | the source was valid while the build was not (D7) |

| Benchmarks on the features page | no table is required; the score after cleanup is refused there | one figure is easier to trust than a table, and the second score needs its explanation beside it (below) |
| Coming next | new: every switch in `next` must match the labels on the page | D20 |

`check_own_rules()` proves the new patterns on every run.

The score after cleanup is on How Halo is measured only. It is higher than the score before (8.23% against 6.33%), and on the features page that read as "cleanup makes it worse". The method page now says why: the references keep every repeat and false start, so each one Halo removes counts as an error, and the whole rise is deleted words. It also says what is not known: nobody has sorted the deleted words yet (`add-asr-benchmarks` C.1), and a fairer test is still to come (C.2).

### D15. Paper is light

Dark values and the `.lydite` scope apply to screens only, in the generated `tokens.css` and in `site.css`, so a printed page has dark text on light whatever the reader's setting. Before printing, every demonstration jumps to its end frame. Browsers drop backgrounds by default, and light text on no background cannot be read.

### D16. Share image

`website/public/og.png` is a 1200 by 630 capture of the hero: the mark, the headline and the lockup. It replaces the banner image.

### D17. Cleanup examples are real

The sentence about the pricing review and the counted agenda were run through S1-mini, the model Halo uses, and give exactly what the page shows. "Thursday no scratch that Friday" drops the start of the sentence, so the example uses "no wait", which works. Two counted items are not made a list, so the copy says three or more.

### D18. A voice in words

The hero shows what was said, word by word as it is said, and then what Halo types. The words cleanup removes are struck through when the key is released. That one line explains cleanup better than a paragraph does.

The sentences are ones anybody could say, with a filler and a change of mind, and each ran through the app's real cleanup (`CleanupPipeline` with S1-mini, the installed model) with the output the page shows:

| Said | Typed |
|---|---|
| um can you send Maya the deck on Thursday no wait Friday | Can you send Maya the deck on Friday? |
| um let's move the launch to Monday no wait Tuesday and uh tell the team | Let's move the launch to Tuesday and tell the team. |
| um I'll bring the cake no wait the drinks on Saturday | I'll bring the drinks on Saturday. |

Candidates that fell back to rules, and so kept their correction, were dropped ("milk no wait oat milk", "lunch to one no wait one thirty"). The earlier line about a signed copy read as a message to a stranger.

### D19. The key on the page

The owner wants to hold Fn and see it work. No browser on a Mac tells a page about Fn, so the page cannot do that. Read in the sources on 2026-12-18:

| Engine | Where | What it does |
|---|---|---|
| Chromium `28518395` | `content/app_shim_remote_cocoa/render_widget_host_view_cocoa.mm`, the flags-changed branch of `keyEvent:` | returns early for key code 63, with the comment "Ignore NSEventTypeFlagsChanged events from the NumLock and Fn keys as Safari does" |
| WebKit `9611764c` | `Source/WebKit/UIProcess/mac/WebViewImpl.mm`, `flagsChanged` | "Don't make an event from the num lock and function keys" |
| Firefox `2161b67e` | `widget/cocoa/TextInputHandler.mm`, `HandleFlagsChanged` | "Currently we don't support Fn key since other browsers don't dispatch events for it" |

Pointer events do not help either: Chromium and WebKit never set an Fn modifier on them, and Firefox sets one only on key events.

Right Option is one of Halo's own dictation keys, and all three engines report it as `AltRight`. So on a Mac, holding right Option anywhere on the page drives the hero while at least 60 percent of the mark is in view, and the key says "Hold right Option". The note under it says why it is not Fn. An `Fn` event is also accepted, so the page needs no change if a browser starts to send one. On a phone, or on a computer that is not a Mac, the button says "Press and hold". Without JavaScript it is a drawing that says "Hold Fn to talk", which is true of Halo.

The page never calls `preventDefault` for that key. A second key while it is held means a shortcut or a special character, so the demonstration stops and the browser does what it always does. It also ignores the key with Command, Control or Shift, and in a text field. The hold ends on key-up, when the window loses focus, when the page is hidden, when the mark leaves the view, when a pointer event shows that Option is no longer down, and after 20 seconds. The button takes a pointer, a finger, Space and Return.

If Halo is running and uses right Option, it hears the key too and starts a real dictation. That is correct.

### D20. What is ready, and how the page says so

Nothing can be downloaded yet, so the page describes what Halo 0.0.2 will contain. Every claim was sorted against README.md, the change folders and `LibrarySectionRegistry.shipping`:

| Works today | Built, switched off in standard builds | Planned |
|---|---|---|
| Dictation: hold, hands-free, toggle, pause; cleanup with Undo AI Edit | People and companies: names, aliases, workplaces with dates, timelines | Search by meaning |
| Dictionary, names on screen, learning from corrections, Teach Halo, snippets | Graph: Strata and Web, As of and During, Connections, playback | Meeting summaries, decisions and action items |
| History with replay, crash recovery, full-text search, open at login | Suggestions from Contacts | Telling speakers apart on a call |
| Notes: Markdown, links both ways, versions, import of a folder or vault, export | | An agent that edits and uses tools, with Undo |
| Meetings: no bot, two tracks, live captions, transcript, replay | | Meeting export, chapters, Command Mode |
| Ask and Quick Ask: numbered sources, dated questions, approved web search | | |

The second and third columns carry one label, "Coming next", where they are shown. `next` in `site.ts` has one switch per feature and `Soon.astro` draws the label, so shipping one is a one-word change that `site-check` enforces. The page uses one label for both columns because a visitor cannot use either yet. A transcript says only Me and Others today, so "who said what" by name is under "Who said it", labelled.

The page says "a folder of Markdown" and does not name the note apps it can import from, because the rule against naming other products also covers them.

### D21. The second brain, as one story

A list of features does not show why they belong together, so the section follows one launch down the app's own Timeline rail: a note on Friday, a call on Monday, the people behind it since September, a question on Tuesday. The marks are the rail's shapes (square note, ring meeting, filled circle, and a diamond for the question).

- **The details agree.** The call moves the launch to Tuesday, the note's newest version says Tuesday, the dictation in the hero asks for the deck on Friday, and the answer cites all three.
- **The map.** It follows the app's Strata layout: bands by month with the newest on top, shape for kind, neutral only, gold only on where a connection was read. It plays six dates, and the visitor can then drag the date or choose an item. Each person rises to the month they last came up in. Positions are a percentage across and a month down, so one drawing fits every width with no layout code. A moved connection waits until its ends arrive, so a line never points at nothing.
- **Ask.** The question, the evidence line, the numbered answer and the cards use the app's words and shapes, and each number opens the exact passage beside it.
- **What comes next** stands beside the Quick Ask picture: four lines, each labelled (D20).

### D22. Everyday features

Eight short lines for what the app does and the page used to hide: snippets, hands-free, Teach Halo, replay, search, crash recovery, languages and opening at login. Static, with no icons. Each is in README.md as available.

## Risks

- **The page must follow the app.** `next` in `site.ts`, the story, the table in D6 and the FAQ go stale when features ship. CLAUDE.md says to update them in the same change.
- **Drawing cost.** The mark is drawn on a 2D canvas at up to 2x pixel density, and only while it moves. Measured while it fills and writes: a median frame of 8.3 ms in Chromium and 8 ms in Firefox on a 120 Hz screen, and 17 ms in WebKit, which runs at 60 Hz.
- **Unarchived deltas.** `add-asr-benchmarks` and `add-license` also modify "One features page", "Honest content" or the footer. Archive them before this change.

## Open questions

- The owner chooses the first public channel and supplies its address.
- A custom domain.
