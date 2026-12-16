# Spec Delta: notch-island

## Purpose

Defines how Halo presents dictation and meeting capture in a black island that grows out of the hardware notch on notched Mac displays: what it shows in each capture state, how each dictation ends, how the user reaches it with the pointer or a drag, how it shares the menu bar, when it yields to the floating bar, and its focus, accessibility and energy guarantees.

## ADDED Requirements

### Requirement: Surface selection
Halo SHALL use the notch island only when the built-in display has a camera notch at least 20 pt tall, the Mac's model identifier is on Halo's allowlist of known notched models, and either "Show Halo in" is Automatic with the pointer on that display or it is Notch. Otherwise it SHALL show the same states in the floating bar, placed by the bar's own rule. Halo SHALL never draw a notch-like shape on a display without a notch, nor beside or over a hardware Dynamic Island.

#### Scenario: Notched built-in display
- **WHEN** the setting is Automatic, the Mac is an allowlisted notched model, the pointer is on its built-in display and the user presses the dictation hotkey
- **THEN** the island appears around the notch and the floating bar does not appear

#### Scenario: External display
- **WHEN** the setting is Automatic and the pointer is on an external display without a notch
- **THEN** the floating bar appears on the external display and no shape is drawn at its top

#### Scenario: Notch setting with the pointer on an external display
- **WHEN** the setting is Notch, the Mac is an allowlisted notched model and the pointer is on an external display
- **THEN** the island is used on the built-in display

#### Scenario: Clamshell
- **WHEN** the built-in display is closed and only external displays are connected
- **THEN** the floating bar is used

#### Scenario: Hardware Dynamic Island
- **WHEN** Halo runs on a Mac whose built-in display has a hardware Dynamic Island instead of a notch
- **THEN** the floating bar is used and nothing is drawn near the system island

#### Scenario: Unknown model with a notch-like inset
- **WHEN** the Mac's model identifier is not on the allowlist and its built-in display reports a 32 pt top safe-area inset with auxiliary areas
- **THEN** the floating bar is used and no island is drawn

#### Scenario: User prefers the floating bar
- **WHEN** the user sets "Show Halo in" to Floating bar
- **THEN** capture state appears in the floating bar on every display, including the notched one

### Requirement: Surface switches wait for a state boundary
A change of surface (island or floating bar, or a different display) SHALL take effect only at the next state boundary and never during an utterance.

#### Scenario: Display changes mid-utterance
- **WHEN** the pointer moves to another display while the user is speaking
- **THEN** the surface stays where it is until the dictation ends, and the next dictation uses the surface for the new display

### Requirement: Invisible and idle at rest
When nothing is capturing and the pointer is not reaching for it, the island SHALL draw nothing and SHALL run no animation, display link, timer, poll or event monitor. Its hover sensor SHALL lie entirely within the camera housing rectangle, so the hardware notch and the menu bar beside and below it look exactly as they do without Halo.

#### Scenario: Idle Mac
- **WHEN** Halo is running, nothing is capturing and the pointer is away from the notch
- **THEN** no pixel beside or below the notch differs from a Mac without Halo, and the island uses no measurable CPU

### Requirement: Merges with the hardware
The island SHALL be filled opaque black (`#000000`) in both system appearances, SHALL use the dark Touchstone tokens for everything inside it, SHALL use no glass, blur or translucency in its hull, and SHALL overdraw the housing by 1 pt per side. Nothing SHALL be drawn inside the camera housing rectangle, because those pixels are hidden from the eye but present in screenshots and screen shares.

#### Scenario: Light appearance
- **WHEN** macOS is in light appearance and Halo is listening
- **THEN** the island is black with dark-token inks and matte dark gold, not a light plate

#### Scenario: Screenshot during capture
- **WHEN** the user takes a full-screen screenshot while Halo is listening
- **THEN** the area inside the camera housing rectangle is plain black in the capture

### Requirement: Gold only for listening and provenance
Gold SHALL appear in the island only for the live or processing ribbon and the lower chamber (warming, listening, always-on, processing, the Strike), the meeting dot while recording, and the dial hallmark. Gold SHALL never appear while paused (dictation or meeting), on the struck latency figure, on the peek, on hover, on any button (including Dictate and Insert), on notices, faults, the drop well, the destination glyph, or any keyline or polish line.

#### Scenario: Hover without capture
- **WHEN** nothing is capturing and the user opens the dial with the pointer
- **THEN** no gold is visible except the hallmark of the last dictation, if one is shown

#### Scenario: Fault
- **WHEN** a dictation fails
- **THEN** the gold leaves the ribbon, and the fault badge and notice use the semantic warning, error or info color, never gold

### Requirement: Capture wing widths
While capturing, the island SHALL extend beside the notch by 56 pt per side for dictation states (warming, listening, paused, processing, the Strike, faults), by 72 pt per side for a meeting and for meeting plus dictation, by one 40 pt leading wing for always-on, and by one 24 pt wing for a settled meeting, subject to the menu bar coverage rules.

#### Scenario: Meeting wings
- **WHEN** a meeting recording starts
- **THEN** the island extends 72 pt on each side of the notch

