## ADDED Requirements

### Requirement: One release channel
`website/src/site.ts` SHALL hold one release channel, `soon`, `dmg`, `testflight` or `appstore`, and every release button, support line, availability line and page description SHALL follow it. The channel SHALL stay `soon` until the build it would name is public.

#### Scenario: Nothing published yet
- **WHEN** the channel is `soon`
- **THEN** every release button reads "Follow the release on GitHub" and opens the repository, and no page says Halo can be downloaded, is on TestFlight or is on the Mac App Store

### Requirement: What leaves your Mac
The features page SHALL state, without JavaScript, what is never sent and, in one table, everything that can leave the Mac through Halo with who receives it and when. It SHALL agree with `docs/legal/privacy.md`, include the app the visitor dictates into and the clipboard, and link the policy.

#### Scenario: Same list as the policy
- **WHEN** the table is compared with "What leaves your Mac" in the Privacy Policy
- **THEN** every way out in the policy is in the table, and the table promises nothing the policy does not

### Requirement: Path of a voice
The page SHALL draw the path from microphone to cursor as one line inside a frame labelled "This Mac", gold only on the microphone's stretch, which is drawn as the mark's milled ribbon and never as a waveform. Where CSS view timelines are supported and motion is allowed the line MAY be revealed by scrolling; everywhere else it SHALL stand complete.

#### Scenario: Reduce Motion
- **WHEN** the page is shown with `prefers-reduced-motion: reduce`
- **THEN** the whole line is visible without scrolling through the section

#### Scenario: Line completes on screen
- **WHEN** the line is revealed by scrolling at 360 x 640, 390 x 844 or 1440 x 900
- **THEN** it is complete while the whole drawing is still below the navigation bar

### Requirement: Everyday features
The page SHALL name at most eight further features in one static list, each one that README.md describes as available. The crash line SHALL say that the last moment can be lost.

#### Scenario: Crash line
- **WHEN** the list is read
- **THEN** it says Halo transcribes all but the last moment after it quits midway, and never that nothing is lost

### Requirement: Notes demonstration
The Notes chapter SHALL show a link typed into a note and listed under Outgoing links, the note's backlinks, and a version history whose entries show the note's earlier wording.

#### Scenario: Earlier version
- **WHEN** the visitor chooses "Today 10:51 AM" after the demo finished
- **THEN** the note shows that version's line and the entry is marked as pressed

### Requirement: Coming next label
`next` in `website/src/site.ts` SHALL hold one switch for each feature the page shows that a standard build does not have. While a switch is on, every place that shows the feature SHALL carry the label "Coming next", and `make site-check` SHALL fail when a label is missing, left behind or worded otherwise.

#### Scenario: Graph is not shipped
- **WHEN** the features page shows the map of people and time while `graph` and `people` are on
- **THEN** the heading above it carries the label, without JavaScript too

#### Scenario: A feature ships
- **WHEN** its switch is set to `false` and the site is built
- **THEN** its labels are gone and `make site-check` passes

### Requirement: One story from note to answer
The Second brain section SHALL tell one story with the same people and project in four chapters, in order: a note, a call, the people and the map behind it, and a question answered from all of it. Every name, date and sentence in one chapter SHALL agree with the others.

#### Scenario: Sources agree
- **WHEN** the three sources of the Ask answer are compared with the Meetings and Notes chapters and the hero
- **THEN** the cited line of the call, the line of the note and the dictated sentence are the same words

### Requirement: Map of people and time
The map SHALL draw notes, meetings, people and companies by shape in bands by month, newest at the top, with no gold on the canvas. A slider SHALL move the "As of" date, and the items, the connections and the chosen item's panel SHALL show only what was recorded by that date. Choosing an item SHALL list its connections and say whether each came from a note, a meeting or People.

#### Scenario: Where a person worked then
- **WHEN** the visitor moves the date to September 28 with Maya Chen chosen
- **THEN** the panel names the earlier company, and on October 19 it names the new one and shows the first as ended

#### Scenario: Keyboard and touch
- **WHEN** the map is used by keyboard or on a phone
- **THEN** every item is a labelled button of at least 44 px and the slider moves with the arrow keys

