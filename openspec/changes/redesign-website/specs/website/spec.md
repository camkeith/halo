## ADDED Requirements

### Requirement: One release channel
`website/src/site.ts` SHALL hold one release channel, `soon`, `dmg`, `testflight` or `appstore`, and every release button, support line, availability line and page description SHALL follow it. The channel SHALL stay `soon` until the build it would name is public.

#### Scenario: Nothing published yet
- **WHEN** the channel is `soon`
- **THEN** every release button reads "Follow the release on GitHub" and opens the repository, and no page says Halo can be downloaded, is on TestFlight or is on the Mac App Store

### Requirement: Privacy section
The upper half of the features page SHALL hold a Privacy section that lists what works without the internet and everything that uses it, with who receives it and when. It SHALL agree with `docs/legal/privacy.md`, name the app the visitor dictates into, the clipboard and exports as places words go, and link the policy.

#### Scenario: Same list as the policy
- **WHEN** the section is compared with "What leaves your Mac" in the Privacy Policy
- **THEN** model downloads, web search in Ask, remote images, links, copies and exports are all there, and nothing is promised that the policy does not

#### Scenario: Wi-Fi switch
- **WHEN** the visitor turns the example switch off, with or without JavaScript
- **THEN** the four features on the Mac still read "Works" and the three that use the internet read "Waits", "Off" and "Not loaded"

### Requirement: Privacy promises
The hero SHALL say "Your voice never leaves your Mac." The page SHALL NOT say or imply that nothing ever leaves the Mac, that Halo is completely private or cannot be attacked, or that it keeps words forever.

#### Scenario: Absolute wording
- **WHEN** the built features page contains such a phrase
- **THEN** `make site-check` fails and names it

### Requirement: Everyday features
The page SHALL name at most eight further features in one static list, one sentence each, each one that README.md describes as available. The crash line SHALL NOT say that nothing is lost.

#### Scenario: Crash line
- **WHEN** the list is read
- **THEN** it says Halo transcribes what it kept when it reopens

### Requirement: In any app
One section after the hero SHALL show the notch, Quick Ask and the floating bar on one desktop scene the visitor switches between. The notch SHALL open and close its dial and its shelf of recent dictations, by pointer and by the arrow keys. The shelf SHALL offer Copy and no Paste. The section SHALL say that Halo copies the words when there is no text field, never types into a password field, and does not hide itself while a screen is shared.

#### Scenario: Dial by keyboard
- **WHEN** the dial has focus and the visitor presses Right, Down and Escape
- **THEN** the focus moves along the dial, then into the shelf, and then the dial closes with the focus on the notch

#### Scenario: A Mac without a notch
- **WHEN** the visitor chooses the floating bar
- **THEN** the scene shows no notch, and the bar listens, writes, lands a sentence and goes, then shows a second dictation paused

### Requirement: The app's window
The page SHALL show one window with the app's own sidebar order, drawn from the app's layout, where choosing Home, Calendar, Ask, Notes, Meetings, Dictations, People, Graph, Action items or Inbox changes the view and one line of text. It SHALL work without JavaScript and by the arrow keys, and SHALL show only what a standard build ships.

#### Scenario: Without JavaScript
- **WHEN** JavaScript is disabled and the visitor chooses Notes
- **THEN** the note and its line show

### Requirement: Calendar section
A section after the app's window SHALL show five days with events and what was dictated, and choosing a day SHALL change both lists. It SHALL say that Halo reads the calendars already on the Mac, asks first and cannot change an event, and that notes and recorded meetings are in Home's timeline, because the app's calendar does not show them.

#### Scenario: Choose a day
- **WHEN** the visitor chooses Tuesday
- **THEN** that day's events and dictations replace Monday's without moving the page

### Requirement: Coming next label
`next` in `website/src/site.ts` SHALL hold one switch for each feature the page shows that a standard build does not have. While a switch is on, every place that shows the feature SHALL carry the label "Coming next", and `make site-check` SHALL fail when a label is missing, left behind or worded otherwise.

#### Scenario: Graph is not shipped
- **WHEN** the features page shows the map of people and time while `graph` and `people` are on
- **THEN** the heading above it carries the label, without JavaScript too

#### Scenario: A feature ships
- **WHEN** its switch is set to `false` and the site is built
- **THEN** its labels are gone and `make site-check` passes