### Requirement: Width is stable while speaking
The island's outline SHALL NOT change while the user is speaking, except once when a dictation timer passes 59:59.

#### Scenario: Speaking does not resize
- **WHEN** the user speaks loudly and softly during one dictation
- **THEN** only the ribbon meter changes; the island's outline does not move

### Requirement: Wing content rides out of the housing
Wing content SHALL appear by sliding out from under the camera housing together with the wing's edge, not by fading in, and SHALL slide back under the housing when the wing closes. At no frame during a close (`land` or `retract`) SHALL a lone glyph, or part of one, remain visible on the housing edge: each piece of wing content SHALL be fully transparent before only its farthest glyph remains outside the housing.

#### Scenario: Hotkey from rest
- **WHEN** the user presses the dictation hotkey with nothing capturing
- **THEN** within two display frames the island begins growing 56 pt wings, the mark rides out from under the housing, and the destination appears in the trailing wing once the focused-field read returns

#### Scenario: Strike close leaves no fragment
- **WHEN** the island closes into the housing after a Strike that showed `0.38 s`
- **THEN** no frame shows the trailing `s`, or any part of it, alone on the housing edge

### Requirement: Live ribbon meter
While listening, the leading wing SHALL show the Halo mark as the meter: the upper lobe SHALL follow low-band energy and the lower lobe high-band energy, each lobe drawing from the waist outward on both strands, over the undrawn ribbon shown at 45 % on black. The meter SHALL never use waveform bars, rings or sweeps.

#### Scenario: Speaking
- **WHEN** the user speaks while listening
- **THEN** gold draws outward from the mark's waist in step with the voice, over an undrawn ribbon that measures at least 3:1 at its light stop and at least 1.75:1 at its shadow stop on the black hull

### Requirement: Meter timing and silence
The meter level SHALL rise with a 15 ms attack and fall with a 120 ms release, and voice-to-pixel latency SHALL be at most 45 ms. After 300 ms of input below the noise gate the meter SHALL stop redrawing until input crosses the gate again.

#### Scenario: Silence
- **WHEN** the user stops speaking for more than 300 ms while listening
- **THEN** the meter settles and the island stops redrawing until the user speaks again

### Requirement: Destination and timer readout
For the first 5 s of every dictation the trailing wing SHALL show where the words will go: an I-beam glyph in ink-2 when a text field had focus at the hotkey, or a tray glyph in ink-2 when none did (the words will be saved to Dictations). Then it SHALL cross-fade to the running timer (`mm:ss`, tabular Martian Mono, ink-2), whose digits change without animation. The app's name SHALL appear in the dial and VoiceOver.

#### Scenario: Text field focused
- **WHEN** the user starts dictating with the cursor in a Slack message field
- **THEN** the trailing wing shows the I-beam glyph and VoiceOver announces "Listening, into Slack"

#### Scenario: No text field
- **WHEN** the user starts dictating with no text field focused
- **THEN** the trailing wing shows the tray glyph in ink-2 once the focus read returns, and VoiceOver announces "Listening, no text field, saving to Dictations"

#### Scenario: Long dictation
- **WHEN** a dictation passes 5 s
- **THEN** the destination glyph cross-fades to the timer reading `00:05`

### Requirement: Pending destination
Because the focused-field read is asynchronous, the trailing wing SHALL ride out empty and the destination glyph SHALL cross-fade in when the read returns. If the read times out or is unknown, the trailing wing SHALL stay empty until the timer appears, SHALL never show a glyph the insertion might contradict, and VoiceOver SHALL announce "Listening".

#### Scenario: Focus read returns during the opening
- **WHEN** the focused-field read returns 40 ms after the hotkey with a text field focused
- **THEN** the trailing wing, which rode out empty, cross-fades to the I-beam glyph

#### Scenario: Focus read times out
- **WHEN** the frontmost app does not answer the focused-field read within its 0.1 s deadline
- **THEN** the trailing wing stays empty until the timer appears at 5 s, and VoiceOver announces "Listening"

### Requirement: No-input reading
While listening, if the input stays below the digital-silence threshold (about -60 dBFS) for 2.5 s, the trailing wing SHALL show a `mic.slash` glyph in ink-2, and the dial SHALL show it in the warning color beside an ink label naming the microphone in use. The reading SHALL clear on the first sample above the gate. If the dictation ends with nothing captured, Halo SHALL show a "Halo heard nothing." notice.

#### Scenario: Wrong microphone
- **WHEN** the selected microphone delivers digital silence for 2.5 s during a dictation
- **THEN** the trailing wing shows `mic.slash` in ink-2 and VoiceOver announces "No microphone input from" followed by the microphone's name

#### Scenario: Input returns
- **WHEN** the microphone starts delivering signal again
- **THEN** the `mic.slash` reading disappears on the next sample above the gate

### Requirement: Paused state
When dictation is paused, the gold SHALL leave the mark (static ink-3), a 9 pt pause badge SHALL appear at the mark's lower right, the timer SHALL freeze and dim to ink-3, and the meter SHALL stop. Resuming SHALL restore the live meter from zero.