#### Scenario: Still page
- **WHEN** the page is printed, or read with Reduce Motion or without JavaScript
- **THEN** the map stands complete at the last date, with every connection drawn

### Requirement: Questions and price
The page SHALL answer common questions in static `details` elements that work without JavaScript, and SHALL state the price and the license limits in plain words that agree with `LICENSE` and the Terms.

#### Scenario: Without JavaScript
- **WHEN** JavaScript is disabled and the visitor opens "Does it work offline?"
- **THEN** the answer shows

### Requirement: Hero stage
The hero SHALL be a full-width Lydite stage with Halo's thick hourglass at large scale and a key the visitor holds. While it is held the mark SHALL fill with gold from the bottom with the scripted voice's loudness. On release the state SHALL read Writing while one gold streak traces the figure eight; then the sentence and the hallmark "on this Mac · Parakeet" SHALL land in one piece as the mark settles on its lower lobe.

#### Scenario: Hold and release
- **WHEN** the visitor holds the key for one second and releases it
- **THEN** nothing is typed while it is held, the state reads Listening and then Writing, the next sentence lands in one piece, and nothing states how long that took

#### Scenario: Back from off screen
- **WHEN** the mark leaves the view while the key is held
- **THEN** the hold ends, the typed sentence shows, and no frame is requested

#### Scenario: Phone's first screen
- **WHEN** the page loads at 375 by 553, 390 by 664 or 360 by 640
- **THEN** the mark and the typed line are visible without scrolling

### Requirement: Hero restraint
The hero's gold SHALL have a liquid surface that is flat when the level is steady. Nothing SHALL glow, shimmer or pulse, and the hero copy SHALL never be animated.

#### Scenario: Steady level
- **WHEN** the scripted voice holds one level
- **THEN** the surface of the gold settles flat

### Requirement: Keys that drive the hero
On a Mac, holding right Option anywhere on the page SHALL drive the hero while most of the mark is in view; on every device the button SHALL work with a pointer, a finger, Space and Return. The label SHALL name only an input that works in the visitor's browser.

#### Scenario: Right Option without a click
- **WHEN** the page has loaded on a Mac and the visitor holds right Option without clicking first
- **THEN** the mark fills, and it writes when the key is released

#### Scenario: Phone
- **WHEN** the page is opened on a phone
- **THEN** the button reads "Press and hold" and no key is mentioned on it

### Requirement: Keys stay the visitor's
The page SHALL NOT prevent the default action of right Option or of any key pressed with it, and SHALL ignore it in a text field or with Command, Control or Shift. The hold SHALL end on key-up, another key, loss of focus, a hidden page, a lost key-up that a pointer event reveals, and after 20 seconds.

#### Scenario: Shortcut with Option
- **WHEN** the visitor presses another key while right Option is held
- **THEN** the demonstration stops and the browser handles the keys as usual

#### Scenario: Space does not take over the page
- **WHEN** the button does not have focus and the visitor presses Space
- **THEN** the page scrolls as usual and the hero does not start

### Requirement: Spoken and typed lines
The hero SHALL show what was said and what Halo types. The words that cleanup removes SHALL be struck through after release. Each pair SHALL be output of the app's own cleanup.

#### Scenario: A change of mind
- **WHEN** "Thursday no wait Friday" was said
- **THEN** "Thursday no wait" is struck through and the typed sentence says Friday

### Requirement: Meetings tile
The Meetings tile SHALL show the bar's meeting state with a solid gold dot and "Recording", captions forming on two tracks named Me and Others, the recording stopping, the transcript taking its hallmark, and a replay with one contour per track. After playing, each turn's time SHALL be a button that moves the replay to it. It SHALL NOT show a summary.

#### Scenario: Move the replay
- **WHEN** the visitor activates 01:04 after the demo finished
- **THEN** that turn is marked and the playhead stands at 01:04

### Requirement: Ask tile
The Ask chapter SHALL show one question, an evidence line, an answer with a numbered citation after each claim, a card for each source, a hallmark, and the passage of the source chosen, in the app's words. It SHALL show reading only, never an edit.