### Requirement: Section menu
The features page's nav SHALL name at most five sections, in page order. Under 1024 px it SHALL hold them in a menu that closes after a choice, on Escape and on a press outside.

#### Scenario: Phone menu
- **WHEN** the visitor opens the menu at 390 px and chooses Privacy
- **THEN** the menu closes smoothly and the page scrolls to Privacy

### Requirement: One story
The hero, the scene, the app's window, the calendar, the map and Ask SHALL tell one story with the same project. People SHALL be first names only, Cameron and Jon. Every date and sentence SHALL agree.

#### Scenario: Sources agree
- **WHEN** the three sources of the Ask answer are compared with the app's window and the hero
- **THEN** the cited line of the call, the line of the note and the dictated sentence are the same words

### Requirement: Map of people and time
The map SHALL draw notes, meetings, people and companies by shape in bands by month, newest at the top, with no gold on the canvas. A slider SHALL move the "As of" date, and the items, the connections and the chosen item's panel SHALL show only what was recorded by that date. Choosing an item SHALL list its connections and say whether each came from a note, a meeting or People.

#### Scenario: Where a person worked then
- **WHEN** the visitor moves the date to September 28 with Jon chosen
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
- **WHEN** JavaScript is disabled and the visitor opens "Which Macs does it run on?"
- **THEN** the answer shows

### Requirement: Opening and closing
Everything that opens, closes or changes SHALL use the page's three timings, from `tokens.json`, and one ease-out curve: 140 ms for hover and press, 220 ms for a change of view, 280 ms for a part that opens or closes. A second press partway SHALL turn it around from where it is. Nothing outside the part SHALL move, except what an opened answer pushes down.

#### Scenario: Partway
- **WHEN** the visitor opens a question and presses it again after 110 ms, in Chromium, WebKit or Firefox
- **THEN** its height goes back from where it was, without a jump

#### Scenario: Reduce Motion
- **WHEN** a question is opened or the sheet is opened with `prefers-reduced-motion: reduce`
- **THEN** the answer has its full height at once and the sheet fades in 120 ms without moving

### Requirement: Links within the page
A link to a place on the same page SHALL scroll there smoothly in 0.4 to 0.6 s whatever the distance, end with the target under the sticky nav, move the focus to it, update the address, and leave Back returning to where the visitor was. The visitor's own wheel, touch, press or key SHALL stop it at once. A link to a question SHALL open it. Under Reduce Motion it SHALL jump.

#### Scenario: A demonstration loads on the way
- **WHEN** the visitor follows Questions from the top of the page at 390 px
- **THEN** the heading stands below the nav when the page is still

#### Scenario: The visitor scrolls
- **WHEN** the visitor turns the wheel while the page is on its way
- **THEN** the page follows the wheel and does not go on to the target

### Requirement: Word accuracy
The Benchmarks section SHALL lead with the word accuracy and say right below that it is 100 minus the word error rate, with that rate, the number of recordings and that it is before cleanup. Each figure SHALL be worked out from `docs/benchmarks/results.json`.

#### Scenario: Limits in view
- **WHEN** the built page does not show the accuracy, the error rate, "before cleanup" and that the visitor's own voice will differ outside the sheet, or a figure differs from the results file
- **THEN** `make site-check` fails

### Requirement: Measurement sheet
In the Benchmarks section a button SHALL open a `dialog` with the table, the Mac, the date, what the numbers mean and a link to How Halo is measured. Escape, the close button and a press outside SHALL close it and return the focus to the button, and the page behind SHALL NOT scroll or shift. Without JavaScript the button SHALL be a link to How Halo is measured. No limit and no privacy fact SHALL be only in the sheet.

#### Scenario: Close from outside
- **WHEN** the visitor opens the sheet and presses beside it
- **THEN** it closes, the button has the focus, and the page is where it was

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

### Requirement: Ask tile
The second brain's Ask demonstration SHALL show one question, an evidence line, an answer with a numbered citation after each claim, a card for each source, a hallmark, and the passage of the source chosen, in the app's words. It SHALL show reading only, never an edit.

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
The stage SHALL say how to hold the key and that the page never uses the microphone; the dictation section SHALL say why the demo uses right Option and not Fn. A short press SHALL play the scripted hold. A typed sentence SHALL be announced to assistive technology only after the visitor's own input. Without a 2D canvas the mark's stills SHALL stand in its place.

