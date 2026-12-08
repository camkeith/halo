# Spec Delta: calendar-popovers

## Purpose

Defines every popover in the Calendar section as a finished surface: the read-only event popover for each kind of event, the Halo meeting, recording and dictation popovers, the day and cluster overflow popover, Go to Date and the hidden-calendars popover. Covers their shared presentation (anchoring, edges, sizing, dismissal, keyboard, VoiceOver, hover, appearance, contrast and motion), each one's content and actions, live updates while open, and a snapshot entry per state.

## ADDED Requirements

### Requirement: One presenter, one popover
Every calendar popover SHALL be shown by one `CalendarPopoverController` through `NSPopover` with SwiftUI content and the system arrow pointing at its anchor, and at most one calendar popover SHALL be open at a time.

#### Scenario: Second popover
- **WHEN** an event popover is open and the user presses ⇧⌘T
- **THEN** the event popover closes and Go to Date opens with its arrow on the period title

### Requirement: Anchor rect
The positioning rect SHALL be the anchor clipped to the visible area: an event block's visible rect; the clicked segment of a multi-day or all-day bar, or its first visible segment when opened by keyboard; a 44 pt band at the top of the visible part of a block taller than the viewport; or the frame of a Month pill, a Month "+N more" label, a cluster's "+N more" block, a dictation tick, the period title or the hidden-calendars button.

#### Scenario: Multi-day bar
- **WHEN** the user clicks the Wednesday segment of a Monday-to-Friday all-day bar and presses Return
- **THEN** the popover's arrow points at the Wednesday segment

#### Scenario: Tall block
- **WHEN** the user opens a block taller than the visible grid
- **THEN** the arrow points at the top of the block's visible part, near its title

### Requirement: Preferred edge
For grid anchors the preferred edge SHALL be trailing (right) when the popover's width plus 18 pt fits beside the anchor inside the window, else leading, else bottom; for header and sidebar anchors it SHALL be bottom.

#### Scenario: Room on the right
- **WHEN** the user opens Monday's 10:00 AM event in Week at the ideal window width
- **THEN** the popover opens on the block's trailing side

#### Scenario: Block at the trailing edge
- **WHEN** the user opens an event in Sunday's column
- **THEN** the popover opens on the block's leading side

### Requirement: Never clipped, on any display
A calendar popover SHALL never be clipped by the main window or a screen edge: near a screen edge it SHALL flip to the opposite edge or slide along its anchor edge with the arrow still on the anchor, and on a window that spans displays it SHALL open on the display of the anchor rect. Moving the window SHALL move the popover with it.

#### Scenario: Bottom of the screen
- **WHEN** a block near the bottom of a short screen is opened
- **THEN** the popover slides up so it fits, and its arrow still points at the block

#### Scenario: Two displays
- **WHEN** the window spans two displays and the anchor block is on the second
- **THEN** the popover opens on the second display, fully visible

### Requirement: Fixed widths and a bounded height
Each popover kind SHALL have a fixed width (event and Halo item 320 pt, day and cluster overflow 280 pt with a pushed event at 320 pt, Go to Date the shared picker's fixed width or the interim provider's fixed width, hidden calendars 280 pt). Height SHALL be at most the anchor screen's visible height minus 24 pt and at most 640 pt; overflowing content SHALL scroll in one scroll view while the header and the action row stay pinned.

#### Scenario: Long notes
- **WHEN** an event's notes are longer than the maximum height allows
- **THEN** the popover reaches its maximum height, the body scrolls, and the title and actions stay visible

### Requirement: Anchor scrolled away
If the anchor scrolls out of view while its popover is open, the popover SHALL stay open pointing at the nearest visible edge of the grid, and SHALL close only by the dismissal rules.

#### Scenario: Scroll past
- **WHEN** an event popover is open and the user scrolls the grid until the block is out of view
- **THEN** the popover stays open with its arrow at the grid's edge nearest the block

### Requirement: Opens at its final size
A popover SHALL open at its final size whenever its data is available. The event popover SHALL wait up to 80 ms for the event's detail before showing.

#### Scenario: Fast detail
- **WHEN** the detail arrives in 20 ms
- **THEN** the popover appears once with all rows and never resizes