#### Scenario: Pause and resume
- **WHEN** the user pauses a latched dictation and then resumes it
- **THEN** the island shows the ink-3 mark with the pause badge and a frozen timer while paused, and the live gold meter again after resuming, without changing size

### Requirement: Truthful processing
When work after the key release takes longer than 150 ms, the ribbon SHALL wind to full gold, then dim (light stop 60 %, shadow stop 72 %, each at least 3:1 on black) while the lower chamber fills with solid gold from the bottom at the rate estimated from the real model speed and audio length. The fill SHALL hold at 95 % if the estimate is exceeded and SHALL never loop, creep or restart. Results within 150 ms SHALL show no fill.

#### Scenario: Slow transcription
- **WHEN** processing a 20 s utterance takes about 1 s
- **THEN** the lower chamber fills steadily over about that second with a crisp flat level, with no looping animation

#### Scenario: Fast transcription
- **WHEN** the text lands within 150 ms of the key release
- **THEN** no processing fill is shown and the dictation goes straight to its ending

### Requirement: The Strike trigger
The Strike SHALL play when a read-back within 150 ms of the paste finds the inserted text just before the caret, or when the result is unverified (no readable value, a secure field, an ambiguous or rewritten value, or the budget expires). Only a target whose character count and text around the caret are both unchanged SHALL end in failure. Halo SHALL never read a field's whole value for this.

#### Scenario: Verified insertion
- **WHEN** the user releases the key and the text is read back from the focused field
- **THEN** the Strike plays and VoiceOver announces "Text inserted into Slack, 0.38 seconds"

#### Scenario: Unverifiable target
- **WHEN** the target app does not expose its text to Accessibility
- **THEN** the Strike plays when the paste is dispatched, looking the same as a verified one

#### Scenario: Target rewrites the pasted text
- **WHEN** the target converts the pasted text (for example markdown or smart quotes) so the read-back differs from what Halo pasted
- **THEN** the Strike plays as unverified and no failure notice appears

#### Scenario: Nothing was inserted
- **WHEN** the target's character count and the text around its caret are unchanged at the read-back
- **THEN** the failure ending plays

### Requirement: The Strike sequence
In the Strike outside a meeting, the chamber SHALL complete and the ribbon return to full gold; the struck figure, the measured latency from key release to paste (`0.38 s` under 10 s, `12.4 s` under 100 s, `m:ss` above) SHALL replace the trailing wing's content in ink-2 (the timer's ink, never gold) with a small stamp; everything SHALL hold still for the hold time (240 ms by default); then the wings SHALL slide into the housing in 180 ms. No checkmark, toast or sound SHALL be shown.

#### Scenario: Default Strike
- **WHEN** a dictation is inserted 0.38 s after the key release
- **THEN** the chamber completes in gold, `0.38 s` appears in ink-2 in the trailing wing, everything holds for 240 ms, and the island closes into the notch

### Requirement: Strike hold setting and interruption
The setting "Show the latency after each dictation" SHALL turn the hold off, so the island begins closing 90 ms after the Strike. A hotkey during the hold or the close SHALL stop the close and move the wings back out from where they are, without a jump.

#### Scenario: Hallmark setting off
- **WHEN** "Show the latency after each dictation" is off
- **THEN** the island begins closing 90 ms after the Strike, without the hold

#### Scenario: New dictation during the close
- **WHEN** the user presses the hotkey during the hold or the close
- **THEN** the wings move back out from where they are and the island shows listening

### Requirement: Failure ending
On failure (the target is unchanged after read-back, the paste failed, transcription failed, the microphone was lost, or the model failed) the processing fill SHALL freeze at its last level; after 90 ms the gold SHALL leave, a semantic badge SHALL appear and a notice SHALL drop. The island SHALL NOT close into the housing.

#### Scenario: Could not type
- **WHEN** the paste into Figma fails and the text is copied instead
- **THEN** the fill freezes, the gold leaves, and a notice "Couldn't type into Figma." with "Copied instead." and a Paste action drops below the notch; VoiceOver announces it at high priority

### Requirement: Held dictation ending
When a dictation is held for Paste Last Transcript and nothing was typed or copied (the user switched apps, paused too long, the Mac slept, or the field became a password field), the island SHALL end as a failure with a notice that says why, and SHALL NOT say "Couldn't type into" or "copied instead". Its action SHALL be Paste (Paste Last Transcript), or OK for a password field. VoiceOver SHALL hear the floating bar's sentence at high priority.

#### Scenario: Switched apps while hands-free
- **WHEN** a hands-free or toggle dictation is held because the user switched apps before it was inserted
- **THEN** the notice "Not inserted: you switched apps." with a Paste action drops below the notch, nothing is copied, and VoiceOver says "Not inserted: you switched apps. Use Paste Last Transcript." at high priority

#### Scenario: Paused too long or interrupted
- **WHEN** a dictation is held because it stayed paused too long, or because the Mac slept
- **THEN** the notice is "Paused too long, so not inserted." or "Interrupted by sleep." with a Paste action, and VoiceOver hears the floating bar's sentence ending "Use Paste Last Transcript."

#### Scenario: Password field
- **WHEN** a dictation is held because the field became a password field
- **THEN** the notice "Not typed into a password field." offers OK and no Paste