#### Scenario: Click from assistive technology
- **WHEN** a screen reader activates the key without holding it
- **THEN** the scripted hold plays once and the typed sentence is announced

### Requirement: Lydite in both schemes
The features page's nav, the hero stage, the desktop scene, the Ask and map plates and the closing band SHALL use Lydite values in both color schemes.

#### Scenario: Light appearance
- **WHEN** the page is shown with `prefers-color-scheme: light`
- **THEN** the hero stage and the desktop scene look the same as in dark

### Requirement: Scroll-linked motion
Nothing on the page SHALL be linked to the scroll position. A named timeline SHALL never stand inside the `animation` shorthand, where a browser drops it.

#### Scenario: Minified CSS
- **WHEN** the built CSS holds an `animation` shorthand with a named timeline
- **THEN** `make site-check` fails

### Requirement: Frame loops
Halo's own website code SHALL call `requestAnimationFrame` only in `website/src/islands/lib/hourglass.ts`, for the hero's mark, and in `website/src/lib/page.ts`, for a link's way to its target. The first SHALL stop when nothing moves, off screen and on a hidden page, and SHALL never start under Reduce Motion. The second SHALL end within 2.1 s.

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

### Requirement: Printing
Printed pages SHALL use the light values whatever the screen's color scheme, with the demonstrations at their end frames and no text lost or overlapping.

#### Scenario: Print from a dark screen
- **WHEN** the features page is printed with `prefers-color-scheme: dark`
- **THEN** the text is dark on light, the hero shows the mark, the typed line and its hallmark, and the open dial of the notch can be read

### Requirement: One main action in view
On a dark surface the release button SHALL be light with dark text, never gold, with a visible hover and press. One filled release button SHALL be in view at a time: the features page's nav SHALL show an outline while the hero's or the closing band's button is in view, and the footer always. Under the hero's button SHALL stand only the availability line and, in a live channel, its support line.

#### Scenario: First screen
- **WHEN** the hero is in view
- **THEN** one control has a light fill, the release button

#### Scenario: Past the hero
- **WHEN** the hero's button has scrolled under the nav
- **THEN** the nav's button is filled, and it is an outline again once the closing band's button is in view

### Requirement: Scenes start filled
A demonstration that has not played SHALL stand on a frame with content, and SHALL reach its useful state within about a second of coming into view. Ask SHALL start with the question and its first claim, the map with at least six items and Jon's connections listed, the desktop with a written sentence and the dial open, and dictation with the spoken sentence. Starting SHALL NOT show another frame first or log an error.

#### Scenario: Scrolling fast
- **WHEN** the visitor jumps to the map at 390 or 1440 px
- **THEN** the first frame shows six connected items and three connections of Jon's

### Requirement: What to do after following
While the channel is `soon`, how to watch the repository SHALL open under the release button once it is pressed, and SHALL also be in the first question. Without JavaScript it SHALL show from the start.

#### Scenario: Back from GitHub
- **WHEN** the visitor presses the hero's button and returns from the new tab
- **THEN** the steps stand under the button

## MODIFIED Requirements

### Requirement: One features page
The features page (`/`) SHALL contain, in this order: nav; hero stage; In any app; Privacy; the app's window; the calendar; Second brain (Ask, people and the map, what comes next); Dictation; Names; Benchmarks; everyday features; Price; Questions; a closing band with the release button; and a footer. The page SHALL NOT contain testimonials, user counts, a blog, a team section, a newsletter or email capture, or a cookie banner.

#### Scenario: Section order
- **WHEN** the page is loaded at 1440 by 900
- **THEN** the `main` element contains exactly those parts in the order above

#### Scenario: Nav over scrolled content
- **WHEN** the page is scrolled 200 px at 390 and at 1440 px wide
- **THEN** the sticky nav shows its opaque surface and bottom rule, so no content shows through it

#### Scenario: Page length
- **WHEN** the page is measured after every demo has finished
- **THEN** its scroll height is at most 10,500 px at 1440 by 900 and at most 14,500 px at 390 by 844

### Requirement: Availability and the only action
The page's only call to action SHALL be the release channel's button, in the nav, the hero, the closing band and the footer. The availability line SHALL show the channel's `availability` text as real text. The site SHALL show an App Store badge only in the `appstore` channel: Apple's unmodified artwork, 40 px or taller, with Apple's credit line in the footer. It SHALL NOT show another Apple asset or a third-party asset.

