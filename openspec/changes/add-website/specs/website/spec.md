# Spec Delta: website

## Purpose

Adds Halo's public features page under `website/`: its structure, the demonstration for each feature, the motion rules, Reduce Motion, responsive layout, light and dark, accessibility, honesty rules, metadata, icons and the 404 page.

## ADDED Requirements

### Requirement: One features page
`website/index.html` SHALL contain, in this order, a sticky nav, a hero, six feature sections (Dictation as one scene of Hold, Let go and Lands; Meetings; Second brain; Ask; the floating bar and the notch island; On this Mac) and a footer, with the copy given in design.md D4. It SHALL NOT contain testimonials, pricing, a blog, a team section, a newsletter or email capture, a cookie banner or an FAQ.

#### Scenario: Section order
- **WHEN** the page is loaded at 1440 by 900
- **THEN** the `main` element contains exactly the hero and the six feature sections in the order above, and every H2 matches design.md D4 word for word

#### Scenario: Nav over scrolled content
- **WHEN** the page is scrolled 200 px at 390 and at 1440 px wide
- **THEN** the sticky nav shows its opaque surface overlay and bottom rule, so no hero content shows through it

#### Scenario: Page length
- **WHEN** the page is measured after every demo has finished
- **THEN** its scroll height is at most 8,100 px at 1440 by 900 and at most 11,500 px at 390 by 844

### Requirement: Availability and the only action
The page's only call to action SHALL be a link to `https://github.com/camkeith/halo` labelled "View on GitHub", styled as the one graphite primary button in the nav, the hero and the footer. The availability line SHALL show the constant in `Scripts/site/site.json` as real text. The site SHALL NOT show an App Store badge, Apple logo, SF Symbol image, Apple product image or third-party asset.

#### Scenario: Changing availability
- **WHEN** the owner changes `availability` in `Scripts/site/site.json` and runs `make design`
- **THEN** every availability line and every page description on the site shows the new text and `make site-check` passes

#### Scenario: One primary button
- **WHEN** the page's buttons and links with a graphite background are listed
- **THEN** they are exactly the three "View on GitHub" links on `index.html` (other graphite fills, such as the rail marker, the timeline brush and the progress fill, are not buttons or links)

### Requirement: No third-party requests and no cookies
Every resource a page loads SHALL come from the site's own origin. The site SHALL set no cookies and use no analytics, tracker, embed, web storage or network API in its script.

#### Scenario: Request log
- **WHEN** `http://127.0.0.1:8787/halo/` is loaded in a browser and scrolled to the end
- **THEN** every entry of `performance.getEntriesByType('resource')` has the origin `http://127.0.0.1:8787` and `document.cookie` is empty

### Requirement: Colors from tokens
Every color in the site's HTML, CSS and JavaScript SHALL be a custom property from the generated `website/assets/tokens.css`, except the two `theme-color` values (equal to `ground` light and dark) and byte-identical brand image copies. Light and dark SHALL follow `prefers-color-scheme`, High Contrast values SHALL apply under `prefers-contrast: more`, and the hero plate and the notch island SHALL use Lydite values in both schemes.

#### Scenario: Dark appearance
- **WHEN** the page is shown with `prefers-color-scheme: dark`
- **THEN** the body background computes to `rgb(16, 20, 18)` and the hero plate looks the same as in light

#### Scenario: Gold only for listening and provenance
- **WHEN** every element whose computed color or background uses `gold-ink`, `gold-wash` or a gold mark image is listed after all demos finish
- **THEN** each one is a hallmark, a citation anchor, a cited span, the listening meter, the recording dot or a mark, and none is a button other than a citation anchor, a link, a selection, a rail marker, a brush, a progress fill, a graph node or edge, or "on this Mac" place text

### Requirement: Self-hosted fonts
Archivo and Martian Mono SHALL be served from `website/assets/fonts/` with their OFL license files, and SF Pro and New York SHALL come from system font stacks only; no font SHALL be loaded from another origin and no Apple font SHALL be bundled.

#### Scenario: Font files
- **WHEN** the page's font requests are listed
- **THEN** they are the two files under `assets/fonts/` and both OFL files are linked from the footer