### Requirement: No-field and cancel endings
When no text field was focused, the chamber SHALL complete, no latency figure SHALL appear, and an info notice "No text field. Saved to Dictations." SHALL drop instead of the close into the housing. On cancel (Esc) or when nothing was heard, the wings SHALL retract with no fill.

#### Scenario: Saved to Dictations
- **WHEN** a dictation completes with no focused text field
- **THEN** the chamber completes, no latency figure appears, and the info notice drops

#### Scenario: Cancel
- **WHEN** the user presses Esc while listening
- **THEN** the ribbon fades as the wings retract into the housing, no fill appears, and VoiceOver announces "Dictation cancelled"

### Requirement: Meeting presentation
While a meeting records, the island SHALL show a solid 8 pt gold dot (no pulse) in the leading wing and the meeting timer (`h:mm:ss`, ink-2) in the trailing wing. During a meeting, dictation SHALL keep the gold dot visible beside the ribbon. Ending a meeting SHALL NOT play the Strike. The word "Recording" SHALL remain available in the dial, the menu bar menu and VoiceOver.

#### Scenario: Meeting starts
- **WHEN** the user starts a meeting recording
- **THEN** 72 pt wings show the gold dot and `0:00:00`, and VoiceOver announces "Recording meeting"

#### Scenario: Dictating during a meeting
- **WHEN** the user dictates during a meeting
- **THEN** the leading wing shows the live ribbon next to the housing and the gold dot beside it, and the meeting timer keeps running

#### Scenario: Dictation inside a meeting is inserted
- **WHEN** a dictation inside a meeting is inserted
- **THEN** the chamber completes, no latency figure appears, the meeting timer is unchanged, and the island returns to the meeting state after the hold

### Requirement: Meeting pause
When a meeting recording is paused, the gold dot SHALL turn ink-3 and gain a 9 pt ink-2 pause badge, a shown meeting timer SHALL freeze in ink-3, the island SHALL NOT change width at the pause itself, and nothing in it SHALL be gold. A dictation in progress SHALL pause with the recording. Resuming SHALL return to the meeting state it came from, keeping the settled placement if the paused island had settled, except that a dictation paused with the recording resumes at full width.

#### Scenario: Pausing a meeting
- **WHEN** the user pauses a meeting recording from the dial
- **THEN** the dot turns ink-3 with a pause badge, the timer freezes in ink-3, no gold remains, and VoiceOver announces "Recording paused"

#### Scenario: Resuming a meeting
- **WHEN** the user resumes the paused meeting
- **THEN** the dot turns gold again, the badge leaves and the timer continues

### Requirement: Paused meeting settles
Because a pause can last as long as the meeting, a paused meeting shown at 72 pt per side SHALL, at the first state boundary 10 s after the pause, take the settled-meeting placement (the long-running wing placement), unless "Keep the meeting timer in the notch" is on and both sides have room.

#### Scenario: Long pause leaves the menu bar
- **WHEN** a meeting has been paused for 10 s at full width with the pointer away from the island, and "Keep the meeting timer in the notch" is off
- **THEN** the frozen timer slides into the housing and only the ink-3 dot with its pause badge remains, in one 24 pt wing on a side known to have room, or in the floating bar with its "Recording" label when no side does

### Requirement: Meeting settles to a dot
After 10 s of a meeting, at a state boundary (the pointer away from the island and no dictation running; otherwise at the next hover exit or dictation end), the island SHALL settle to the gold dot alone in one 24 pt wing, unless "Keep the meeting timer in the notch" is on.

#### Scenario: Meeting settles
- **WHEN** a meeting has recorded for 10 s with the pointer away and no dictation running
- **THEN** the timer slides into the housing and only the gold dot remains, in one 24 pt wing

### Requirement: Always-on presentation
While always-on recording is on, the island SHALL show only a 40 pt leading wing with a static gold dot and no all-day meter (the meter shows on hover), with no trailing wing and no Strike; while it is paused, the wing SHALL show the paused glyph without gold. The wing SHALL NOT be the only surface carrying the word Recording.

#### Scenario: Always-on enabled
- **WHEN** the user enables always-on recording
- **THEN** one 40 pt wing with a static gold dot appears on one side of the notch, nothing appears on the other side, and the compact labelled floating bar stays on screen

### Requirement: Free space beside the notch
Halo SHALL determine the free space on each side of the notch from the frontmost app's menus (including menus right of the notch) and the status items on the island's screen, when the frontmost app changes, capture starts, screen parameters change, and every 5 s while a long-running wing shows. A side not determined SHALL count as having no free space.

#### Scenario: Unknown free space
- **WHEN** the status items' positions cannot be read
- **THEN** the trailing side is treated as full and no long-running wing is placed there

### Requirement: Status-item reads are validated
A status-item read SHALL count only if Halo's own item is among the bounds (its frame, converted to the same top-left global coordinates, matching a bound within 1 pt in x and in width) and no window spans the notch. Any other read SHALL leave the trailing side undetermined.

#### Scenario: One menu-bar-wide window
- **WHEN** the window list reports a single status-level window spanning the whole menu bar, or none at all
- **THEN** the trailing side is unknown and treated as full, not as free

