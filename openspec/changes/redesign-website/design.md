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

Hero, In any app, Privacy, the app's window, the calendar, the second brain, dictation step by step, names, the measurement, everyday features, price, questions, closing band.

The owner asked for the notch and Quick Ask right after the hero, privacy in the upper half, and the app and the second brain next. The page now goes from what a visitor can do at once, to why it is safe, to what it adds up to. Dictation step by step moved down, because the hero and the scene already show it. The calendar stands beside the window it belongs to and before the question that uses it. The four facts, the What leaves your Mac table and the drawn path of a voice became the Privacy section, so each fact is said once.

Measured with every demonstration finished: 9,743 px at 1440 and 13,665 px at 390, so the caps went down to 10,500 and 14,500.

### D3. The nav belongs to the stage

On the features page the nav is Lydite in both schemes and names five sections in page order: In any app, Privacy, The app, Second brain, Questions. Under 1024 px they are in a menu, which is a `details` element. It needs the page's script to close after a choice, so it is not offered without one. Under 360 px the release button leaves the nav, because the hero has the same one. How Halo is measured is linked from the measurement and the footer.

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

### D5. The four facts (replaced)

They are in the Privacy section now (D24).

### D6. What leaves your Mac

The list in the Privacy section follows the Privacy Policy, plus the two ways out that are easy to forget: the app you dictate into, and text you copy. When the policy changes, it changes in the same change; a build with update checks must add them.

### D7. Where your voice goes (removed)

The drawn line said what the Wi-Fi switch now lets a visitor try. With it went the page's only scroll-linked motion.

### D8. Names without a number

The section shows what was heard and what is written. Halo's term-recall results are in README.md but not in `docs/benchmarks/results.json`, the only source the site may quote, so no figure appears. The example leads with work terms, at the owner's wish, and was run through the app's own matching with the Mac's spell checker: with kubectl ("sounds like" cube cuttle), GitHub and Jon ("sounds like" John) saved, "Ask John to run cube cuttle before the Git Hub release." gives exactly what the page shows. From the spelling alone only Git Hub is fixed; kubectl and Jon need one correction or a "sounds like", and the copy says so.

### D9. Crash-safe history

It is one line among the everyday features now (D22). It says "all but the last moment", because a crash loses about a second.

### D10. No pictures of the app

The pictures of the library window and Quick Ask are gone. They showed people this page does not use, could not be operated, and had to be rendered again for every change. The window and the scene are drawn from the app's layout instead (D23, D25).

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
| Frame loop only in `hourglass.ts` | also in `lib/page.ts`; naming the scroll or wheel event is refused everywhere else | links within the page (D27) |
| Repository links | `/releases` is refused unless the channel is `dmg` | that page holds test builds (D1) |
| Channel wording | "TestFlight", "App Store" and "Download Halo" are refused while `soon`, in labels and alternative text too | D1 |
| Store badge | the credit line is required, and CSS may not resize it | Apple's guidelines |
| Built CSS | keyframes, and named timelines in the shorthand, are checked after minifying | the source was valid while the build was not (D7) |

| Benchmarks on the features page | the table is in the sheet, with the same semantics rules; the score after cleanup is refused there | one figure is easier to trust than a table, and the second score needs its explanation beside it (below) |
| Promises | new: absolute privacy wording is refused, "any app" needs its limits, and the figure's limits must be outside the sheet | D23, D24, D26 |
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
| um can you send Jon the deck on Thursday no wait Friday | Can you send Jon the deck on Friday? |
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

Right Option is one of Halo's own dictation keys, and all three engines report it as `AltRight`. So on a Mac, holding right Option anywhere on the page drives the hero while at least 60 percent of the mark is in view, and the key says "Hold right Option". The dictation section says why it is not Fn (D28). An `Fn` event is also accepted, so the page needs no change if a browser starts to send one. On a phone, or on a computer that is not a Mac, the button says "Press and hold". Without JavaScript it is a drawing that says "Hold Fn to talk", which is true of Halo.

The page never calls `preventDefault` for that key. A second key while it is held means a shortcut or a special character, so the demonstration stops and the browser does what it always does. It also ignores the key with Command, Control or Shift, and in a text field. The hold ends on key-up, when the window loses focus, when the page is hidden, when the mark leaves the view, when a pointer event shows that Option is no longer down, and after 20 seconds. The button takes a pointer, a finger, Space and Return.

If Halo is running and uses right Option, it hears the key too and starts a real dictation. That is correct.

### D20. What is ready, and how the page says so

Nothing can be downloaded yet, so the page describes what Halo 0.0.2 will contain. Every claim was sorted against README.md, the change folders and `LibrarySectionRegistry.shipping`:

