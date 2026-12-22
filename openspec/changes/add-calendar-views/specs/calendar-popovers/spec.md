# Spec Delta: calendar-popovers

## Purpose

Defines every popover in the Calendar section as a finished surface: the read-only event popover for each kind of event, the Halo meeting, recording and dictation popovers, the day and cluster overflow popover, Go to Date and the hidden-calendars popover. Covers their shared presentation (anchoring, edges, sizing, dismissal, keyboard, VoiceOver, hover, appearance, contrast and motion), each one's content and actions, live updates while open, and a snapshot entry per state.

## ADDED Requirements

### Requirement: One presenter, one popover
Every calendar popover except Go to Date SHALL be shown by one `CalendarPopoverController` through `NSPopover` with SwiftUI content and the system arrow pointing at its anchor. Go to Date SHALL use the shared picker's presenter (or the interim provider) with that picker's close rules. Both presenters SHALL open through one `CalendarPopoverCoordinator`, so at most one popover is open in the section at a time, in either order.

#### Scenario: Second popover
- **WHEN** an event popover is open and the user presses ⇧⌘T
- **THEN** the event popover closes and Go to Date opens with its arrow on the period title

#### Scenario: Go to Date then an event
- **WHEN** Go to Date is open and the user double-clicks an event block
- **THEN** Go to Date closes as a cancel and the event's popover opens

### Requirement: Anchor rect
The positioning rect SHALL be the anchor clipped to the visible area: an event block's visible rect; the clicked segment of a multi-day or all-day bar, or its first visible segment when opened by keyboard; a 44 pt band at the top of the visible part of a block taller than the viewport; or the frame of a Month pill, a Month "+N more" label, a cluster's "+N more" block, a dictation tick, the period title or the hidden-calendars button.

#### Scenario: Multi-day bar pointer and keyboard anchors
- **WHEN** the user clicks the Wednesday segment of a Monday-to-Friday all-day bar once in Week
- **THEN** the popover's arrow points at the Wednesday segment
- **WHEN** the user dismisses it, then presses Return with the bar selected and Tuesday the first visible segment
- **THEN** the arrow points at Tuesday

#### Scenario: Tall block
- **WHEN** the user opens a block taller than the visible grid
- **THEN** the arrow points at the top of the block's visible part, near its title

### Requirement: Anchor view and visible area
The positioning view SHALL be one stable, non-hit-testing `CalendarPopoverAnchorView` over the visible grid (one each for the header and the sidebar) that lives as long as the section and is never a recycled strip column or Month cell. The visible area SHALL be the clip view's visible rect minus the pinned gutter, day header and all-day strip, and a clipped rect SHALL never be empty (at least 1 by 8 pt at the nearest visible edge).

#### Scenario: Block under the all-day strip
- **WHEN** an event popover is open and the user scrolls the hours until the block sits under the pinned all-day strip
- **THEN** the arrow points at the visible edge below the all-day strip nearest the block, never at the hidden block

### Requirement: Preferred edge
For every grid anchor (Day, Week and Month) the preferred edge SHALL be trailing when the popover's width plus 18 pt fits between the anchor and the trailing edge of the anchor screen's visible frame, else leading on the same test, else below; for header and sidebar anchors it SHALL be below. Placement SHALL return a semantic edge that the presenter maps with the positioning view's `isFlipped`.

#### Scenario: Room on the right
- **WHEN** the user opens Monday's 10:00 AM event in Week at the ideal window width
- **THEN** the popover opens on the block's trailing side

#### Scenario: Block at the trailing edge
- **WHEN** the user opens an event in Sunday's column
- **THEN** the popover opens on the block's leading side

#### Scenario: Narrow window on a wide screen
- **WHEN** the Halo window is 700 pt wide with free screen space to its right and the user opens an event in the last column
- **THEN** the popover opens on the block's trailing side, extending past the window

### Requirement: Never clipped, on any display
A calendar popover SHALL never be clipped by the main window or a screen edge: near a screen edge it SHALL flip to the opposite edge or slide along its anchor edge with the arrow still on the anchor, and on a window that spans displays it SHALL open on the display of the anchor rect. Moving the window SHALL move the popover with it.

#### Scenario: Bottom of the screen
- **WHEN** a block near the bottom of a short screen is opened
- **THEN** the popover slides up so it fits, and its arrow still points at the block

#### Scenario: Two displays
- **WHEN** the window spans two displays and the anchor block is on the second
- **THEN** the popover opens on the second display, fully visible

### Requirement: Fixed widths and a bounded height
Each popover kind SHALL have a fixed width that never changes while it is open (event and Halo item 320 pt, day and cluster overflow 320 pt in its list and with a pushed event, Go to Date the shared picker's fixed width or the interim provider's fixed width, hidden calendars 280 pt). Height SHALL be at most the anchor screen's visible height minus 24 pt and at most 640 pt; overflowing content SHALL scroll in one scroll view while the header and the action row stay pinned.

#### Scenario: Long notes
- **WHEN** an event's notes are longer than the maximum height allows
- **THEN** the popover reaches its maximum height, the body scrolls, and the title and actions stay visible

### Requirement: Anchor scrolled away
If the anchor scrolls out of view while its popover is open, the popover SHALL stay open pointing at the nearest visible edge of the grid, and SHALL close only by the dismissal rules.