#### Scenario: Halo's own item missing
- **WHEN** the window list returns status-item bounds but none of them matches Halo's own status item
- **THEN** the trailing side is unknown and treated as full

### Requirement: Long-running wing placement
Long-running states (always-on, a settled meeting, a meeting kept at full width, and a paused meeting once it has settled or been kept at full width) SHALL use a wing only where it fits without covering menu titles or status items: the leading side first, else the trailing side, else no wing, with the floating bar and its "Recording" or "Listening" label carrying the state. A wing SHALL move only at a state boundary or a frontmost-app change, at most once per 2 s.

#### Scenario: Crowded menu bar during a meeting
- **WHEN** a meeting settles and neither side of the notch has room for a 24 pt wing
- **THEN** no wing is drawn, the floating bar shows the meeting with its "Recording" label, and every menu title and status item stays visible and clickable

### Requirement: Covered menu items stay clickable
Brief states SHALL keep their wing widths even over menu items, but any menu title or status item a wing covers SHALL still receive clicks, and the island SHALL NOT open from a click on it. A side whose item positions are unknown SHALL be handled as covered.

#### Scenario: Clicking a covered status item
- **WHEN** a 56 pt dictation wing covers part of the first status item and the user clicks that item
- **THEN** the status item receives the click and the island does not open

#### Scenario: Item positions unknown
- **WHEN** the status items' positions cannot be read and a dictation wing extends over that side
- **THEN** a click on that side beside the notch reaches whatever item is there, and the island does not open

### Requirement: Recording consent stays visible
A meeting or always-on capture SHALL always be shown either in an island wing on a side known to be free or in the floating bar with its label. The menu bar item's capture dot SHALL never be its only indicator, and this SHALL NOT depend on detecting whether Halo's own menu bar item is visible.

#### Scenario: Halo's item hidden by the notch
- **WHEN** a meeting is recording, macOS has hidden Halo's menu bar item, and no side of the notch is known to have room
- **THEN** the floating bar shows the recording state with its "Recording" label

#### Scenario: Item visibility cannot be confirmed
- **WHEN** a meeting has settled on a macOS version where Halo cannot confirm its menu bar item is visible, and the leading side is known to have room
- **THEN** the island shows the meeting in a leading wing, and the menu bar dot is not the only indicator

### Requirement: Peek on approach
When the pointer deliberately reaches the notch, the island SHALL acknowledge it within 120 ms with a peek: the shape grows 4 pt sideways and down by at most the smaller of 4 pt and the menu bar strip height minus the notch height, never below the menu bar strip, with no gold, glow or content. The peek SHALL close 100 ms after the pointer leaves.

#### Scenario: Deliberate reach
- **WHEN** the user moves the pointer up into the notch and slows down
- **THEN** the island peeks within 120 ms

### Requirement: Peek stays visible on black
While the dial opens only on a click (full screen, full screen not yet known, or an auto-hiding menu bar), where the surface behind the notch may be black, the peek's lower edge and corners SHALL carry a static 1 pt line in the dark rule color, never gold and never animated apart from moving with the lip.

#### Scenario: Peek on the black band
- **WHEN** a full-screen app is focused on the notched display and the user moves the pointer up into the notch
- **THEN** the peek shows with a visible edge against the black band, and a click opens the dial

### Requirement: Passing pointers are ignored
A fast pass (above 300 pt/s and in the notch area for less than 120 ms) and a horizontal sweep (horizontal speed more than twice the vertical and above 150 pt/s) SHALL NOT peek. The hover-sensitive area SHALL never extend below the menu bar strip, so it never takes clicks meant for window title bars.

#### Scenario: Sweep across the menu bar
- **WHEN** the user moves the pointer horizontally from an app menu to a status item, crossing the notch
- **THEN** the island does not peek

#### Scenario: Title bar click below the notch
- **WHEN** the user clicks a window's title bar just below the menu bar, under the notch
- **THEN** the click reaches the window and the island does not react

### Requirement: Opening the dial
The dial SHALL open after 300 ms of continuous presence in the notch area or island, when the pointer comes to rest after the peek has shown for at least 80 ms, on a click on the notch or wings, or from the "Show Halo controls" shortcut or menu item. When the focused window is full screen or the menu bar auto-hides, only a click or the shortcut SHALL open it; the peek still shows.

#### Scenario: Dwell to open
- **WHEN** the user rests the pointer on the notch for 300 ms
- **THEN** the dial drops below the menu bar

#### Scenario: Full screen
- **WHEN** a full-screen video is focused and the user rests the pointer on the notch
- **THEN** the island peeks but does not open until the user clicks

### Requirement: Closing the dial
The dial SHALL close 240 ms after the pointer leaves the island and its 10 pt margin, at once on a click outside it (the click still reaches its target) or on a click on the notch strip. An exit reported within 1.5 pt of the screen top SHALL close only after two consecutive outside samples 80 ms apart.

#### Scenario: Click outside
- **WHEN** the dial is open and the user clicks in another app's window
- **THEN** the dial closes and the click reaches that window

