# Spec Delta: date-entry

## Purpose

The one control a user enters dates, times and date ranges with: the field, its popover (typed entry, chips, month grid, time field, range mode), keyboard, VoiceOver, hover, motion and contrast; how the popover is anchored, placed, sized, drawn, focused, kept live and closed; the library Lens's range on it; the clock-time lint guard; and the snapshots that show every state.

## ADDED Requirements

### Requirement: One shared date control

Every place in Halo where a user enters a date, a time or a date range SHALL use the shared HaloUI control (`DateField`, `.datePickerPopover` or `.dateRangePickerPopover`) in `.date`, `.dateAndTime` or `.range` mode. No view SHALL use a stepper-only or text-only date field.

#### Scenario: No stepper date fields
- **WHEN** the Swift sources in `App` and `Packages/HaloUI` are searched for `.datePickerStyle(.stepperField)`, `.datePickerStyle(.field)` and `CustomRangePopover`
- **THEN** nothing is found

### Requirement: Field shows the value in words

`DateField` SHALL show its value as English words in the locale's order: "Today", "Tomorrow" or "Yesterday", otherwise a short date such as "Wed, Dec 9" with the year when it is not the current year, then in `.dateAndTime` mode the time in the Mac's hour cycle. The field, the popover's preview and Apply's accessibility label SHALL use one wording; the preview MAY only add the date after a relative word.

#### Scenario: Today with a time on a US Mac
- **WHEN** a `.dateAndTime` field holds today at 14:30 on an en_US Mac
- **THEN** it reads "Today, 2:30 PM"

#### Scenario: 24-hour Mac
- **WHEN** the same field is shown on an en_GB Mac
- **THEN** it reads "Today, 14:30"

#### Scenario: Another year
- **WHEN** a `.date` field holds December 4, 2025 and now is in 2026
- **THEN** it reads "Thu, Dec 4, 2025"

#### Scenario: Same wording in the preview
- **WHEN** the pending value is Friday, December 11, 2026 at 3:00 PM
- **THEN** the preview reads "Fri, Dec 11, 3:00 PM", and after Apply the field reads "Fri, Dec 11, 3:00 PM"

#### Scenario: A day-only phrase preserves and previews the time
- **WHEN** on December 7, 2026, the user types "tomorrow" into a `.dateAndTime` field holding December 7 at 2:30 PM on an en_US Mac
- **THEN** the preview and its settled VoiceOver announcement read "Tomorrow, Tue, Dec 8, 2:30 PM", and Apply keeps 2:30 PM

### Requirement: Time zone shown only when it differs

A field and the popover's time row SHALL show the value's time zone short name only when that zone differs from the Mac's time zone. The name SHALL follow daylight saving on the value's own date, in the calendar's locale.

#### Scenario: Different time zone
- **WHEN** a field holds today, December 7, 2026, at 11:30 AM in America/Los_Angeles on a Mac set to America/New_York
- **THEN** it reads "Today, 11:30 AM PST"

#### Scenario: Summer value
- **WHEN** a field holds July 14, 2027 at 11:30 AM in America/Los_Angeles on an en_US Mac set to America/New_York
- **THEN** the zone reads "PDT" and VoiceOver reads "Pacific Daylight Time"

#### Scenario: Same time zone
- **WHEN** a field's value is in the Mac's own time zone
- **THEN** no time zone name is shown

### Requirement: Field look

The field SHALL follow DESIGN.md Inputs (`surface` fill, `border` stroke, 6 pt radius, a minimum height of 28 that grows when the text wraps, the `calendar` symbol in ink-2, the graphite focus ring). It SHALL never cut its text; it wraps when its container is narrower than the words, and a caller MAY give a minimum width so a row does not shift when the value changes.

#### Scenario: Narrow container
- **WHEN** the field's container is narrower than "Thu, Dec 4, 2025, 11:30 AM PST"
- **THEN** the words wrap to a second line, the field grows to two lines, and no character is cut or replaced by an ellipsis

### Requirement: Empty, disabled and invalid fields

An empty optional field SHALL show its placeholder (default "Add Date") in ink-2. A disabled field SHALL show no hover, take no focus and open no popover. A field the caller marks invalid SHALL draw its stroke in `error`.