### Requirement: Motion rules
Animations SHALL change only `transform`, `opacity`, SVG `stroke-dashoffset` and `clip-path`, with the durations and curves of `tokens.json` and no overshoot; no transition SHALL exceed 280 ms, except the meter tracks and the linear fills that depict elapsed time (processing and progress). There SHALL be no scroll listener, scrubbing, parallax, glow, shimmer, pulse, marquee or particle effect. Animated SVG node groups SHALL scale about their own centers.

#### Scenario: Animated properties
- **WHEN** the keyframes of every animation returned by `document.getAnimations()` during a full scroll of the page are collected
- **THEN** they set only `transform`, `opacity`, `strokeDashoffset` and `clipPath`, and every animation longer than 280 ms is a meter track or a linear processing or progress fill

### Requirement: Only the demonstrations move
Headlines, body copy and plates SHALL be static at first paint; only the demonstrations inside the plates SHALL animate.

#### Scenario: Copy is static
- **WHEN** the page loads with motion allowed and is scrolled to any section
- **THEN** that section's headline and body copy are at full opacity before its demonstration plays

### Requirement: Play on entry, rest after
A demo SHALL play once when 40 percent of it, or 90 percent of the viewport height for a taller plate, is visible. A demo that leaves view completely before it finished SHALL cancel and reset, and play again on re-entry. When a demo finishes, its animations SHALL be cancelled so the authored end frame shows with no animation attached. At rest no animation, timer or `requestAnimationFrame` callback SHALL run.

#### Scenario: Nothing runs at rest
- **WHEN** every demo on the page has finished playing
- **THEN** `document.getAnimations().length` is 0 and no timer is pending

#### Scenario: Reset when out of view
- **WHEN** the Meetings demo is playing and the visitor scrolls until it is fully out of view, then back
- **THEN** its animations are cancelled when it leaves and it plays again from its start frame on re-entry

#### Scenario: Smooth playback
- **WHEN** a performance observer records long tasks while each demo plays in Chrome
- **THEN** no long task over 50 ms is recorded

### Requirement: Finished demos keep their state
A finished demo SHALL stay at its end frame, keeping what the visitor changed, until the visitor presses Replay. When the page is hidden, running demos SHALL jump to their end frames and nothing SHALL replay on return. Live controls SHALL act on elements with no animation attached.

#### Scenario: Finished demo keeps its state
- **WHEN** the visitor moves the graph timeline to 90 days after the Second brain demo finished, scrolls it out of view, switches tabs and returns
- **THEN** the graph still shows 90 days and nothing replays

#### Scenario: Live controls after autoplay
- **WHEN** the Second brain demo has finished and the visitor presses the 90 days preset
- **THEN** the opacity of nodes that enter or leave visibly changes

### Requirement: Skip while playing
While a demo plays, its corner control SHALL read "Skip" and jump the demo to its end frame when pressed; once the demo is done the control SHALL read "Replay".

#### Scenario: Skip
- **WHEN** the Meetings demo is playing and the visitor presses its corner control, which reads "Skip"
- **THEN** the demo jumps to its end frame and the control reads "Replay"

### Requirement: Reduce Motion and no JavaScript
Under `prefers-reduced-motion: reduce`, and when JavaScript does not run, every demo SHALL show its finished end frame on load, the hero turn SHALL be skipped, and the meters SHALL show a static stepped frame. Under Reduce Motion every transition SHALL be an opacity change of 120 ms with no transform, Replay SHALL be hidden, and the live controls SHALL stay visible and keep working. Without JavaScript, Replay and the live controls SHALL be hidden.

#### Scenario: Reduce Motion end frames
- **WHEN** the page loads with `prefers-reduced-motion: reduce`
- **THEN** the hero shows the typed line and its hallmark, the meeting summary shows its anchors and the washed 00:19 span, the graph is settled, Ask shows the Undo button, and no transform animation runs

#### Scenario: Live controls under Reduce Motion
- **WHEN** the page loads with `prefers-reduced-motion: reduce` and the visitor presses Undo in Ask, then a graph preset
- **THEN** both are visible and work, with 120 ms opacity changes, and no Replay control is visible

