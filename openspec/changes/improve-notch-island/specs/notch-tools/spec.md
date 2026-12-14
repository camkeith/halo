# Spec Delta: notch-tools

## Purpose

Defines Halo's own tools in the notch: the icon controls and their fixed slots, captions, the More menu, the recent dictations shelf, the status figure, the keyboard paths, how a new user finds the dial, the Hide While Presenting state, the status menu parity and the Settings rows that configure them.

## ADDED Requirements

### Requirement: Icon controls, never text chips
Every control in the dial SHALL be an SF Symbol button (28 × 28 pt, or 40 × 28 pt for the one graphite primary) with no visible text label. Each control SHALL have a help tag, a VoiceOver label and a hover caption with the same words; the caption SHALL also show the bound chord. A disabled control SHALL show its glyph in ink-3 and carry its reason as its label. No control text SHALL be truncated.

#### Scenario: Hover caption with the chord
- **WHEN** the pointer rests on Paste while Safari is frontmost
- **THEN** the meta row reads "Paste into Safari" followed by "⌃⌘V", at once

#### Scenario: Start while the model downloads
- **WHEN** the speech model is downloading and the dial is open
- **THEN** Start is disabled and its help tag and VoiceOver label read "Start dictation: model downloading"

### Requirement: Hover on controls
On hover a control's glyph SHALL lift from ink-2 to ink and its well lighten over 100 ms, with no scale, glow or gold, and hover SHALL never be the only path to an action.

#### Scenario: Moving across the row
- **WHEN** the pointer moves across the controls row
- **THEN** each control it passes lightens within 100 ms and returns when the pointer leaves, with nothing growing or turning gold

### Requirement: Fixed slots
The controls row SHALL have eight fixed slots at the same x positions and the same y (T + 8) in every layout: 1 primary (Start, or Insert while capturing), 2 Paste, 3 Copy, 4 Paste as Spoken, 5 Dictations or Recent, 6 Microphone, 7 Cancel, Don't insert or a notice's action, and 8 More (Close in a notice). A control that does not apply SHALL leave its slot empty and reserved.

#### Scenario: Push-to-talk shows no Pause
- **WHEN** the dial is open during a push-to-talk hold
- **THEN** slot 1 is empty, there is no Pause, Microphone is disabled with "Change the microphone after this dictation", and Cancel and More are present

#### Scenario: Swap keeps positions
- **WHEN** the dial swaps from rest to the capturing layout under a still pointer
- **THEN** every remaining control keeps its x and y, and clicks are ignored for 300 ms

### Requirement: Copy Last confirmation
After an accepted Copy Last write, slot 3 SHALL show a checkmark and the label "Copied" for two seconds measured from the write. Another accepted write SHALL restart the interval. A refused write or a replacement dictation SHALL show the normal Copy icon.

#### Scenario: Repeat the last dictation copy
- **WHEN** the pasteboard accepts a second Copy Last while the checkmark is visible
- **THEN** the checkmark remains in slot 3 until two seconds after the second write, then the copy icon returns

#### Scenario: A different dictation becomes the last
- **WHEN** a new dictation replaces the copied dictation before the checkmark expires
- **THEN** the new dictation's Copy control shows its normal copy icon

#### Scenario: Reopen after closing during Copy confirmation
- **WHEN** the dial closes before the Copy Last checkmark expires
- **THEN** the dial leaves no Copy expiry timer scheduled while closed
- **AND** reopening shows the checkmark only for the remaining time from the original write

### Requirement: No dead controls
A control that would do nothing SHALL be absent, a control that is temporarily blocked SHALL be disabled with its reason, and the dial, the More menu, the status menu and Settings › Dictation › Shortcuts SHALL contain no control or shortcut row without a working action.

#### Scenario: No dead controls
- **WHEN** every layout's slot table is enumerated
- **THEN** every filled slot has a symbol, a label and an action that is not a no-op, and no "Record a meeting" control exists

#### Scenario: Every new shortcut acts
- **WHEN** the user records a chord for Undo AI Edit or Open Dictations and presses it
- **THEN** the same action as the status menu item runs

### Requirement: The tools act without stealing focus
Start, Insert, Pause, Cancel, Paste, Copy, Paste as Spoken and Microphone SHALL act without activating Halo, so the frontmost app keeps focus. Only Dictations, a shelf row, Open Halo, Settings… and actions that open System Settings SHALL activate another app or Halo, and their glyph or help tag SHALL say so.