#### Scenario: Answer at rest
- **WHEN** the Ask demo finishes
- **THEN** the answer shows citations 1, 2 and 3 to a call, a note and a dictation, and the passage of citation 1

### Requirement: Ask numbered citations
Each Ask citation SHALL be a button that switches the passage shown to its source and exposes whether it is the one shown.

#### Scenario: Second source
- **WHEN** the visitor activates citation 2
- **THEN** the note's cited line shows and citation 2 and its card are marked as pressed

### Requirement: Release addresses
A live channel SHALL have its address: a `.dmg` under this repository's releases with a version and SHA-256, one `testflight.apple.com/join/` address, or one `apps.apple.com` address. The build SHALL fail when a live channel has no address, and `make site-check` SHALL fail when an address is missing, malformed or set for a channel that is not live.

#### Scenario: Live channel without an address
- **WHEN** `channel` is `testflight` and `testflightUrl` is empty
- **THEN** `make site-build` fails, and `make site-check` names the empty constant

### Requirement: Hero says what it is
The stage SHALL say it is a scripted demo and never uses the microphone. A short press SHALL play the scripted hold. A typed sentence SHALL be announced to assistive technology only after the visitor's own input. Without a 2D canvas the mark's stills SHALL stand in its place.

#### Scenario: Click from assistive technology
- **WHEN** a screen reader activates the key without holding it
- **THEN** the scripted hold plays once and the typed sentence is announced

### Requirement: Lydite in both schemes
The features page's nav, the hero stage, the pipeline, the closing band and the notch island SHALL use Lydite values in both color schemes.

#### Scenario: Light appearance
- **WHEN** the page is shown with `prefers-color-scheme: light`
- **THEN** the hero stage and the pipeline look the same as in dark

### Requirement: Scroll-linked motion
Motion linked to scrolling SHALL be CSS only, limited to `transform`, `opacity`, `clip-path` and `stroke-dashoffset`, and only under `prefers-reduced-motion: no-preference`. A browser without CSS view timelines SHALL show the finished state. A named timeline SHALL be written so that the built CSS keeps it valid, never inside the `animation` shorthand.

#### Scenario: Minified CSS
- **WHEN** the built CSS holds an `animation` shorthand with a named timeline
- **THEN** `make site-check` fails

#### Scenario: No view timelines
- **WHEN** the page is opened in a browser that does not support `animation-timeline: view()`
- **THEN** the pipeline's line stands complete

### Requirement: One animation frame loop
Halo's own website code SHALL call `requestAnimationFrame` only in `website/src/islands/lib/hourglass.ts`. Its loop SHALL stop when nothing moves, when the stage is off screen and when the page is hidden, and SHALL never start under Reduce Motion.

#### Scenario: Off screen while held
- **WHEN** the visitor holds the key and the stage is scrolled out of view
- **THEN** no further animation frame is requested

### Requirement: Sources of figures
Figures SHALL appear only inside demonstrations and example pictures, with the footer line saying they are examples; as Halo's own measurements read from `docs/benchmarks/results.json`; or as requirements, sizes and retention windows stated in README.md or the Privacy Policy.

#### Scenario: Figure without a published source
- **WHEN** a figure exists only in a development note, such as the term-recall results
- **THEN** the page does not show it

#### Scenario: Example duration
- **WHEN** a demonstration or a sentence outside Benchmarks states a duration in seconds or milliseconds that could be read as speed
- **THEN** `make site-check` fails

### Requirement: The app's own window
The Second brain section SHALL show Halo's library window and, from 600 px, its Quick Ask panel in the page's color scheme, rendered by the app's snapshot run from fixture data and captioned as example content. They SHALL show no real person's data and no third-party app's name or icon.

#### Scenario: Dark appearance
- **WHEN** the page is shown with `prefers-color-scheme: dark`
- **THEN** both pictures are the dark ones

### Requirement: Printing
Printed pages SHALL use the light values whatever the screen's color scheme, with the demonstrations at their end frames and no text lost or overlapping.

#### Scenario: Print from a dark screen
- **WHEN** the features page is printed with `prefers-color-scheme: dark`
- **THEN** the text is dark on light, the hero shows the mark, the typed line and its hallmark, and the table of what leaves the Mac ends above the paragraph after it