#### Scenario: No JavaScript
- **WHEN** the page loads with JavaScript disabled
- **THEN** every demo shows its end frame and no Replay button or live control is visible

### Requirement: Script and motion classes
The inline head script SHALL mark the page with one class whenever JavaScript runs and a second class only when Reduce Motion is off; demo start frames SHALL depend on the second class and live controls on the first. Turning Reduce Motion on mid-session SHALL remove the second class and finish every demo. If `site.js` fails to arm, every demo SHALL fall back to its end frame within 3 seconds.

#### Scenario: Reduce Motion turned on mid-session
- **WHEN** a demo is playing and the visitor turns on Reduce Motion
- **THEN** the demo jumps to its end frame and its live controls stay visible

#### Scenario: Script fails
- **WHEN** `site.js` fails to load
- **THEN** within 3 seconds every demo shows its authored end frame

### Requirement: Push-to-talk shown truthfully
In every dictation demo the target field SHALL stay empty while the key is held, spoken words SHALL appear only in a "Said" lane outside the window mock, and the text SHALL land in one piece after release.

#### Scenario: Hold then release
- **WHEN** the Hold step plays
- **THEN** the composer contains no text until the Let go step's release, and the hallmark "0.38 s" stamps after the text lands

### Requirement: Truthful processing fill
At release the upper lobe SHALL wind to full while the lower lobe drains to its ghost; processing SHALL appear 150 ms after release and fill the lower lobe linearly for the rest of the hallmark's stated latency, so no lobe goes full, ghost and full again. The hallmark figure and the fill duration SHALL come from the same `data-latency-ms` value.

#### Scenario: No flicker at release
- **WHEN** the hero's release is sampled every 30 ms
- **THEN** the lower lobe only drains, then fills once over 230 ms, and the hallmark reads "0.38 s"

### Requirement: Hero demonstration
The hero SHALL show the glossy mark on a Lydite plate turning 180 degrees once per page load, then a press of a drawn fn key, the gold drawing on and following a scripted level while listening, the truthful processing fill, a sentence landing in the field and a hallmark stamping "on this Mac · Parakeet · 0.38 s". The hero copy SHALL be painted at first paint and never animated.

#### Scenario: Replay skips the turn
- **WHEN** the visitor presses the hero's Replay
- **THEN** the sequence plays again from the key press without the 180 degree turn

### Requirement: Dictation scene
At viewports at least 1024 px wide and 700 px tall the dictation plate SHALL be sticky beside three step blocks (Hold, Let go, Lands) whose active step is chosen by an observer, with an ink active step, ink-3 inactive steps and a graphite rail marker. Scrolling back SHALL show the active step's end frame without reverse playback. Below that size the steps SHALL be a static list followed by one plate that plays them as one timeline (the end frame under Reduce Motion).

#### Scenario: Step activation
- **WHEN** the visitor scrolls the Let go step block to the middle of the viewport at 1440 by 900
- **THEN** the rail marker moves to step 2 and the Let go timeline plays from the Hold end frame

#### Scenario: Phone layout
- **WHEN** the page is 390 px wide
- **THEN** no element in the dictation section is sticky and the plate follows the three steps

### Requirement: Sticky plate fits the viewport
The sticky dictation plate SHALL be centered in the viewport with a fixed height and SHALL NOT change height between steps.

#### Scenario: Short desktop viewport
- **WHEN** the page is 1024 by 700 and the dictation scene is stuck
- **THEN** the whole plate, including its bottom edge, is inside the viewport in every step

### Requirement: Text lands where you type
The Lands step SHALL show each destination receiving text: tiles that rise empty with a caret and then receive their text in one piece, a document receiving a list after the Said lane shows its spoken form, a terminal with the text pasted and the note "Pasted. Return not pressed.", and the notice "No text field. Saved to Dictations and Today."

#### Scenario: Lands tiles
- **WHEN** the Lands step finishes
- **THEN** the three tiles are visible, the Said lane reads "agenda for friday one pricing two launch dates", and the terminal tile shows the caret still on the pasted line

