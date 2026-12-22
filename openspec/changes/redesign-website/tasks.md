## 1. Release channel

- [x] 1.1 Add the typed channel to `site.ts` and `Download.astro`, used by the nav, hero, closing band and footer. Verify: `site-check` finds at least four release buttons on the features page, all with the channel's address.
- [x] 1.2 Teach `site-check.py` the channel rules with self-test cases. Verify: temporarily set each channel with and without its address; only complete, correct settings pass, and a live channel without an address stops the build.

## 2. Page

- [x] 2.1 Hero stage with the ribbon, the key, the typed line and the fallbacks (D4). Verify: in a browser, hold, tap, Space and blur work; no frame is requested at rest or off screen; Reduce Motion, no JavaScript and no WebGL 2 show the mark and the typed line.
- [x] 2.2 Static sections: facts, what leaves, pipeline, names, history, price, questions, closing band. Verify: all read fully without JavaScript, and the wording switch and the questions work without it.
- [x] 2.3 Meetings, Notes and Ask islands that show only shipped behavior, and the Planned list. Verify: compare with README.md and `LibrarySectionRegistry.shipping`.
- [x] 2.4 Bar stage at the section's width, and the benchmark figure and bars beside the table. Verify: every figure carries `data-measured`.
- [x] 2.5 Remove the Second brain and On this Mac islands and the code and styles only they used. Verify: `astro check` and a search for unused classes and exports.
- [x] 2.6 New share image. Verify: 1200 by 630.

## 3. Review and gates

- [x] 3.1 Full-page review at 390, 1024 and 1440 px in light and dark, and layout at 360, 768 and 2560 px. Verify: no horizontal scroll, no text under 11 px, heights within the caps.
- [x] 3.2 Update README.md, CLAUDE.md and DESIGN.md.
- [x] 3.3 Run `make site-check`, `make infra-check`, `make docs-check` and the design checks of `make lint`.

- [x] 3.4 Fix what the design, truth and engineering reviews found (D4, D7, D8, D10, D14 to D17). Verify: hold the key, scroll away, let go and return; toggle Reduce Motion; lose and restore the WebGL context; print from a dark screen; load at 375 by 553; play the hero in Chromium, WebKit and Firefox.

## 5. The owner's review, 2026-12-18

- [x] 5.1 Replace the ribbon with the live mark at full size (D4). Verify: frame by frame in Chromium, WebKit and Firefox; no frame is requested at rest.
- [x] 5.2 Right Option drives the hero from anywhere on the page, and the label is true for each device (D19). Verify with browser-level events: hold, release, another key, loss of focus, lost key-up, Space, Return, a pointer, a tap, and out of view, in all three engines.
- [x] 5.3 Sentences anyone would say, checked against the real cleanup and name matching (D8, D18).
- [x] 5.4 The second brain as one story, with the map and Ask (D21). Verify: play each demonstration frame by frame; drive the map with a pointer, a finger and the arrow keys; compare every sentence the chapters share.
- [x] 5.5 One switch and one label for each feature a standard build does not have (D20). Verify: remove a label from the built page, then mislabel one; `site-check` fails both times.
- [x] 5.6 Everyday features, and cuts to the crash section, the bar strip, the benchmark block, the questions and the closing band (D2, D22). Verify: heights within the caps at 390 and 1440.
- [x] 5.7 The score after cleanup only on How Halo is measured, with its reason (D14). Verify: `site-check` refuses it on the features page.
- [x] 5.8 Chromium and WebKit at 390, 768, 1024, 1440 and 2560 px, light and dark, with Reduce Motion, without JavaScript and on paper. Verify: no horizontal scroll, no error, no request to another site.

## 6. The owner's second review, 2026-12-18

- [x] 6.1 New headline, subtitle, menu, title, description and share image; the hero ends with the sentence in the library (D2, D3). Verify: two lines from 320 to 2560 px.
- [x] 6.2 Cameron and Jon only; names led by work terms, run through the app's matching and cleanup (D8, D18).
- [x] 6.3 In any app: one scene for the notch, Quick Ask and the bar (D23). Verify: keys, copy, shelf, Escape and turning around partway in Chromium and WebKit.
- [x] 6.4 Privacy section with the Wi-Fi switch, compared line by line with the policy (D24).
- [x] 6.5 The app's window and the calendar, without JavaScript (D25).
- [x] 6.6 The measurement sheet (D26). Verify: focus, Escape, outside press, wheel behind it, Reduce Motion and no JavaScript in three engines.
- [x] 6.7 Smooth questions, menu, hover and press, and links within the page (D27). Verify: every link at 390 and 1440 px in three engines, with and without Reduce Motion; frame times with the CPU slowed four times.
- [x] 6.8 `site-check` rules for promises, limits, the sheet and the page script.
- [x] 6.9 One main action on the stage, one line under it, the Watch steps after the press, and a shorter hint (D28). Verify: press it in three engines, with Reduce Motion and without JavaScript.

## 7. Before the merge, 2026-12-18

- [x] 7.1 Light main button on dark surfaces, one filled button in view (D28). Verify: list the filled buttons at five scroll positions in three engines, light and dark.
- [x] 7.2 Scenes start filled (D30). Verify: jump to each at 390 and 1440 px and look at the first frames.
- [x] 7.3 Word accuracy first, derived and checked (D29). Verify: change each figure in the built page; `site-check` fails.
- [x] 7.4 What learning reads, and Teach Halo Your Words (D31). Verify against Learning in the Privacy Policy.
- [x] 7.5 No `flushSync` inside an effect (D30). Verify: no error in the development console, and no frame before the start frame.
- [x] 7.6 Shorter footer; the Ask model is one constant.
- [x] 7.7 An early press in the hero never stalls, and a hold ends when the island is replaced. Verify: press right Option, and the mouse, 0, 200, 500, 800 and 1500 ms after hydration in three engines and hold for 1.5 s; the timer, the words and the gold all follow. Then save `Hero.tsx` under `astro dev` while the key is down; the hero returns to a whole state.

## 4. Release (owner and lead)

- [ ] 4.1 Review in Safari and with VoiceOver on a Mac, and on a phone.
- [ ] 4.4 Before advertising (owner approves, public changes): rewrite the GitHub repository description without competitor names, get the current README onto `main`, and remove the `qa-*` pre-releases, which also notify people who watch releases.
  - Draft of the description, for the owner to paste (the live one still names three other products):
    "Local-first dictation, meetings and notes for macOS. Your voice becomes text in any app and never
    leaves your Mac. Source-available." (131 characters.)
  - Longer, if the owner wants the promise first: "Say it once. Your Mac remembers. Local-first
    dictation, meetings and notes for macOS: your words go into the app you are in and stay in an
    encrypted library on your Mac. Source-available."
  - Topics, none of them a product name: `macos`, `swift`, `dictation`, `speech-to-text`, `local-first`,
    `on-device`, `privacy`, `meetings`, `notes`.
  - The text only. The GitHub settings, the README on `main` and the `qa-*` pre-releases are the
    owner's, and no agent touches them.
- [ ] 4.2 Deploy with `make site-deploy` (lead only).
- [ ] 4.3 When a public build exists, meet D1's preconditions, set its address and change `channel`.