#### Scenario: Scroll past
- **WHEN** an event popover is open and the user scrolls the grid until the block is out of view
- **THEN** the popover stays open with its arrow at the grid's edge nearest the block

### Requirement: Opens at its content's height
A popover SHALL open in the same turn as the action that asked for it, at the height of the content it already has, so it never waits and no open is ever pending. An event's notes, invitees and alerts SHALL be read only once its popover shows, never on selection and never for a neighbour. The presenter SHALL own the size: the hosting view's sizing options SHALL be empty while it shows, and `contentSize` SHALL be set from one measured fitting size.

#### Scenario: Event with nothing more to read
- **WHEN** the user opens an event with no notes, invitees or alerts
- **THEN** the popover appears once with all rows and never resizes

#### Scenario: Names wait for the popover
- **WHEN** keyboard navigation selects an event with invitees and the user presses Return
- **THEN** no invitee name was read before the popover showed

### Requirement: Late detail changes the height once
Until the detail arrives, the popover SHALL show every detail row known to exist with its label and skeleton lines (three for notes, two for invitees, one for alerts), then crossfade the text in over 120 ms and change height at most once per anchor. After every size change the presenter SHALL re-show the popover relative to the same anchor so the arrow still meets the anchor rect. A read that fails SHALL remove the skeleton lines.

#### Scenario: Slow detail
- **WHEN** the detail arrives after 300 ms for an event with notes and four invitees
- **THEN** the popover shows at once with the Notes and Invitees labels and skeleton lines, and when the detail arrives the text fades in, the height changes exactly once, and the arrow still points at the block

### Requirement: Reloads never blank a popover
A reload of the shown object SHALL keep the current content until the new content is laid out, SHALL never show an empty or skeleton frame, and SHALL animate any height change once with `snap` (no size or move animation under Reduce Motion).

#### Scenario: Reload of the same event
- **WHEN** a sync changes the event's location while its popover is open
- **THEN** the old location stays until the new one replaces it in a 120 ms crossfade, with no blank frame

### Requirement: Popover text wraps instead of truncating
Popover text SHALL wrap and never truncate mid-word: titles in full, notes to 8 lines then Show More, invitees to 5 names then "and N more", each expanding in place.

#### Scenario: Many invitees
- **WHEN** an event has twelve invitees
- **THEN** five names show with "and 7 more", which expands the list in place

### Requirement: Dismissal rules
Popovers SHALL use application-defined behavior with one local mouse-down monitor and one `close(reason:)` that every close, including one the system starts, goes through, and SHALL never detach. A mouse-down in the main window outside the popover SHALL close it and the click SHALL still act; a mouse-down in the popover, its child windows, an open menu, the floating bar, the notch island, Settings or another Halo window SHALL NOT close it. Esc and click-outside SHALL have the same effect.

#### Scenario: Click another block
- **WHEN** an event popover is open and the user clicks a different block once
- **THEN** the popover closes and the clicked block is selected. A Week event block, a Week all-day or multi-day bar segment or a Month event pill opens the newly clicked occurrence on that same completed click

#### Scenario: Click the floating bar
- **WHEN** an event popover is open and the user clicks the floating bar's pause button
- **THEN** the popover stays open

### Requirement: Clicks on anchors while open
A primary click on another Week event or Month pill SHALL open details on the clicked anchor. An opening double-click on a Week bar or Month pill SHALL open once. A later click on its own anchor SHALL close the popover, preserve selection and leave it closed. A double-click on a different meeting or recording block SHALL close on the first click and open on the second without animation. A click on an open header anchor SHALL close its popover without reopening it.

#### Scenario: Double-click a Week bar or Month pill
- **WHEN** the user double-clicks a Week bar segment or Month pill with its popover closed
- **THEN** the first completed click opens its details and the second leaves the same popover visible once at the same anchor
- **WHEN** the user later clicks that anchor once
- **THEN** the popover closes and stays closed, with the occurrence still selected

#### Scenario: Double-click another meeting or recording block
- **WHEN** an event popover is open and the user double-clicks a different meeting or recording block
- **THEN** the popover closes on the first click without animation and opens on the second click at that block, without animation, showing that block's content

#### Scenario: Click the period title while Go to Date is open
- **WHEN** Go to Date is open and the user clicks the period title
- **THEN** Go to Date closes and stays closed

### Requirement: Keys, navigation and window events close popovers
Esc, ⌘W while the popover is key, a section, period or view change, the day strip starting to move sideways, closing or minimizing the window, or a sheet SHALL close the popover; a vertical scroll of the hours and Halo becoming inactive SHALL NOT close it.

#### Scenario: Watching another app
- **WHEN** an event popover is open and the user switches to Calendar.app
- **THEN** the popover stays open in Halo's window

#### Scenario: Strip starts to move
- **WHEN** an event popover is open and the user starts a sideways swipe on the strip
- **THEN** the popover closes before the strip has moved a column, and a vertical scroll before that left it open

### Requirement: Focus on open
Opening a popover by Return, Space, ⌘I, a click or a double-click SHALL make it key. An event or Halo item popover SHALL put focus on its content root; a list popover (day or cluster overflow, dictation cluster, hidden calendars) SHALL put focus on its list with the first row selected.