#### Scenario: Paste from the dial
- **WHEN** TextEdit is frontmost and the user clicks Paste in the dial
- **THEN** the last dictation is inserted into TextEdit and TextEdit stays frontmost

### Requirement: Paste as Spoken
When cleanup changed the last dictation's words and those words may be pasted, slot 4 SHALL be Paste as Spoken, which SHALL insert the words as spoken into the frontmost app (Option-click copies them), in both history modes.

#### Scenario: Paste as spoken
- **WHEN** cleanup changed a dictation's words and the user clicks slot 4 with TextEdit frontmost
- **THEN** the words as spoken are inserted into TextEdit and TextEdit stays frontmost

### Requirement: Undo AI Edit in the menus
With history on, Undo AI Edit SHALL be in More and the status menu, not in a slot. It SHALL switch the last dictation to the words as spoken so Paste and Copy use them, then become Redo AI Edit, SHALL NOT change text already inserted in another app, and SHALL confirm its effect in the dial's meta row.

#### Scenario: Undo then paste
- **WHEN** the user chooses Undo AI Edit in More and then clicks Paste
- **THEN** the meta row has read "Paste and Copy now use your words as spoken", the words as spoken are pasted, and the dictation's detail in Dictations shows the AI edit as undone

### Requirement: The More menu
More SHALL open a menu anchored under it without activating Halo, holding Language, Clean Up Dictation, Paste and Copy as Spoken and Undo AI Edit (when they apply), Listening Mode, Show Halo In, the two Show … in the Notch toggles, Hide While Presenting, Hide Halo (For 1 Hour, Until Halo Relaunches), Open Dictations, Open Halo and Settings…, with the Settings strings and checkmarks. Language and Cleanup SHALL apply from the next dictation.

#### Scenario: A dictation finishes during an edit
- **WHEN** an Undo or Redo AI Edit launched from More completes after another dictation has become current
- **THEN** the dial does not show the previous dictation's edit confirmation

#### Scenario: A dictation finishes while More is open
- **WHEN** a new dictation replaces the last one before the user selects Paste or Copy as Spoken or Undo AI Edit in the already open More menu
- **THEN** the old menu row does not paste, copy or edit either dictation

#### Scenario: Switch language from the notch
- **WHEN** the user chooses another language under Language ▸ in More
- **THEN** the next dictation uses that language and the Settings language picker shows it

### Requirement: Control-click opens the status menu
A secondary click on the island's black, or on the housing at rest, SHALL open the status item's menu at the notch, so every tool is one keyboard-navigable menu away.

#### Scenario: Control-click at rest
- **WHEN** the user Control-clicks the housing with nothing drawn
- **THEN** Halo's status menu opens under the notch and the frontmost app keeps focus

### Requirement: Microphone from the notch
Slot 6 SHALL open a menu of input devices plus Automatic, with a checkmark on the current choice, writing the same value as the Settings microphone picker. While a dictation captures it SHALL be disabled with "Change the microphone after this dictation".

#### Scenario: Choose a microphone
- **WHEN** the user picks an external microphone from slot 6 at rest
- **THEN** the next dictation captures from it and Settings › Dictation shows it selected

### Requirement: The status figure
An open dial or hub SHALL show at most one clickable figure in the band right of the housing: an unresolved P2 notice's role glyph, otherwise an unseen P1 within 120 s, otherwise a model download percentage updated at most once a second. A click on it SHALL show that notice in place; a click elsewhere on the band SHALL close the dial.

#### Scenario: Download in progress
- **WHEN** Parakeet Ultra is 62 percent downloaded and the dial is open
- **THEN** the band shows "62%" and a click on it shows the download notice

#### Scenario: A download refresh starts late
- **WHEN** the download refresh task starts after its deadline while the dial is still open
- **THEN** the dial reads progress once on that wake and schedules the next refresh one second after the actual read

### Requirement: Recent dictations shelf
When "Show recent dictations in the notch" is on (default off) and history has items, slot 5 SHALL be Recent; a click on it, or the shortcut while the dial is pinned, SHALL open the hub with up to three dictations before the last one, newest first, from a cache refreshed on history change events, with no store read when it opens. The hub SHALL never open on hover.

#### Scenario: Shelf off
- **WHEN** "Show recent dictations in the notch" is off
- **THEN** slot 5 is Dictations and no hub can open