#### Scenario: Changing availability
- **WHEN** the owner sets a live channel and its address in `website/src/site.ts` and runs `make site-check`
- **THEN** every button, availability line and page description follows it and `make site-check` passes

#### Scenario: One primary button
- **WHEN** the release buttons on the page are listed
- **THEN** they all have the same label and address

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
- **THEN** each one is a hallmark, a citation, a cited span, the listening level, the mark warming up, writing or ready, or a mark, and none is a button other than a citation, a link or a selection

### Requirement: Motion rules
Animations SHALL change only `transform`, `opacity`, SVG `stroke-dashoffset` and `clip-path`, with the durations and curves of `tokens.json` and no overshoot; no transition SHALL exceed 280 ms, except the level tracks. CSS transitions MAY also change colors, and the row height of an answer that opens. The hero's canvas follows "Hero stage". There SHALL be no scroll listener, parallax, glow, shimmer, pulse, marquee or particle effect.

#### Scenario: Animated properties
- **WHEN** the keyframes of every animation returned by `document.getAnimations()` during a full scroll of the page are collected
- **THEN** they set only `transform`, `opacity`, `strokeDashoffset`, `clipPath`, `visibility` and, after a hover or a press, colors

#### Scenario: A keyframe that causes layout
- **WHEN** a stylesheet's `@keyframes` sets `width`
- **THEN** `make site-check` fails and names the property

### Requirement: Only the demonstrations move
Headlines, body copy and plates SHALL be static at first paint; only the demonstrations and what the visitor operates SHALL animate.

#### Scenario: Copy is static
- **WHEN** the page loads with motion allowed and is scrolled to any section
- **THEN** that section's headline and body copy are at full opacity before its demonstration plays

### Requirement: Play on entry, rest after
A demo in a plate SHALL play when 40 percent of it, or 90 percent of the viewport height for a taller plate, is visible. One that leaves view before it finished SHALL reset and play again on re-entry. When a demo finishes, its animations SHALL be cancelled so the authored end frame shows. The scene, the map and Ask SHALL play once. At rest no animation, timer or `requestAnimationFrame` callback SHALL run.

#### Scenario: Nothing runs at rest
- **WHEN** the hero has finished and the visitor has not touched the key
- **THEN** no `requestAnimationFrame` callback is requested

#### Scenario: Reset when out of view
- **WHEN** the Ask demo is playing and the visitor scrolls until it is fully out of view, then back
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
- **WHEN** the scene has finished and the visitor presses "Close the dial"
- **THEN** the dial closes

### Requirement: Reduce Motion and no JavaScript
Under `prefers-reduced-motion: reduce`, when JavaScript does not run, and before an island hydrates, every demo SHALL show its server-rendered end frame. Under Reduce Motion every transition SHALL be an opacity change of 120 ms with no transform, Replay SHALL be hidden, and the live controls SHALL stay visible and keep working. Without JavaScript, Replay and the live controls SHALL NOT be rendered.

#### Scenario: Reduce Motion end frames
- **WHEN** the page loads with `prefers-reduced-motion: reduce`
- **THEN** the hero shows the mark, the typed line and its hallmark, the scene shows the notch with its dial and shelf open, Ask shows its answer and a source, and no transform animation runs

#### Scenario: Live controls under Reduce Motion
- **WHEN** the visitor holds and releases the hero's key with `prefers-reduced-motion: reduce`
- **THEN** the state reads Listening, then the next sentence is typed, and no animation frame is requested

#### Scenario: No JavaScript
- **WHEN** the page loads with JavaScript disabled
- **THEN** every demo shows its end frame, the hero's key is a drawing labelled "Hold Fn to talk", and no Replay button is visible

### Requirement: Islands render the end frame
Each of the five demonstrations that play (hero, the desktop scene, the map, Ask, dictation) SHALL be one React island hydrated when it nears the viewport, whose server render is its end frame; everything else on every page SHALL be static HTML and CSS. If an island in a plate fails while arming or playing, it SHALL show its end frame. The built HTML SHALL contain no `style` attribute.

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
React, Motion, Astro's island runtime and one page script (`website/src/lib/page.ts`: the sheet, the menu, closing a question, and links within the page) SHALL load only on the features page, as same-origin files, with at most 110 KB of gzip-compressed JavaScript in total; the privacy, terms, benchmarks and 404 pages SHALL load no JavaScript. Halo's own website code SHALL add no scroll listener, and only the page script MAY listen to the wheel, passively and only while it scrolls.