### Requirement: Late detail changes the height once
When the detail arrives after the wait, the popover SHALL show every detail row known to exist with its label and a one-row skeleton line (three lines for notes), then crossfade the text in over 120 ms and change height at most once, by the difference, keeping its anchor edge and arrow.

#### Scenario: Slow detail
- **WHEN** the detail arrives after 300 ms for an event with notes and four invitees
- **THEN** the popover shows at once with the Notes and Invitees labels and skeleton lines, and when the detail arrives the text fades in and the height changes exactly once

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
Popovers SHALL use application-defined behavior: a click inside Halo outside the popover closes it and the click still acts; a double-click on another block re-anchors the open popover to that block; Esc, a section, period or view change, the day strip starting to move sideways, closing the window, or a sheet from another feature closes it; a vertical scroll of the hours and Halo becoming inactive SHALL NOT close it. Esc and click-outside SHALL have the same effect.

#### Scenario: Watching another app
- **WHEN** an event popover is open and the user switches to Calendar.app
- **THEN** the popover stays open in Halo's window

#### Scenario: Click another block
- **WHEN** an event popover is open and the user clicks a different block once
- **THEN** the popover closes and the clicked block is selected

#### Scenario: Double-click another block
- **WHEN** an event popover is open and the user double-clicks a different block
- **THEN** the same popover moves to that block and shows its content

### Requirement: Focus in and Tab order
Opening a popover by Return, Space, ⌘I, a click or a double-click SHALL make it key with focus on its content root. Tab and ⇧Tab SHALL move through the popover's controls in visual order and stay inside it.

#### Scenario: Tab order
- **WHEN** the popover of an invitation with seven invitees, a URL and a Join button has focus on its root and the user presses Tab repeatedly
- **THEN** focus visits the invitees disclosure, Reply in Calendar, the URL, Join and Open in Calendar in that order, then returns to the invitees disclosure

### Requirement: Esc, Return and Space
Esc SHALL close a popover from anywhere inside and return focus to its anchor (a block keeps its selection). Return SHALL perform the popover's one primary action when it has one and otherwise do nothing; Return or Space on a focused control SHALL activate it; Space on the root SHALL close the popover; ⌘I SHALL close an event or Halo item popover.

#### Scenario: Return with a primary action
- **WHEN** the popover of a recorded event is open with focus on the root and the user presses Return
- **THEN** the linked meeting opens

#### Scenario: Esc returns focus
- **WHEN** the user opens an event with Return and presses Esc
- **THEN** the popover closes and the event's block is selected and focused

### Requirement: Arrows move between events while open
With focus on the root of an event or Halo item popover, ↑ ↓ ← → SHALL move the selection to the nearest event by the grid's rules and re-anchor the same popover to it with its content, stopping at the visible period's edge. Menu chords SHALL keep working, and one that changes the period or view SHALL close the popover first.

#### Scenario: Keyboard only
- **WHEN** the user selects an event with Tab, presses Return, then →
- **THEN** the popover moves to the nearest event on the next day and shows that event

#### Scenario: Period chord
- **WHEN** a popover is open and the user presses ⌃⌘3
- **THEN** the popover closes and Month shows

### Requirement: VoiceOver in popovers
A popover SHALL be announced with its object's label and move VoiceOver focus to its title; rows SHALL read as "label, value" in visual order; buttons SHALL say their effect and destination ("Join, opens the call in Zoom", "Open in Calendar, opens the Calendar app"); closing SHALL return VoiceOver focus to the anchor; an arrow move SHALL announce the new event's label.

#### Scenario: Reading a row
- **WHEN** VoiceOver reaches the Repeat row of a weekly event
- **THEN** it reads "Repeat, every week on Tuesday"

### Requirement: Live announcements
Live changes in an open popover SHALL post accessibility announcements: "Updated in another app" at medium priority, and "This event was deleted." and "Halo can't see your calendar anymore." at high priority.

#### Scenario: Deleted while reading
- **WHEN** VoiceOver is on, an event popover is open and the event is deleted on the phone
- **THEN** VoiceOver announces "This event was deleted." and focus is on Close

### Requirement: Hover in popovers
Every clickable row and button in a popover SHALL show a fill step to `sunken` on hover (100 to 120 ms in, 160 ms out; links go ink-2 to ink; instant under Reduce Motion); plain text rows SHALL show none; hover SHALL never reveal the only path to an action.

