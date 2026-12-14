# Spec Delta: notch-presentation

## Purpose

Defines what the notch island shows in each state, how it moves between states, how it reacts to the pointer, how it shows the last dictation without exposing words it should not, and its accessibility, Reduce Motion, energy and latency behaviour.

## ADDED Requirements

### Requirement: Nothing at rest
At rest the island SHALL draw nothing and SHALL run no display link, timer, poll or mouse monitor; the only cost SHALL be one tracking area on the housing-sized sensor.

#### Scenario: Idle Mac
- **WHEN** no dictation, notice or pointer interaction is in progress
- **THEN** nothing is drawn at the notch and Halo has no island timers, display links or event monitors installed

### Requirement: Aware on a deliberate reach
When a pointer slows over the housing, the notch SHALL lean out 10 pt on each side and down to the menu bar's lower edge on the `detent` spring, with no content, sound or haptic; it SHALL retract 100 ms after the pointer leaves. A pointer sweeping along the menu bar SHALL NOT trigger it. While a P2 notice is unresolved, Aware SHALL show that notice's compact form instead of the empty lean.

#### Scenario: Sweep along the menu bar
- **WHEN** the pointer crosses the notch horizontally faster than 150 pt/s
- **THEN** nothing is drawn

#### Scenario: A missed problem is still there
- **WHEN** H2 "Halo can't hear the Fn key." showed compact while the user was away and the user then reaches for the notch
- **THEN** Aware shows the badged ink-3 mark and the `fn` glyph

### Requirement: Opening needs fresh intent
The dial SHALL open on a 300 ms dwell, a slow-pointer rest commit, a click, or the "Show Halo Controls" shortcut. Aware, the dwell and the rest commit SHALL be armed only by pointer motion inside the sensor or a Halo target that arrives after the latest shape or state change; a change not caused by the pointer SHALL disarm them until the pointer leaves and returns. The hub SHALL never open on hover.

While compact capture wings show, the dial SHALL open only on click or shortcut, not on dwell.

#### Scenario: Parked pointer through a dictation
- **WHEN** the pointer rests at the top centre without moving while a push-to-talk dictation runs through Ready and rest
- **THEN** no dial opens

#### Scenario: One fresh move re-arms
- **WHEN** the pointer then moves inside the housing and rests for 300 ms
- **THEN** the dial opens

### Requirement: Compact states acknowledge hover
When an armed pointer enters the housing or the free part of a compact wing, the notch SHALL acknowledge hover without glow, scaling or overshoot. A compact notice SHALL lean out 6 pt per side and deepen to T. Compact capture wings SHALL deepen to T + 6 on entry into their base silhouette, and the added area SHALL pass clicks through. When T equals H, both SHALL draw a 1 pt `border-dark` lower edge.

#### Scenario: Hover over a compact notice
- **WHEN** an armed pointer enters the housing while L1 "Recovered 1 dictation." shows compact
- **THEN** the wings widen by 6 pt per side, the shape reaches the menu bar's lower edge, and the tray glyph cross-fades to `chevron.down`
- **AND** the acknowledgement reverses 100 ms after the pointer leaves

#### Scenario: Hover over compact capture wings
- **WHEN** an armed pointer enters the base silhouette of the compact capture wings
- **THEN** the wings deepen once, hold while the pointer stays within the grown silhouette, and contract once on exit without following the pointer
- **AND** the trailing reading lifts from ink-2 to ink except the paused timer, which remains dimmed and readable

### Requirement: The live mark in the leading wing
During a dictation the leading wing SHALL show the same live thick-hourglass mark the floating bar draws, over a 45 percent ghost on black: Warming draws the ribbon on from the waist; Listening fills the hourglass from the bottom with the smoothed loudness; Paused freezes, fades to ink-3 over 180 ms and adds the pause badge; Writing shows an ink-3 hourglass with one gold streak looping the figure-eight after 150 ms, holding the fill until then.

#### Scenario: A sub-second result does not flicker
- **WHEN** processing finishes 120 ms after the key is released
- **THEN** no gold streak is drawn and the mark goes from the held fill to Ready

### Requirement: Ready lands into the housing
On insertion the mark SHALL fill the lower lobe and turn 180 degrees in 240 ms, the trailing wing SHALL stamp the latency figure in ink-2 when "Show the latency after each dictation" is on, the result SHALL hold 240 ms, and the wings SHALL land into the housing over 180 ms with their readings fading before they reach it. Ready SHALL be the only success signal.

#### Scenario: Insert into a field
- **WHEN** a dictation is inserted into Notes with the latency setting on
- **THEN** the lower lobe fills, the mark turns once, "0.38 s" appears in ink-2, and the wings land with no notice