#### Scenario: List popover focus
- **WHEN** the user opens a day overflow popover
- **THEN** its first row is selected and focused, and ↓ selects the second row

#### Scenario: Hidden calendars opens key
- **WHEN** the user opens the hidden-calendars popover from its button
- **THEN** the popover is the key window, its body is opaque `surface` so no header or all-day text reads through it, and Esc closes it without a click inside first

### Requirement: Tab order in both keyboard modes
Tab and ⇧Tab SHALL move through the popover's controls in visual order, wrap, and stay inside it. With Keyboard navigation on, every control SHALL be a stop. With it off, the stops SHALL be lists and the in-place disclosures ("and N more", Show More), which no key and no menu item reaches; every other button SHALL have a key or an Event menu item. Tests SHALL set the mode explicitly.

#### Scenario: Tab order with Keyboard navigation on
- **WHEN** Keyboard navigation is on and the popover of an invitation with seven invitees, a URL and a Join button has focus on its root and the user presses Tab repeatedly
- **THEN** focus visits the invitees disclosure, Reply in Calendar, the URL, Open in Calendar, Join and Close in that order, then returns to the invitees disclosure

#### Scenario: Tab order with Keyboard navigation off
- **WHEN** Keyboard navigation is off and the popover of an event with seven invitees and long notes has focus on its root and the user presses Tab repeatedly
- **THEN** focus visits the invitees disclosure and Show More, and no other button

### Requirement: Esc, Return and Space
Esc and ⌘W SHALL close a popover from anywhere inside and return focus to its anchor (a block keeps its selection). Return SHALL perform the popover's one primary action when it has one and otherwise close it; Return or Space on a focused control SHALL activate it; Space on the root SHALL close the popover; ⌘I SHALL close an event or Halo item popover. View › Back SHALL do nothing while a calendar popover is key.

#### Scenario: Return with a primary action
- **WHEN** the popover of a recorded event is open with focus on the root and the user presses Return
- **THEN** the linked meeting opens

#### Scenario: Esc returns focus
- **WHEN** the user opens an event with Return and presses Esc
- **THEN** the popover closes and the event's block is selected and focused

#### Scenario: Return without a primary action
- **WHEN** the popover of an event with no call link and no meeting is open with focus on its root and the user presses Return
- **THEN** the popover closes and focus returns to the block

### Requirement: Arrows move between events while open
With focus on the root of an event, meeting, recording or single dictation popover, ↑ ↓ ← → SHALL move the selection to the nearest event by the grid's rules and re-anchor the same popover to it with its content, stopping at the visible period's edge. Menu chords SHALL keep working, and one that changes the period or view SHALL close the popover first.

#### Scenario: Keyboard only
- **WHEN** the user selects an event with Tab, presses Return, then →
- **THEN** the popover moves to the nearest event on the next day and shows that event

#### Scenario: Period chord
- **WHEN** a popover is open and the user presses ⌃⌘3
- **THEN** the popover closes and Month shows

#### Scenario: Arrows in a list popover stay in the list
- **WHEN** a dictation cluster popover is open and the user presses ↓
- **THEN** the second dictation row is selected and the popover does not move to another event

### Requirement: VoiceOver in popovers
A popover SHALL be announced with its object's label and move VoiceOver focus to its title; rows SHALL read as "label, value" in visual order; buttons SHALL say their effect and the destination `NSWorkspace` resolves ("Join, opens the call in your browser" when the default browser handles the link, an app's name only when it is the handler; "Open in Calendar, opens the Calendar app"); closing SHALL return VoiceOver focus to the anchor; an arrow move SHALL announce the new event.

#### Scenario: Reading a row
- **WHEN** VoiceOver reaches the Repeat row of a weekly event
- **THEN** it reads "Repeat, every week on Tuesday"

### Requirement: Live announcements
Live changes in an open popover SHALL post accessibility announcements: "Updated just now" at medium priority, and "This event was deleted." and "Halo can't see your calendar anymore." at high priority.

#### Scenario: Deleted while reading
- **WHEN** VoiceOver is on, an event popover is open and the event is deleted on the phone
- **THEN** VoiceOver announces "This event was deleted." and focus is on Close

### Requirement: Hover in popovers
Every clickable row and button in a popover SHALL show a fill step to `sunken` on hover (100 to 120 ms in, 160 ms out; links go ink-2 to ink; instant under Reduce Motion); plain text rows SHALL show none; hover SHALL never reveal the only path to an action.

#### Scenario: Hover a link
- **WHEN** the pointer rests on the URL row's link
- **THEN** its text goes from ink-2 to ink over about 110 ms and back over 160 ms when the pointer leaves

#### Scenario: Hover a plain button
- **WHEN** the pointer rests on Open in Calendar
- **THEN** it gains the `sunken` fill step, and its text color does not change

### Requirement: Popover appearance
The system popover SHALL be treated as system chrome (design.md D35): popover content SHALL draw no background, glass, blur or translucency of its own, so the system popover material runs under the body and the arrow as one surface; every fill inside SHALL be an opaque token and an inner scroll view SHALL draw no background. The popover SHALL inherit the anchor window's appearance in light and dark.

#### Scenario: Dark appearance
- **WHEN** the Mac is in dark mode and an event popover is open
- **THEN** the content sits on the dark popover material with dark tokens, no seam at the arrow, and no gold

