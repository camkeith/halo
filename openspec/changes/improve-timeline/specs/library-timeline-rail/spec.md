# Spec Delta: library-timeline-rail

## Purpose

The library's Timeline mode as a chronological rail: item order, the opening position and the now line, paging older days, the pinned day header, gap markers, marks by kind, motion, the way back to now, accessibility, performance and the snapshots that prove it.

## ADDED Requirements

### Requirement: Chronological order

The library's Timeline mode SHALL list items oldest to newest: days in ascending date order and, within a day, rows in ascending start time, with ties broken by id. Search results in Timeline mode and the Dictations section's own list SHALL keep their newest-first order.

#### Scenario: Older above, newer below
- **WHEN** Home holds dictations at 09:00 yesterday, 08:00 today and 10:30 today and the Lens is All time
- **THEN** the rail reads the Yesterday header, the 09:00 row, the Today header, the 08:00 row, then the 10:30 row

#### Scenario: Search keeps its order
- **WHEN** a query is active in Timeline mode
- **THEN** the results are grouped by day with the newest day and the newest result first, and no rail or now line is drawn

#### Scenario: Copy follows the drawing order
- **WHEN** the 08:00 and 10:30 rows are selected and the user chooses Copy
- **THEN** the copied text holds the 08:00 dictation before the 10:30 dictation

### Requirement: The now line

When the Lens range contains the current time and admits at least one item, the rail SHALL draw a now line between the last item at or before now and the first item after now: a rule that crosses the time gutter, with the current time in Martian Mono set on the rule in the gutter. The rail SHALL draw the Today header and the now line even when today has no item.

#### Scenario: Now follows a linked item
- **WHEN** the last item and the Now line are adjacent and linked
- **THEN** the time labels share the trailing edge of the Timeline gutter and the item's rail reaches the Now rule along one uninterrupted vertical line

#### Scenario: The locale determines the hour format
- **WHEN** Now is 14:18 in the user's local time zone
- **THEN** its label is "2:18 PM" in en_US or "14:18" in en_GB

#### Scenario: Today before the first dictation
- **WHEN** the Lens is All time, the latest dictation was yesterday and the window opens
- **THEN** the Today header and the now line are drawn below yesterday's rows, and nothing but empty ground is drawn below the now line

#### Scenario: A range with no items
- **WHEN** the Lens range is Today and today has no item while other days do
- **THEN** the filtered-empty state "Nothing in this range" is shown and no rail is drawn

#### Scenario: An empty library
- **WHEN** Home has no item at all
- **THEN** the library-empty state of `add-library-views` is shown unchanged and no rail, now line or Now button is drawn

### Requirement: The window clock

The now line's time and place, the day headers and the gap markers SHALL come from the window's stored clock, which SHALL advance at least once a minute while the window is visible, and on a day change, a system clock change and wake.

#### Scenario: Midnight with the window open
- **WHEN** the window is open on Home's Timeline and the local day changes
- **THEN** the rows that were under "Today" are under "Yesterday", and a new Today header with the now line follows them, without any other input

### Requirement: Home header above the Lens bar

Home's header (the dictation key, the instruction and this week's figures) SHALL be drawn in the opaque top inset above the Lens bar, not as a row of the rail, and SHALL keep its rule of hiding while the Lens narrows rows. Nothing SHALL be drawn below the now line other than items after now.

#### Scenario: Header stays in view
- **WHEN** the user scrolls Home's Timeline three days into the past
- **THEN** Home's header and the Lens bar are still shown at the top and the rows scroll beneath them

### Requirement: Opening position

When the Timeline opens, the list SHALL scroll so the now line is vertically centered, with empty space after the now line so that centering is possible. When the entries above now are shorter than half the column, the rows SHALL start at the top instead. When the Lens range ends before now, there SHALL be no now line and the list SHALL open on the range's newest rows.