#### Scenario: Empty optional field
- **WHEN** an optional field has no value
- **THEN** it reads "Add Date" in ink-2, and opening a `.dateAndTime` one shows today selected with the time set to now rounded down to 5 minutes and no Remove Date

#### Scenario: Disabled field
- **WHEN** a disabled field is clicked or hovered
- **THEN** no popover opens and no hover fill is drawn

### Requirement: Field changes are undoable

A field SHALL register an undo on its window's undo manager for each change it makes to its value (Apply, Remove Date, Delete), unless its caller turns this off because it journals its own edits.

#### Scenario: No window undo manager
- **WHEN** a field that owns its Undo has no window undo manager
- **THEN** it shows its current value but is disabled, does not open the picker, and leaves the value unchanged
- **AND** a field whose caller journals its edits remains editable without a window undo manager unless otherwise disabled

#### Scenario: Undo a cleared date
- **WHEN** an optional field with a value has keyboard focus and the user presses Delete and then Command-Z
- **THEN** the field is empty after Delete and holds its old value again after Command-Z

### Requirement: Popover contents

The popover SHALL contain, top to bottom: a typed entry line with a preview line under it; quick chips; a month header with previous and next month buttons; a month grid; in `.dateAndTime` mode a time row; and a footer with Cancel and Apply, plus Remove Date for an optional field with a value. Nothing in the picker SHALL be gold.

#### Scenario: Date and time popover
- **WHEN** a `.dateAndTime` field opens its popover
- **THEN** the typed line, the four single-date chips, the month header, six grid rows, the time row, Cancel and Apply are shown

#### Scenario: Range popover
- **WHEN** a `.range` picker opens
- **THEN** the five range chips are shown and there is no time row

#### Scenario: Remove Date
- **WHEN** an optional field with a value opens its popover and the user chooses Remove Date
- **THEN** the popover closes and the field is empty

### Requirement: Quick chips

Single-date chips SHALL be Today, Tomorrow, Next Monday and In a week; range chips SHALL be Today, This week, Last 7 days, This month and Last 30 days. In `.date` and `.range` mode a chip SHALL apply and close at once. In `.dateAndTime` mode a chip SHALL set the pending day, keep the time and show its month, and SHALL draw as selected when the pending value's day equals it. Chips SHALL wrap and never be cut.

#### Scenario: Chip keeps the time
- **WHEN** a `.dateAndTime` value is today at 2:30 PM and the user chooses Tomorrow
- **THEN** the pending value is tomorrow at 2:30 PM, the Tomorrow chip is selected and the popover stays open

#### Scenario: Date chip applies
- **WHEN** a `.date` field opens its popover and the user chooses Tomorrow
- **THEN** the popover closes, the field reads "Tomorrow" and the field has keyboard focus

### Requirement: A day click applies in date mode

In `.date` mode a single click on a day, or Space on the focused day, SHALL apply that day and close the popover. In `.dateAndTime` mode it SHALL set the pending day and keep the time.

#### Scenario: One click
- **WHEN** a `.date` field opens its popover and the user clicks December 11
- **THEN** the popover closes and the field reads "Fri, Dec 11"

### Requirement: Month grid

The month grid SHALL start each week on the calendar's first weekday (the system setting) and SHALL always draw six rows of seven days, so switching months never changes its size. It SHALL mark today with a graphite ring, draw the selected day with a graphite fill and on-graphite number, draw unselected day numbers and weekday initials in `ink` for contrast on the opaque picker body, and draw a 3 pt dot under each day in `marks`.

#### Scenario: Four-row month
- **WHEN** February 2026 (which starts on a Sunday) is shown with Sunday as the first weekday
- **THEN** the grid still has six rows and the popover's size equals its size for August 2026

#### Scenario: Monday first
- **WHEN** the calendar's first weekday is Monday
- **THEN** the weekday header starts with M and each row starts on a Monday

### Requirement: Month grid without a picker

`DatePickerMonthGrid` SHALL draw from its own model (the shown month, an optional selection day or band, today, marks, the focused and hovered days, the contrast and motion flags) and report clicks, drags, paging and hover through closures, so another view can show it without a picker state or an Apply step.

#### Scenario: A band with no picker
- **WHEN** the grid is drawn from a model whose selection is the week of December 6, 2026 with graphite ends turned off
- **THEN** that week is drawn as one `selection` band and a click on a day calls the select closure at once

### Requirement: Month change motion

