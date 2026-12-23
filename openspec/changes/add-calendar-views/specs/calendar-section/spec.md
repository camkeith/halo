# Spec Delta: calendar-section

## Purpose

Defines the Calendar sidebar section: its Day, Week, Month and Year views, the continuous day strip with swipe and snap, the header and its now and next line, the sidebar's Calendars group and mini month, grid geometry and time rules, block text and dense clusters, event blocks and their state channels, the now line, Halo's own items on the grid, search, shortcuts, the Settings › Calendar rows, the retirement of Home's Calendar view mode, and the section's snapshots.

## ADDED Requirements

### Requirement: Calendar is its own sidebar section
The library SHALL have a Calendar section (`LibrarySection.calendar`, title "Calendar", symbol `calendar`) in the primary group directly after Home, listed in `LibrarySectionRegistry.shipping`, whose root is supplied through the owner view seam.

#### Scenario: Section order
- **WHEN** the main window opens on a build with this change
- **THEN** the sidebar lists Home, then Calendar, then the other shipped sections, and ⌘2 selects Calendar

#### Scenario: Opening lands on now
- **WHEN** the user selects Calendar for the first time in an app session
- **THEN** the Week containing today shows, scrolled so the time about one hour before now is at the top of the grid

#### Scenario: Returning restores the place
- **WHEN** the user navigated to next month in Calendar, went to Dictations and came back the same day
- **THEN** Calendar shows next month at the same view and scroll, and on a new day it shows today's period instead

### Requirement: Home's Calendar mode retires
Home and Meetings SHALL no longer offer a Calendar view mode; ⌥⌘3 SHALL stay reserved so the other view mode chords keep their digits, and `CalendarGrid` SHALL remain for the shared month grid. A stored `library.mode.home` of `calendar` SHALL be rewritten to `timeline` once, with a one-time notice "Calendar has its own place in the sidebar." that offers Show Calendar.

#### Scenario: Retired Home mode
- **WHEN** the user's stored Home mode was Calendar and the app launches
- **THEN** Home opens in Timeline, the notice "Calendar has its own place in the sidebar." shows once with Show Calendar, and it never shows again

### Requirement: Four views with Apple Calendar's layout
The section SHALL offer Day (one wide column with a 280 pt day ledger pane listing that day's Halo items and, when an event or Halo item is selected, its details through the popover's content view, in place of a popover: opening an object in Day view moves focus into the ledger and never shows the same content in a popover), Week (7 days, or 5 per Settings), Month (6 by 7 cells) and Year (12 mini months, 4 by 3, or 3 by 4 under 900 pt). Week SHALL be the default.

#### Scenario: Day ledger with nothing selected
- **WHEN** Day view shows a day with two meetings and no event is selected
- **THEN** the ledger pane lists the day's agenda and the two meetings with their kind symbols, and never shows "Nothing selected"

#### Scenario: Day ledger with a selection
- **WHEN** Day view shows a day and the user double-clicks an event
- **THEN** the ledger shows the event's details with the popover's rows and actions, keyboard focus moves into the ledger, and no popover opens

#### Scenario: Month cell overflow
- **WHEN** a Month cell holds more events than fit
- **THEN** each pill shows its time and a title wrapping to at most two lines at a word boundary, and the last line reads "+N more" with N the hidden count

#### Scenario: Year shading
- **WHEN** Year view shows a year with busy and empty days
- **THEN** each day is shaded in one of four neutral steps by its event count, never in a calendar color or gold, today has the graphite tab, and a click on a day opens Day on that date

#### Scenario: Year month title
- **WHEN** the user hovers over a Year month title
- **THEN** a neutral fill appears on the title and clears on exit, with the current view, focus and selection preserved
- **WHEN** the user clicks the title once or activates the focused title button with Return, Space or its accessibility action
- **THEN** Month opens once on the year and month named by the button
- **WHEN** the user drags or scrolls across the title
- **THEN** Year stays open

### Requirement: Calendar header
A pinned header SHALL show, in order: the previous chevron, Today and the next chevron as one fixed-width group; the period title in Archivo 20 pt (wdth 112) as a button that opens Go to Date; and on the trailing edge the hidden button when anything is hidden (named as in calendar-popovers), the time zone menu when Time zone support is on, and the Day, Week, Month, Year segmented control at small size with text segments whose tooltips name both chords.

#### Scenario: Buttons do not move
- **WHEN** the user steps from September to December in Month
- **THEN** the chevrons and Today stay at the same position while the title's width changes

#### Scenario: Small window
- **WHEN** the week of November 29 to December 5, 2026 shows with one calendar hidden in a column too narrow for the whole header
- **THEN** the hidden button reads "1 hidden", the title "Nov 29 to Dec 5, 2026" or "Nov 29 to Dec 5", and in the smallest window the segments are a menu, while the previous chevron and the views stay inside the column and the tooltips and VoiceOver keep the whole title and label

#### Scenario: Hidden button
- **WHEN** the user unchecks two calendars
- **THEN** the header shows "2 calendars hidden", and with none hidden the button is absent