#### Scenario: Pointer at the top edge
- **WHEN** the pointer rests against the top screen edge over the notch while the dial is open
- **THEN** the dial stays open and does not flicker open and closed

### Requirement: Pinned controls and Esc
"Show Halo controls" (a menu item with a default global shortcut) SHALL open the dial pinned, without the pointer. A pinned dial SHALL close on a click outside it or on Esc, and that Esc SHALL be consumed so the frontmost app does not receive it. Halo SHALL NOT observe or consume Esc while the dial is not pinned.

#### Scenario: Esc closes pinned controls over full-screen video
- **WHEN** a full-screen video is focused, the user opens the dial with "Show Halo controls" and presses Esc
- **THEN** the dial closes and the video stays full screen

#### Scenario: Esc with a pointer-opened dial
- **WHEN** the dial was opened with the pointer and the user presses Esc
- **THEN** the frontmost app receives Esc and Halo does not react to it

### Requirement: Hover guards
Hover SHALL NOT reopen the dial for 400 ms after a pointer-driven close (a click still can). Nothing SHALL peek, open or close while a mouse button is held, except for a content drag. Nothing SHALL peek or open by hover while a menu bar menu is open, until the pointer has once moved well below the menu bar.

#### Scenario: Reopen cooldown
- **WHEN** the dial has just closed because the pointer left, and the pointer returns within 400 ms
- **THEN** the dial does not reopen by hover until 400 ms have passed

#### Scenario: Sliding from an open menu into the notch
- **WHEN** the user opens the Help menu and moves the pointer right into the notch while the menu is open
- **THEN** the island neither peeks nor opens over the menu

### Requirement: Dial shape keeps the menu bar usable
The dial, notice and drop well SHALL hang from a neck no wider than the current island through the menu bar strip, widening only below it, so menu titles and status items beside the notch stay visible and clickable while they are open. A body SHALL be either exactly as wide as the neck or wider by at least 12 pt on each side that widens.

#### Scenario: Dial open at rest
- **WHEN** nothing is capturing and the dial is open
- **THEN** every menu title and status item visible before opening is still visible and clickable

### Requirement: Needles do not move
Opening, changing or closing the dial, a notice or the drop well SHALL NOT move any wing content, and changing capture state SHALL NOT move any dial or notice content. Dial and notice content SHALL be laid out once at its own width (the dial's fixed width, or the notice's measured need), independent of the body width and the capture state, so text never re-truncates and buttons never move while the body opens, closes or changes width.

#### Scenario: Opening while listening
- **WHEN** the user opens the dial while listening
- **THEN** the meter and the timer stay in exactly the same pixels as before the dial opened

#### Scenario: Capture changes while a notice is open
- **WHEN** a notice is open and the user presses the dictation hotkey, or a meeting settles
- **THEN** the notice's body may change width with the island, but its title and its action button stay in exactly the same pixels

### Requirement: Dial content
At rest the dial SHALL show the last dictation (two lines, SF Pro) with its hallmark ("on this Mac · <model> · <latency>"), or the user's dictation chord when there is none or when "Show last dictation in the notch" is off. While capturing it SHALL show the state label, the destination app or the processing percentage, and the live partial transcript with provisional words lighter than settled ones. In a meeting it SHALL show "Recording", the timer and the note title.

#### Scenario: Privacy setting
- **WHEN** "Show last dictation in the notch" is off and the user opens the dial at rest
- **THEN** the dial shows the dictation chord hint instead of the last dictation's text

### Requirement: Dial controls
The dial's controls SHALL be Dictate, Re-paste, Copy, Record meeting, Mode and Hide at rest; Pause or Resume, Insert, Cancel and Hide while capturing; Pause or Resume, Stop recording, Open note and Hide in a meeting. Each SHALL have a VoiceOver verb label, a matching help tag shown while another app is active, a menu bar menu item, and an assignable global shortcut, unbound by default unless the dictation change already defines its chord.

#### Scenario: Keyboard equivalent
- **WHEN** a VoiceOver user cannot reach the dial with the pointer
- **THEN** every dial action can be performed from the menu bar menu, and the user can assign it a global shortcut

#### Scenario: Help tag in another app
- **WHEN** TextEdit is frontmost and the user rests the pointer on the Re-paste button in the dial
- **THEN** the help tag "Paste last dictation again" appears

#### Scenario: Clicking a dial button
- **WHEN** the dial is open and the user clicks Dictate
- **THEN** the Dictate action runs and the frontmost app does not change

### Requirement: Dial button hover
Hovering a dial control SHALL change it visibly without gold and without scale: an icon button's glyph SHALL go from ink-2 to ink and its fill SHALL become lighter than the inlay by a step of at least 1.25:1.

#### Scenario: Hovered button is visible
- **WHEN** the dial is open and the pointer moves onto the Copy button
- **THEN** the Copy glyph turns ink and its fill turns lighter than the other icon buttons, with no gold

### Requirement: Dial layout changes
The controls row SHALL be at the same position in every dial layout. A layout change, including a notice replacing the open dial, SHALL remove the old rows before the new rows appear, never cross-fading two layouts, and clicks in the dial or notice SHALL be ignored for 300 ms after the change.