#### Scenario: Hover a link
- **WHEN** the pointer rests on "Open in Calendar"
- **THEN** its text goes from ink-2 to ink over about 110 ms and back over 160 ms when the pointer leaves

### Requirement: Popover appearance
Popover content SHALL draw no background of its own, so the system popover material runs under the body and the arrow as one surface (the same rule as the shared date picker), in light and dark, with `rule` separators, ink-3 labels, ink values, Martian Mono times and an SF Pro 17 semibold title in every state. Nothing in a popover SHALL be gold except a live recording's dot inside its `surface` well. Content changes SHALL fade with `settle` or 120 ms, never scale, glow or bounce.

#### Scenario: Dark appearance
- **WHEN** the Mac is in dark mode and an event popover is open
- **THEN** the content sits on the dark popover material with dark tokens, no seam at the arrow, and no gold

### Requirement: Increase Contrast in popovers
With Increase Contrast on, the system popover border SHALL show, popover separators and outlines SHALL use `border`, swatches SHALL gain a 1 pt `border` ring, and skeleton lines SHALL use `border` at 40 percent.

#### Scenario: Increase Contrast
- **WHEN** Increase Contrast is on and an event popover is open
- **THEN** its separators are `border` and the calendar swatch has a 1 pt `border` ring

### Requirement: Event popover field order
The event popover SHALL be read only in this change and SHALL show, in this order and omitting rows with nothing to show: title with location and a video-call line; one status caption (canceled, changed occurrence, in progress, starting soon); the live line; Date; Repeat; Calendar (swatch, name, account); Alerts; Show as (only when not Busy); Invitation or Invitees; URL; Notes; Halo rows; and a footer with any read-only reason and Open in Calendar.

#### Scenario: Own event
- **WHEN** the user opens a non-repeating event on a writable calendar with a location, a 10-minute alert and notes
- **THEN** the popover shows the title, location, Date, Calendar "Work · iCloud", Alert "10 minutes before", the notes and a footer with Open in Calendar, and no Repeat, Invitees or Show as row

### Requirement: Event popover rows stay in place
Rows SHALL keep their order and positions in every state of the event popover, with a 68 pt label column.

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
An invitation's popover SHALL show an Invitation row reading "From <organizer>." followed by the user's own status ("You haven't replied.", "You said maybe.", "You declined." or "You accepted."), Reply in Calendar, up to 5 other invitee names, and the footer "Invitation: change it in Calendar"; an organized event with invitees SHALL show an Invitees row with "You're the organizer", the names and Invite in Calendar.

#### Scenario: Needs reply
- **WHEN** the user opens an invitation they have not answered
- **THEN** the Invitation row reads "From Sam Lee. You haven't replied." with Reply in Calendar, and no control offers to accept or decline in Halo

#### Scenario: Organizer
- **WHEN** the user opens an event they organize with three invitees
- **THEN** the Invitees row reads "You're the organizer" with three names and Invite in Calendar

#### Scenario: Accepted
- **WHEN** the user opens an invitation they accepted on their phone
- **THEN** the Invitation row reads "From Sam Lee. You accepted." with Reply in Calendar, and the footer reads "Invitation: change it in Calendar"

### Requirement: Invitee names are held only while open
Invitee names SHALL be read when the popover opens, held only while it is open, and never stored or logged; other invitees' reply statuses SHALL NOT be read.

#### Scenario: Names dropped on close
- **WHEN** the user opens and then closes an invitation's popover with three invitees
- **THEN** no invitee name remains in the model, and the backend was never asked for another invitee's status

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
The event popover SHALL offer Open in Calendar in every state, Reply or Invite in Calendar where invitees apply, Join from 10 minutes before the start until the end when a call link exists (tooltip naming the app or "in your browser"), Open Meeting when a meeting is linked or recording, the Record switch when the event qualifies, and URL and notes links that open in the browser and say so, each only when `CalendarLinkRouter` serves it. No control SHALL edit, move or delete the event.

#### Scenario: Join a call
- **WHEN** the user opens an event starting in 5 minutes with a meet.google.com link and presses Return
- **THEN** the link opens in the browser, and the Join tooltip said "Opens the call in your browser"

#### Scenario: Too early to join
- **WHEN** the event starts in 40 minutes
- **THEN** the popover shows no Join button

