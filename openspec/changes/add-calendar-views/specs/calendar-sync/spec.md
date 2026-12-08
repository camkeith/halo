# Spec Delta: calendar-sync

## Purpose

Defines how Halo reads the Mac's calendar and keeps the Calendar section current without a refresh: the one `CalendarStore`, fetching and prefetch, the change observer and coalescing, fetch generations and the diff, preservation of the user's place across reloads, permission states and the Halo-only fallback, the API meeting capture becomes a client of, the entitlement and usage string, and the privacy and logging rules for event data.

## ADDED Requirements

### Requirement: One store owns EventKit
The app SHALL have one `EKEventStore` for the calendar, owned by the `CalendarStore` actor, and every calendar EventKit call SHALL run inside it. No `EKEvent` or `EKCalendar` SHALL leave the actor; callers receive `Sendable` values (`CalendarOccurrence`, `CalendarInfo`, `CalendarEventDetail`).

#### Scenario: One store for every reader
- **WHEN** the Calendar section, the Day ledger and the meeting contract test all read events in one test run
- **THEN** exactly one `EKEventStore` was created and every value they received is a `Sendable` Halo type

### Requirement: EventKit import confinement
Only `App/Calendar/EventKitBackend.swift` SHALL import EventKit, enforced by a lint guard that also covers HaloCore and HaloUI. Until `add-calendar-links` converts it, the guard SHALL also allow `App/Meetings/CalendarLink.swift` when that file exists, with the reason in the guard.

#### Scenario: Lint guard
- **WHEN** a Swift file other than `App/Calendar/EventKitBackend.swift` and the allowed meeting file contains `import EventKit`
- **THEN** `make lint` fails naming that file

### Requirement: The API meeting capture becomes a client of
`CalendarService` SHALL offer the access state, a full-access request and `occurrences(overlapping:)`, run off the main thread at utility QoS, returning for each occurrence its external identifier, occurrence key, start, end, all-day flag and call link host (found in its URL, location or notes without keeping the notes text), so `add-meeting-capture`'s `CalendarLink` can find the event in progress at a meeting's start through this store alone.

#### Scenario: Event in progress at a meeting's start
- **WHEN** the contract test asks for occurrences overlapping the 10 minutes around 3:01 PM while a 3:00 PM event with a zoom.us link is in progress
- **THEN** it receives that occurrence with its series key, occurrence key, end and call link host "zoom.us", and no fetch ran on the main thread

### Requirement: Occurrence identity
Each occurrence SHALL be keyed by its `calendarItemIdentifier` plus `occurrenceDate` when its event repeats or is detached, and by `calendarItemIdentifier` alone otherwise, so a key never depends on a non-repeating event's start date.

#### Scenario: Non-repeating event moved elsewhere
- **WHEN** a non-repeating event is moved from 2:00 PM to 4:00 PM on the phone
- **THEN** its key is unchanged, its block moves with `snap` instead of fading out and in, and its selection stays

#### Scenario: Detached occurrence
- **WHEN** one occurrence of a weekly series was moved to Wednesday
- **THEN** it keeps the key of its original Tuesday `occurrenceDate`

### Requirement: Fetch ranges
In Day and Week the store SHALL keep the visible days plus 14 days on each side loaded, fetching ahead whenever the visible window has moved 7 days from the last fetch's center; in Month and Year it SHALL fetch the visible period plus one period before and after. No fetch SHALL span more than four years. Hidden calendars SHALL be excluded from the predicate, and no fetch SHALL run when every calendar is hidden.

#### Scenario: Prefetch neighbors
- **WHEN** Week of December 7 is visible and the user presses ⌘→
- **THEN** the week of December 14 draws from the prefetched range without waiting for a fetch

#### Scenario: No empty edge while swiping
- **WHEN** the user flicks the Week strip 14 days forward with a fake backend that takes 50 ms per fetch
- **THEN** every column that becomes visible already has its events, and a fetch for the next range has started

#### Scenario: Everything hidden
- **WHEN** every calendar is unchecked
- **THEN** no EventKit fetch runs and Halo items still draw

### Requirement: Fetch generations
Fetches SHALL run at utility QoS off the main thread and carry a generation number; a result older than the newest started fetch SHALL be dropped.

#### Scenario: Stale result
- **WHEN** fetch 4 starts, then fetch 5 starts and finishes before fetch 4
- **THEN** fetch 4's result is ignored

### Requirement: Change observer while visible
While a calendar surface (the Calendar section or the Day ledger) is on screen, Halo SHALL observe the event store's change notification and SHALL remove the observer when none is visible. Notifications SHALL be coalesced by a 120 ms trailing timer capped at 500 ms from the first; a notification during a fetch SHALL schedule exactly one more fetch after it.

#### Scenario: Burst
- **WHEN** five change notifications arrive within 100 ms
- **THEN** exactly one fetch runs, starting 120 ms after the last of them

#### Scenario: Cap
- **WHEN** notifications keep arriving every 100 ms for two seconds
- **THEN** a fetch starts no later than 500 ms after the first notification

#### Scenario: Hidden section
- **WHEN** the user switches from Calendar to Dictations
- **THEN** the observer is removed and no fetch runs for later changes until a calendar surface shows again

### Requirement: Refresh sources without polling
Halo SHALL call `refreshSourcesIfNecessary()` when a calendar surface appears, when the window becomes key, on wake and on ⌘R, and SHALL never poll the calendar.

#### Scenario: Window becomes key
- **WHEN** the window becomes key with Calendar showing and then idles for an hour
- **THEN** `refreshSourcesIfNecessary()` was called once, and no timer called it or fetched during the hour