#### Scenario: Period title focus
- **WHEN** keyboard focus is on the period title
- **THEN** the title shows the calendar's focus mark, a 2 pt `graphite` ring with rounded corners inside the title, and no system focus ring; the pointer over it shows the neutral hover fill

### Requirement: Header follows the period
The toolbar subtitle SHALL count the events the period shows. In Day and Week the title SHALL name the days whose columns are at least half visible, updating as the strip moves. Today SHALL always be enabled: away from today's period it goes there, and on today's period it scrolls the hours back to about an hour before now.

#### Scenario: Title follows the strip
- **WHEN** the user swipes the Week strip two days forward from December 7 to 13
- **THEN** the title reads "December 9 to 15, 2026" once those columns are at least half visible

#### Scenario: Today on today's period
- **WHEN** Week of today shows, scrolled to 6:00 AM at 2:18 PM, and the user clicks Today
- **THEN** the hours scroll so about 1:18 PM is at the top, and the period does not change

#### Scenario: Today on a weekend in five-day Week
- **WHEN** the user clicks Today in five-day Week and today is a weekend day
- **THEN** Calendar shows that date in Day view, scrolled to about an hour before now, without changing the five-day Week setting

#### Scenario: Subtitle count
- **WHEN** the visible week holds 14 events
- **THEN** the toolbar subtitle reads "14 events this week"

### Requirement: Now and next line
The header's second line SHALL state what is happening now and next among visible calendars: "Now: <title>, <n> min left · Next: <title> at <time>", "Next: <title> in <n> min" when nothing is in progress, or "Nothing else today", with "· Halo will record" when the next event is armed and the router serves the Record intent.

#### Scenario: In progress and next
- **WHEN** "Design review" runs until 2:36 PM, now is 2:18 PM and "1:1 with Sam" starts at 3:30 PM
- **THEN** the line reads "Now: Design review, 18 min left · Next: 1:1 with Sam at 3:30 PM"

#### Scenario: Canceled meeting
- **WHEN** "Vendor demo" at 3:00 PM is canceled and "1:1 with Sam" starts at 3:30 PM
- **THEN** the line names "1:1 with Sam" as next, never "Vendor demo"

#### Scenario: Armed next event
- **WHEN** the next event is armed to record
- **THEN** the line ends with "· Halo will record"

### Requirement: Now and next line behavior
The now and next line SHALL show on every period, wrap at word boundaries to at most two lines and then truncate, with its full text in its tooltip, follow the calendar's minute clock, and be read by VoiceOver after the period title; each event name in it SHALL be a button that goes to today, scrolls to that event and selects it.

#### Scenario: Jump from the line
- **WHEN** Month view of next month is shown and the user clicks "1:1 with Sam" in the line
- **THEN** Week of today shows, scrolled to that event, and it is selected

### Requirement: Sidebar Calendars group
While Calendar is the selected section, the sidebar SHALL show, after every section row, a Calendars group with account disclosure headers and each calendar's checkbox, color swatch and name. The full row SHALL highlight on hover, and one primary click anywhere in the row SHALL toggle that calendar. Space SHALL toggle the focused calendar, ⌘-click SHALL toggle all, and ⌥⌘-click SHALL show only the clicked calendar. Hidden calendars SHALL be stored as calendar identifiers in Halo's own settings.

#### Scenario: Group placement
- **WHEN** the user selects Calendar with the pointer over the Dictations row
- **THEN** no section row moves, and the Calendars group appears below the last section row with `snap` (a 120 ms fade under Reduce Motion)

#### Scenario: Show only one
- **WHEN** the user ⌥⌘-clicks "Work"
- **THEN** only Work's events remain visible and the header says how many calendars are hidden

#### Scenario: Click the row padding
- **WHEN** the pointer enters the trailing padding of the visible Work row
- **THEN** the whole row shows hover feedback, one primary click there unchecks Work and hides its events, and the feedback clears when the pointer leaves

### Requirement: Sidebar Halo group
Below the Calendars group the sidebar SHALL show a Halo group with one row per Halo kind that has a source in the build, each with its kind symbol, a checkbox and no swatch; the Dictations row SHALL also draw one dictation tick as the lane's legend. Each kind SHALL be shown or hidden by its row and by Settings › Calendar.

#### Scenario: Dictations legend
- **WHEN** Calendar shows on a build without meeting capture
- **THEN** the Halo group holds one row, Dictations, with its symbol and one 2 pt ink-3 tick, and unchecking it removes every tick from the grid

### Requirement: Sidebar mini month
The sidebar SHALL pin a mini month at its bottom with the footer "Add Account in Calendar". With add-date-picker merged it SHALL be the shared month grid with the visible period as a `selection` band, today's graphite tab and event dots; before then, a graphical system date picker in range mode whose selected range follows the visible period, with no dots and no Halo-drawn grid. A click on a day SHALL go to it in the current view (Year stays in Year with that day focused).

#### Scenario: Mini month
- **WHEN** add-date-picker has merged and Week of December 7 is visible
- **THEN** the mini month shows December with that week as a `selection` band, today with the graphite tab and a 3 pt ink-3 dot under days with events, and a click on December 21 shows the week of December 21