### Requirement: Recorded event rows
A recorded event's Halo rows SHALL show "Recorded in Halo · <length>", then the summary's first line in New York with its open next steps count, or "Transcript only" without a summary.

#### Scenario: Recorded with a summary
- **WHEN** the fixture router and source report the event as recorded with a summary and two open next steps
- **THEN** the Halo rows read "Recorded in Halo · 42 min", the summary's first line in New York, "2 next steps open", and Open Meeting is the prominent button

#### Scenario: Recorded, transcript only
- **WHEN** the linked meeting has no summary
- **THEN** the Halo rows read "Recorded in Halo · 42 min" and "Transcript only"

### Requirement: Primary action
The event popover's primary action SHALL be Open Meeting when present, else Join when joinable now, else none; it SHALL be drawn as the one prominent graphite button.

#### Scenario: Recorded and joinable
- **WHEN** an in-progress event is both linked to a recording meeting and has a call link
- **THEN** Open Meeting is the prominent button and Join is a plain button

### Requirement: Changed and moved while open
On every refetch the store SHALL re-resolve the open popover's exact occurrence. Changed rows SHALL update in place with a 120 ms crossfade and the live line "Updated in another app" for 4 s. A move within the drawn range SHALL re-anchor the popover to the new block; a move outside it SHALL keep the popover in place with "Moved to <day>, <time>." and Go There, which navigates there and keeps the popover on the event.

#### Scenario: Renamed on the phone
- **WHEN** the popover for "Design review" is open and the title is changed to "Design crit" on the phone
- **THEN** the title crossfades to "Design crit", "Updated in another app" shows for 4 s, and the popover does not move or close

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
A dictation tick SHALL open a popover with its time, its first three lines of words cut at a word boundary (full text for VoiceOver), its length, Open in Dictations (primary) and Copy. A cluster SHALL list its dictations by time and first line, with ↑ ↓ moving and Return opening the selected one in Dictations.

#### Scenario: Dictation cluster
- **WHEN** the user clicks a tick that clusters four dictations and presses ↓ then Return
- **THEN** the second dictation opens in Dictations

### Requirement: Halo items change while open
A meeting moved to Trash while its popover is open SHALL show "This meeting was moved to Trash." with Close; a deleted dictation SHALL show "This dictation was deleted." with Close; a state change SHALL crossfade. No Halo item popover SHALL offer to move a recorded item.

#### Scenario: Meeting trashed
- **WHEN** a meeting's popover is open and the meeting is moved to Trash from another window
- **THEN** the popover shows "This meeting was moved to Trash." with Close

#### Scenario: Dictation deleted
- **WHEN** a dictation's popover is open and the dictation is deleted in Dictations
- **THEN** the popover shows "This dictation was deleted." with Close focused, and Copy and Open in Dictations are gone

### Requirement: Halo item popover keyboard
Halo item popovers SHALL follow the shared keyboard rules with these Tab orders: meeting and recording, the linked event (only when drawn), Open Meeting or Open Recording, then Put Back when trashed and add-trash-everywhere has merged; dictation, Copy then Open in Dictations, with ⌘C copying; dictation cluster, the list as one stop with ↑ ↓ inside, then Open in Dictations. A trashed or deleted state SHALL have Close as its only stop.

#### Scenario: Linked event from a meeting
- **WHEN** a meeting popover has a drawn linked event and the user presses Tab then Return
- **THEN** the event's block is selected and the same popover moves to it showing the event

#### Scenario: Copy a dictation by keyboard
- **WHEN** a dictation popover is open with focus on its root and the user presses ⌘C
- **THEN** the dictation's text is on the pasteboard and "Copied" shows in place

### Requirement: Month day overflow popover
In Month, "+N more" SHALL open a popover anchored to the label listing every event and Halo item of that day, all-day and multi-day first then timed by start, each with its stripe, time or "All day", a two-line title and its status glyphs, under a header button with the day's date that opens Day view; at most 10 rows SHALL be visible before the list scrolls. A click on a Month day number SHALL open Day view.

#### Scenario: See hidden events
- **WHEN** December 9 shows "+3 more" and the user clicks it
- **THEN** a popover lists all of December 9's events in order with "Wednesday, December 9" at the top