#### Scenario: Opens centered on now
- **WHEN** Home's Timeline opens with three days of dictations that fill more than the column
- **THEN** the now line lies in the middle third of the visible list and the rows above it are today's earlier items

#### Scenario: A short day starts at the top
- **WHEN** Home's Timeline opens with two dictations, both today
- **THEN** the Today header is the first row under the Lens bar, the two rows follow, then the now line

#### Scenario: A range in the past
- **WHEN** the Lens range is a custom range that ended last week
- **THEN** no now line is drawn and the list opens showing the range's newest rows at the bottom

### Requirement: Positioned before shown

The list SHALL NOT show any row or load any page before its opening position has applied.

#### Scenario: No page loads on open
- **WHEN** Home's Timeline opens on 1,000 dictations
- **THEN** after the list is positioned on now only the first page is built

### Requirement: Back restores the position

Returning with Back from an opened item SHALL restore the first entry that was fully in view under the pinned day header, again fully in view directly under it, without motion and without centering on now. The restored position SHALL be used once: a later visit to the Timeline SHALL open at now.

#### Scenario: Back from an item
- **WHEN** the user scrolls to last Tuesday, opens a dictation and chooses Back
- **THEN** the Timeline shows last Tuesday's rows at the top as before, the first of them whole under the pinned day, with no draw-in

#### Scenario: A later visit
- **WHEN** the user has come back with Back, then switches to List and back to Timeline
- **THEN** the Timeline opens with the now line centered

### Requirement: Follow now on arrival

When rows are inserted above the now line while the now line is visible, the list SHALL keep the now line at the same place on screen without animation. When the now line is not visible (its rule outside the readable area, even if the list has laid its row out), inserted rows SHALL NOT move the view.

#### Scenario: Dictating with the window open
- **WHEN** the now line is centered and three dictations arrive one after another
- **THEN** the now line stays at the same height on screen and each new row appears above it

#### Scenario: Reading the past
- **WHEN** the user is reading last week's rows and a dictation arrives
- **THEN** the rows on screen do not move

### Requirement: Arrivals land above now

A dictation that lands SHALL be placed above the now line. The window's clock SHALL advance to the current time before a reload's rows are applied, so a dictation that started after the clock's last minute tick is not placed after now.

#### Scenario: Mid-minute arrival
- **WHEN** the clock last moved at 14:18:00 and a dictation that started at 14:18:30 is loaded
- **THEN** its row is placed above the now line, and the now line reads the current time

### Requirement: Gold on the now line only while live

The now line and its time SHALL be drawn in ink-2 at rest and SHALL be drawn in gold-ink only while Halo is listening or recording; in this change only dictation listening sets it. Paused and finalizing dictations SHALL NOT count as listening. No other part of the rail SHALL be gold in this change.

#### Scenario: At rest
- **WHEN** no dictation is listening
- **THEN** the now line and its label use the ink-2 token and nothing on the rail uses a gold token

#### Scenario: While listening
- **WHEN** the dictation controller enters the listening state while the Timeline is shown
- **THEN** the now line and its label turn gold-ink, and return to ink-2 when the controller leaves the listening state

#### Scenario: Paused
- **WHEN** the dictation controller is paused or finalizing
- **THEN** the now line is ink-2

### Requirement: Paging older days

The rail SHALL build view rows for a page of about 200 items back from the end of the range, extended to whole days. A single day larger than twice the page size SHALL be cut inside the day, with that day's header heading the page. The rail SHALL add the next page when the topmost visible entry is within 20 entries of the first entry while older items remain, and every page added SHALL add rows.

#### Scenario: First page cuts at a day boundary
- **WHEN** Home holds 1,000 dictations spread evenly over 50 days
- **THEN** the first page holds the items of the newest days up to at least 200 items, every included day is complete, and older items remain

#### Scenario: An oversized day
- **WHEN** today alone holds 500 dictations
- **THEN** the first page is cut inside today, starts with the Today header, and older items remain