## MODIFIED Requirements

### Requirement: One features page
The features page (`/`) SHALL contain, in this order: nav; hero stage; four facts; Dictation; Second brain (a note, a call, people and the map, Ask and what comes next); everyday features; Names; What leaves your Mac; Where your voice goes; the floating bar and the notch; Benchmarks; Price; Questions; a closing band with the release button; and a footer. It SHALL NOT contain testimonials, user counts, a blog, a team section, a newsletter or email capture, or a cookie banner.

#### Scenario: Section order
- **WHEN** the page is loaded at 1440 by 900
- **THEN** the `main` element contains exactly those parts in the order above

#### Scenario: Nav over scrolled content
- **WHEN** the page is scrolled 200 px at 390 and at 1440 px wide
- **THEN** the sticky nav shows its opaque surface and bottom rule, so no content shows through it

#### Scenario: Page length
- **WHEN** the page is measured after every demo has finished
- **THEN** its scroll height is at most 13,500 px at 1440 by 900 and at most 16,500 px at 390 by 844

### Requirement: Availability and the only action
The page's only call to action SHALL be the release channel's button, in graphite, in the nav, the hero, the closing band and the footer. The availability line SHALL show the channel's `availability` text as real text. The site SHALL show an App Store badge only in the `appstore` channel: Apple's unmodified artwork, 40 px or taller, with Apple's credit line in the footer. Apart from what macOS draws in "The app's own window", it SHALL NOT show another Apple asset or a third-party asset.

#### Scenario: Changing availability
- **WHEN** the owner sets a live channel and its address in `website/src/site.ts` and runs `make site-check`
- **THEN** every button, availability line and page description follows it and `make site-check` passes

#### Scenario: One primary button
- **WHEN** the page's links with a graphite background are listed
- **THEN** they are exactly the release buttons, all with the same label and address

### Requirement: New tab or same tab
Every link to another site SHALL open in a new tab with `target="_blank"` and `rel="noopener noreferrer"`, show a small arrow glyph after its text (never gold, hidden from assistive technology) and carry a visually hidden " (opens in a new tab)". Links to this site's pages, in-page anchors and files the site serves (the font licenses) SHALL open in the same tab without a `target`. One `isExternal(href)` helper SHALL decide this for the Astro `Link` component and for the legal Markdown.

#### Scenario: View on GitHub
- **WHEN** the channel is `soon` and a visitor clicks "Follow the release on GitHub" in the nav
- **THEN** a second tab opens on `https://github.com/camkeith/halo` and the first tab stays on the site

#### Scenario: Privacy
- **WHEN** a visitor clicks Privacy in the footer
- **THEN** the privacy page opens in the same tab

#### Scenario: Off-site link in the legal Markdown
- **WHEN** `docs/legal/privacy.md` links to the issues page and the site is built
- **THEN** the built link has `target="_blank"`, `rel="noopener noreferrer"`, the arrow and the hidden note

### Requirement: Colors from tokens
Every color in the site's sources SHALL be a custom property from the generated `website/src/styles/tokens.css`, except the two `theme-color` values (equal to `ground` light and dark) and byte-identical brand image copies. Light and dark SHALL follow `prefers-color-scheme`, and High Contrast values SHALL apply under `prefers-contrast: more`.

#### Scenario: Dark appearance
- **WHEN** the page is shown with `prefers-color-scheme: dark`
- **THEN** the body background computes to `rgb(16, 20, 18)` and the hero stage looks the same as in light

#### Scenario: Gold only for listening and provenance
- **WHEN** every element whose computed color or background uses `gold-ink`, `gold-wash` or a gold mark image is listed after all demos finish
- **THEN** each one is a hallmark, a citation, a cited span, the listening level, the mark warming up, writing or ready, the recording dot, the microphone's stretch of the pipeline or a mark, and none is a button other than a citation, a link or a selection