Switching months SHALL slide the days 12 pt in the direction of travel and cross-fade over the `snap` duration with no overshoot, or change opacity over 120 ms with no slide under Reduce Motion. Nothing in the picker SHALL animate while idle.

#### Scenario: Reduce Motion
- **WHEN** Reduce Motion is on and the user moves to the next month
- **THEN** the grid changes by an opacity transition of 120 ms with no slide

### Requirement: Typed entry with a preview

Each edit of the typed line SHALL resolve through `DateResolver` with the picker's preference (`resolveRange` with the same preference in range mode). A readable result SHALL show in words in the preview line and be selected in the grid at once, before anything is applied. Return in the typed line SHALL apply the previewed result, or the grid's value when the line is empty.

#### Scenario: Phrase previewed
- **WHEN** the user types "next fri 3pm" on Monday, December 7, 2026
- **THEN** the preview reads "Fri, Dec 11, 3:00 PM", the grid shows December with the 11th selected, and the field's value is unchanged until Apply or Return

#### Scenario: Typing on the field opens the popover
- **WHEN** a field has keyboard focus and the user types "t"
- **THEN** the popover opens with "t" in the typed line and the typed line focused

#### Scenario: Typing after applying the previous draft
- **WHEN** the user applies "thu", returns to the field and types "t" to open the picker again
- **THEN** the new draft starts with "t" and remains editable if the dismissed editor delivers a late update

#### Scenario: Typing after a click
- **WHEN** the user clicks a `.date` field to open its popover and types "tomorrow"
- **THEN** the characters go into the typed line and the preview reads "Tomorrow, Tue, Dec 8"

### Requirement: A typed time keeps the day

A time typed with no day SHALL keep the pending day when the field had a value or a day was chosen in the popover; only an empty field with no chosen day SHALL take the resolver's today-or-tomorrow day.

#### Scenario: Time only keeps the day
- **WHEN** a `.dateAndTime` field holds Friday, December 11, 2026 at 2:30 PM and the user types "3pm"
- **THEN** the preview reads "Fri, Dec 11, 3:00 PM"

#### Scenario: Rolled to tomorrow
- **WHEN** an empty optional `.dateAndTime` field opens at 6:44 PM on an en_US Mac and the user types "6"
- **THEN** the preview reads "Tomorrow, Tue, Dec 8, 6:00 PM"

### Requirement: Unreadable typed text

While the user types, unresolved text SHALL show no message: the last readable preview stays, dimmed, and Apply keeps its look. After a 500 ms pause, or on Return or Apply, unreadable non-empty text SHALL show "Halo can't read that as a date." (range mode: "as a range.") with an example and the error glyph, and Apply SHALL turn off until the text is readable or empty. Nothing unreadable SHALL be applied.

#### Scenario: No flicker while typing
- **WHEN** the user types five characters 100 ms apart that do not resolve yet
- **THEN** no unreadable message is shown until 500 ms after the last character

#### Scenario: Unreadable text
- **WHEN** the user types "blue moon" and pauses
- **THEN** the preview line shows the unreadable message with the error glyph and Apply is off

#### Scenario: Unreadable range
- **WHEN** the user types "blue moon" in a range picker and pauses
- **THEN** the preview line reads "Halo can't read that as a range. Try “last 2 weeks” or “Dec 1 to 7”." with the error glyph and Apply is off

#### Scenario: Return before the pause
- **WHEN** the user types "blue moon" and presses Return at once
- **THEN** the unreadable message shows, nothing is applied and the popover stays open

### Requirement: Preview height

In every mode the preview area SHALL reserve 32 pt for two lines of wrapping text and show the complete error example when present.

#### Scenario: Stable popover during text entry
- **WHEN** the user types in any picker mode and the preview changes from a readable date to an error and its example
- **THEN** the complete example fits within the reserved two lines and the popover keeps its size throughout typing and error display

### Requirement: Time field

In `.dateAndTime` mode the time row SHALL show the time in the Mac's hour cycle, step by 5 minutes with Up and Down and its step buttons (snapping to the 5-minute grid first), and by one hour with Shift-Up and Shift-Down. Its step buttons SHALL name their keys in their tooltips. It SHALL accept typed times read by `resolveTime` and keep typed minutes exactly. A date-only choice SHALL keep the current wall-clock time on the new day, also across a daylight saving change.