#### Scenario: Five-day Week spans a weekend
- **WHEN** the visible Week columns are Friday and the following Monday through Thursday
- **THEN** the shared mini month highlights those five days and omits the in-range accessibility label on Saturday and Sunday

#### Scenario: Interim mini month
- **WHEN** add-date-picker has not merged and the user swipes the Week strip from December 7 to December 14
- **THEN** the system picker's selected range moves to December 14 to 20, and a click on December 21 shows the week of December 21

### Requirement: Hour grid geometry
Day and Week SHALL draw a 56 pt gutter with hour labels in Martian Mono 11 ink-3 in the Mac's hour cycle, hour rules and half-hour rules, an all-day strip of up to three rows with "+N more" that opens it (remembered), overlap clusters side by side under the minimum readable width rule, a minimum block height of 22 pt, `sunken` ground outside Halo's day start and end, and today's column on `surface` inside working hours.

#### Scenario: Hour cycle
- **WHEN** the Mac uses a 12-hour locale
- **THEN** the gutter reads "9 AM", "10 AM", and no UI string uses a fixed 24-hour pattern

#### Scenario: Overlaps
- **WHEN** three events overlap from 10:00 to 11:00 AM on a 200 pt wide day
- **THEN** they share the column in three side-by-side columns, each 1 pt inset from its neighbors

### Requirement: The closed all-day strip shows what fits
Closed, the all-day strip SHALL draw its first two rows as packed and, in its last row, each column's one bar from that row down; "+N more" SHALL appear in a column only when it has two or more such bars. A multi-day bar SHALL be drawn in the last row over each run of columns where it is alone, with a flat end where it is cut, and counted in "+N more" elsewhere.

#### Scenario: Closed all-day strip shows a bar that fits
- **WHEN** Monday has four all-day events and Tuesday three, and the strip is closed
- **THEN** Monday shows two bars and "+2 more", and Tuesday shows all three bars with no "+N more"

#### Scenario: All-day titles wrap
- **WHEN** an all-day title does not fit one line of its bar, as "Pearl Harbor Remembrance Day" in a Week column
- **THEN** its row grows to the lines the title needs, up to three, so the title wraps at word boundaries instead of being cut; a row whose titles fit one line keeps the one-line height, and a title longer than three lines is cut at a word with the whole title in its tooltip and VoiceOver label

### Requirement: Zoom
⌘+ and ⌘− (and pinch) SHALL step the hour height of Day and Week through 32, 40, 48, 64, 80 and 96 pt, stopping at the ends, with block text scaling with it, and SHALL keep the minute at the top of the hours in view. In Month and Year the zoom items SHALL be disabled and text SHALL keep its size (design.md, finishing pass decisions).

#### Scenario: Zoom
- **WHEN** the user presses ⌘+ twice from the default
- **THEN** the hour height is 80 pt and block titles are 14 pt

#### Scenario: Zoom stops at the end
- **WHEN** the hour height is 96 pt
- **THEN** View › Zoom In is disabled and ⌘+ changes nothing

#### Scenario: No zoom in Month
- **WHEN** Month shows
- **THEN** View › Zoom In and Zoom Out are disabled

### Requirement: Time rules
Placement SHALL use the wall-clock hour and minute in the display zone; 23-hour and 25-hour days SHALL draw 24 rows; floating and all-day events SHALL keep their wall-clock time in every display zone without changing the app's default time zone; an all-day span SHALL be the same for an end at 23:59:59 of the last day and at midnight after it; the fetch SHALL be widened by one day on each side of the period.

#### Scenario: Spring forward
- **WHEN** a Week contains the day clocks skip 2:00 to 3:00 AM and an event starts at 3:30 AM
- **THEN** the 2 AM row is empty and the event sits at the 3:30 AM row

#### Scenario: Display zone
- **WHEN** Time zone support is on and the user shows London time while a floating 12:00 PM lunch exists
- **THEN** the lunch still draws at 12:00 PM, and `NSTimeZone.default` is unchanged

### Requirement: Event block anatomy
Each event block SHALL draw a 3 pt leading stripe in its calendar color and a tint of that color (14 percent in light, 22 percent in dark) clamped so ink and ink-2 measure at least 4.5:1, then its title, time range and location by the block text rules, with the full text in its tooltip and VoiceOver label, and glyphs for repeating, call link, location without room, read only, recorded (meeting symbol) and armed (`record.circle` in ink).

#### Scenario: Contrast clamp
- **WHEN** a calendar's color is pure yellow
- **THEN** the block's tint is clamped so ink and ink-2 measure at least 4.5:1 in light, dark and Increase Contrast, and nothing on the block is a gold token

#### Scenario: An all-day bar has no clock time
- **WHEN** a two-day all-day event draws as a bar wide enough for a time after its title
- **THEN** the bar shows its title alone, never a midnight-to-midnight range such as "12 to 12 AM", and its tooltip and VoiceOver label say "All day"

