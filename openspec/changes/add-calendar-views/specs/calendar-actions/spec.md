# Spec Delta: calendar-actions

## Purpose

Defines how every action on a calendar surface reaches the rest of Halo or another app: one `CalendarLinkRouter`, the actions served by this change (Open in Calendar, Join, links in the browser, Open in Dictations), the rule that an action the router cannot serve is not drawn anywhere, the Record When It Starts surface with the contract `add-calendar-links` implements behind it, and the seams (clock, date picker provider, Halo item sources) that let this change ship before `add-meeting-capture`, `improve-timeline` and `add-date-picker` merge.

## ADDED Requirements

### Requirement: One router for every action
Every action a calendar surface offers (popover rows and buttons, block hover toggles, context menu items, VoiceOver custom actions, the primary action, the now and next line's "· Halo will record") SHALL ask one `CalendarLinkRouter` whether it is available and SHALL perform through it. An action the router reports as hidden SHALL be absent from every surface at once: not drawn, not in the Tab order, not in a menu, not a VoiceOver action, and never shown disabled.

#### Scenario: No dead buttons on develop
- **WHEN** the production router cannot open meetings and the user opens an upcoming event with a Zoom link
- **THEN** the popover shows Join and Open in Calendar, and no Open Meeting button, no Record switch, no Record item in the block's context menu and no Record action for VoiceOver

#### Scenario: Fixture router shows every surface
- **WHEN** the Debug fixture router serves every action and the same event is opened
- **THEN** the Record switch and its note appear in the popover, the block shows the Record toggle on hover, and the context menu lists Record When It Starts

### Requirement: Actions served by this change
The default router SHALL serve Open in Calendar (opens the Calendar app, tooltip "Opens the Calendar app", never promising a specific event), Join (opens the call link with the registered app or the browser, tooltip naming which), links from the URL row and notes (open in the browser, tooltip "Opens in your browser"), and Open in Dictations (selects the Dictations section and pushes that dictation's detail).

#### Scenario: Reply to an invitation
- **WHEN** the user presses Reply in Calendar in an invitation's popover
- **THEN** the Calendar app opens and Halo's popover stays open

#### Scenario: Open a dictation from the calendar
- **WHEN** the user opens a dictation tick's popover and presses Return
- **THEN** the Dictations section shows that dictation's detail

### Requirement: Actions hidden or never offered
The default router SHALL report Open Meeting, Open Recording, Open Note and the Record intent as hidden. No action SHALL edit, move or delete a calendar event, and Halo SHALL make no network call for any action.

#### Scenario: Default router answers
- **WHEN** the tests ask the default router about each action for an upcoming event with a call link
- **THEN** Open Meeting, Open Recording, Open Note and the Record intent are hidden, and performing Join through a fake workspace opens the link without any network request from Halo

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

### Requirement: Record intent storage contract
The router that serves the Record intent (supplied by `add-calendar-links`) SHALL store it per occurrence by identifiers only (the series key and, for a repeating or detached occurrence, its occurrence date; for a non-repeating event its item identifier), never by start date and never with the title; SHALL keep it when the event is rescheduled; and SHALL forget it when the event is deleted. This change SHALL call `forgetRecordIntent` when an open popover's event is declared deleted.

#### Scenario: Deleted while armed
- **WHEN** an armed event's popover is open and the event is deleted elsewhere
- **THEN** the popover shows the deleted state and the router receives `forgetRecordIntent` for that occurrence

### Requirement: Record intent start contract
The router that serves the Record intent SHALL start recording only when the armed event is in progress and its call app is detected, and otherwise SHALL show the existing record offer; this change SHALL never start a recording itself.

#### Scenario: Call app not running
- **WHEN** a router from `add-calendar-links` holds an armed event that starts while no call app is detected
- **THEN** no recording starts and the existing record offer shows, and no code in this change asked for a recording

### Requirement: Clock seam
The calendar SHALL take time from one `CalendarClock` that ticks at each minute boundary, on day change, on clock and time zone changes and on wake. Until improve-timeline's shared clock is adopted, `LocalMinuteClock` SHALL run its timer only while a calendar surface is visible.

#### Scenario: Minute tick
- **WHEN** the clock ticks from 2:18 PM to 2:19 PM with Week of today showing
- **THEN** the now line, its pill, "18 min left" and the now and next line all update in the same frame from the same `now`

#### Scenario: No timer when hidden
- **WHEN** no calendar surface has been visible for a minute
- **THEN** `LocalMinuteClock` has no scheduled timer

### Requirement: Date picker seam
Go to Date and the mini month SHALL use `add-date-picker`'s `.datePickerPopover` and `DatePickerMonthGrid` when that change has merged. Otherwise they SHALL use a graphical system date picker through `CalendarDatePickerProvider` with Today, Cancel and Go, and SHALL never ship a second implementation of the shared picker or a stepper-only date field.

#### Scenario: Interim picker
- **WHEN** add-date-picker has not merged and the user presses ⇧⌘T
- **THEN** a popover with a graphical month and Today, Cancel and Go opens below the period title, and Go moves the calendar to the chosen day

### Requirement: Halo item sources
Halo items SHALL reach the grid only through `CalendarHaloItemSource` values, one per kind. This change SHALL ship the dictation source; a kind with no source SHALL not be drawn, listed in the sidebar's Halo group or offered in Settings › Calendar.

#### Scenario: Develop build
- **WHEN** the app runs without meeting capture
- **THEN** the sidebar's Halo group lists only Dictations, Settings › Calendar offers only Dictations under Show in Calendar, and no meeting block is drawn