#### Scenario: Strike while the dial is open
- **WHEN** a dictation completes while the pointer rests on the Insert button in the open dial
- **THEN** the capturing rows leave, the rest rows appear with the hallmark, the controls row does not move, and a click within 300 ms is ignored

### Requirement: Notice replacing the open dial
When a notice replaces the open dial, the body SHALL stay at least as tall as the dial while the pointer is below the notice's rows, so the pointer never ends up over the window beneath the island, and SHALL shrink to the notice's height only after the pointer leaves that part of the body.

#### Scenario: Notice replaces the open dial under the pointer
- **WHEN** the user clicks Insert in the open dial, the paste fails, and a "Couldn't type" notice replaces the dial while the pointer is still where Insert was
- **THEN** the body stays tall enough that the pointer is still over the island, a click within 300 ms does nothing and does not reach the window below, and the body shrinks to the notice once the pointer moves up into the notice or leaves

### Requirement: Notices
Notices (could not type, held for Paste Last, no text field, transcription failed, microphone unavailable, Accessibility missing, heard nothing, and background events) SHALL drop below the notch with a semantic glyph, a one-line title and detail, and one action. A notice SHALL stay 4 s, pause its countdown while the pointer is over it, and close 240 ms after the pointer leaves once hovered. Notices SHALL never be gold.

#### Scenario: Notice under the pointer
- **WHEN** a notice appears and the user moves the pointer onto it
- **THEN** it stays open while the pointer is over it and closes 240 ms after the pointer leaves

### Requirement: Drag-in drop well
When a drop action is in scope, dragging a supported item (file URL, URL or text) toward the notch SHALL show the peek within 96 pt and open a drop well with a verb (for example "Transcribe") at a collar of the notch area plus 24 pt per side inside the menu bar strip. Unsupported items SHALL show "Halo can't open this" and be refused. Accepting a drop SHALL NOT activate Halo.

#### Scenario: Dropping an audio file
- **WHEN** drop actions are enabled and the user drags an audio file from Finder onto the notch
- **THEN** a drop well labelled "Transcribe" opens, and after the drop Finder is still the frontmost app

### Requirement: Drags that are not content
Window drags and text selections SHALL never wake the notch. When no drop action is in scope, no drag SHALL wake the notch.

#### Scenario: Dragging a window
- **WHEN** the user drags a window by its title bar past the notch
- **THEN** the island does not peek or open

### Requirement: Trackpad haptic
When a hover commits to opening the dial and nothing is capturing, Halo SHALL play one generic trackpad haptic aligned with the first frame of the opening, at most once per 0.5 s, only with no mouse button pressed, and only while "Trackpad feedback" (on by default) is on. Halo SHALL never play a haptic on a peek, on a click-open, or while capturing audio.

#### Scenario: Hover open while listening
- **WHEN** the user opens the dial by dwelling on the notch during a dictation
- **THEN** no haptic plays

### Requirement: Never takes focus
The island and every part of it SHALL never become the key window, never activate Halo, never change the frontmost app and never contain a text field. Clicking any island control SHALL act without moving keyboard focus out of the app the user is typing in.

#### Scenario: Clicking Insert
- **WHEN** the user clicks Insert in the dial while dictating into a document
- **THEN** the document's app remains frontmost with its text cursor in place, and the text is inserted there

### Requirement: Deadbeat springs
Every island spring SHALL settle without visible overshoot: bounce 0, except the dial's drop, which uses the existing `settle` spring (at most 0.2 % overshoot). Wings SHALL open on `morph` (0.28 s), bodies drop on `settle` (0.24 s), the peek moves on `detent` (0.16 s), exits run on `retract` (0.22 s), and the post-Strike close lands in 180 ms, so exits are faster than the entrances they reverse.

#### Scenario: Dial drop
- **WHEN** the dial opens
- **THEN** its lower edge reaches its final position with no visible overshoot or recoil

### Requirement: Interruptible and responsive motion
Any island motion SHALL be interruptible at any frame and SHALL continue from its current position and velocity without a jump. The first island frame after a hotkey SHALL be drawn within two display frames, even when Halo's own work after the hotkey blocks the main thread, and the island SHALL keep animating smoothly while Halo's main thread is busy. No island motion SHALL loop, pulse, glow, shimmer or follow the pointer.

#### Scenario: Rapid hover in and out
- **WHEN** the user moves the pointer in and out of the notch repeatedly while the dial is opening
- **THEN** the shape reverses smoothly from wherever it is, never jumps and never restarts from closed

#### Scenario: Busy main thread at the hotkey
- **WHEN** Halo's main thread is blocked for 500 ms just after the hotkey, in the same turn that handled it
- **THEN** the wings start within two display frames of the hotkey, and the wings and their content keep moving together without stalling

### Requirement: Accessibility reads never block the island
Every Accessibility read Halo makes for the island (the focused field, menu positions, full-screen state, the insertion read-back) SHALL run off the main thread and SHALL return a result or unknown within about 0.1 s, whatever the target app does. A read that fails or times out SHALL count as unknown: no destination glyph, no free space on that side, open by click only, and an unverified insertion. No hotkey response, hover decision or Strike SHALL wait for one.