### Requirement: Recorded event tooltip
When the Halo item source provides them, a recorded event's tooltip SHALL add the meeting's summary first line and its open next steps count, or its length and "Transcript only" without a summary.

#### Scenario: Recorded tooltip
- **WHEN** the pointer rests on a recorded event whose fixture meeting has a summary and two open next steps
- **THEN** the tooltip shows the title, time, the summary's first line and "2 next steps open"

### Requirement: Block state channels
Hover SHALL change only the fill, selection only the outline plus one tint step, and in progress only the split of the tint at now plus a time-left line. Past, declined, tentative, needs reply and canceled SHALL each have their pattern as specified in design.md D5.

#### Scenario: Channels combine
- **WHEN** the in-progress block is also selected and hovered
- **THEN** it shows the split tint with "18 min left", the 2 pt graphite outline with the stepped tint, and the hover fill, each distinguishable

#### Scenario: Declined hidden by default
- **WHEN** the user declined an event and Show declined events is off
- **THEN** the event is not drawn; with it on, it draws as an outline with a struck title in ink-2

### Requirement: Calendar colors are user data
User calendar colors SHALL appear only on stripes, tints, swatches and the popover's calendar row, never on text, controls, rules or the now line.

#### Scenario: Colors stay on their marks
- **WHEN** the snapshot fixtures render Week with Apple's twelve preset calendar colors
- **THEN** every pixel in a calendar color belongs to a stripe, a tint, a swatch or a popover calendar row

### Requirement: The now line on the grid
On a period containing today, a 1 pt now line SHALL cross today's column in ink-2 and the other days in `rule`, with a 7 pt dot and a Martian Mono 11 time pill on a ground knockout, drawn above today's blocks with a 1 pt knockout where it crosses one and never across another day's events, and read by VoiceOver as "Now, <time>".

#### Scenario: Above blocks
- **WHEN** the now line crosses an event block in today's column
- **THEN** the line is drawn over the block with a ground knockout on each side and the hour label under the pill is hidden

#### Scenario: No today
- **WHEN** the visible week does not contain today
- **THEN** no now line is drawn

### Requirement: Now line color and timing
The now line SHALL be gold-ink only while Halo is listening or recording and ink-2 (pill text included) at every other time, never red, and SHALL move on the calendar's minute clock, also at midnight, on clock or time zone changes and on wake.

#### Scenario: Pill at rest
- **WHEN** Halo is neither listening nor recording
- **THEN** the now pill's text, the line and the dot are ink-2 and nothing on them is a gold token

#### Scenario: Listening
- **WHEN** the user holds the dictation key while Week of today shows
- **THEN** the line, dot and pill turn gold-ink, and return to ink-2 when listening ends

### Requirement: Halo items on the grid
Halo items SHALL come from one source per kind, and a kind without a source SHALL not be drawn. Meetings and recordings SHALL draw as `surface` blocks with a `border` outline and their kind symbol, never in a calendar color; a meeting linked to an event SHALL draw once as that event's block with the meeting glyph, and as a Halo block when the event's calendar is hidden; a live recording SHALL show the gold dot inside an opaque `surface` well; recorded items SHALL have no move or resize handles.

#### Scenario: Linked meeting drawn once
- **WHEN** a meeting is linked to the 2:00 PM "Design review" occurrence
- **THEN** one block shows, the event's block with the meeting glyph, and no separate Halo block

#### Scenario: Hidden calendar keeps the meeting
- **WHEN** the linked event's calendar is unchecked
- **THEN** the meeting still draws as a Halo block

### Requirement: Dictation lane
Dictations SHALL draw as 2 pt ink-3 ticks in a 6 pt trailing lane per day, 4 pt wide for a cluster within 15 minutes, with no numeral or other mark at rest.

#### Scenario: Dictation tick hover
- **WHEN** the pointer rests on a dictation tick
- **THEN** a tooltip shows the dictation's first words, and a click opens the dictation popover

#### Scenario: Cluster tick
- **WHEN** four dictations fall between 2:02 and 2:14 PM
- **THEN** one 4 pt tick is drawn with no number beside it, and its tooltip reads "4 dictations, 2:02 to 2:14 PM"

### Requirement: Search in Calendar
⌘F SHALL focus the toolbar search while Calendar shows, handled by the calendar view as library lists handle it, and this change SHALL NOT add an Edit › Find item. A query SHALL replace the grid with a list grouped by day of matching events (one year back to one year ahead, filtered in memory) and Halo items with kind symbols; Return SHALL go to the selected item's day and select it; Esc or clearing the field SHALL restore the grid at the same period and scroll.

#### Scenario: Find an appointment
- **WHEN** the user presses ⌘F, types "dentist" and presses Return on the first result
- **THEN** the grid shows that event's day with the event selected

#### Scenario: Command-F outside Calendar unchanged
- **WHEN** a dictation's detail is shown in Dictations and the user presses ⌘F
- **THEN** it behaves as it did before this change, and the calendar search is not involved

### Requirement: Calendar search result count
While a query is active the toolbar subtitle SHALL count Calendar's own results ("3 results") and show nothing until the first answer arrives, never the library's count of matches in collections Calendar does not show.