### Requirement: Meetings demonstration
The meetings demo SHALL show the bar's meeting state with a solid gold dot and "Recording", two-track turns forming in caption chunks with timestamp and speaker gutters (each turn starting after the previous turn's last chunk), the bar stopping, a summary streaming in New York with gold-ink citation anchors and one hallmark, and a cited span washed in gold-wash. After playing, each anchor SHALL be a button that washes its own span.

#### Scenario: Anchor moves the wash
- **WHEN** the visitor activates the 02:31 anchor after the demo finished
- **THEN** the 02:31 transcript span is washed in gold-wash and the 00:19 span is not

### Requirement: The human and machine seam
At the end of the meetings demo a user edit SHALL change a next step's due date from Friday to Thursday, typed in SF Pro, and the edited line SHALL switch from New York to SF Pro with the caption "Edited by you · 11:05".

#### Scenario: Edited line
- **WHEN** the meetings demo finishes
- **THEN** the next step reads "Write up the data-residency answer, due Thursday." in the system sans serif and the other summary lines stay in the serif

### Requirement: Second brain demonstration
The second brain demo SHALL show a link typed in a note with an autocomplete popover, a new graph edge, a selection with neighbors in ink and others dimmed to 0.3, a Connections row ending in a gold-ink anchor (non-interactive text), and a timeline strip whose presets, During and As of modes and two range thumbs filter nodes and edges by their validity months, read from the HTML. The graph canvas SHALL contain no gold.

#### Scenario: As of
- **WHEN** the visitor selects As of with the end at Sep 30
- **THEN** "Annual first" is hidden, "Monthly first" is shown and the caption reads "As of Sep 30"

### Requirement: Graph on phones
Below 560 px of plate width the graph SHALL be 300 px tall and only the selected node, its neighbors and the decision nodes SHALL be labelled.

#### Scenario: 390 px graph
- **WHEN** the page is 390 px wide and the Second brain demo has finished
- **THEN** no two graph labels overlap and unlabelled nodes are named in the hidden "Graph as list"

### Requirement: Operable timeline
After the second brain demo plays, its timeline strip SHALL be operable by pointer, touch and keyboard, with thumbs named "Window start" and "Window end" that expose their dates as value text, SHALL announce the range in an `aria-live` readout only for visitor input (not during the autoplay), and SHALL keep a visually hidden "Graph as list" in sync with the filter.

#### Scenario: Keyboard brush
- **WHEN** the start thumb has focus and the visitor presses the Left Arrow key
- **THEN** the window grows by one step, newly valid nodes enter and the readout updates

### Requirement: Ask demonstration
The Ask demo SHALL show a question, an evidence row before any answer text, an answer in New York citing a meeting moment (00:19) and a note version (11:05), a source preview with a cited span, one hallmark, a tool row marked "on this Mac", and a recorded change with an Undo button. The autoplay SHALL NOT press Undo; a visitor's Undo SHALL revert the change and offer Redo, with focus moving to Redo, and Redo SHALL move focus back to Undo.

#### Scenario: Undo by the visitor
- **WHEN** the visitor presses Undo after the Ask demo finished
- **THEN** the diff line is struck and removed, the row reads "Undone. Pricing review is back to how it was." with a Redo button, and Redo has focus

### Requirement: Ask citation anchors
Each Ask anchor SHALL be a button that switches the source preview to its source: the meeting span for 00:19 and the edited note version for 11:05.

#### Scenario: Anchor shows the note version
- **WHEN** the visitor activates the 11:05 anchor in the answer
- **THEN** the source preview shows the edited Pricing review note line with "due Thursday" on gold-wash

### Requirement: Bar and notch demonstration
The bar and notch demo SHALL show a stylized screen with an abstract notch and the floating bar at true size, and SHALL play in sequence, never both at once: the bar in Listening, Writing and Typed with the island hull at rest; then the island in Listening, Writing and its Strike showing "0.38 s" in ink-2, with the bar absent and the caption "Around the notch"; then the bar in Listening, ending Paused. No bezel, camera, keyboard, device outline or menu bar SHALL be drawn.

#### Scenario: Resting frame
- **WHEN** the autoplay finishes
- **THEN** the bar reads "Paused 00:41" with Resume, the island draws nothing beyond its hull, and no timer ticks