### Requirement: Shelf rows
A shelf row SHALL open its dictation when clicked and show its time and a one-line preview cut at a word boundary. In both preview and metadata modes, a row SHALL show Copy on hover or focus and offer a Copy accessibility action only if its full saved text is nonblank and its outcome is inserted, inserted unverified, copied or cancelled. Other outcomes SHALL show "Not inserted" with its time and without preview or buttons. The shelf SHALL NOT offer Paste.

#### Scenario: Password-field words stay off the shelf
- **WHEN** a dictation refused by a password field is stored with the held outcome, the user makes one more dictation, quits and reopens Halo, and opens the hub
- **THEN** that row reads "Not inserted · <time>" with no preview and no Copy

#### Scenario: Copy without hover
- **WHEN** the hub is pinned and the user moves the focus ring onto a row with copyable saved text
- **THEN** that row shows its Copy button, and VoiceOver offers "Copy" as an action on it

#### Scenario: Copy availability follows the full saved text
- **WHEN** a row with an eligible outcome has a blank saved correction
- **THEN** the row still opens in Dictations and offers neither the Copy button nor the accessibility action
- **AND** another eligible row with words beyond its preview still offers Copy

### Requirement: Show Halo Controls
"Show Halo Controls" SHALL be a status menu item and a bound global shortcut that opens the dial pinned; pressed again it SHALL open the hub when the shelf is on, and otherwise close. A pinned dial SHALL stay open until the shortcut, a click outside, Esc or another key, and SHALL NOT close when the pointer leaves.

#### Scenario: Pinned dial ignores pointer exit
- **WHEN** the user opens the dial with the shortcut and moves the pointer away
- **THEN** the dial stays open

### Requirement: Pinned keys
While the dial is pinned, Halo SHALL register Esc, the four arrows and Return as session hot keys, the same mechanism that registers Esc during a dictation, and SHALL unregister them when the dial unpins; no consuming keyboard tap SHALL exist. The arrows SHALL move a `border-hc-dark` focus ring across enabled slots and into shelf rows, skipping empty slots, and Return SHALL activate the focused control. Any other key SHALL reach the frontmost app and unpin the dial.

#### Scenario: Keyboard through the dial
- **WHEN** the dial is pinned over TextEdit and the user presses → twice and Return
- **THEN** the focus ring moves to slot 3 and Copy runs

#### Scenario: Any other key
- **WHEN** the user types a letter while the dial is pinned
- **THEN** the letter reaches TextEdit and the dial closes

#### Scenario: Nothing registered after unpinning
- **WHEN** the pinned dial closes
- **THEN** no arrow or Return hot key is registered, and Esc is registered only if a dictation is in progress

#### Scenario: A notice replaces the pinned dial
- **WHEN** a notice replaces a pinned dial or hub
- **THEN** Halo releases the dial's keys before drawing the notice, keeping Esc only if the dictation still needs it
- **AND** dismissing the notice does not reopen or repin the dial

### Requirement: Esc while pinned
While the dial is pinned, Esc SHALL close the dial and SHALL NOT cancel a dictation; with the dial closed, Esc SHALL keep cancelling a dictation.

#### Scenario: Esc in a pinned capturing dial
- **WHEN** a toggle dictation is listening, the dial is pinned, and the user presses Esc twice
- **THEN** the first Esc closes the dial and the second cancels the dictation

### Requirement: Finding the dial
After the first dictation that ends in Ready on the notch, outside presenting, hidden and full-screen states, Halo SHALL show once ever the tip "Point here for Paste, Copy and more." with "Or press <Show Halo Controls chord>." Settings › Dictation › Notch SHALL carry the same words.

#### Scenario: First notch dictation
- **WHEN** a new user's first dictation is inserted while the notch draws it
- **THEN** the tip unfolds from the landing wings for 4 s, and later dictations do not show it

### Requirement: Hide While Presenting state
While Hide While Presenting is on, the status item SHALL show its template image with an `eye.slash` badge, and More and the status menu SHALL show the mode checked. Turning the mode on or off SHALL post one VoiceOver announcement ("Halo hidden while presenting" or "Halo showing again"); turning it off SHALL draw the compact confirmation "Halo is showing again." for 1.5 s.

#### Scenario: Chord turns it off
- **WHEN** Hide While Presenting is on and the user presses its chord
- **THEN** the notch shows "Halo is showing again." in compact wings, the status item returns to its normal image, and VoiceOver hears "Halo showing again"