### Requirement: Hidden calendars popover is opaque
The hidden-calendars popover SHALL draw an opaque `surface` body, the one exception to "Popover appearance", because it opens over the header and the all-day strip, whose text reads through the system's glass (issue #201).

#### Scenario: Header text under the list
- **WHEN** the hidden-calendars popover opens over the day header and an all-day bar
- **THEN** none of their text shows through the list in light or dark

### Requirement: Popover contrast gate
The popover's text SHALL meet DESIGN.md's ink contrast over the busiest fixture with Increase Contrast and Reduce Transparency each on and off, measured from the snapshots; if any ratio fails, every Halo popover SHALL switch to an opaque `surface` body.

#### Scenario: Failed ratio
- **WHEN** the measured ink-3 contrast over `calendar-week-colors` under an event popover is below the DESIGN.md minimum
- **THEN** every Halo calendar popover draws an opaque `surface` body before merge, and design.md Records lists the ratio

### Requirement: Popover drawing
While its popover is open, the anchor SHALL draw in the focused selected style. The popover SHALL be drawn with `rule` separators, ink-3 labels, ink values, Martian Mono times and an SF Pro 17 semibold title in every state. Nothing in a popover SHALL be gold except a live recording's dot inside its `surface` well. Content changes SHALL fade with `settle` or 120 ms, never scale, glow or bounce.

#### Scenario: Anchor stays visibly selected
- **WHEN** an event popover is open and is the key window
- **THEN** the event's block draws the 2 pt graphite selected outline, not the unfocused outline

### Requirement: Increase Contrast in popovers
Increase Contrast and Reduce Motion SHALL reach the popover states as explicit inputs. With Increase Contrast on, the system popover border SHALL show, popover separators and outlines SHALL use `border`, swatches SHALL gain a 1 pt `border` ring, and skeleton lines SHALL use `border` at 40 percent.

#### Scenario: Increase Contrast
- **WHEN** Increase Contrast is on and an event popover is open
- **THEN** its separators are `border` and the calendar swatch has a 1 pt `border` ring

### Requirement: Event popover field order
The event popover SHALL be read only and SHALL show, in this order and omitting empty rows: title with location and a video call line with Copy Link (while a call link exists and the event has not ended); one status caption (canceled, changed occurrence, in progress, starting soon); the live line; Date; Repeat; Calendar (swatch, name, account); Alerts; Show as (only when not Busy); Invitation or Invitees; URL; Notes; Halo rows; and a footer (any read-only reason, Open in Calendar).

#### Scenario: Own event
- **WHEN** the user opens a non-repeating event on a writable calendar with a location, a 10-minute alert and notes
- **THEN** the popover shows the title, Date, the location under its own secondary-text "Location" label, Calendar "Work · iCloud", Alert "10 minutes before", the notes and a footer with Open in Calendar, and no Repeat, Invitees or Show as row

### Requirement: Event popover rows stay in place
Rows SHALL keep their relative order in every state of the event popover, with a 68 pt label column and fixed row heights. A later change MAY insert a row only at its fixed position in design.md D13 and SHALL NOT reorder rows.

#### Scenario: Live state keeps rows
- **WHEN** an open event popover switches from its normal state to "This event was deleted."
- **THEN** every remaining row keeps its order and its label column stays 68 pt wide

### Requirement: Date row forms
The Date row SHALL use the Mac's locale and hour cycle with a form for timed ("Monday, December 7, 2026" then "2:00 to 3:00 PM"), all-day, multi-day all-day ("December 7 to 9, 2026 · All day, 3 days"), timed across days, another time zone (a second line in that zone, when Time zone support is on) and floating ("Floating: same time in every time zone") events.

#### Scenario: Multi-day all-day
- **WHEN** the user opens a three-day all-day offsite
- **THEN** the Date row reads "December 7 to 9, 2026 · All day, 3 days"

#### Scenario: Other time zone
- **WHEN** Time zone support is on and a London-time event is shown in Los Angeles time
- **THEN** the Date row has a second line "2:00 to 3:00 PM London time"

### Requirement: Invitations and invitees
An invitation's popover SHALL show an Invitation row reading "From <organizer>." followed by the user's own status ("You haven't replied.", "You said maybe.", "You declined." or "You accepted."), then up to 5 other invitee names, then Reply in Calendar, and the footer "Invitation: change it in Calendar"; an organized event with invitees SHALL show an Invitees row with "You're the organizer", the names and Invite in Calendar.

#### Scenario: Needs reply
- **WHEN** the user opens an invitation they have not answered
- **THEN** the Invitation row reads "From Sam Lee. You haven't replied." with Reply in Calendar, and no control offers to accept or decline in Halo

#### Scenario: Organizer
- **WHEN** the user opens an event they organize with three invitees
- **THEN** the Invitees row reads "You're the organizer" with three names and Invite in Calendar

#### Scenario: Accepted
- **WHEN** the user opens an invitation they accepted on their phone
- **THEN** the Invitation row reads "From Sam Lee. You accepted." with Reply in Calendar, and the footer reads "Invitation: change it in Calendar"

### Requirement: Invitee names are held only while shown
Invitee names SHALL be read when an event's details are shown (its popover, or the Day ledger with that event selected), held only while they are shown, dropped when the popover closes or the ledger's selection changes, and never stored or logged; other invitees' reply statuses SHALL NOT be read.