#### Scenario: Snap then step
- **WHEN** the time is 2:32 PM and the user presses Up
- **THEN** the time is 2:35 PM

#### Scenario: Typed exact minutes
- **WHEN** the user types "3:07pm" and presses Tab
- **THEN** the time is 3:07 PM

#### Scenario: Time kept across a change
- **WHEN** the value is March 13, 2027 at 9:00 AM in America/New_York and the user chooses March 14
- **THEN** the pending value is March 14, 2027 at 9:00 AM EDT (13:00 UTC)

### Requirement: Unreadable time

An unreadable typed time SHALL show "Type a time like 2:30 PM." with the example in the Mac's hour cycle, draw the time field's stroke in `error`, and turn Apply off until it is fixed.

#### Scenario: Unreadable time
- **WHEN** the user types "25:99" and presses Tab on an en_US Mac
- **THEN** the error line reads "Type a time like 2:30 PM." and Apply is off

#### Scenario: Example on a 24-hour Mac
- **WHEN** the same happens on an en_GB Mac
- **THEN** the error line reads "Type a time like 14:30."

### Requirement: Range mode

In `.range` mode a click SHALL select one day as the whole range and set the anchor; a Shift-click or a second click SHALL end the range at that day; a drag SHALL select from the press day to the release day; Space and Shift-arrow keys SHALL do the same from the keyboard. A clicked or dragged range SHALL wait for Apply or Return. The ends SHALL always be ordered, paging months SHALL keep the anchor, and the line above the grid SHALL name the range and its day count.

#### Scenario: Before choosing a range on the grid
- **WHEN** the range picker opens
- **THEN** the empty preview line reads "Click the start date, then the end date." in the existing preview style, until the user starts a range on the grid or the typed preview takes its place

#### Scenario: Drag
- **WHEN** the user drags from December 2 to December 5
- **THEN** December 2 to 5 is drawn as one band, the line reads "Dec 2 to 5 · 4 days", and Apply gives December 2 at 00:00 to December 6 at 00:00

#### Scenario: Backwards clicks
- **WHEN** the user clicks December 9 and then December 1
- **THEN** the range is December 1 to 9

#### Scenario: Across months
- **WHEN** the anchor is November 28 and the user pages to December and Shift-clicks December 3
- **THEN** the range is November 28 to December 3 and the band covers the leading November days in December's grid

### Requirement: Keyboard opening and grid keys

Space, Return or Down Arrow on the field SHALL open the popover with focus on the typed line and the grid's focused day on the selected day (or today). Down Arrow in the typed line SHALL move focus to the grid. In the grid, Left and Right SHALL move a day, Up and Down a week, Page Up and Page Down a month (same day number, clamped), T SHALL go to today, and Space SHALL select. Moving the focused day out of the shown month SHALL show the month that holds it.

#### Scenario: Space opens
- **WHEN** a field holding December 11 has keyboard focus and the user presses Space
- **THEN** the popover is key, the typed line has focus and the grid's focused day is December 11

#### Scenario: Into the grid
- **WHEN** the popover is open with focus on the empty typed line and the user presses Down Arrow
- **THEN** the grid has focus on its focused day

#### Scenario: Arrow across a month
- **WHEN** the focused day is December 31 and the user presses Right
- **THEN** January of the next year is shown with January 1 focused

#### Scenario: Page with clamping
- **WHEN** the focused day is January 31 and the user presses Page Down
- **THEN** February is shown with its last day focused

#### Scenario: Today key
- **WHEN** the grid has focus on a day in March and the user presses T
- **THEN** the current month is shown with today focused and selected

### Requirement: Tab order

With Full Keyboard Access on, Tab SHALL move through the typed line, the chips, the previous and next month buttons, the grid, the time field, Remove Date, Cancel and Apply in that order, skipping parts the mode does not show. With Full Keyboard Access off, Tab SHALL move through the typed line, the grid and the time field (the macOS convention for buttons), and every button's action SHALL have a key or a typed equivalent.

#### Scenario: Range mode tab order
- **WHEN** Full Keyboard Access is on and the user presses Tab repeatedly in a range popover
- **THEN** focus visits the typed line, the five chips, the month buttons, the grid, Cancel and Apply, and never a time field

#### Scenario: Tab order without Full Keyboard Access
- **WHEN** Full Keyboard Access is off and the user presses Tab repeatedly in a `.dateAndTime` popover
- **THEN** focus visits the typed line, the grid and the time field, in that order