#### Scenario: A long day above the page
- **WHEN** yesterday holds 390 dictations, today 50, and older days remain
- **THEN** the first page holds today and the whole of yesterday, and each page added after it adds older rows until none remain

### Requirement: Paging keeps the reading position

Adding a page SHALL keep the row that was at the top of the visible list at the top, SHALL NOT animate, and SHALL NOT read the store. It SHALL correct only for the rows added above that row, so a scroll the user makes while the page is added is kept. The page limit SHALL reset when the section, the Lens or the kinds change.

#### Scenario: Scrolling up adds a page in place
- **WHEN** the user scrolls up until the topmost visible entry is near the first entry of the page
- **THEN** the next page is added above it and the row that was at the top of the list is still at the top

#### Scenario: Changing the Lens resets paging
- **WHEN** two pages are loaded and the user picks This week in the range menu
- **THEN** the rail is rebuilt with the default page limit

### Requirement: Rail rebuilt only when its inputs change

The window state SHALL keep the built rail as a stored value and SHALL rebuild it only when the snapshot, the section, the effective Lens, the kinds, the calendar, the fineness option, the page limit or the clock changes. Scrolling, visibility changes, selection, the overlay, search text and the live state SHALL NOT rebuild it.

#### Scenario: Scrolling does not rebuild
- **WHEN** the user scrolls through the middle of a loaded page
- **THEN** the rail's revision is unchanged

#### Scenario: Selecting does not rebuild
- **WHEN** the user selects two rows and the dictation controller starts listening
- **THEN** the rail's revision is unchanged

### Requirement: Rail and marks by kind

A thin ink-3 rail SHALL run in a column between the time gutter and the title, with one mark per item whose shape follows the kind: a filled dot for a dictation, a filled square for a note and a hollow ring for a meeting. Rows of the same day SHALL be linked by the rail, the rail SHALL break at every day header, and on today the rail SHALL link the last item at or before now to the now line. Row rules SHALL NOT cross the rail.

#### Scenario: Marks by kind
- **WHEN** the fixture registry shows notes, meetings and dictations on Home
- **THEN** a dictation row shows a dot, a note row a square and a meeting row a ring

#### Scenario: Day boundary breaks the rail
- **WHEN** the last row of yesterday is followed by the Today header
- **THEN** that row draws no rail below its mark and today's first row draws no rail above its mark

### Requirement: Gap markers

Within a day, where more than two hours pass between two consecutive entries, including the last row and the now line, a gap marker SHALL read "N hours later" with N the whole hours rounded down, and the rail SHALL be dotted through it. Gap markers SHALL NOT cross a day boundary and SHALL NOT be selectable.

#### Scenario: Gap marker
- **WHEN** today holds dictations at 09:00 and 12:30
- **THEN** a marker reading "3 hours later" with a dotted rail sits between the two rows

#### Scenario: No gap at two hours
- **WHEN** today holds dictations at 09:00 and 11:00
- **THEN** the two rows are linked directly with no gap marker

#### Scenario: A gap opens while the window is open
- **WHEN** the last dictation was at 09:00, the window has been open since 10:30 with no input and the clock reaches 12:30
- **THEN** a marker reading "3 hours later" sits between the 09:00 row and the now line

### Requirement: Pinned day header

When the header row of the day that owns the topmost visible row has scrolled out of view, the rail SHALL show that day's header and short date pinned at the top of the list, under the Lens bar, on opaque ground, without changing the height of the top inset. The pinned header SHALL be hidden from VoiceOver.

#### Scenario: Scrolled into an earlier day
- **WHEN** the user scrolls up until the middle of Tuesday's rows is at the top of the list
- **THEN** "Tuesday" and its short date are pinned under the Lens bar and the rows below do not move when it appears

#### Scenario: Header in view
- **WHEN** Tuesday's own header row is visible at the top of the list
- **THEN** no pinned header is drawn

### Requirement: Arrival motion