#### Scenario: Names dropped on close
- **WHEN** the user opens and then closes an invitation's popover with three invitees
- **THEN** no invitee name remains in the model, and the backend was never asked for another invitee's status

#### Scenario: Names dropped when the ledger moves on
- **WHEN** Day view's ledger shows an invitation with three invitees and the user selects another event
- **THEN** the first event's invitee names are no longer in the model

### Requirement: Declined, canceled and repeating events
A declined event's popover (when shown) SHALL say "You declined." in its Invitation row and have no Record switch; a canceled event's SHALL have "Canceled by the organizer." and no Join or Record switch; a repeating event's SHALL have its Repeat summary with its end, and "This occurrence was changed." when detached.

#### Scenario: Canceled
- **WHEN** the user opens a canceled event that had a Zoom link
- **THEN** the caption reads "Canceled by the organizer." and there is no Join and no Record switch

#### Scenario: Detached occurrence
- **WHEN** the user opens the moved occurrence of a weekly series
- **THEN** the Repeat row reads "Every week on Tuesday" and the caption reads "This occurrence was changed."

### Requirement: All-day, read-only and in-progress events
An all-day event's popover SHALL use the all-day date and alert words with no Join or Record switch; a read-only calendar's SHALL show a `lock` footer reason ("Read only: subscribed calendar", "Read only: Holidays", "Read only: Birthdays from Contacts"); an event in progress SHALL show "In progress · <n> min left", updated on the minute clock.

#### Scenario: Birthday
- **WHEN** the user opens a birthday
- **THEN** the footer reads "Read only: Birthdays from Contacts" with a lock symbol

#### Scenario: In progress
- **WHEN** the user opens an event that ends in 18 minutes
- **THEN** the caption reads "In progress · 18 min left" and changes to 17 at the next minute

### Requirement: Event popover actions
The event popover SHALL offer Open in Calendar in every state but deleted, Reply or Invite in Calendar where invitees apply, Open Meeting when a meeting is linked or recording, the Record switch when the event qualifies, and URL and notes links that open in the browser and say so, each only when `CalendarLinkRouter` serves it. In a build that cannot change calendars, no control SHALL edit, move or delete the event.

#### Scenario: No edit controls
- **WHEN** the user opens an own event on a writable calendar in a build that cannot change calendars
- **THEN** the popover offers Open in Calendar and no control that edits, moves or deletes the event

#### Scenario: Edit controls
- **WHEN** `CalendarEditing.isAvailable` is true and the user opens an event Halo can change (`add-calendar-editing`)
- **THEN** the popover also offers Edit and Delete

### Requirement: Join and Copy Link
The event popover SHALL offer Join and Copy Link whenever a call link exists and the event has not ended. Join SHALL be a plain button until 10 minutes before the start and the primary action from then, its tooltip naming the app `NSWorkspace` resolves or "in your browser".

#### Scenario: Join a call
- **WHEN** the user opens an event starting in 5 minutes with a meet.google.com link and presses Return
- **THEN** the link opens in the browser, and the Join tooltip said "Opens the call in your browser"

#### Scenario: Too early to join
- **WHEN** the event starts tomorrow and has a Zoom link in its location
- **THEN** Join is shown as a plain button, not the primary action, the "Video call · Zoom" line opens the link, and Copy Link puts the link on the pasteboard

### Requirement: Recorded event rows
A recorded event's Halo rows SHALL show "Recorded in Halo · <length>", then the summary's first line in New York with its open next steps count, or "Transcript only" without a summary.

#### Scenario: Recorded with a summary
- **WHEN** the fixture router and source report the event as recorded with a summary and two open next steps
- **THEN** the Halo rows read "Recorded in Halo · 42 min", the summary's first line in New York, "2 next steps open", and Open Meeting is the prominent button

#### Scenario: Recorded, transcript only
- **WHEN** the linked meeting has no summary
- **THEN** the Halo rows read "Recorded in Halo · 42 min" and "Transcript only"

### Requirement: Primary action
The event popover's primary action SHALL be Open Meeting when present, else Join from 10 minutes before the start until the end, else Go There in the moved-out state, Close in the deleted state and Open System Settings in the access-lost state, else none; it SHALL be drawn as the one prominent graphite button.

#### Scenario: Recorded and joinable
- **WHEN** an in-progress event is both linked to a recording meeting and has a call link
- **THEN** Open Meeting is the prominent button and Join is a plain button

### Requirement: Changed and moved while open
On every refetch the store SHALL re-resolve the open popover's exact occurrence. Changed rows SHALL update in place with a 120 ms crossfade and "Updated just now" on the live line for 4 s, shown only when a rendered row value changed. A move within the visible columns SHALL re-anchor the popover to the new block; a move outside them SHALL keep it in place with "Moved to <day>, <time>." and Go There, which navigates there and keeps the popover on the event.

#### Scenario: Renamed on the phone
- **WHEN** the popover for "Design review" is open and the title is changed to "Design crit" on the phone
- **THEN** the title crossfades to "Design crit", "Updated just now" shows for 4 s, and the popover does not move or close