### Requirement: Status menu parity
Every dial control in the parity table SHALL also be a status item menu item whose title equals the control's shared menu title, with the shortcut the table names. More, Close, a notice's action, the status figure and Recent SHALL be exempt.

#### Scenario: Parity check
- **WHEN** a hosted test enumerates the parity table
- **THEN** each id has a status menu item with exactly its menu title and the named shortcut, and each exempt id is absent from the table

### Requirement: Parity for dictation controls
The parity table SHALL map start to "Start Dictation" and insert to "Insert Now" (both the Toggle Dictation shortcut), pause to "Pause Dictation" or "Resume Dictation" (Pause Dictation), and cancel to "Cancel Dictation". Esc while capturing SHALL be a session key, not an AppKit key equivalent for the Cancel Dictation row, so the menu can use Esc for dismissal.

#### Scenario: Insert in both places
- **WHEN** a toggle dictation is listening
- **THEN** the dial's Insert and the status menu's "Insert Now" run the same action as the Toggle Dictation shortcut

### Requirement: The parity table
The parity table SHALL map paste to "Paste Last Transcript" and copy to "Copy Last Transcript" (their shortcuts), paste as spoken to "Paste Last Transcript as Spoken" (Paste's Option alternate, no independent shortcut), Undo AI Edit to "Undo AI Edit" or "Redo AI Edit" (Undo AI Edit), dictations to "Open Dictations" (Open Dictations), and microphone to the "Microphone" submenu (no shortcut).

#### Scenario: Paste in both places
- **WHEN** the dial's Paste caption reads "Paste into Safari ⌃⌘V"
- **THEN** the status menu item reads "Paste Last Transcript" and runs the same action

### Requirement: Status menu contents
The status menu SHALL gain Undo AI Edit, Open Dictations, Microphone, Language, Clean Up Dictation, Listening Mode, Show Halo Controls and Hide While Presenting, SHALL make Hide Halo a submenu with For 1 Hour and Until Halo Relaunches, and SHALL NOT contain "Record a meeting".

#### Scenario: Record a meeting is gone
- **WHEN** the status menu is built
- **THEN** it has no "Record a meeting" item and Hide Halo is a submenu

### Requirement: New shortcuts
Settings › Dictation › Shortcuts SHALL list Show Halo Controls and Hide While Presenting, bound by default to chords that pass the shortcut collision check and do not use Control-Option, and Undo AI Edit and Open Dictations, unbound by default. Each SHALL run the same action as its status menu item.

#### Scenario: Collision refused
- **WHEN** the user records ⌃⌘V for Show Halo Controls
- **THEN** the shortcut is not saved and the row says Halo already uses it for pasting the last transcript

### Requirement: Notch Settings rows
Settings › Dictation › Notch SHALL contain Show Halo in, Hide While Presenting (its footer says screen sharing can capture the notch), Open the notch (On hover by default, or On click; its footer names the Show Halo Controls chord), Trackpad feedback when the notch opens (on), Show the latency after each dictation, Show last dictation in the notch, and Show recent dictations in the notch (off; disabled with "Turn on Keep dictations in Privacy" without history). Rows apply at once.

#### Scenario: Open on click
- **WHEN** the user sets Open the notch to On click
- **THEN** a 300 ms hover over the housing shows Aware but no dial, and a click opens the dial

### Requirement: Notch rows only where they act
No Notch row SHALL be shown where it can do nothing. While Show Halo in is Floating bar, only Show Halo in and Hide While Presenting SHALL show. On a Mac that cannot show the island (no notched built-in display, a mirrored one, or a `systemIslandModels` Mac), the section SHALL be titled Presenting and hold only Hide While Presenting, whose footer says screen sharing can capture the floating bar.

#### Scenario: Floating bar chosen
- **WHEN** Show Halo in is Floating bar
- **THEN** the section shows Show Halo in and Hide While Presenting, and no Open the notch, Trackpad feedback, latency, last dictation or recent dictations row

#### Scenario: Mac without the island
- **WHEN** the Mac has no notched built-in display the island can use
- **THEN** Settings › Dictation shows a Presenting section with only Hide While Presenting

### Requirement: One-time presenting hint
The first time the dial opens, its meta row SHALL read "Presenting? <chord> hides Halo" with the bound Hide While Presenting chord, once ever; later opens SHALL show the normal meta row.

#### Scenario: Second open
- **WHEN** the dial opens for the second time
- **THEN** the meta row shows the destination and time, not the hint