### Requirement: Popover anchored with an arrow

The popover SHALL be an `NSPopover` anchored to its field (or to the anchor control the caller names, such as the Lens range control), preferring the edge below the anchor, with its arrow pointing at the anchor.

#### Scenario: Below with an arrow
- **WHEN** a field in the middle of the screen opens its popover
- **THEN** the popover window lies entirely below the field and its arrow points at the field

### Requirement: Popover stays on screen

When the screen has no room below the anchor, the popover SHALL open above it; near a side of the screen it SHALL shift along the edge to stay inside the screen's visible frame. Because it is its own window, it SHALL never be clipped by Halo's window.

#### Scenario: Bottom of the screen
- **WHEN** a field within 100 pt of the bottom of the screen's visible frame opens its popover
- **THEN** the popover window lies entirely above the field and inside the visible frame, with the arrow pointing down at the field

#### Scenario: Right edge of the screen
- **WHEN** a field within 40 pt of the right edge of the visible frame opens its popover
- **THEN** the popover window lies entirely inside the visible frame and the arrow still points at the field

#### Scenario: Left edge of the screen
- **WHEN** a field within 40 pt of the left edge of the visible frame opens its popover
- **THEN** the popover window lies entirely inside the visible frame and the arrow still points at the field

#### Scenario: Taller than the window
- **WHEN** a field near the bottom of a small window opens its popover
- **THEN** the popover extends past the window's frame and is drawn whole

### Requirement: Popover size is fixed

The popover's content size SHALL be fixed per mode and set before it opens, so switching months, typing, previews, errors, live updates and range changes never change its size while it is open.

#### Scenario: Size is stable
- **WHEN** the user pages through twelve months and types into the typed line
- **THEN** the popover window's frame never changes

### Requirement: Popover surface, appearance and motion

The popover body SHALL draw an opaque `surface` fill so content behind it does not show through. AppKit SHALL continue to draw the arrow. The picker SHALL follow its window's light or dark appearance, draw Halo's boundaries in their High Contrast values when its Increase Contrast input is on, and open and close without animation when its Reduce Motion input is on. Both inputs SHALL come from the system settings unless a caller fixes them.

#### Scenario: Dark appearance
- **WHEN** a field in a dark window opens its popover
- **THEN** the popover, its arrow and every control in it use the dark appearance with no light seam at the arrow

#### Scenario: Reduce Motion
- **WHEN** Reduce Motion is on and the popover opens
- **THEN** it appears at full size with no scale animation

### Requirement: Live while open

While the popover is open it SHALL take a new time, time zone, accessibility setting or set of marks without changing its size, its pending value or its shown month: on a change of the caller's data, after each page, at midnight, and on a time zone, clock or accessibility setting change. The marks SHALL be asked from the caller for each month the grid shows.

#### Scenario: Midnight while open
- **WHEN** the popover is open at 11:59 PM on December 7, 2026 and the day changes
- **THEN** the today ring moves to December 8, the chips are evaluated for December 8, and the popover's frame is unchanged

#### Scenario: New item while open
- **WHEN** the Lens range popover is open and a dictation finishes today
- **THEN** today's day gains a dot without the popover closing or resizing

#### Scenario: Marks for a paged month
- **WHEN** the user pages from December to November
- **THEN** the caller's marks are asked for November's grid and its days with items are dotted

### Requirement: Popover focus

On every open, the popover SHALL become key and move keyboard focus to its typed line. After Apply, Cancel or Esc, the anchor's window SHALL become key and keyboard focus SHALL return to the anchor through the caller's focus binding; when the anchor cannot take focus (a menu with Full Keyboard Access off), focus SHALL return to the window's first responder from before the popover opened.

#### Scenario: Focus moves in
- **WHEN** the user opens a field's popover with a click
- **THEN** the popover window is key and the typed line has focus

#### Scenario: Return applies and returns focus
- **WHEN** the user selects December 11 in a `.dateAndTime` grid with Space and presses Return
- **THEN** the popover closes, the field reads "Fri, Dec 11" with its time and the field is the focused element

### Requirement: Popover closing