When a dictation arrives while the Timeline is shown, the rail SHALL extend from the previous mark, then the new mark SHALL appear, then the row's text SHALL fade in, in 370 ms or less in total using the quick and stamp motion tokens. An item SHALL count as arriving only when it is new since a previously loaded snapshot and is not a recovered dictation.

#### Scenario: A dictation lands
- **WHEN** a dictation finishes while Home's Timeline is shown
- **THEN** its row draws in with the rail extension, the mark and the text in that order within 370 ms, above the now line

#### Scenario: A long dictation lands
- **WHEN** a five-minute hands-free dictation finishes while Home's Timeline is shown
- **THEN** its row draws in with the same motion

#### Scenario: A recovered dictation
- **WHEN** a reload adds a recovered dictation
- **THEN** its row appears without motion

### Requirement: Draw-in on a visit

On the first visit to the Timeline since launch, only the rows that fit the visible column SHALL draw in, nearest to now first, with a stagger that ends within 400 ms. On later visits, from a section change, a mode change to Timeline or reopening the window, only visible rows created after the newest item the user has already seen SHALL draw in, and every other row SHALL be drawn at once. Scrolling, paging, reloads, Lens changes and Back SHALL NOT animate rows.

#### Scenario: Opening Home
- **WHEN** the main window opens on Home's Timeline for the first time since launch
- **THEN** the visible rows draw in nearest to now first and all are fully drawn within 400 ms

#### Scenario: Coming back with nothing new
- **WHEN** the user goes to Dictations and back to Home with no new dictation
- **THEN** every row is drawn at once

#### Scenario: Coming back after a dictation
- **WHEN** the user dictates while Dictations is shown and then returns to Home
- **THEN** only the new row draws in

#### Scenario: Scrolling back
- **WHEN** the Timeline has settled and the user scrolls up and back down
- **THEN** no row animates

### Requirement: Reduce Motion and rest

With Reduce Motion, the draw-in SHALL show everything at once and an arrival SHALL be a single 120 ms opacity change. Reduce Motion SHALL reach the rail as an explicit window input set from the system setting. Nothing on the rail SHALL move while idle, and the rail SHALL have no glow, shimmer or pulse.

#### Scenario: Reduce Motion arrival
- **WHEN** Reduce Motion is on and a dictation arrives
- **THEN** its row appears through one 120 ms opacity change with no rail extension or scale

#### Scenario: Idle
- **WHEN** the Timeline is shown and nothing arrives
- **THEN** no animation runs and only the now line's minute label changes, once a minute, without motion

### Requirement: Back to now

While the window draws a rail with a now line (Timeline mode, no query, a library-owned root with items, and a Lens range that contains now), the command palette SHALL offer Scroll to Now, and, while the now line is out of view, the Lens bar SHALL show a Now button; both SHALL scroll the now line back to the vertical center. Neither SHALL be offered anywhere else. No new key equivalent SHALL be bound, and the reserved shortcuts SHALL stay reserved.

#### Scenario: Now button
- **WHEN** the user has scrolled three days into the past and clicks Now in the Lens bar
- **THEN** the list scrolls so the now line is centered

#### Scenario: Now in view
- **WHEN** the Timeline has just opened with the now line centered
- **THEN** the Lens bar shows no Now button, and it appears once the user scrolls the now line out of view

#### Scenario: Now reads as a button
- **WHEN** the Now button is shown
- **THEN** it sits at the Lens bar's trailing edge in the bordered style of the Calendar's Today, and its tooltip and VoiceOver label are both "Scroll to Now"

#### Scenario: Palette in Timeline
- **WHEN** the user opens the palette in Home's Timeline with the Lens on All time
- **THEN** the palette lists Scroll to Now, and running it scrolls to the now line

#### Scenario: Past range
- **WHEN** the Lens range ended before now
- **THEN** the Lens bar shows no Now button and the palette does not offer Scroll to Now