#### Scenario: Result count in the subtitle
- **WHEN** a query matches two events and a dictation in Calendar's search range
- **THEN** the toolbar subtitle reads "3 results", and after Esc it reads the period's count again

### Requirement: Direct activation of Calendar search results
A single click anywhere within a visible result row SHALL open that exact item through the same navigation as Return. Hover SHALL show a quiet fill without changing selection. A click whose result is no longer available in the current search SHALL leave the search open.

#### Scenario: Open a search result with one click
- **WHEN** the user hovers over another visible result and clicks its row once
- **THEN** hover leaves selection alone and the click opens the clicked result's date with that item selected

#### Scenario: Ignore a stale row activation
- **WHEN** the clicked result is no longer available in the current search
- **THEN** the query stays open and the grid does not navigate to a different result

### Requirement: Calendar shortcuts
`LibraryShortcuts` SHALL bind, with owner `add-calendar-views`: ⌃⌘1 to ⌃⌘4 (Day, Week, Month, Year in the View menu while Calendar shows), D W M Y and T in the grid, ⇧⌘T Go to Date, ⌘← and ⌘→ Previous and Next Period and ⌃⌘← and ⌃⌘→ Previous and Next Day (all four disabled while a text view is first responder), ⌘+ and ⌘− Zoom In and Out, ⌘I Get Info and ⌘R Refresh Calendars.

#### Scenario: Period chords
- **WHEN** Calendar shows Week and the user presses ⌃⌘3
- **THEN** Month shows, and ⌘3 still selects the third section

#### Scenario: Arrows in a text field
- **WHEN** the search field is first responder and the user presses ⌘←
- **THEN** the insertion point moves to the line start and the period does not change

### Requirement: Grid keyboard
In the grid, Tab and ⇧Tab SHALL move to the next and previous event in time, ⌃Tab and ⌃⇧Tab SHALL leave the grid, and arrows, Return, Space and Esc SHALL act as in design.md D20.

#### Scenario: Slot cursor
- **WHEN** nothing is selected in Week and the user presses ↓ twice and → once
- **THEN** a slot outline sits 30 minutes below its start on the next day, and Tab selects the next event after it in time

### Requirement: Shortcut reservations
`LibraryShortcuts` SHALL keep ⌥⇧⌘N, ⌘D, ⌃⌥ arrows and Delete reserved for `add-calendar-editing`, remove the ⌃⌘G reservation, and bind no period to ⌘1 to ⌘4. View › Go to Today SHALL exist without a chord. `ShortcutCollisionTests` SHALL pass with every row.

#### Scenario: Collision check
- **WHEN** `ShortcutCollisionTests` runs against the built menus
- **THEN** it passes with the calendar rows, ⌃⌘G is absent, and ⌥⇧⌘N, ⌘D and Delete are listed as reserved for `add-calendar-editing`

### Requirement: Settings › Calendar
Settings SHALL have a Calendar pane with: Show Calendar Events (access state and the button for that state), Day starts at and Day ends at (defaults 8:00 AM and 6:00 PM), Days per week (7 or 5), Swipe moves by (Day or Week, default Day), First day of week (System or a weekday), Show week numbers, Time zone support, Show declined events, Show in Calendar (one checkbox per Halo kind that has a source), the privacy line and the sync line of design.md D21.

#### Scenario: Working hours
- **WHEN** the user sets Day starts at 7:00 AM
- **THEN** the grid's `sunken` ground ends at 7:00 AM in every day column

#### Scenario: Denied access row
- **WHEN** calendar access is denied
- **THEN** the row reads that Halo can't see the calendar and offers Open System Settings

### Requirement: Settings › Calendar limits
Day starts at and Day ends at SHALL use the shared time field, or the interim system time field before add-date-picker merges. The pane SHALL NOT show rows for event defaults that only `add-calendar-editing` uses.

#### Scenario: Develop build pane
- **WHEN** Settings › Calendar opens on a build without meeting capture
- **THEN** there is no Default duration, Default alert or Default calendar row, and Show in Calendar lists only Dictations

### Requirement: Day and Week are one continuous day strip
Day and Week SHALL draw their day columns on one horizontal strip that moves continuously with a trackpad's two-finger swipe (and any input with precise, phased scroll deltas), momentum included, at the display's refresh rate, while the time gutter stays fixed and the day header and all-day strip move with the columns. In a 5-day Week the strip SHALL hold weekdays only.

#### Scenario: Follows the fingers
- **WHEN** the user drags two fingers 40 pt to the left in Week and holds
- **THEN** every day column, its header and its all-day bars have moved 40 pt left with the fingers, and the hour gutter has not moved

### Requirement: Axis lock and scroll wheels
A gesture SHALL lock to its dominant axis: mostly vertical scrolls hours only, mostly horizontal moves days only. Shift with a vertical gesture SHALL move days. A notched wheel SHALL move exactly one day per notch.

#### Scenario: Axis lock
- **WHEN** a gesture starts mostly vertical and drifts sideways
- **THEN** only the hours scroll for the whole gesture