#### Scenario: Moved to another week
- **WHEN** the open event is moved to next Thursday in Calendar.app
- **THEN** the popover reads "Moved to Thu, Dec 17, 3:00 PM." and Go There shows that week with the popover on the event's new block

### Requirement: Deleted while open
An event SHALL be declared deleted only when the re-resolve finds nothing and `refresh()` returns false, never from absence. Its popover SHALL keep the content in ink-3 under the live line "This event was deleted." with Close as the primary action, remove Join, Record and Open in Calendar, and tell the router to forget the event's Record intent.

#### Scenario: Deleted elsewhere
- **WHEN** the open event is deleted in Calendar.app
- **THEN** the popover shows "This event was deleted." with Close focused, the content dimmed, and the block fades out behind it

### Requirement: Read only, access lost or hidden while open
An event that became read only SHALL gain its footer reason; lost access SHALL replace the popover's content with "Halo can't see your calendar anymore." with Open System Settings and Close; hiding the event's calendar SHALL close the popover.

#### Scenario: Access revoked
- **WHEN** an event popover is open and Calendars access is revoked
- **THEN** the content is replaced by "Halo can't see your calendar anymore." with Open System Settings and Close

### Requirement: Meeting popover
A Halo meeting block SHALL open a popover with its title, "Meeting recorded in Halo" with the meeting symbol, date and time, duration, source app when known, linked event when linked, the summary's first line and open next steps (or "Transcript only"), transcript state, Open Meeting as the primary action when the router serves it, and the footer "On this Mac". A recording SHALL open the same with Open Recording.

#### Scenario: Meeting popover
- **WHEN** the user double-clicks a Halo meeting block
- **THEN** the popover shows the meeting's facts and Return opens the meeting

#### Scenario: Recording popover
- **WHEN** the fixture source supplies an imported recording and the user opens its block
- **THEN** the popover reads "Recording imported into Halo" with the recording symbol, and Open Recording is the prominent button that Return performs

### Requirement: Live meeting popover and sources
A live meeting's popover SHALL add the gold dot in its well and the elapsed time. Meeting and recording popovers SHALL open only for items a Halo item source supplies.

#### Scenario: Live meeting
- **WHEN** the user opens the popover of a fixture meeting that is recording
- **THEN** the gold dot sits in its opaque well beside the elapsed time, and nothing else in the popover is gold

### Requirement: Dictation popover
A dictation tick SHALL open a popover with its time, its first three lines of words cut at a word boundary (full text for VoiceOver), its length and Open in Dictations (primary). For a ready dictation with copyable text, it SHALL offer Copy through the same function as Dictations' Copy. A cluster SHALL list its dictations by time and first line, open with focus on the list and the first row selected, with ↑ ↓ moving the row selection and Return opening the selected one in Dictations.

#### Scenario: Dictation length in the popover
- **WHEN** the owner opens a dictation with a measured length of 59,999 ms
- **THEN** the detail shows `0:59` using the Dictations clock format, with an accessibility label of "Duration, 59 seconds"
- **AND** a measured zero shows `0:00`, while an unknown length is omitted

#### Scenario: Dictation cluster
- **WHEN** the user clicks a tick that clusters four dictations and presses ↓ then Return
- **THEN** the second dictation opens in Dictations

#### Scenario: Dictation has no words to copy
- **WHEN** a saved correction makes a completed dictation's shown text empty or only spaces, tabs, carriage returns or line feeds
- **THEN** its popover, tick context menu and Event menu offer Open in Dictations and omit Copy
- **AND** restoring nonblank shown text makes Copy available again, including when the first word falls beyond the grid preview

### Requirement: Halo items change while open
A meeting moved to Trash while its popover is open SHALL show "This meeting was moved to Trash." with Close; a deleted dictation SHALL show "This dictation was deleted." with Close; a state change SHALL crossfade. No Halo item popover SHALL offer to move a recorded item.

#### Scenario: Meeting trashed
- **WHEN** a meeting's popover is open and the meeting is moved to Trash from another window
- **THEN** the popover shows "This meeting was moved to Trash." with Close

#### Scenario: Dictation deleted
- **WHEN** a dictation's popover is open and the dictation is deleted in Dictations
- **THEN** the popover shows "This dictation was deleted." with Close focused, and Copy and Open in Dictations are gone

### Requirement: Halo item popover keyboard
Halo item popovers SHALL follow the shared keyboard rules with these Tab orders with Keyboard navigation on (design.md D15 lists them with it off): meeting and recording, the linked event (when drawn), Open Meeting or Open Recording, then Put Back when trashed and add-trash-everywhere has merged; dictation, Copy then Open in Dictations, with ⌘C copying; dictation cluster, the list as one stop with ↑ ↓ inside, then Open in Dictations. A trashed or deleted state SHALL have Close as its only stop.

#### Scenario: Linked event from a meeting
- **WHEN** a meeting popover has a drawn linked event and the user presses Tab then Return
- **THEN** the event's block is selected and the same popover moves to it showing the event

#### Scenario: Copy a dictation by keyboard
- **WHEN** a dictation popover is open with focus on its root and the user presses ⌘C
- **THEN** the dictation's text is on the pasteboard and "Copied" shows in place