#### Scenario: No rail, no Now
- **WHEN** the Dictations section's own list is shown in Timeline, or the Lens range is Today with no item today, or the library is empty
- **THEN** the Lens bar shows no Now button and the palette does not offer Scroll to Now

### Requirement: Rail accessibility

VoiceOver SHALL read the rail in chronological drawing order: day headers with the header trait, each row as one element with its existing label, gap markers by their text, and the now line with the label "Now" and the current time as its value. Marks, rail segments and the empty space after now SHALL be hidden from VoiceOver.

#### Scenario: Reading order
- **WHEN** VoiceOver reads Home's Timeline holding dictations at 08:00 and 10:30 today
- **THEN** it reads "Today", the 08:00 row, the 10:30 row, then "Now" with the current time

### Requirement: Starting point for VoiceOver and the keyboard

When the Timeline opens or Scroll to Now runs, VoiceOver focus SHALL move to the now line. With no selection, the first Up or Down arrow SHALL select the newest row at or before now.

#### Scenario: VoiceOver starts at now
- **WHEN** a VoiceOver user opens Home's Timeline with 1,000 dictations
- **THEN** VoiceOver focus is on the now line

#### Scenario: First arrow selects the latest
- **WHEN** Home's Timeline has no selection and the user presses the Down arrow
- **THEN** the newest row at or before now is selected

### Requirement: Rail row seam

A library item of any kind SHALL join the rail by being in the window's snapshot with its kind: dictations, notes and meetings SHALL be placed in time order with a dot, a square or a ring. The rail's mark and cell types SHALL stay internal to HaloUI, and a ledger row drawn without a rail cell SHALL render as before.

#### Scenario: Dictations list unchanged
- **WHEN** the Dictations section's list is rendered
- **THEN** its rows show no rail column and no mark

#### Scenario: A meeting row joins
- **WHEN** the snapshot holds a meeting item and its kind is visible on Home
- **THEN** its row is placed on the rail in time order with a ring mark and no new view code

### Requirement: Rail titles wrap in full

A rail row's title SHALL wrap over as many lines as it needs and SHALL NOT be truncated; the time and the mark SHALL stay on the title's first line. Ledger rows drawn without a rail cell SHALL keep their existing line limits.

#### Scenario: A long dictation on the rail
- **WHEN** a dictation's title is longer than the title column on the rail
- **THEN** the whole title is shown over several lines and the row grows to fit it

#### Scenario: Dictations list keeps one line
- **WHEN** the same dictation is shown in the Dictations list
- **THEN** its title stays on one line, as before

### Requirement: Rail performance budget

On 10,000 items, a cold rail build at the default page SHALL take under 12 ms at p95, and a rebuild with formatted rows already cached at a limit of 10,000 SHALL take under 16 ms at p95. The checks SHALL be an opt-in suite that runs only with `HALO_PERF_TESTS=1` and never in CI, and the same suite SHALL record the snapshot load time of 10,000 library rows.

#### Scenario: Opt-in budget
- **WHEN** `HALO_PERF_TESTS=1 swift test --package-path Packages/HaloUI --filter TimelineRailPerformanceTests` runs on the development Mac
- **THEN** the suite passes with both measured p95 values under their budgets

#### Scenario: Not in CI
- **WHEN** `make test` runs without the opt-in variable
- **THEN** the performance suites report as skipped

### Requirement: Rail snapshots

The window snapshot registry SHALL render, in light and dark, the rail at now, scrolled into the past with the pinned day header, with a gap marker, with a single item, on today with no items yet, while listening, with mixed kinds, with a selected row, on a past range, and the Calendar header on a week that spans two months. The existing empty-library entry SHALL re-render unchanged.

#### Scenario: Snapshots registered
- **WHEN** `make snapshots` runs
- **THEN** `build/snapshots/` holds light and dark PNGs for every `library-rail-*` entry, for `library-calendar-week-span` and for `library-shipping-home-empty`