| Works today | Coming next |
|---|---|
| Dictation: hold, hands-free, toggle, pause; cleanup with Undo AI Edit | An agent that edits and uses tools, with Undo |
| Dictionary, names on screen, learning from corrections, Teach Halo, snippets | |
| History with replay, crash recovery, full-text search, open at login | |
| Notes: Markdown, links both ways, versions, import of a folder or vault, export | |
| Meetings: no bot, two tracks, live captions, transcript, replay | |
| Ask and Quick Ask: numbered sources, dated questions, approved web search | |
| People and companies, the Graph, the Inbox for names, suggestions from Contacts | |
| Search by meaning, with an optional download | |
| Meeting summaries, decisions, suggested action items and export of one meeting | |
| Telling the speakers of a call apart, with names you type (since 0.1.0) | |
| Changing text by voice in a note or another app, a style for each kind of writing, a language for each app, and a meeting at the notch (since 0.1.0) | |
| Marking a moment in a meeting (since 0.1.0) | |
| Chapters in a meeting, the live captions card and, off until turned on, short titles for dictations (since 0.1.0; the page does not mention them yet) | |

The second column carries one label, "Coming next", where it is shown. `next` in `site.ts` has one switch per feature and `Soon.astro` draws the label, so shipping one is a one-word change that `site-check` enforces. "Who said it" lost its label with 0.1.0: Halo numbers the voices and you type the names, so the text says that.

The page says "a folder of Markdown" and does not name the note apps it can import from, because the rule against naming other products also covers them.

### D21. The second brain, as one story

One launch runs through the whole page: the hero asks for the deck on Friday, the call moves the launch to Tuesday, the note says ten percent on the first day, the calendar shows the week, and Ask answers "What did we decide about the launch?" from all three. The people are Cameron and Jon, first names only, at the owner's wish.

- **Heading.** "Ask what you decided last week." says what a person can do. "Remembers" is in the headline already. Dictations are deleted after 30 days unless the person chooses otherwise, so no line says forever.
- **The map.** It follows the app's Strata layout: bands by month with the newest on top, shape for kind, neutral only, gold only on where a connection was read. It plays six dates, and the visitor can then drag the date or choose an item. Each person rises to the month they last came up in. Positions are a percentage across and a month down, so one drawing fits every width with no layout code.
- **Ask.** The question, the evidence line, the numbered answer and the cards use the app's words and shapes, and each number opens the exact passage beside it.
- **What comes next** stands under the map: search by meaning and meeting summaries, which work, and two lines that are labelled (D20).

### D22. Everyday features

Eight short lines for what the app does and the page used to hide: snippets, hands-free, Teach Halo, replay, search, crash recovery, languages and opening at login. Static, with no icons. Each is in README.md as available.

### D23. In any app

The notch, Quick Ask and the floating bar answer one question: where is Halo while I work? So they share one desktop the visitor switches between, not three demonstrations. The sizes are the app's (`NotchLayout`): a 187 by 32 pt housing, 299 pt wings, a 320 by 172 pt dial, 264 pt with the shelf. The notch is one shape that a `clip-path` opens and closes. The dial has the app's controls in the app's order and its keys: Left and Right along the row, Down into the shelf, Escape to close.

What the app does not do is not shown: the shelf has Copy and no Paste, the shelf is called optional because it is off until chosen, and a line says to press Control-Shift-Command-H before sharing a screen, because nothing hides by itself. The floating bar's Mac has no notch. Icons are drawn for the page; none is an Apple symbol.

"In any app" is the owner's phrase and README's. The earlier spec refused it as an overclaim. It now stands only beside its two limits, no text field and password fields, and `site-check` fails without them.

### D24. Privacy

The owner wants privacy to be prominent without badges or absolutes. The hero says "Your voice never leaves your Mac.", which the policy supports: audio never leaves through Halo. The section's switch is a checkbox and CSS. It changes words, not only colors, and says that it is an example. The lists name the only three kinds of request Halo makes. `site-check` refuses absolute promises such as "nothing leaves your Mac", "100% private" and "forever".

### D25. The app's window and the calendar

Radio buttons and `:has(:checked)`, so the arrow keys, a screen reader and a browser without JavaScript all work, and no island loads. Each view is drawn from the app's own window, with only what a standard build ships; Meetings shows Me and Others, with the app's Summary and Transcript tabs. The page says with the summary that Halo misses many decisions and can miss or misread a task, and that a task is listed only once a person adds it. People, Graph, Action items and Inbox follow Dictations, as in the app; the graph there is the app's Web layout with the map's people and dates, and the map further down is the one to try.

The owner asked for a day with meetings, notes and dictations in it. The app's calendar shows the Mac's calendar events and dictations only (`CalendarHaloItems.swift`); recorded meetings and notes are in Home's timeline. The page follows the app and says where the others are.