### Requirement: Month day overflow popover
In Month, "+N more" SHALL open a popover anchored to the label listing every event and Halo item of that day, all-day and multi-day first then timed by start, each with its stripe, time or "All day", a two-line title and its status glyphs, under a header button with the day's date and a trailing chevron that opens Day view; at most 10 rows SHALL be visible before the list scrolls. A click on a Month day number SHALL open Day view.

#### Scenario: See hidden events
- **WHEN** December 9 shows "+3 more" and the user clicks it
- **THEN** a popover lists all of December 9's events in order with "Wednesday, December 9" at the top

### Requirement: Cluster overflow popover
In Day and Week, a cluster's "+N more" block SHALL open the same overflow popover anchored to that block, listing every event of the cluster (shown and hidden) under the header "<weekday, month day> · <span>", with the same rows, keys, push and live rules as the day overflow popover; its Open in Day View header button SHALL be omitted in Day view.

#### Scenario: Whole overlap in one place
- **WHEN** a Week cluster from 2:00 to 4:00 PM on December 9 shows two events and "+3 more", and the user presses Tab until "+3 more" is focused and presses Return
- **THEN** a popover headed "Wednesday, December 9 · 2:00 to 4:00 PM" lists all five events by start, with its arrow on the "+3 more" block

### Requirement: Overflow navigation
In the overflow popover, ↑ ↓ SHALL move a row selection; Return or a click SHALL push that row's event or Halo item content into the same popover with a "‹ <day>" back button, at the same width with its anchor kept; ← or Esc SHALL go back with the row still selected; Esc on the list SHALL close it. Rows SHALL insert and remove with a height animation when the day changes elsewhere.

#### Scenario: Open and go back
- **WHEN** the user presses ↓ twice, Return, then Esc
- **THEN** the third event's details show in the popover, then the list returns with the third row selected

### Requirement: Go to Date popover
⇧⌘T and a click on the period title SHALL open Go to Date below the title, closing any calendar popover first. With add-date-picker merged it SHALL be that change's picker popover in date mode (typed line with its preview, chips, and a month grid that always draws six rows) and the section SHALL add no parser; before then it SHALL be the interim graphical system picker with Today, Cancel and Go at a fixed size, closing by the shared picker's rules (a click outside is Cancel).

#### Scenario: Stable height
- **WHEN** the user pages from February to March in Go to Date's grid
- **THEN** the popover's height does not change

### Requirement: Go to Date keyboard
In Go to Date, Return (or Go) SHALL go to the date in the current view (Year stays in Year with that day focused; Day and Week move the strip there), except that a weekend date in five-day Week SHALL open in Day view. Esc SHALL cancel and return focus to the period title, and arrows SHALL move days. With the shared picker, T SHALL choose today, Page Up and Page Down SHALL move months and Tab SHALL follow its order (typed line, chips, month buttons, grid, Cancel, Apply).

#### Scenario: Typed date
- **WHEN** add-date-picker has merged and the user presses ⇧⌘T, types "first week of March" and presses Return
- **THEN** the resolved date showed under the typed line before Return, and the view moves to that week

#### Scenario: A weekend date in five-day Week
- **WHEN** the user applies a weekend date from Go to Date in five-day Week
- **THEN** Calendar shows the chosen date in Day view without changing the five-day Week setting

### Requirement: Interim Go to Date keyboard
With the interim system picker, Tab SHALL move through the grid, Today, Cancel and Go with Keyboard navigation on, and SHALL stay on the grid with it off, where Return SHALL be Go, Esc Cancel and T Today.

#### Scenario: Interim keyboard
- **WHEN** add-date-picker has not merged and the user presses ⇧⌘T, → twice and Return
- **THEN** the view moves to the day two days after the period's start, and focus returns to the period title

### Requirement: Hidden-calendars popover
The hidden button SHALL name what is hidden ("2 calendars hidden", "Dictations hidden", "2 calendars and Dictations hidden") and open a popover below it with the same heading, listing hidden calendars by account (unchecked checkbox, swatch, name) and hidden Halo kinds, with Show All (shows every hidden calendar and Halo kind, then closes) and Show Calendar List. Checking a row SHALL show that calendar at once while the row stays, checked, until the popover closes, and the count SHALL update.

#### Scenario: Sidebar collapsed
- **WHEN** the sidebar is collapsed, Work is hidden, and the user clicks "1 calendar hidden"
- **THEN** the popover lists Work under its account, and checking it brings Work's events back while the row stays in place

#### Scenario: Only a Halo kind hidden
- **WHEN** no calendar is hidden and the user unchecks Dictations
- **THEN** the header button reads "Dictations hidden", and its popover lists Dictations with its symbol

### Requirement: Hidden-calendars keyboard
In the hidden-calendars popover, focus SHALL open on the list with the first row selected, Space SHALL toggle the focused row, ↑ ↓ SHALL move between rows, Tab SHALL go rows, Show All, Show Calendar List with Keyboard navigation on (rows only with it off, where both buttons are View menu items), and Show Calendar List SHALL reveal the sidebar's Calendars group and flash its header once.

#### Scenario: Reveal the list
- **WHEN** the user tabs to Show Calendar List and presses Space
- **THEN** the sidebar shows its Calendars group and the group header flashes once