#### Scenario: Scroll wheel
- **WHEN** the user turns a notched wheel three notches with Shift held
- **THEN** the strip moves exactly three days, each settling on a day boundary

### Requirement: Snap on release
When the fingers lift, the strip SHALL settle on a unit boundary with a critically damped spring of about 250 ms that starts at the finger's velocity and never overshoots its target: below the flick threshold the nearest boundary to where it is; at or above it the boundary nearest to its projected resting place, at least one unit in the flick's direction and at most 14 days away.

#### Scenario: Slow release
- **WHEN** the user drags the Week strip 40 percent of a column and lifts slowly
- **THEN** it settles back on the day it started from

#### Scenario: Flick
- **WHEN** the user flicks the Week strip hard to the left
- **THEN** it carries several days, then settles exactly on a day boundary no more than 14 days away

### Requirement: Snap unit
The snap unit SHALL be one day by default and the week from the first weekday when Settings › Calendar › Swipe moves by is Week; Day view SHALL always use one day.

#### Scenario: Swipe by week
- **WHEN** Swipe moves by is Week, the first weekday is Sunday, and the user drags two days' worth and lifts
- **THEN** the strip settles on the nearest Sunday

### Requirement: Navigation along the strip
Today, ⌘← and ⌘→ (a week in Week, a day in Day) and ⌃⌘← and ⌃⌘→ (a day) SHALL move the strip with the same spring, and a move of more than 14 days SHALL crossfade instead of sliding. Arrow keys that move the selection or slot cursor past the visible edge SHALL move the strip one day. As days pass under the strip, the header title, the mini month's band and the toolbar count SHALL update once per column crossed. The now line SHALL stay in today's column.

#### Scenario: Next day
- **WHEN** Week shows December 7 to 13 and the user presses ⌃⌘→
- **THEN** the strip slides one column and settles on December 8 to 14, and the mini month's band moves with it

#### Scenario: Far jump
- **WHEN** the user picks a date three months away in Go to Date
- **THEN** the strip crossfades to that week instead of sliding through twelve weeks

### Requirement: Strip, popovers and hover
Horizontal movement of the strip SHALL close an open event popover and return focus to its block if still visible, else to the grid; vertical scrolling SHALL NOT close it. Hover effects SHALL be suppressed while the strip moves.

#### Scenario: Swipe with a popover open
- **WHEN** an event popover is open and the user swipes the strip sideways
- **THEN** the popover closes as the strip starts to move

### Requirement: Strip under Reduce Motion and VoiceOver
Under Reduce Motion the strip SHALL NOT follow the fingers or glide: at the gesture's end it SHALL move by the snapped amount (at least one unit in the gesture's direction) with a 120 ms fade, and buttons and keys SHALL fade the same way. VoiceOver's scroll gesture SHALL move one period.

#### Scenario: Reduce Motion swipe
- **WHEN** Reduce Motion is on and the user swipes left
- **THEN** the columns stay still during the gesture, then the next day appears with a 120 ms fade

### Requirement: Strip performance
On a 7-day view with 60 events, swiping across 21 days on a 120 Hz display SHALL keep the p95 frame time at or under 8.3 ms with no frame over 16.7 ms, measured by a `calendarStrip` signpost per frame in the opt-in performance run, and no visible column SHALL be drawn without its events after a 14-day flick.

#### Scenario: Opt-in measurement
- **WHEN** the lead runs the strip performance test with `TEST_RUNNER_HALO_PERF_TESTS=1` on an optimized build
- **THEN** the recorded p95 and worst frame times meet the budget, or a follow-up is filed with the figures

### Requirement: Block text never hides its words
Event block content SHALL be laid out so that the title wraps first over every line the block allows; the time range takes its own line when the block has room for one more line, and is atomic ("2:00 to 3:00 PM", else "2:00 PM", else omitted, never a broken range); the location follows when a line is left; a title SHALL be cut only when the block has no more lines, at a word boundary, with the full text in the tooltip and VoiceOver label.

#### Scenario: Room to wrap
- **WHEN** "Sync with Alex about the launch plan" sits in a 110 pt wide, 72 pt tall block
- **THEN** the title wraps over two lines in full and the time takes the next line

#### Scenario: Tight block
- **WHEN** a 15-minute event's block is one line tall
- **THEN** it shows the title alone, cut at a word with an ellipsis if needed, and the tooltip shows the full title and time

### Requirement: Block glyphs never cover text
Block glyphs SHALL sit after the last text line when they fit, else on their own line, else be dropped, and SHALL never be drawn over text.

#### Scenario: Glyphs never cover text
- **WHEN** "Design crit" with a location and a video link sits in a one-hour block at the default height
- **THEN** the title, "5:00 to 6:00 PM" and the glyphs each have their own space, and no glyph overlaps any text

### Requirement: Month pills keep whole words
A Month pill SHALL show its start time only when the longest word of its title fits beside it, SHALL cut a title only between words, and SHALL give the whole title and the time in its tooltip and VoiceOver label.