### D26. The measurement and its sheet

The page states one figure in plain words with its limits. The table behind it opens in a sheet over the page: a `dialog`, centered, or the whole screen on a phone. The button is a link to How Halo is measured, which is what it does without JavaScript. The sheet has no address of its own, because the full page has one. The score after cleanup stays on that page, and the sheet says why it is separate. No speed is stated: `results.json` marks the timing as deferred.

### D27. Opening, closing and going somewhere

Three timings from `tokens.json`, one curve: 140 ms for hover and press, 220 ms for a change of view, 280 ms for a part that opens or closes.

- **Questions.** The answer's row grows from `0fr` to `1fr` while it fades in. `interpolate-size` is not needed, so Firefox and WebKit animate too. WebKit 26.5 hides the content the moment a `details` closes, and transitions on `::details-content` did not run reliably there, so an element inside it carries the transition and the page script closes the `details` after it. Without JavaScript, only WebKit closes at once. Find in page and a link to a question still open it.
- **Links within the page.** `scroll-behavior: smooth` was measured first. Chromium took 0.3 s for a short way and 1.5 s for a long one, stopped early once, and missed the heading twice when a demonstration loaded on the way. WebKit crossed 12,000 px in 0.2 s, which reads as a jump. So the page script moves the page itself in 0.4 to 0.6 s, aims at where the target is in every frame, and holds it there for 1.5 s while the page settles. A wheel, a finger, a press or a key ends it. CSS still does it when the script does not run.
- **What was removed.** Dictation's sticky scene changed its height after loading, so links below it landed wrong. It plays as one chain now.

Rules changed for D27, each still enforced: `requestAnimationFrame` is allowed in one more file, and the name of the wheel event in that file only, once, for a passive listener.

### D28. One main action on the stage

Graphite on Lydite is mid grey on near black, and the main button looked switched off. On every dark surface it is now ink with ground-colored text, the strongest neutral contrast the tokens have; hover and press lay 16 and 32 percent of the ground over it. On a light surface it stays graphite. One filled button is in view at a time: the bar's is an outline until the hero's has left the screen and again beside the closing band's, and the footer's is always an outline. An `IntersectionObserver` in `lib/page.ts` decides, so there is no scroll listener. Gold stays for listening and provenance.

Under the button stands one line: when, and which Macs. The GitHub Watch steps are of use only after the press, so they open under the button that was pressed, in 280 ms, and are there when the visitor comes back from the new tab. The first question holds them for good, and without JavaScript they always show. In the live channels the line under the button stays visible, because a download's size matters before the press. "See it work" went: the next section starts just below.

The hint under the key has two sentences. Why the page uses right Option and not Fn is said in "Hold Fn. Speak. Let go.", where Fn is introduced.

### D29. Accuracy first, with its arithmetic

"6.33% of words wrong." was honest and read as a complaint. The headline is "93.7% word accuracy.", and the line below it says what that is: 100 minus the word error rate of 6.33%, on how many recordings, before cleanup. The table in the sheet keeps the error rates under that name. Neither figure is typed in: `accuracy()` in `lib/benchmarks.ts` works the headline out of `results.json`, `site-check` works it out again, and a percentage anywhere else on the page without `data-measured` fails.

### D30. A scene starts with something to read

People who scroll fast met a dark box. Each demonstration now starts from a frame that already says something, and is complete in about a second: Ask with the question, the first claim and its source; the map on October 19, with six items and Jon's connections; the desktop with the sentence written and the dial open; dictation with the sentence said and the key about to go up. Replay plays the whole of it. `first` in `useDemo` names the step a scene starts from. The server's frame is unchanged.

Arming used `flushSync` inside an effect, which React reports as an error. It runs in a microtask now: after the effect, before the next paint.

### D31. What learning reads

"It never learns by watching you type" left out that, with Learn from my corrections on, Halo reads the same text box once at the next dictation there. The section says both, and that it can be turned off. It also names Teach Halo Your Words, whose recordings are not kept.

## Risks

- **The page must follow the app.** The model in the Ask scene is `askModel` in `site.ts`. `next` in `site.ts`, the story, the lists in D24 and the FAQ go stale when features ship. CLAUDE.md says to update them in the same change.
- **Drawing cost.** The mark is drawn on a 2D canvas at up to 2x pixel density, and only while it moves. Measured while it fills and writes: a median frame of 8.3 ms in Chromium and 8 ms in Firefox on a 120 Hz screen, and 17 ms in WebKit, which runs at 60 Hz.
- **Unarchived deltas.** `add-asr-benchmarks` and `add-license` also modify "One features page", "Honest content" or the footer. Archive them before this change.

## Open questions

- The owner chooses the first public channel and supplies its address.
- A custom domain.
