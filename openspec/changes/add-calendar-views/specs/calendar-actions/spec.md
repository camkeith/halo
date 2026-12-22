# Spec Delta: calendar-actions

## Purpose

Defines how every action on a calendar surface reaches the rest of Halo or another app: one `CalendarLinkRouter`, the actions served by this change (Open in Calendar, Join, links in the browser, Open in Dictations), the rule that an action the router cannot serve is not drawn anywhere, the Record When It Starts surface with the contract `add-calendar-links` implements behind it, and the seams (clock, date picker provider, Halo item sources) that let this change ship before `add-meeting-capture`, `improve-timeline` and `add-date-picker` merge.

## ADDED Requirements

### Requirement: One router for every action
Every action a calendar surface offers (popover rows and buttons, block hover toggles, context menu items, Event menu items, VoiceOver custom actions, the primary action, the now and next line's "· Halo will record") SHALL ask one `CalendarLinkRouter` whether it is available and SHALL perform through it. An action the router reports as hidden SHALL be absent from every surface at once: not drawn, not in the Tab order, not in a menu, not a VoiceOver action, and never shown disabled.

#### Scenario: No dead buttons on develop
- **WHEN** the production router cannot open meetings and the user opens an upcoming event with a Zoom link
- **THEN** the popover shows Join and Open in Calendar, and no Open Meeting button, no Record switch, no Record item in the block's context menu and no Record action for VoiceOver

#### Scenario: Fixture router shows every surface
- **WHEN** the Debug fixture router serves every action and the same event is opened
- **THEN** the Record switch and its note appear in the popover, the block shows the Record toggle on hover, and the context menu lists Record When It Starts

### Requirement: Actions served by this change
The default router SHALL serve Open in Calendar (opens the Calendar app, tooltip "Opens the Calendar app", never promising a specific event), Copy Link (only the link to the pasteboard), links from the URL row and notes (open in the browser, tooltip "Opens in your browser"), and Open in Dictations (selects the Dictations section and pushes that dictation's detail).

#### Scenario: Reply to an invitation
- **WHEN** the user presses Reply in Calendar in an invitation's popover
- **THEN** the Calendar app opens and Halo's popover stays open

#### Scenario: Open a dictation from the calendar
- **WHEN** the user opens a dictation tick's popover and presses Return
- **THEN** the Dictations section shows that dictation's detail

### Requirement: Join through the default router
The default router SHALL serve Join by opening the call link with the handler `NSWorkspace.urlForApplication(toOpen:)` returns, and Join's tooltip SHALL name that app, or say "in your browser" when the handler is the default browser, never guessing the app from the link's host.

#### Scenario: Zoom link in the browser
- **WHEN** the fake workspace resolves an https zoom.us link to the default browser
- **THEN** Join's tooltip reads "Opens the call in your browser"

### Requirement: Actions hidden or never offered
The default router SHALL report Open Recording and the Record intent as hidden. It SHALL show Open Meeting and Open Note when their sections ship (`add-small-requests` D1). No action SHALL edit, move or delete a calendar event while `CalendarEditing.isAvailable` is false (`add-calendar-editing` adds Edit, Duplicate and Delete once it is true), and Halo SHALL make no network call for any action.

#### Scenario: Default router answers
- **WHEN** the tests ask the default router about each action for an upcoming event with a call link
- **THEN** Open Recording and the Record intent are hidden, Open Meeting and Open Note are shown, and performing Join through a fake workspace opens the link without any network request from Halo

### Requirement: Record When It Starts surface
When the router serves the Record intent for an occurrence that has not started, is not all-day, declined or canceled, and has a call link in its URL, location or notes, Halo SHALL offer "Record When It Starts" on the block on hover (an icon toggle with the armed symbol), in the event popover's Halo rows as a switch with its note, in the block's context menu and as a VoiceOver custom action.

#### Scenario: No call link
- **WHEN** an upcoming event has no call link
- **THEN** no Record toggle appears anywhere for it, even with the fixture router

### Requirement: Armed occurrence
An armed occurrence SHALL show the armed symbol `record.circle` in ink at rest on its block, "Halo will record this event when it starts." in its popover, "· Halo will record" in the now and next line when it is next, and the VoiceOver value "Halo will record". A repeating event's switch SHALL apply to that occurrence only and say "Only this occurrence." Nothing about an armed event SHALL be gold.

#### Scenario: Armed at rest
- **WHEN** the fixture router reports the 3:30 PM call as armed
- **THEN** its block shows `record.circle` in ink without hover, the header line ends "· Halo will record", and no other block shows the symbol

#### Scenario: Repeating event
- **WHEN** the user turns on the switch for one occurrence of a weekly call with the fixture router
- **THEN** the switch's note reads "Only this occurrence." and the router receives that occurrence's key only

### Requirement: Forget the Record intent of a deleted event
This change SHALL call the router's `forgetRecordIntent` with the occurrence key when an open popover's event is declared deleted, and SHALL pass the router identifiers only, never the event's title. How a router stores and applies the intent is add-calendar-links' (design.md D8).

#### Scenario: Deleted while armed
- **WHEN** an armed event's popover is open and the event is deleted elsewhere
- **THEN** the popover shows the deleted state and the router receives `forgetRecordIntent` for that occurrence

### Requirement: This change never starts a recording
No code in this change SHALL start, stop or ask for a recording; an armed event's start SHALL change only the calendar's own surfaces (design.md D33), and what happens at the start is the serving router's (design.md D8).

#### Scenario: Armed event starts
- **WHEN** the fixture router reports the 3:00 PM call as armed and the clock reaches 3:00 PM
- **THEN** the popover's Record switch leaves, and no call to the capture hub or meeting capture was made by this change

### Requirement: Clock seam
The calendar SHALL take time from one `CalendarClock` that ticks at each minute boundary, on day change, on clock and time zone changes and on wake. It SHALL be the library window's own clock, so the window runs one minute timer, and it SHALL pass ticks on only while a calendar surface is visible.

#### Scenario: Minute tick
- **WHEN** the clock ticks from 2:18 PM to 2:19 PM with Week of today showing
- **THEN** the now line, its pill, "18 min left" and the now and next line all update in the same frame from the same `now`

#### Scenario: No tick when hidden
- **WHEN** no calendar surface is visible and a minute passes
- **THEN** the calendar gets no tick, and it gets one as soon as a surface is visible again

#### Scenario: No timer when the window is hidden
- **WHEN** the library window is covered, minimized or closed
- **THEN** no minute timer is scheduled

### Requirement: Date picker seam
Go to Date and the mini month SHALL use `add-date-picker`'s `.datePickerPopover` and `DatePickerMonthGrid` when that change has merged. Otherwise Go to Date SHALL use a graphical system date picker through `CalendarDatePickerProvider` with Today, Cancel and Go, and the mini month SHALL be a graphical system date picker in range mode showing the visible period, without event dots; neither SHALL be a second implementation of the shared picker or a stepper-only date field.

#### Scenario: Interim picker
- **WHEN** add-date-picker has not merged and the user presses ⇧⌘T
- **THEN** a popover with a graphical month and Today, Cancel and Go opens below the period title, and Go moves the calendar to the chosen day

### Requirement: Halo item sources
Halo items SHALL reach the grid only through `CalendarHaloItemSource` values, one per kind. This change SHALL ship the dictation source; a kind with no source SHALL not be drawn, listed in the sidebar's Halo group or offered in Settings › Calendar.

#### Scenario: Develop build
- **WHEN** the app runs without meeting capture
- **THEN** the sidebar's Halo group lists only Dictations, Settings › Calendar offers only Dictations under Show in Calendar, and no meeting block is drawn