Return and Apply SHALL apply and close. Esc and Cancel SHALL close without changing the value. A click outside SHALL close without changing the value (macOS convention) and leave focus where the click put it. A click on the anchor while its popover is open SHALL close it as a cancel and SHALL NOT reopen it. Only one picker popover SHALL be open at a time, and a popover SHALL close when its anchor leaves its window.

#### Scenario: Esc cancels and returns focus
- **WHEN** the user opens a field's popover, chooses another day in the grid and presses Esc
- **THEN** the popover closes, the field's value is unchanged and the field has keyboard focus

#### Scenario: Click outside cancels
- **WHEN** the user chooses another day and clicks outside the popover
- **THEN** the popover closes and the value is unchanged

#### Scenario: Click on the field while open
- **WHEN** the popover is open and the user clicks its field
- **THEN** the popover closes as a cancel and does not reopen

#### Scenario: One at a time
- **WHEN** one field's popover is open and another field's popover is opened
- **THEN** the first popover is closed

### Requirement: Picker inside another popover

A picker opened from inside another popover SHALL close alone on Esc or Cancel, leave the parent open and key with focus back on its field, and SHALL treat a click on the parent as a click outside.

#### Scenario: Inside another popover
- **WHEN** a field inside an open popover opens its picker and the user presses Esc
- **THEN** only the picker closes, the parent popover stays open and key, and the field inside it has keyboard focus

#### Scenario: Click on the parent
- **WHEN** a picker opened from inside a popover is open and the user clicks elsewhere in the parent popover
- **THEN** the picker closes without changing its value and the parent popover stays open

### Requirement: VoiceOver names

The field SHALL be one button element with the caller's label, the value in words with any time zone spelled out, and the hint "Opens a calendar." The grid SHALL be labeled with its month, and each day SHALL be a button labeled with its full date followed by today, selected or range position, and "has items" where they apply. Apply's accessibility label SHALL name what it applies. The hosted views SHALL carry these strings, not only the state.

#### Scenario: Day label
- **WHEN** VoiceOver reaches December 7, 2026, which is today, selected and has items
- **THEN** it reads "Monday, December 7, today, selected, has items"

#### Scenario: Apply names the value
- **WHEN** the pending value is Friday, December 11 at 3:00 PM
- **THEN** Apply's accessibility label is "Apply Fri, Dec 11, 3:00 PM"

### Requirement: VoiceOver announcements

The settled preview line, typed-entry errors and time errors SHALL be announced, at most once per 500 ms while the user is typing, so there is no announcement per keystroke.

#### Scenario: Debounced preview
- **WHEN** the user types five characters 200 ms apart
- **THEN** one announcement is made, for the text after the last character

### Requirement: Quiet hover

Fields, days, chips, month buttons and time step buttons SHALL show a quiet hover: the `sunken` fill fading in over about 110 ms and out over about 160 ms, with no scale, shadow, glow or gold, distinct from selection and focus, absent on disabled controls, and instant under Reduce Motion. Every action SHALL be reachable without hover.

#### Scenario: Hover is not the only way
- **WHEN** a day, chip or button is used from the keyboard without a pointer
- **THEN** every action is reachable with no hover

### Requirement: Increase Contrast

When the picker's Increase Contrast input is on, the today ring SHALL be 2 pt, hovered and in-range days and chips SHALL add a `border` stroke so a fill is never the only boundary, and colors SHALL resolve to their High Contrast token values in the matching light or dark appearance. Text drawn on the opaque picker body SHALL measure at least 4.5:1 and the dots at least 3:1 in light, dark and Increase Contrast.

#### Scenario: Increase Contrast
- **WHEN** Increase Contrast is on and a day is hovered
- **THEN** the day has a `border` stroke in addition to its fill, and the today ring is 2 pt

### Requirement: Library Lens custom range

The Lens range menu SHALL offer All time, Today, This week, Last 7 days, This month, Last 30 days and Custom…. Custom… SHALL open the range picker anchored to the range control with the recent preference, on the current Lens range or, from All time, on the last 7 days, with the days that hold visible items in the section dotted. Apply SHALL set the Lens range to the chosen days (exclusive end); Cancel, Esc and a click outside SHALL leave it unchanged.

#### Scenario: Opens on the last 7 days
- **WHEN** the Lens is All time and the user chooses Custom… on December 7, 2026
- **THEN** the range picker opens with December 1 to 7 selected and the "Last 7 days" chip selected