#### Scenario: Time gives way
- **WHEN** a Month cell has room for "Standup" but not for "Standup" beside "9:30 AM"
- **THEN** the pill reads "Standup" on one line, and its tooltip reads "Standup, 9:30 AM"

### Requirement: Opening a selection outside the visible hours
Return, Space, ⌘I and Event › Get Info SHALL scroll a selected event or dictation mark into view before opening its details.

#### Scenario: Scrolled away
- **WHEN** a 9:00 PM event is selected, the morning is showing and the user presses Return
- **THEN** the hours scroll to the event and its popover opens on its block

### Requirement: Dense clusters keep a readable width
No event column in Day or Week SHALL be narrower than 60 pt. When a cluster needs more columns than fit, the layout SHALL keep as many events as fit minus one (by start, then longer first) and fill the last column with a list block over the span of the events without a column, listing them as rows (calendar color, start time, title) in start order, as many as its height holds.

#### Scenario: Five overlapping events in a narrow day
- **WHEN** five events overlap from 2:00 to 4:00 PM in a 150 pt wide day
- **THEN** one event column and a list block are drawn, each at least 60 pt wide, and the block lists the other four events as rows with no "+N more"

#### Scenario: Two overlapping events in a Week column
- **WHEN** a 1:30 to 2:30 PM review and a 2:24 to 2:54 PM call overlap in a Week column that fits one 60 pt column
- **THEN** one block lists both as rows, and clicking the call's row opens the call's details at that row

#### Scenario: More events than rows
- **WHEN** ten events start every 10 minutes from 1:00 PM, each 90 minutes long, in a Week column that fits one 60 pt column at 48 pt per hour
- **THEN** the block lists the first six as rows and its last row reads "+4 more", which opens a popover listing all ten

#### Scenario: A block too short for two rows
- **WHEN** two 15 minute events start at the same time in a column that fits one 60 pt column
- **THEN** their 22 pt block reads "+2 more" alone

### Requirement: "+N more" only for what does not fit
A list block's last row SHALL read "+N more" only when some of its events have no row, N being those events. It SHALL never take the place of the one event that would fit in its row, and SHALL stand alone only in a block too short for two rows.

#### Scenario: Every event has a row
- **WHEN** three events overlap in a column that fits one 60 pt column and their block holds four rows
- **THEN** the block lists all three and shows no "+N more"

### Requirement: List rows and "+N more" are reachable
A list block's row SHALL open its event as a block does (click, double-click, context menu, Tab and Return, VoiceOver "<title>, <time range>"). "+N more" SHALL open the cluster overflow popover by click, Return or Space, be reachable by Tab after the rows in time order, and be read by VoiceOver as "<N> more events, <span>".

#### Scenario: Tab through a list block
- **WHEN** a list block holds one row and "+2 more" and the user presses Tab from the block before it
- **THEN** focus moves to the row's event, then to "+2 more", then to the next event in time order

### Requirement: Select and open event details in Day, Week and Month
A single primary click or double-click on a timed event or all-day/multi-day bar SHALL select the occurrence and show it in Day's ledger or Week's anchored popover. A completed primary click on a Month event pill SHALL select its current occurrence and open its detail popover at that pill. A Week bar or Month pill SHALL open on the first completed click without waiting for a second click. An opening double-click SHALL show exactly one popover.

#### Scenario: Select a meeting or recording
- **WHEN** the user clicks a meeting or recording block once
- **THEN** the object is selected
- **AND** its details fill the ledger in Day view, while in other views the click opens nothing

#### Scenario: Day bar keeps focus in the grid
- **WHEN** the user clicks a Day all-day or multi-day bar once
- **THEN** the occurrence fills the ledger and focus stays in the grid
- **WHEN** the user double-clicks it or activates its details by keyboard
- **THEN** focus moves into the ledger and no event popover opens

#### Scenario: Open details by double-click or keyboard
- **WHEN** the user double-clicks an object or presses Return, Space or ⌘I with it selected
- **THEN** its corresponding detail surface opens

#### Scenario: Open a dictation or overflow popover
- **WHEN** the user clicks a dictation tick once
- **THEN** the tick is selected and its popover opens
- **WHEN** the user clicks a "+N more" block or label once
- **THEN** the overflow popover opens

#### Scenario: Single click on an event
- **WHEN** the user clicks a timed event block once in Week
- **THEN** the block is selected with the graphite outline and its anchored detail popover opens

#### Scenario: Open a Month pill
- **WHEN** the user clicks a pill once in Month
- **THEN** that exact occurrence is selected and one popover opens with its arrow on the clicked pill
- **WHEN** the user presses Esc
- **THEN** the popover closes and focus returns to that same pill
- **WHEN** the user presses Return or Space on the focused pill, invokes its Show Event Details accessibility action, or invokes ⌘I or Event › Get Info for the selected pill
- **THEN** one popover opens for that occurrence at that pill

#### Scenario: Open the visible Week bar segment
- **WHEN** the user completes a primary click on the Wednesday segment of a multi-day Week bar
- **THEN** the occurrence is selected and one detail popover opens at Wednesday
- **WHEN** the user opens the selected bar by keyboard after dismissal
- **THEN** the popover opens at the first visible day segment
- **WHEN** the user presses without releasing, drags, moves the strip, right-clicks or Control-clicks the bar
- **THEN** the gesture does not open event details