### Requirement: Motion rules
Animations SHALL change only `transform`, `opacity`, SVG `stroke-dashoffset` and `clip-path`, with the durations and curves of `tokens.json` and no overshoot; no transition SHALL exceed 280 ms, except the level tracks, the replay's playhead and linear fills that depict elapsed time. The hero's canvas follows "Hero stage". There SHALL be no scroll listener, parallax, glow, shimmer, pulse, marquee or particle effect.

#### Scenario: Animated properties
- **WHEN** the keyframes of every animation returned by `document.getAnimations()` during a full scroll of the page are collected
- **THEN** they set only `transform`, `opacity`, `strokeDashoffset` and `clipPath`

#### Scenario: A keyframe that causes layout
- **WHEN** a stylesheet's `@keyframes` sets `width`
- **THEN** `make site-check` fails and names the property

### Requirement: Only the demonstrations move
Headlines, body copy and plates SHALL be static at first paint; only the demonstrations and the pipeline's line SHALL animate.

#### Scenario: Copy is static
- **WHEN** the page loads with motion allowed and is scrolled to any section
- **THEN** that section's headline and body copy are at full opacity before its demonstration plays

### Requirement: Play on entry, rest after
A demo in a plate SHALL play when 40 percent of it, or 90 percent of the viewport height for a taller plate, is visible. One that leaves view before it finished SHALL reset and play again on re-entry. When a demo finishes, its animations SHALL be cancelled so the authored end frame shows. Meetings, Notes, the map and Ask SHALL play once. At rest no animation, timer or `requestAnimationFrame` callback SHALL run, apart from the pipeline's scroll-linked line.

#### Scenario: Nothing runs at rest
- **WHEN** the hero has finished and the visitor has not touched the key
- **THEN** no `requestAnimationFrame` callback is requested

#### Scenario: Reset when out of view
- **WHEN** the Meetings demo is playing and the visitor scrolls until it is fully out of view, then back
- **THEN** its animations are cancelled when it leaves and it plays again from its start frame on re-entry

#### Scenario: Smooth playback
- **WHEN** a performance observer records long tasks while each demo plays in Chrome
- **THEN** no long task over 50 ms is recorded

### Requirement: Finished demos keep their state
A finished demo SHALL stay at its end frame, keeping what the visitor changed, until the visitor presses Replay. When the page is hidden, running demos SHALL jump to their end frames and nothing SHALL replay on return. Live controls SHALL act on elements with no animation attached.

#### Scenario: Finished demo keeps its state
- **WHEN** the visitor chooses source 2 after the Ask demo finished, scrolls it out of view, switches tabs and returns
- **THEN** source 2 still shows and nothing replays

#### Scenario: Live controls after autoplay
- **WHEN** the Notes demo has finished and the visitor presses an earlier version
- **THEN** the note's text visibly changes

### Requirement: Reduce Motion and no JavaScript
Under `prefers-reduced-motion: reduce`, when JavaScript does not run, and before an island hydrates, every demo SHALL show its server-rendered end frame. Under Reduce Motion every transition SHALL be an opacity change of 120 ms with no transform, Replay SHALL be hidden, and the live controls SHALL stay visible and keep working. Without JavaScript, Replay and the live controls SHALL NOT be rendered.

#### Scenario: Reduce Motion end frames
- **WHEN** the page loads with `prefers-reduced-motion: reduce`
- **THEN** the hero shows the mark, the typed line and its hallmark, Meetings shows its transcript and hallmark, Ask shows its answer and a source, and no transform animation runs

#### Scenario: Live controls under Reduce Motion
- **WHEN** the visitor holds and releases the hero's key with `prefers-reduced-motion: reduce`
- **THEN** the state reads Listening, then the next sentence is typed, and no animation frame is requested

#### Scenario: No JavaScript
- **WHEN** the page loads with JavaScript disabled
- **THEN** every demo shows its end frame, the hero's key is a drawing labelled "Hold Fn to talk", and no Replay button is visible

### Requirement: Islands render the end frame
Each of the seven demonstrations (hero, dictation, Notes, Meetings, the map, Ask, bar and notch) SHALL be one React island hydrated when it nears the viewport, whose server render is its end frame; everything else on every page SHALL be static HTML and CSS. If an island in a plate fails while arming or playing, it SHALL show its end frame. The built HTML SHALL contain no `style` attribute.