#### Scenario: Applies a dragged range
- **WHEN** the user drags December 2 to 4 and presses Return
- **THEN** the Lens range is December 2 at 00:00 to December 5 at 00:00 and the label reads "Dec 2 to 4"

#### Scenario: Esc leaves the Lens
- **WHEN** the user opens Custom…, drags another range and presses Esc
- **THEN** the Lens range is unchanged

#### Scenario: Typed month looks back
- **WHEN** the user types "March" into the Lens range picker on December 7, 2026
- **THEN** the preview selects March 1 to 31, 2026

### Requirement: Lens presets stay relative

A preset chosen for the Lens (from the menu, from a range chip, or by applying a range equal to a preset at the current time) SHALL be kept as that preset and evaluated at the current time whenever the Lens is read. If a chosen chip represents different days by the time the Lens commits, the interval selected in the picker SHALL be kept as fixed days. A hand-picked range that equals no preset SHALL be kept as fixed days.

#### Scenario: Last 7 days the next day
- **WHEN** the user chooses Last 7 days on December 7, 2026 and the Lens is read on December 8
- **THEN** the range is December 2 to December 9 (exclusive end), the label reads "Last 7 days" and the menu checks Last 7 days

#### Scenario: Midnight before a chip choice commits
- **WHEN** the picker selects Last 7 days on December 7, 2026 and the Lens receives that selection just after local midnight
- **THEN** the Lens keeps December 1 to 8 (exclusive end) as fixed days, the label reads "Dec 1 to 7" and the menu checks Custom…

### Requirement: Lens range label and removal

The Lens range menu label and its checkmark SHALL name the same preset when the Lens holds one or its range equals one at the current time ("Last 7 days"), otherwise the label SHALL name the days ("Dec 1 to 7") and the menu SHALL check Custom…. `CustomRangePopover`, the stepper `DateField` and `CustomRange` SHALL be removed.

#### Scenario: Label names a chip
- **WHEN** the user opens Custom… and chooses the Last 30 days chip
- **THEN** the popover closes, the range menu's label reads "Last 30 days" and the menu checks Last 30 days

### Requirement: Clock times follow the Mac

Every time of day the picker shows SHALL be formatted with `Date.FormatStyle` or a `DateFormatter` template in the Mac's locale, so the hour cycle and the 24-hour switch apply. `make lint` SHALL fail on any `"HH:mm"`, `"H:mm"` or `"HH:mm:ss"` string literal in `App` or `Packages/HaloUI/Sources` (guard `clockTimes`).

#### Scenario: Planted literal
- **WHEN** a Swift file in `Packages/HaloUI/Sources` contains the literal `"HH:mm"`
- **THEN** `make lint` reports `clockTimes` and fails

### Requirement: Snapshots of every popover state

`App/WindowSnapshot.swift` SHALL register 27 `date-picker-*` whole-window entries covering the field gallery (including disabled, invalid and narrow fields) and every popover state listed in design.md D16, rendered in light and dark, and SHALL draw `library-shipping-lens-custom` as the whole library window with the range popover open. Every entry SHALL be key in both appearances.

#### Scenario: Snapshot run
- **WHEN** `make snapshots` runs
- **THEN** it writes `date-picker-*-light.png` and `date-picker-*-dark.png` for all 27 entries and `library-shipping-lens-custom-light.png` and `-dark.png`, and no line reads `key=false`

#### Scenario: Same size across months
- **WHEN** `date-picker-month-four-rows` and `date-picker-month-six-rows` are rendered
- **THEN** the popover frames in their log lines are the same size (a smoke check; the binding check is the popover frame test while paging)

### Requirement: Snapshot run captures popovers whole

The snapshot run SHALL place a window that adopts `SnapshotPlacement` with it instead of centering it, SHALL capture the union of a window's frame and its child windows' frames clipped to the screen, and SHALL log the first child window's size. Existing entries SHALL keep their names and image sizes.

#### Scenario: Flipped entry
- **WHEN** the `date-picker-flipped` PNG is rendered
- **THEN** the popover lies above its field with the arrow pointing down at it, and the whole popover is in the image

#### Scenario: Existing entries unchanged
- **WHEN** `make snapshots` runs after this change and its `snapshot wrote` lines are compared with a baseline run made before the snapshot run changed
- **THEN** every entry registered before this change, except the redrawn `library-shipping-lens-custom`, is written under the same name with the same image size