### Requirement: Refetch on appear
Whenever a calendar surface appears, Halo SHALL draw its cached occurrences at once and refetch, diffing the result over them, so changes made while no surface was visible appear without any user action.

#### Scenario: Change while hidden
- **WHEN** the user renames an event in Calendar.app while Halo shows Dictations, then selects Calendar
- **THEN** the new title appears without a click

### Requirement: Diff and calm reloads
The model SHALL apply each fetch as a diff by occurrence key: unchanged blocks untouched, changed blocks moved or resized with `snap`, new blocks faded in and removed blocks faded out over `quick` (each a 120 ms fade under Reduce Motion). A key missing from a fetch SHALL never be treated as deleted.

#### Scenario: Unchanged week
- **WHEN** a notification arrives but nothing in the visible range changed
- **THEN** no block redraws or animates

#### Scenario: Moved out of range
- **WHEN** an event in the visible week is moved to next month elsewhere
- **THEN** its block fades out and nothing is reported as deleted

### Requirement: Reloads keep the user's place
A reload SHALL keep the scroll anchor (the minute at the grid's top edge), the day strip's horizontal position and any settle in flight, the selection by key, the all-day strip's open state, the slot cursor, the search query, keyboard focus and any open popover. A selection whose event left the range SHALL clear silently unless its popover is open.

#### Scenario: Insert above
- **WHEN** the grid is scrolled to 2:00 PM and an event is added at 9:00 AM elsewhere
- **THEN** 2:00 PM stays at the top edge

#### Scenario: Open popover survives
- **WHEN** an event's popover is open and a reload arrives that changes another event
- **THEN** the popover stays open, anchored, with focus where it was

### Requirement: Permission states
The section SHALL show, under the header, the banner and buttons for each authorization state as specified in design.md D11 (not determined, denied, restricted, write only, revoked while running), and in every state SHALL keep the Halo layer, navigation, the four views and the mini month working. Show My Calendar SHALL request full access, and after a grant Halo SHALL call `reset()` and fetch.

#### Scenario: First grant
- **WHEN** access is not determined and the user clicks Show My Calendar and allows it
- **THEN** the banner leaves and the week's events appear without a relaunch

#### Scenario: Restricted
- **WHEN** access is restricted by an administrator
- **THEN** the banner reads "Calendar access is turned off on this Mac by its administrator." with no button

### Requirement: Access changes while running
Halo SHALL re-read the authorization status on app activation, on each change notification and on any `eventStoreNotAuthorized` error. When access is lost it SHALL drop every cached occurrence from memory, remove the observer and show the denied banner.

#### Scenario: Revoked while running
- **WHEN** the user turns off Halo's Calendars access in System Settings and returns to Halo
- **THEN** every event block disappears, Halo items remain, and the denied banner shows with Open System Settings

### Requirement: Fetch errors and loading
A failed fetch SHALL show "Couldn't read your calendar." with Try Again under the header while Halo items still draw; loading SHALL show skeleton blocks only after 300 ms and never a spinner over drawn blocks.

#### Scenario: Error
- **WHEN** the fake backend fails a fetch
- **THEN** the error banner shows, Try Again fetches again, and the previously drawn blocks are not cleared

### Requirement: Event data stays in memory
Event data SHALL live only in memory for the fetched range and SHALL be dropped 5 minutes after the last calendar surface hides. Halo SHALL read the user's own participant status and whether the organizer is someone else for fetched events, and invitee names only while an event popover is open. This change SHALL write nothing from an event to the library.

#### Scenario: Cache dropped
- **WHEN** no calendar surface has been visible for 5 minutes
- **THEN** the model holds no occurrences

### Requirement: Calendar logs carry codes and counts
Every calendar log line SHALL be built by `CalendarLogLine` with codes and counts only, never a title, location, note, URL, attendee, calendar or account name, or a length.

#### Scenario: Sentinel titles
- **WHEN** the tests fetch, swipe, search, and open and close popovers on events whose titles, locations, notes and invitee names hold a sentinel string
- **THEN** no log line and no library row contains the sentinel, and no invitee name remains in memory after the popover closes

### Requirement: Calendars entitlement
The signed app SHALL hold `com.apple.security.personal-information.calendars` in both entitlements files, and a smoke check SHALL fail when the entitlement or the calendar usage string is missing from the built app.

#### Scenario: Smoke check
- **WHEN** `make smoke` runs on a plain build
- **THEN** the calendars check passes, finding the entitlement in the signed app and the usage string in its `Info.plist`

### Requirement: Calendar usage string
The app SHALL have exactly one `NSCalendarsFullAccessUsageDescription`. Without meeting capture it SHALL read "Halo shows your events in its Calendar, next to your dictations. Your calendar stays on this Mac."; with meeting capture merged it SHALL read "Halo shows your events in its Calendar, names meetings from them and stops recording when an event ends. Your calendar stays on this Mac."

#### Scenario: Develop build
- **WHEN** the app is built without meeting capture
- **THEN** its `Info.plist` has one `NSCalendarsFullAccessUsageDescription` reading "Halo shows your events in its Calendar, next to your dictations. Your calendar stays on this Mac."

### Requirement: Read-version legal text
The Privacy Policy and Terms in `docs/legal/` and their app copies SHALL describe the reads of design.md D22 (while the Calendar is open, changes noticed only while it is open, details in memory and never saved, own reply status, invitee names only in an opened event) in one calendar paragraph that also lists meeting capture's moments when that text is present, and SHALL say nothing that implies Halo writes events.

#### Scenario: Legal copies
- **WHEN** `make lint` runs
- **THEN** guard 12 passes with the amended `docs/legal/privacy.md` and `terms.md` byte-identical to `App/Resources/Legal/`