#### Scenario: Script fails
- **WHEN** the island scripts fail to load
- **THEN** every demo shows its server-rendered end frame and no live control or Replay button is shown

### Requirement: Hero plays on page load
When the hero hydrates within the first 2 s of the page with motion allowed, it SHALL play its script once, as soon as the key and the typed line are both wholly in view, unless the visitor has already used the key. It SHALL NOT loop.

#### Scenario: Hero on load
- **WHEN** the page loads at 1440 by 900 with motion allowed and nobody touches it
- **THEN** the sequence plays once and rests on the typed line and its hallmark

#### Scenario: Key below the fold
- **WHEN** the window is too short to show the key
- **THEN** the script waits until the visitor scrolls the key and the typed line into view

#### Scenario: Hero scripts blocked
- **WHEN** the page loads with scripting enabled but the island scripts fail to load
- **THEN** the hero shows the mark, the typed line and its hallmark

### Requirement: JavaScript only for demonstrations
React, Motion and Astro's island runtime SHALL load only on the features page, as same-origin files, with at most 110 KB of gzip-compressed JavaScript in total; the privacy, terms, benchmarks and 404 pages SHALL load no JavaScript. Halo's own website code SHALL add no scroll listener.

#### Scenario: Legal page without script
- **WHEN** the built privacy, terms, benchmarks and 404 pages are read
- **THEN** none contains a `script` element

#### Scenario: Budget printed
- **WHEN** `make site-check` runs
- **THEN** it prints the features page's gzip-compressed JavaScript total, which is at most 110 KB

### Requirement: The thick mark everywhere
Every place the site draws the Halo mark SHALL use the thick hourglass, the ribbon of the app icon: `halo-mark-thick.svg` and the lockups built from it at large and lockup sizes, and the thick small masters (the same ribbon in matte, crossover break opened) from 14 to 32 px. The favicon and Apple touch icon SHALL be rendered from `Design/Brand/AppIcon/AppIcon.appiconset`.

#### Scenario: No thin master is served
- **WHEN** the built site in `website/dist/` is listed
- **THEN** `brand/` holds `halo-mark-thick.svg` and the thick small masters, and no `halo-mark.svg`, `halo-mark-small.svg` or `halo-mark-small-on-light.svg`, and no page or stylesheet references them

#### Scenario: Every mark is thick
- **WHEN** the nav and footer lockups, the hero's still, the hallmarks, the bar and island glyphs, the 404 page and the Open Graph image are inspected
- **THEN** each draws the thick ribbon, never a thinner master

#### Scenario: The hero matches the icon
- **WHEN** the hero's still frame (Reduce Motion) is compared side by side with the app icon rendered by Apple's `ictool`
- **THEN** the ribbon has the icon's width, faces and crossover, without the squircle ground

### Requirement: Bar and notch demonstration
The demo SHALL show a stylized screen with an abstract notch, one plain window and the floating bar, on a Lydite ground in both schemes and drawn larger than life, and SHALL play in sequence, never both at once: the bar from Warming up to Typed; then the island in Listening, Writing and Ready, captioned "Around the notch"; then the bar in Listening, ending Paused. No bezel, camera, keyboard, device outline or menu bar SHALL be drawn.

#### Scenario: Resting frame
- **WHEN** the autoplay finishes
- **THEN** the bar reads "Paused 00:41" with Resume, the island draws nothing beyond its hull, and no timer ticks

#### Scenario: Draft fills
- **WHEN** the autoplay starts
- **THEN** the window's draft is empty, and it takes one sentence as each of the first two runs is ready

#### Scenario: Paused has no gold
- **WHEN** the bar reads Paused
- **THEN** its mark is ink-3 only

#### Scenario: One indicator at a time
- **WHEN** the autoplay is sampled at any moment
- **THEN** the bar and the island are never both showing a dictation state

### Requirement: Accessible demonstrations
Each demo plate SHALL be a `figure` with a visually hidden `figcaption` that says what it shows, animated decoration SHALL be hidden from assistive technology, every live control SHALL be a labelled button or input reachable by keyboard with a visible 2 px graphite focus ring, and every page SHALL have one `h1`, `lang="en"` and landmarks.