### Requirement: Every popover action has a keyboard path
With Keyboard navigation off, every button in every popover state SHALL be reachable without the pointer: by Return (the primary action), Esc or ⌘W (close), ⌘C (copy a selection, or the dictation), Tab then Space (an in-place disclosure), ← (back in the overflow popover), or an item in the Event menu (Get Info, Join Call, Copy Link, Open in Calendar, Record When It Starts, the Open item for a Halo item, Show Linked Event), which acts on the open popover's object.

#### Scenario: Join with Keyboard navigation off
- **WHEN** Keyboard navigation is off and the popover of an event starting tomorrow with a Zoom link is open
- **THEN** Event › Join Call opens the call and Event › Copy Link copies it, though Tab never reaches either button

### Requirement: Selectable text and Copy Link
The event popover's title, location, URL and notes, and a dictation popover's words, SHALL be selectable, and ⌘C SHALL copy a selection; with nothing selected ⌘C SHALL do nothing in an event popover. Copy Link SHALL put only the link on the pasteboard and confirm "Copied" in place.

#### Scenario: Copy an address
- **WHEN** the user selects the location text in an event popover and presses ⌘C
- **THEN** the selected address is on the pasteboard

### Requirement: Focus returns even when the anchor is gone
When a popover closes, focus SHALL return to the first of: its anchor; the same object at its new place; the slot cursor at the object's former time in the visible period; the grid; the period title (header and sidebar anchors: the button or row, else the period title or the sidebar list). The presenter SHALL make the main window key before setting focus, and VoiceOver focus SHALL follow.

#### Scenario: Deleted event
- **WHEN** an event's popover shows "This event was deleted." and the user presses Return
- **THEN** the popover closes and the slot cursor sits at the deleted event's start time with keyboard focus

#### Scenario: Show All removes the anchor
- **WHEN** the user presses Show All in the hidden-calendars popover
- **THEN** the popover closes, the hidden button leaves the header, and focus is on the period title

### Requirement: Changes that close an open popover
While a popover is open, a section, period or view change, the strip moving sideways, ⌘F's search list, hiding its calendar, a Settings change to days per week, first day of week, time zone support or the display zone, ⌘W, minimizing or closing the window, a sheet, or another popover SHALL close it.

#### Scenario: Days per week changed
- **WHEN** an event popover is open and the user changes days per week from 7 to 5 in Settings
- **THEN** the popover closes and focus returns by the fallback chain of design.md D32

### Requirement: Changes that re-anchor an open popover
While a popover is open, a reload move within the visible columns, vertical scrolling, zoom (⌘+ ⌘− or pinch), window resize, full screen, the sidebar toggled, the all-day strip opened or closed, or a Settings change to day start or end, week numbers or declined events SHALL re-anchor it after layout, keeping it open.

#### Scenario: Zoom with a popover open
- **WHEN** an event popover is open and the user presses ⌘+
- **THEN** the hours grow, the popover stays open, and its arrow points at the block's new rect

#### Scenario: Sidebar toggled
- **WHEN** an event popover is open and the user hides the sidebar
- **THEN** the popover stays open with its arrow on the block

### Requirement: Time passing while open
An open event popover SHALL follow the calendar's clock. 10 minutes before the start "Starts in 10 min" SHALL appear and Join SHALL become the primary action; the minute numbers SHALL change in place without a height change. Each change SHALL be one crossfade with at most one height change, and focus on a control that leaves SHALL move to the content root.

#### Scenario: Starting soon
- **WHEN** an event popover is open at 2:49 PM for a 3:00 PM call with a Zoom link and the clock reaches 2:50 PM
- **THEN** "Starts in 10 min" appears, Join becomes the prominent button, and the height changes once

### Requirement: Start and end while open
When an open event popover's event starts, the caption SHALL become "In progress · <n> min left", VoiceOver SHALL hear "Starts now", and the Record switch SHALL leave, replaced by "Halo is recording this event" when a linked recording is live. When it ends, the caption, the video call line, Copy Link and Join SHALL leave and VoiceOver SHALL hear "Ended".

#### Scenario: Focused switch leaves at the start
- **WHEN** Keyboard navigation is on, focus is on the Record switch, and the event starts
- **THEN** the switch leaves, focus moves to the popover's root, and VoiceOver hears "Starts now"

#### Scenario: Event ends
- **WHEN** a popover is open for a 3:00 to 3:30 PM call with a Zoom link and the clock reaches 3:30 PM
- **THEN** the caption, the video call line, Copy Link and Join leave in one crossfade, and VoiceOver hears "Ended"

### Requirement: A snapshot entry per popover state
Each popover state in design.md D13 to D18, D28 and D33 SHALL have its own entry in `App/WindowSnapshot.swift`, rendered whole-window in light and dark by `make snapshots` with a real `NSPopover` opened over its anchor by an after-show hook, captured with the union of the window and its child windows clamped to the screen, and reviewed for truncation, clipping, arrow placement, gold misuse, red and the D35 contrast gate.

#### Scenario: Popover entries present
- **WHEN** `make snapshots` finishes
- **THEN** every `calendar-popover-*` entry listed in tasks.md section 14 has a light and a dark PNG showing the popover with its arrow on its anchor

#### Scenario: Popover past the window edge
- **WHEN** the `calendar-popover-edge-leading` entry renders a popover that extends past the window's leading edge
- **THEN** its PNG contains the whole popover, not only the part over the window