### Requirement: One trailing reading during capture
During capture the trailing wing SHALL show one reading, and SHALL stay empty until the focused-field read returns (a read that times out leaves it empty until the timer): the destination glyph (`character.cursor.ibeam` into a field, `tray.and.arrow.down` when saving to Dictations) for the first 5 s, then the `mm:ss` timer in ink-2 (`h:mm:ss` from an hour, which fits the capturing wing); after 2.5 s of digital silence `mic.slash`; while paused, the frozen timer.

#### Scenario: No text field
- **WHEN** a dictation starts with no focused text field and history on
- **THEN** the trailing wing shows `tray.and.arrow.down` for 5 s and then the timer

#### Scenario: A dictation settles without a text field
- **WHEN** a dictation settles with words but no focused text field
- **THEN** the notice and dial only claim a save if that session's transcript committed to Dictations, and only that notice offers Open in Dictations
- **AND** if nothing was saved, they only claim a copy if the clipboard accepted the text; if neither succeeded, the notice reports that the copy failed and the words remain available through Paste Last Transcript

#### Scenario: Hover during pause or writing
- **WHEN** the pointer enters or leaves the capture wings while dictation is paused or Halo is writing
- **THEN** the frozen elapsed timer stays visible at the same reading

#### Scenario: Gold stays in its lane
- **WHEN** any island state is rendered
- **THEN** gold appears only in the live listening fill, the Writing streak, the Ready fill and the hallmark

### Requirement: The hotkey always wins
The first wing frame SHALL appear within two display frames of the dictation key, whatever the island is showing, including with a 500 ms main-thread stall injected right after the hotkey handler. A visible notice, dial or hub SHALL retract on the same frame, and no transition SHALL delay capture.

#### Scenario: Hotkey while the dial is open
- **WHEN** the user presses the dictation key with the dial open and the pointer outside it
- **THEN** the leading mark switches to Warming or Listening on the first frame and the body retracts to the 299 pt capture shape

### Requirement: Showing Halo again shows the dictation as it is now
While Hide Halo or Hide While Presenting hides the island, the dictation SHALL go on, and the island SHALL track its state without drawing. When the island shows again it SHALL show the capture the dictation is in at that moment: rest when the dictation ended, was cancelled or was inserted while hidden (no Ready flourish), and Listening or Paused when it is still running.

#### Scenario: Dictation ends while hidden
- **WHEN** the user hides Halo while listening, the dictation is inserted or cancelled, and the user chooses Show Halo
- **THEN** the island is at rest, with no capture wings

#### Scenario: Pause while hidden
- **WHEN** the user hides Halo while listening, pauses, and chooses Show Halo
- **THEN** the island shows the paused capture

### Requirement: One spring, from the current state
Every shape change SHALL animate w, d, e and r together on one spring without crossing a target it is approaching, starting from the current position and velocity, never from the last target. The base timings are `detent` 0.16 s, `morph` 0.28 s, `unfold` 0.32 s for expanding and `retract` 0.22 s for collapsing. An interrupted transition may shorten the shared spring response to preserve the target bound without resetting velocity.

#### Scenario: Hover exit mid-open
- **WHEN** the pointer leaves 120 ms into an open
- **THEN** the shape bends back from its current size and velocity, with no jump and no frame narrower than the housing