#### Scenario: Legal page without script
- **WHEN** the built privacy, terms, benchmarks and 404 pages are read
- **THEN** none contains a `script` element

#### Scenario: Budget printed
- **WHEN** `make site-check` runs
- **THEN** it prints the features page's gzip-compressed JavaScript total, which is at most 110 KB

#### Scenario: A wheel listener elsewhere
- **WHEN** another source file names the `wheel` or `scroll` event
- **THEN** `make site-check` fails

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

### Requirement: Accessible demonstrations
Each demo plate SHALL be a `figure` with a visually hidden `figcaption` that says what it shows, animated decoration SHALL be hidden from assistive technology, every live control SHALL be a labelled button or input reachable by keyboard with a visible 2 px graphite focus ring, and every page SHALL have one `h1`, `lang="en"` and landmarks.

#### Scenario: Keyboard path
- **WHEN** the visitor tabs through the page
- **THEN** focus reaches the nav links and button, the hero's key, each Replay or Skip control, the scene's views and dial, the Wi-Fi switch, the app's sections, the calendar's days, the Ask citations and cards, the map's items and date, the measurement button and the questions in reading order, each with a visible focus ring and an accessible name, and never an element inside an `aria-hidden` container

### Requirement: Honest content
The site SHALL describe only what the current build does, or label it as planned. It SHALL make no speed claim without a published measurement, SHALL NOT use the words "open source", and SHALL NOT name or compare competitors or third-party apps on the features page.

#### Scenario: Footer disclosure
- **WHEN** the footer is read
- **THEN** it contains "Figures in the demonstrations are examples, not measurements; How Halo is measured explains the accuracy figures." and "No cookies, and nothing loaded from other sites."

#### Scenario: Score after cleanup
- **WHEN** the features page and How Halo is measured are read
- **THEN** the features page gives only the score before cleanup, and How Halo is measured gives both, says why the second is higher and says that a fairer test is still to come

### Requirement: No overclaiming
The features page SHALL NOT promise more than the build does: cleanup can be undone and turned off, and an answer's citations open the passages they come from. "In any app" SHALL stand only on a page that also says what happens without a text field and in a password field. Capabilities a standard build does not have SHALL follow "Coming next label".

#### Scenario: Demo availability
- **WHEN** a visitor reads about Meetings, Notes or Ask
- **THEN** every behavior described is in README.md as available, and current behavior agrees with the Privacy Policy

#### Scenario: Any app without its limits
- **WHEN** the built features page says "any app" and one of the two limits is missing
- **THEN** `make site-check` fails

#### Scenario: Overclaim phrases
- **WHEN** the built features page is searched for "full version history", "every claim", "take everything out" and "the whole time"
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
**Migration**: "Map of people and time", labelled.

### Requirement: Graph on phones
**Reason**: The old graph demonstration is removed.
**Migration**: "Map of people and time".

### Requirement: Operable timeline
**Reason**: The old graph demonstration is removed.
**Migration**: "Map of people and time".

### Requirement: On this Mac demonstration
**Reason**: It previewed a model swap check and an outbound tool confirmation that do not exist.
**Migration**: "Privacy section".

### Requirement: Hero demonstration
**Reason**: The hero is a stage the visitor drives; the turning mark, the drawn key and the two-lobe meter are gone.
**Migration**: "Hero stage".

### Requirement: Meetings demonstration
**Reason**: It ended in a summary with cited moments, which this build does not write.
**Migration**: "The app's window".

### Requirement: Ask demonstration
**Reason**: It showed Ask editing a note, with Undo. The page now shows reading only.
**Migration**: "Ask tile".

### Requirement: Ask citation anchors
**Reason**: Anchors were timestamps that switched to an edited note; citations are now numbered, as in the app.
**Migration**: "Ask numbered citations".

### Requirement: Bar state strip
**Reason**: It took a row of the page to explain states the stage already plays.
**Migration**: "In any app".

### Requirement: Bar and notch demonstration
**Reason**: The bar, the notch and Quick Ask are three answers to one question, so they share one scene the visitor operates.
**Migration**: "In any app".