#### Scenario: Keyboard path
- **WHEN** the visitor tabs through the page
- **THEN** focus reaches the nav links and button, the hero's key, each Replay or Skip control, the note versions, the meeting times, the map's items and date, the Ask citations and cards, and the questions in reading order, each with a visible focus ring and an accessible name, and never an element inside an `aria-hidden` container

### Requirement: Honest content
The site SHALL describe only what the current build does, or label it as planned. It SHALL make no speed claim without a published measurement, SHALL NOT use the words "open source", and SHALL NOT name or compare competitors or third-party apps on the features page.

#### Scenario: Footer disclosure
- **WHEN** the footer is read
- **THEN** it contains "Figures in the demonstrations are examples, not measurements; figures under Benchmarks are measurements, explained in How Halo is measured." and "This page sets no cookies and loads nothing from other sites."

#### Scenario: Score after cleanup
- **WHEN** the features page and How Halo is measured are read
- **THEN** the features page gives only the score before cleanup, and How Halo is measured gives both, says why the second is higher and says that a fairer test is still to come

### Requirement: No overclaiming
The features page SHALL NOT promise more than the build does: dictation works "in the apps you already type in", cleanup can be undone and can be turned off, and an answer's citations open the passages they come from. Capabilities a standard build does not have SHALL follow "Coming next label".

#### Scenario: Demo availability
- **WHEN** a visitor reads about Meetings, Notes or Ask
- **THEN** every behavior described is in README.md as available, and current behavior agrees with the Privacy Policy

#### Scenario: Overclaim phrases
- **WHEN** the built features page (`website/dist/index.html`) is searched for "any app", "every app", "full version history", "every claim", "take everything out" and "the whole time"
- **THEN** there is no match

### Requirement: Metadata, icons and 404
Every page SHALL have a title, a description, an absolute canonical URL built from `SITE_URL` (except the 404 page, which is `noindex` with no canonical), Open Graph and Twitter card tags with an image made from the hero stage, two `theme-color` values for light and dark, a favicon and an apple-touch-icon made from Halo's icon.

#### Scenario: Canonical origin
- **WHEN** the built pages are read after `make site-build`
- **THEN** each canonical, `og:url` and `og:image` URL starts with `SITE_URL`

## REMOVED Requirements

### Requirement: Truthful processing fill
**Reason**: The hero no longer has the two-lobe meter this describes.
**Migration**: "Hero stage" covers Writing, without a figure; "The bar's state is the animation" covers the bar and the notch.

### Requirement: The human and machine seam
**Reason**: It edits a meeting summary, which this build does not write.
**Migration**: None. It can return with meeting summaries.

### Requirement: Second brain demonstration
**Reason**: The graph is not shipped, and the page showed it as if it were.
**Migration**: "Notes demonstration", and later "Map of people and time", labelled.

### Requirement: Graph on phones
**Reason**: The old graph demonstration is removed.
**Migration**: "Map of people and time".

### Requirement: Operable timeline
**Reason**: The old graph demonstration is removed.
**Migration**: "Map of people and time".

### Requirement: On this Mac demonstration
**Reason**: It previewed a model swap check and an outbound tool confirmation that do not exist.
**Migration**: "What leaves your Mac" and "Path of a voice".

### Requirement: Hero demonstration
**Reason**: The hero is a stage the visitor drives; the turning mark, the drawn key and the two-lobe meter are gone.
**Migration**: "Hero stage".

### Requirement: Meetings demonstration
**Reason**: It ended in a summary with cited moments, which this build does not write.
**Migration**: "Meetings tile".

### Requirement: Ask demonstration
**Reason**: It showed Ask editing a note, with Undo. The page now shows reading only.
**Migration**: "Ask tile".

### Requirement: Ask citation anchors
**Reason**: Anchors were timestamps that switched to an edited note; citations are now numbered, as in the app.
**Migration**: "Ask numbered citations".

### Requirement: Bar state strip
**Reason**: It took a row of the page to explain states the stage already plays.
**Migration**: "Bar and notch demonstration".