#### Scenario: Frontmost app is hung
- **WHEN** the frontmost app stops responding and the user presses the dictation hotkey and then reaches for the notch
- **THEN** the island appears within two display frames of the hotkey with an empty trailing wing, the peek appears on time, and the dial opens only on a click

### Requirement: Accessibility timeouts cover every element
Halo SHALL set a messaging timeout of about 0.1 s on every accessibility element before reading from it, including elements returned by an earlier read, because a timeout set on one element does not apply to others.

#### Scenario: Element of a hung app
- **WHEN** Halo reads an element inside an app (a menu bar child or the focused field) whose accessibility handler has stopped responding
- **THEN** the read returns unknown within about 0.1 s

### Requirement: Full-screen apps
Over a full-screen app on the notched display, the island SHALL appear on the black band above the content, open only on click, and separate its dial from black content with a static 1 pt line along its lower edge.

#### Scenario: Full-screen video
- **WHEN** a full-screen video plays on the notched display and the user dictates
- **THEN** the island appears in the black band above the video

### Requirement: Presenting, hiding and system events
While Halo detects a screen share or presentation, or the user has chosen Hide, the island SHALL be hidden like the floating bar, capture SHALL continue, and the menu bar item SHALL carry the capture dot. The island SHALL never appear on the lock screen or login window, and SHALL keep working after sleep, wake, display changes and Space changes without a relaunch.

#### Scenario: Presenting
- **WHEN** Halo detects that the user is sharing the screen and the user dictates
- **THEN** no island is drawn, the dictation still works, and the menu bar item shows the capture dot

#### Scenario: After wake
- **WHEN** the Mac wakes from sleep and the user presses the hotkey
- **THEN** the island appears as before

### Requirement: Reduce Motion
With Reduce Motion on, every change of island size, shape or position SHALL become a 120 ms opacity cross-fade to the final shape with no travel, rise, blur or stagger. The live meter SHALL still step with the voice; processing SHALL show a static mark in full gold with no chamber, and "Writing"; the Strike SHALL swap the figure without scaling, keep its hold, then fade out.

#### Scenario: Reduce Motion hotkey
- **WHEN** Reduce Motion is on and the user presses the hotkey
- **THEN** the listening island fades in at its final size in 120 ms with no sliding, and the meter is live

### Requirement: Increase Contrast and color independence
With Increase Contrast on, the island SHALL use the high-contrast gold set, and the dial SHALL gain a keyline in the high-contrast border color below the menu bar strip only, never gold. No state SHALL rely on color alone: ribbon, dot, ribbon plus dot, pause badge, fault badges, `mic.slash`, the tray glyph and the latency figure SHALL remain distinct shapes.

#### Scenario: Increase Contrast dial
- **WHEN** Increase Contrast is on and the dial is open
- **THEN** a keyline outlines the dial below the menu bar strip, and none at the housing or screen edge

### Requirement: VoiceOver
Halo SHALL post a VoiceOver announcement on every capture change, with the real app, microphone and latency, using these forms: "Listening, into Slack"; "Listening, no text field, saving to Dictations"; "No microphone input from MacBook Pro Microphone"; "Dictation paused"; "Writing"; "Text inserted into Slack, 0.38 seconds"; "Couldn't type into Figma, copied instead" (high priority); "Dictation cancelled"; "Recording meeting"; "Recording paused".

#### Scenario: Paused announcement
- **WHEN** VoiceOver is on and the user pauses dictation
- **THEN** VoiceOver says "Dictation paused"

### Requirement: Accessibility element
Pointer-only reveal changes SHALL NOT be announced. The island SHALL expose one accessibility group named "Halo" whose value is the current state.

#### Scenario: Hover is silent
- **WHEN** VoiceOver is on and the island peeks under the pointer
- **THEN** nothing is announced

### Requirement: Energy
The island SHALL cause no screen updates and do no per-frame work when nothing changes: at rest, while paused, while the dial or a notice is open and still, and in a settled or paused meeting (pointer monitors, a notice countdown and the 5 s free-space read may run). The live meter SHALL redraw only while input is above the gate, at the display's refresh rate, capped at 60 Hz while Low Power Mode is on. A meeting with its timer shown SHALL update the screen at most once per second.

#### Scenario: Hour-long settled meeting
- **WHEN** a meeting has been settled to the dot for an hour
- **THEN** the island has caused no screen updates during that hour

#### Scenario: Low Power Mode
- **WHEN** Low Power Mode is on and the user dictates
- **THEN** the meter updates at no more than 60 Hz

### Requirement: Island settings
Halo SHALL offer these settings with these defaults: "Show Halo in" (Automatic), "Show the latency after each dictation" (on), "Keep the meeting timer in the notch" (off), "Show last dictation in the notch" (on), "Trackpad feedback" (on), and, only when a drop action ships, a drop-actions toggle (off). A change SHALL take effect at the next state boundary without a relaunch.

#### Scenario: Keep the meeting timer
- **WHEN** "Keep the meeting timer in the notch" is on and a meeting has run for a minute with room on both sides of the notch
- **THEN** the island still shows the dot and the timer in 72 pt wings