#### Scenario: Hover on event anchors
- **WHEN** the pointer enters or leaves a Month pill or a Week all-day or multi-day bar in either appearance
- **THEN** the target's hover fill appears or clears without changing focus or selection or opening details, and the bar loses its hover fill while the strip moves

#### Scenario: Stale occurrence activation
- **WHEN** the targeted Month pill or Week bar occurrence key disappears, or calendar access is lost before activation completes
- **THEN** no event details open for that occurrence or another occurrence in its series

#### Scenario: Tick and "+N more"
- **WHEN** the user clicks a dictation tick once, then clicks a "+2 more" block once
- **THEN** the dictation popover opens on the first click, and the cluster overflow popover replaces it on the second

### Requirement: Empty grid and right-click
A click on empty grid SHALL place the slot cursor, clear the selection and close any popover. A right-click or Control-click on an object SHALL select it and show its context menu.

#### Scenario: Empty grid
- **WHEN** an event popover is open and the user clicks an empty slot at 4:00 PM
- **THEN** the popover closes, nothing is selected, and the slot cursor sits at 4:00 PM

#### Scenario: Right-click another block
- **WHEN** block A's popover is open and the user right-clicks block B
- **THEN** the popover closes, B is selected, and B's context menu shows

### Requirement: Event menu and context menus
While the Calendar section is selected the menu bar SHALL have an Event menu directly after View (before Controls and Window), absent while another section is selected. Its items and each object's context menu SHALL come from one builder. An action the router hides SHALL be absent from both; an Event menu item MAY be disabled only for state, and a context menu SHALL omit an item its object cannot use.

#### Scenario: Default router menus
- **WHEN** the user right-clicks an upcoming event with a Zoom link on a build without meeting capture
- **THEN** the context menu lists Get Info, Join Call, Copy Link and Open in Calendar, and the Event menu lists the same items with no Record or Open Meeting item

#### Scenario: Event menu leaves with the section
- **WHEN** the user selects Dictations
- **THEN** the menu bar has no Event menu

### Requirement: Event menu items
The builder SHALL offer, for an event, Get Info (⌘I), Join Call, Copy Link, Open in Calendar and Record When It Starts; for a meeting or recording, Get Info, Open Meeting or Open Recording and Show Linked Event; for a dictation tick, Get Info, Open in Dictations and Copy; and for empty grid, in the context menu only, Go to Today and Go to Date….

#### Scenario: Dictation tick menu
- **WHEN** the user right-clicks a dictation tick
- **THEN** the context menu lists Get Info, Open in Dictations and Copy in that order

### Requirement: View-chord tips
When ⌘1, ⌘2, ⌘3 or ⌘4 is pressed while the Calendar section is selected, the chord SHALL keep selecting its section, and a notice SHALL say once "To change the calendar view, use ⌃⌘1 to ⌃⌘4, or D, W, M and Y.", with Back to Calendar when the chord left Calendar. While ⌘T is unbound in the build, ⌘T in Calendar SHALL say once "Today is T in Calendar." and do nothing else. Neither tip SHALL show twice or during dictation.

#### Scenario: Apple's Month chord
- **WHEN** an Apple Calendar user presses ⌘3 in Calendar for the first time
- **THEN** the third section shows with the notice and Back to Calendar, and a later ⌘3 shows no notice

### Requirement: Week numbers
With Show week numbers on, Day and Week SHALL show "Week <n>" in Martian Mono 11 ink-3 in the cell above the gutter for the first visible column's week, and Month SHALL show each row's week number in a 24 pt leading column in the same style, by the calendar's own week rule; Year SHALL show none.

#### Scenario: Week numbers in Week
- **WHEN** Show week numbers is on and Week of December 7, 2026 shows with a Sunday first weekday in en_US
- **THEN** the cell above the gutter reads "Week 50"

### Requirement: Palette commands in Calendar
While the Calendar section is selected, the command palette SHALL offer Previous Period, Next Period, Today, Day, Week, Month, Year and Go to Date with their chords as hints, and SHALL NOT offer them in other sections.

#### Scenario: Palette in Calendar
- **WHEN** Calendar shows and the user presses ⌘K and types "next"
- **THEN** Next Period is listed with "⌘→" as its hint

### Requirement: Calendar section snapshots
Every view state and every banner of this change SHALL be registered in `App/WindowSnapshot.swift` with fixtures in `App/Calendar/CalendarFixtures.swift` (fixed now, en_US, Los Angeles, fixture Halo item sources and the fixture router), rendered by `make snapshots` in light and dark, and reviewed whole-window for truncation, glyphs over text, gold misuse and red. The entries for Home's retired Calendar mode SHALL be removed.

#### Scenario: Snapshot run
- **WHEN** `make snapshots` runs on an awake, unlocked Mac
- **THEN** every `calendar-*` and `settings-calendar*` entry in tasks.md section 14 writes a light and a dark PNG with `key=true`
