# Spec Delta: library-navigation

## Purpose

Reconciles the archived `library-navigation` requirements with the Timeline rail (design.md D16): the library's Timeline reads in time order, the now line may be gold-ink while Halo listens, and every library time follows the locale's hour format without padding a 12-hour hour.

## MODIFIED Requirements

### Requirement: Timeline day ledger

Timeline SHALL group items by local calendar day. The library's Timeline mode SHALL draw the days and the rows within a day oldest first, as the `library-timeline-rail` capability specifies; search results and the owned Dictations list SHALL keep newest first.

#### Scenario: Daylight-saving day
- **WHEN** items are created at 00:30 and 23:30 local time on 2026-11-01 in America/New_York
- **THEN** both items are under the same day header

#### Scenario: Rail order
- **WHEN** Home's Timeline shows dictations from yesterday and today
- **THEN** yesterday's day header and rows are drawn above today's

### Requirement: Timeline rows

Day headers SHALL read "Today", "Yesterday" or the weekday, with the short date in Martian Mono on the trailing edge. Rows SHALL show the start time in Martian Mono in a leading gutter in the locale's hour format, the title, a caption line, and the right-hand column of "One ledger for dictations". While a query is active the second line SHALL be the search excerpt. Rows SHALL be separated by rules, not cards. Timeline SHALL contain no gold except the now line while Halo listens.

#### Scenario: Search rows carry the excerpt
- **WHEN** the query is `pricing` in Home Timeline with Notes visible
- **THEN** each note hit's second line is its excerpt with "pricing" marked, and each dictation hit shows its marked excerpt as its one line

#### Scenario: Unpadded 12-hour time
- **WHEN** a row was created at 14:18 local time
- **THEN** its time reads "2:18 PM" in en_US (no leading zero) and "14:18" in en_GB

#### Scenario: Gold only while listening
- **WHEN** Halo is not listening
- **THEN** nothing in the Timeline is gold, the now line included

### Requirement: One ledger for dictations

Home, folders, tags, search results and the owned Dictations list SHALL draw rows and day headers with one grammar: the locale-format time right-aligned in a Martian Mono gutter, the title over the caption (the kind when kinds are mixed, a note's folder or a dictation's app), and a right-aligned column with a dictation's length over its marker, or its fineness when no marker applies and it is shown. Rail rows SHALL wrap the title in full (`library-timeline-rail`); other rows SHALL keep one line.

#### Scenario: Same row in Home and Dictations
- **WHEN** a recovered dictation spoken into Safari for 7 seconds is shown in Home Timeline and in the Dictations list
- **THEN** both rows show its time in the gutter, "Safari" under the title, and "0:07" over the info glyph and "Recovered" on the right

#### Scenario: Times line up on their trailing edge
- **WHEN** the Dictations list shows a dictation at 9:41 AM above one at 10:02 AM in en_US
- **THEN** both times end at the same x in the gutter, so their colons and "AM" line up

#### Scenario: Title lines by row kind
- **WHEN** a dictation whose title is longer than its title column is shown in Home's Timeline and in the Dictations list
- **THEN** the Timeline rail row shows the whole title over several lines and the Dictations list row keeps it on one line

### Requirement: Keyboard and VoiceOver

Each Timeline and List row SHALL be one accessibility element labeled with its time, title or preview, and kind. Each Calendar day cell SHALL be one element labeled with its date and item count. Search excerpt matches SHALL carry an accessibility attribute so VoiceOver can announce them. Every collection action SHALL be reachable from the keyboard.

#### Scenario: Row label
- **WHEN** VoiceOver reads a dictation row made at 15:42 with the preview "Send the pricing deck"
- **THEN** it reads one element "3:42 PM, Send the pricing deck, dictation" in an en_US 12-hour locale

#### Scenario: Day cell label
- **WHEN** VoiceOver reads the cell for Friday, December 4 holding three dictations, under en_US
- **THEN** it reads one element "Friday, December 4, 3 dictations"