### Requirement: Content arrives after the hull
When a shape expands, its content SHALL be laid out once at its final position and fade in with a 2 pt rise over 140 ms in two groups, at 60 ms (the controls row or the notice's text and buttons) and 100 ms (the rest); the body SHALL take clicks from 242 ms and never sooner than 300 ms after a layout swap. Closing SHALL fade content over 100 ms and retract the hull from 40 ms.

#### Scenario: Early click is ignored
- **WHEN** the user clicks where Paste will be 150 ms after the dial starts to open
- **THEN** nothing is pasted

#### Scenario: Click after the gate opens
- **WHEN** the user clicks Paste 242 ms after the dial starts to open, with no layout swap in the last 300 ms
- **THEN** the click reaches Paste

### Requirement: Closing and hover guards
An unpinned dial SHALL close 240 ms after the pointer leaves its shape and 10 pt keep zone, or at once on a click outside or on a covered band. It SHALL NOT reopen by hover for 400 ms after a pointer-driven close. Aware and hover open SHALL NOT begin while a pop-up menu is on screen or a mouse button is held. At sensor-only rest, a fresh housing re-entry with the pop-up closed SHALL reset the menu guard without polling.

#### Scenario: Leaving the dial
- **WHEN** the pointer leaves an unpinned dial and its keep zone and stays out for 240 ms
- **THEN** the dial closes, and returning within 400 ms does not reopen it by hover

#### Scenario: The hover wake starts after the exit grace
- **WHEN** the queued wake starts after the unpinned dial's exit grace has elapsed and the pointer is still outside
- **THEN** the dial closes on that wake using the original pointer exit time

#### Scenario: Leaving at the screen's top edge
- **WHEN** the pointer leaves the keep zone at the screen's top edge
- **THEN** Halo counts an exit only after two outside samples

#### Scenario: Menu open
- **WHEN** a menu bar menu is open and the pointer passes over the notch
- **THEN** neither Aware nor the dial appears

#### Scenario: Return after closing a menu
- **WHEN** the pop-up closes with the pointer parked over the housing
- **THEN** hover stays disarmed and no timer runs; a later housing re-entry checks for a pop-up again and re-arms hover if none is open

### Requirement: The last dictation's words in the dial
The dial SHALL show the last dictation's words and hallmark when opened by a click or the shortcut, and on hover only within 120 s of that dictation; later hovers SHALL open the short layout with the destination and time. Within 120 s the meta row SHALL start with the outcome of a non-inserted dictation ("Copied, not typed", "Saved to Dictations", "Not inserted", "Not transcribed", or "Cancelled, not typed" after Esc kept the words, with Paste available).

#### Scenario: Cancelled dictation
- **WHEN** the user pressed Esc during a dictation, the words were kept for Paste Last, and the user opens the dial within 120 s
- **THEN** the meta row starts with "Cancelled, not typed" and Paste is in slot 2

#### Scenario: Old words on hover
- **WHEN** the user hovers the notch 5 minutes after a dictation
- **THEN** the short layout opens with "Slack · 14:02" and no words

### Requirement: Words that must not show
The dial SHALL never show the words of a dictation that a password field refused, and SHALL drop the words of a dictation the user deleted at once. Text longer than two lines SHALL be cut at a word boundary, with its full text in the help tag and VoiceOver label.

#### Scenario: Password field
- **WHEN** the last dictation ended with the password-field outcome and the user clicks the notch
- **THEN** the short dial shows "Not typed into a password field", no words, and no Paste, Copy or Undo AI Edit

#### Scenario: Deleted in Dictations
- **WHEN** the user deletes the last dictation in Dictations and then clicks the notch
- **THEN** the dial shows no dictation text and slots 2 to 4 are empty

### Requirement: The notch hallmark
The dial's hallmark SHALL be the real cartouche with the 14 pt gold mark and the text "on this Mac · <engine> · <seconds>" in Martian Mono 11 at width 75, naming the engine that produced the words, and SHALL fit the 296 pt content width for every engine name with a five-character figure. The cleanup model SHALL appear in its help tag and VoiceOver label, not in the visible line.

#### Scenario: Longest engine
- **WHEN** the hallmark is measured for "Parakeet TDT v2 · 12.40 s"
- **THEN** its width is at most 296 pt and nothing is truncated

### Requirement: Reduce Motion
With Reduce Motion on, every shape change SHALL cross-fade the settled target shape in 120 ms with nothing travelling or growing; the compact hover acknowledgement SHALL cross-fade its shape together with a 1 pt `border-dark` lower edge; content SHALL fade 120 ms without a rise or groups; the listening mark SHALL use the still listening glyph; Writing and Ready SHALL be stills with no streak and no turn.

#### Scenario: Opening with Reduce Motion
- **WHEN** Reduce Motion is on and the user clicks the notch
- **THEN** the dial appears by a 120 ms cross-fade with no spring path

### Requirement: Accessibility of the island
The panel SHALL expose one accessibility group "Halo" whose value is the current state and destination. Nothing SHALL be set below 11 pt and no mark below 14 pt. Under Increase Contrast the hallmark SHALL use high-contrast gold, a 1 pt `border-hc-dark` keyline SHALL run below the content top, and Aware SHALL carry a 1 pt `border-hc-dark` lower edge. Pointer-only reveals SHALL NOT be announced.

#### Scenario: VoiceOver reads the state
- **WHEN** VoiceOver inspects the panel during a toggle dictation into Slack
- **THEN** it reads "Halo" with the value "Listening, into Slack"

### Requirement: Energy budget
Settled shapes SHALL cause no window server updates; the listening meter SHALL use at most 2 percent of a core while voiced and pause after 300 ms of silence; the island SHALL use no extended dynamic range, blur, offscreen pass or per-frame shadow.

#### Scenario: Static dial
- **WHEN** the dial has been open and still for 60 s
- **THEN** no layer of the island animates and no display link runs

### Requirement: Latency signposts
Halo SHALL emit `notchFirstFrame`, `notchOpen` and `notchHubOpen` signposts in the `latency` category. A hover commit or click SHALL reach the first dial frame in under 16 ms and a Recent click SHALL show shelf rows in under 100 ms.

#### Scenario: Measured open
- **WHEN** the dial is opened 50 times by click on this Mac
- **THEN** the p95 of `notchOpen` is under 16 ms