### Requirement: Cluster overflow popover
In Day and Week, a cluster's "+N more" block SHALL open the same overflow popover anchored to that block, listing every event of the cluster (shown and hidden) under the header "<weekday, month day> · <span>", with the same rows, keys, push and live rules as the day overflow popover; its Open in Day View header button SHALL be omitted in Day view.

#### Scenario: Whole overlap in one place
- **WHEN** a Week cluster from 2:00 to 4:00 PM on December 9 shows two events and "+3 more", and the user presses Tab until "+3 more" is focused and presses Return
- **THEN** a popover headed "Wednesday, December 9 · 2:00 to 4:00 PM" lists all five events by start, with its arrow on the "+3 more" block

### Requirement: Overflow navigation
In the overflow popover, ↑ ↓ SHALL move a row selection; Return or a click SHALL push that event's popover content into the same popover with a "‹ <day>" back button, widening once to 320 pt with its anchor kept; ←, ⌘[ or Esc SHALL go back with the row still selected; Esc on the list SHALL close it. Rows SHALL insert and remove with a height animation when the day changes elsewhere.

#### Scenario: Open and go back
- **WHEN** the user presses ↓ twice, Return, then Esc
- **THEN** the third event's details show in the popover, then the list returns with the third row selected

### Requirement: Go to Date popover
⇧⌘T and a click on the period title SHALL open Go to Date anchored below the title with its arrow up, closing any calendar popover first. With add-date-picker merged it SHALL be that change's picker popover in date mode (typed line with its preview, chips, and a month grid that always draws six rows) and the section SHALL add no parser; before then it SHALL be the interim graphical system picker with Today, Cancel and Go at a fixed size.

#### Scenario: Stable height
- **WHEN** the user pages from February to March in Go to Date's grid
- **THEN** the popover's height does not change

### Requirement: Go to Date keyboard
In Go to Date, Return (or Go) SHALL go to the date in the current view (Year goes to Day; Day and Week move the strip there), Esc SHALL cancel and return focus to the period title, and arrows SHALL move days; with the shared picker, T SHALL choose today, Page Up and Page Down SHALL move months and Tab SHALL follow its order (typed line, chips, month buttons, grid, Cancel, Apply); with the interim picker, Tab SHALL move grid, Today, Cancel, Go.

#### Scenario: Typed date
- **WHEN** add-date-picker has merged and the user presses ⇧⌘T, types "first week of March" and presses Return
- **THEN** the resolved date showed under the typed line before Return, and the view moves to that week

#### Scenario: Interim keyboard
- **WHEN** add-date-picker has not merged and the user presses ⇧⌘T, → twice and Return
- **THEN** the view moves to the day two days after the period's start, and focus returns to the period title

### Requirement: Hidden-calendars popover
The "N calendars hidden" button SHALL open a popover anchored below it listing hidden calendars by account (unchecked checkbox, swatch, name) and hidden Halo kinds, with Show All and Show Calendar List. Checking a row SHALL show that calendar at once while the row stays, checked, until the popover closes, and the count SHALL update.

#### Scenario: Sidebar collapsed
- **WHEN** the sidebar is collapsed, Work is hidden, and the user clicks "1 calendar hidden"
- **THEN** the popover lists Work under its account, and checking it brings Work's events back while the row stays in place

### Requirement: Hidden-calendars keyboard
In the hidden-calendars popover, Space SHALL toggle the focused row, ↑ ↓ SHALL move between rows, Tab SHALL go rows, Show All, Show Calendar List, and Show Calendar List SHALL reveal the sidebar's Calendars group and flash its header once.

#### Scenario: Reveal the list
- **WHEN** the user tabs to Show Calendar List and presses Space
- **THEN** the sidebar shows its Calendars group and the group header flashes once

### Requirement: A snapshot entry per popover state
Each popover state in design.md D13 to D18 and D28 SHALL have its own entry in `App/WindowSnapshot.swift`, rendered whole-window in light and dark by `make snapshots` with the popover open over its anchor, and reviewed for truncation, clipping, arrow placement, gold misuse and red.

#### Scenario: Popover entries present
- **WHEN** `make snapshots` finishes
- **THEN** every `calendar-popover-*` entry listed in tasks.md section 14 has a light and a dark PNG showing the popover with its arrow on its anchor