#### Scenario: One indicator at a time
- **WHEN** the autoplay is sampled at any moment
- **THEN** the bar and the island are never both showing a dictation state

### Requirement: Bar state strip
Under the stage a static strip of seven true-size specimens (Warming up; Listening, captioned "Live while you speak"; Paused; Writing; Recording, captioned "Meetings stay in the bar."; Couldn't type here; the island in Listening, captioned "Around the notch") SHALL show every state at rest. The specimens SHALL NOT be controls and SHALL NOT move or tick; their drawn art SHALL be hidden from assistive technology and their state labels SHALL stay readable text.

#### Scenario: Static strip
- **WHEN** the visitor tabs through the bar and notch section
- **THEN** focus reaches only the section's Replay control, and no strip specimen animates

### Requirement: On this Mac demonstration
The On this Mac section SHALL show a rule-separated ledger of roles, model ids and "on this Mac" (as ink-2 place text, not gold), a swapped-in model row that is checked before it becomes ready while the in-use model does not change, and a confirmation block with the "leaves this Mac: tracker.example.com" cartouche that ends without running anything. The features page SHALL NOT name the cleanup model.

#### Scenario: Nothing runs
- **WHEN** the On this Mac demo finishes
- **THEN** the confirmation block is visible with "Run once" and "Cancel" and no further row appears

### Requirement: Responsive layout
The site SHALL lay out from 360 to 2560 px wide with no horizontal scroll, demos SHALL never scale above 1:1, text SHALL never render below 11 px, touch targets SHALL be at least 44 px, nothing SHALL depend on hover, and there SHALL be no sticky bottom banner.

#### Scenario: Narrowest phone
- **WHEN** each page is loaded at 360 by 740
- **THEN** `document.documentElement.scrollWidth` equals the viewport width

### Requirement: Accessible demonstrations
Each demo plate SHALL be a `figure` with a visually hidden `figcaption` that says what it shows, animated decoration SHALL be hidden from assistive technology, every live control SHALL be a labelled button or input reachable by keyboard with a visible 2 px graphite focus ring, and every page SHALL have one `h1`, `lang="en"` and landmarks.

#### Scenario: Keyboard path
- **WHEN** the visitor tabs through the page
- **THEN** focus reaches the nav link and button, each Replay or Skip control, the meeting citation anchors, the graph thumbs, presets and modes, the Ask citation anchors and Undo or Redo in reading order, each with a visible focus ring and an accessible name that says what it does (for example "Show 00:19 in the transcript"), and never an element inside an `aria-hidden` container

### Requirement: Honest content
The site SHALL describe only features recorded in the synthesis or research report 14, SHALL show figures only inside demo hallmarks and demo UI with the footer line saying they are examples and not measurements, SHALL NOT use the words "open source", and SHALL NOT name or compare competitors or third-party apps on the features page.

#### Scenario: Footer disclosure
- **WHEN** the footer is read
- **THEN** it contains "The demonstrations on this page are illustrations; the figures in them are examples, not measurements." and "This page sets no cookies and loads nothing from other sites."

### Requirement: No overclaiming
The features page SHALL NOT promise more than the design: dictation works "in the apps you already type in", notes have "version history", notes and meetings export "as plain Markdown", answers cite "the passages" they come from, the recording indicator is in the bar or the menu bar, and the page SHALL disclose automatic update checks.

#### Scenario: Overclaim phrases
- **WHEN** `index.html` is searched for "any app", "full version history", "every claim", "take everything out" and "the whole time"
- **THEN** there is no match, and the On this Mac body mentions update checks

### Requirement: Metadata, icons and 404
Every page SHALL have a title, a description, an absolute canonical URL under `https://camkeith.github.io/halo/` (except the 404 page, which is `noindex`), Open Graph and Twitter card tags with an image made from Halo's banner, two `theme-color` values for light and dark, a favicon and an apple-touch-icon made from Halo's icon. `404.html` SHALL use the same nav and footer and a base of `/halo/` so its assets load at any missing path.

#### Scenario: Missing page
- **WHEN** a missing path under `/halo/` is requested from GitHub Pages
- **THEN** the 404 page renders with its styles, fonts and a link back to `index.html`
