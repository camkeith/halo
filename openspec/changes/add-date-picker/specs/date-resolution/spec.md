# Spec Delta: date-resolution

## Purpose

How Halo reads a typed date, time or range, and which date a field starts with, as pure `HaloCore` functions shared by the date picker and, later, the calendar's Quick Event and meeting notes (which extend the resolver with free-text matching).

## ADDED Requirements

### Requirement: Deterministic resolution against an injected now

`DateResolver` SHALL resolve phrases only against the `now` and the `Calendar` (time zone, locale, first weekday) it is given, SHALL perform no I/O and no logging, and SHALL NOT use `NSDataDetector`. The same input, `now` and calendar SHALL always give the same result.

#### Scenario: Same input on another day
- **WHEN** "tomorrow" is resolved with `now` set to Monday, December 7, 2026, 6:44 PM in America/New_York
- **THEN** the result is Tuesday, December 8, 2026 with `hasTime` false, whatever the real clock reads

#### Scenario: No logging
- **WHEN** the resolver runs on any input
- **THEN** no log line is written

### Requirement: Gregorian days

Years, months and days SHALL be Gregorian whatever calendar the Mac uses: the resolver, the presets and the defaults SHALL work in a Gregorian calendar that copies the given calendar's time zone, locale, first weekday and minimum days in the first week.

#### Scenario: Non-Gregorian Mac
- **WHEN** "Dec 9, 2027" is resolved with a Japanese calendar and with a Buddhist calendar whose first weekday is Monday
- **THEN** both give December 9, 2027 (Gregorian), and "next week" starts on a Monday

### Requirement: Whole-input resolution

`resolve` SHALL succeed only when the whole trimmed input is one phrase (an optional leading "on" or "at", any letter case, runs of spaces and a comma between the day and the time allowed), and SHALL return nil otherwise, including for invalid dates.

`resolve`, `resolveTime` and `resolveRange` SHALL reject input longer than 256 UTF-8 bytes, including whitespace, before tokenizing it. They SHALL NOT parse or apply a truncated prefix.

#### Scenario: Extra words
- **WHEN** "lunch tomorrow" is resolved
- **THEN** the result is nil

#### Scenario: Invalid date
- **WHEN** "Feb 30" is resolved
- **THEN** the result is nil

### Requirement: Day phrases

The resolver SHALL read today, tomorrow ("tmrw"), yesterday, weekday names bare or with "this", "next" or "last", "in N days|weeks|months|years" and "N days|weeks|months|years ago", "next|last week|month|year", month names with a day and an optional year in either order, a month name alone, numeric dates in the locale's day and month order, and ISO `yyyy-MM-dd`. The full word list is design.md D4. A day phrase without a time SHALL set `hasTime` false.

#### Scenario: Relative days
- **WHEN** "in 2 days" and "in a week" are resolved on Monday, December 7, 2026
- **THEN** the results are Wednesday, December 9 and Monday, December 14, 2026, both with `hasTime` false

#### Scenario: Numeric date follows the locale
- **WHEN** "12/9" is resolved with an en_US calendar and with an en_GB calendar on December 7, 2026 with the upcoming preference
- **THEN** en_US gives December 9, 2026 and en_GB gives September 12, 2027

#### Scenario: Month name with a year
- **WHEN** "9 Dec 2027" and "Dec 9, 2027" are resolved
- **THEN** both give December 9, 2027

### Requirement: Weekday and year choice

A bare weekday SHALL be the first such day on or after today with the upcoming preference, and on or before today with the recent preference. "next" SHALL mean the first such day after today and "last" the first such day before today. A month and day without a year SHALL be the next one on or after today (upcoming) or the last one on or before today (recent).

#### Scenario: Next weekday
- **WHEN** "next fri" is resolved on Monday, December 7, 2026
- **THEN** the result is Friday, December 11, 2026

#### Scenario: Next weekday on the same weekday
- **WHEN** "next monday" is resolved on Monday, December 7, 2026
- **THEN** the result is Monday, December 14, 2026

#### Scenario: Bare weekday with the recent preference
- **WHEN** "fri" is resolved on Monday, December 7, 2026 with the recent preference
- **THEN** the result is Friday, December 4, 2026

#### Scenario: Month and day with the recent preference
- **WHEN** "Dec 9" is resolved on December 7, 2026 with the recent preference
- **THEN** the result is December 9, 2025

### Requirement: Times of day

The resolver SHALL read "3pm", "3 pm", "3p", "3:30pm", "3:30 p.m.", "330pm", "15:30", "noon" and "midnight", alone or with a day in either order joined by an optional "at", "@" or a comma. Minutes outside 0 to 59 and hours outside the clock SHALL give nil. `resolveTime` SHALL read the same forms, and a bare hour, as a time of day with no date.

#### Scenario: Day and time
- **WHEN** "next fri 3pm" is resolved on Monday, December 7, 2026 at 6:44 PM
- **THEN** the result is Friday, December 11, 2026 at 3:00 PM with `hasDay` and `hasTime` true

#### Scenario: Noon tomorrow
- **WHEN** "tomorrow noon" is resolved on December 7, 2026
- **THEN** the result is December 8, 2026 at 12:00 PM

#### Scenario: Time field input
- **WHEN** `resolveTime` reads "330p", "15:30", "noon" and "25:99" on an en_US calendar
- **THEN** it returns 15:30, 15:30, 12:00 and nil

### Requirement: Bare hours follow the hour cycle

Without an explicit AM or PM, on a 12-hour Mac the resolver SHALL read unpadded 1 to 6 as PM, 7 to 11 as AM, and 12 as noon. Zero-padded hours, 0, and 13 to 23 SHALL be literal. On a 24-hour Mac, all hours without AM or PM SHALL be literal. These rules apply with or without minutes, within phrases and as whole input to both `resolve` and `resolveTime`. Explicit AM or PM SHALL take precedence over padding.

#### Scenario: Bare evening hour on a 12-hour Mac
- **WHEN** "6" is resolved at 6:44 PM on December 7, 2026 with an en_US calendar and the upcoming preference
- **THEN** the result is December 8, 2026 at 6:00 PM

#### Scenario: Bare morning hour
- **WHEN** "at 9" is resolved at 6:44 PM on December 7, 2026 with an en_US calendar and the upcoming preference
- **THEN** the result is December 8, 2026 at 9:00 AM

#### Scenario: Zero-padded hour on a 12-hour Mac
- **WHEN** `resolveTime` reads "06", "06:30", "6:30" and "06:30pm" on an en_US calendar
- **THEN** it returns 06:00, 06:30, 18:30 and 18:30 respectively
- **AND** on December 7, 2026, "tomorrow at 06:30" resolves to December 8 at 6:30 AM and "tomorrow at 6:30" resolves to December 8 at 6:30 PM

#### Scenario: Bare hour on a 24-hour Mac
- **WHEN** "6" is resolved at 05:00 on December 7, 2026 with an en_GB calendar and the upcoming preference
- **THEN** the result is December 7, 2026 at 06:00

### Requirement: A time with no day

A time with no day SHALL set `hasDay` false and SHALL be today when that time is still ahead of `now` and tomorrow otherwise (upcoming preference), or today when it is at or before `now` and yesterday otherwise (recent preference). A caller that already has a day (the picker with a value or a chosen day) SHALL keep its day and take only the time. A typed day SHALL always win over these rules, even when it puts the result in the past.

#### Scenario: Time only is marked
- **WHEN** "3pm" is resolved at 6:44 PM on December 7, 2026 with the upcoming preference
- **THEN** the result is December 8, 2026 at 3:00 PM with `hasDay` false and `hasTime` true

#### Scenario: Typed day wins
- **WHEN** "today 9am" is resolved at 6:44 PM with the upcoming preference
- **THEN** the result is today at 9:00 AM

#### Scenario: Midnight rolls forward
- **WHEN** "midnight" is resolved at 6:44 PM on December 7, 2026 with the upcoming preference
- **THEN** the result is December 8, 2026 at 00:00

### Requirement: Relative times

"in N minutes|hours" (also "mins" and "hrs") and "N minutes|hours ago" SHALL add to or subtract from `now` in real time, drop the seconds and set `hasTime` true.

#### Scenario: In three hours
- **WHEN** "in 3 hours" is resolved at 6:44:31 PM on December 7, 2026
- **THEN** the result is 9:44:00 PM on December 7, 2026 with `hasTime` true

### Requirement: Daylight saving

Days SHALL be counted with the calendar, never in seconds. A local time that does not exist on its day SHALL move forward by the length of the gap, and a repeated local time SHALL resolve to its first occurrence.

#### Scenario: Spring gap
- **WHEN** "Mar 14 2027 2:30am" is resolved in America/New_York
- **THEN** the result is March 14, 2027 at 3:30 AM EDT

#### Scenario: Fall overlap
- **WHEN** "Nov 7 2027 1:30am" is resolved in America/New_York
- **THEN** the result is 1:30 AM EDT (05:30 UTC)

#### Scenario: Days across a change
- **WHEN** "in 1 day" is resolved at 9:00 AM on March 13, 2027 in America/New_York and the result is shown with the field's time kept
- **THEN** the day is March 14, 2027 and the time is 9:00 AM EDT

### Requirement: Range phrases

`resolveRange(_:now:preference:)` SHALL return a day-aligned interval with an exclusive end and ordered ends for: any day phrase (that day, read with the preference), "this|last|next week|month|year", "last|past N days|weeks|months" (N days counting today), a month name with or without a year, "X to Y", "X - Y", "from X to Y" and "X through Y" with day phrases, the short forms "Dec 1 to 7" and "1 to 7 Dec", and weekday spans such as "Mon-Fri". Anything else SHALL give nil.

#### Scenario: Last 7 days
- **WHEN** "last 7 days" is resolved on Monday, December 7, 2026
- **THEN** the interval runs from December 1, 2026 at 00:00 to December 8, 2026 at 00:00

#### Scenario: Short range
- **WHEN** "Dec 1 to 7" is resolved on December 7, 2026 with the recent preference and with the upcoming preference
- **THEN** both intervals run from December 1, 2026 at 00:00 to December 8, 2026 at 00:00

#### Scenario: Reversed ends
- **WHEN** "Dec 9 to Dec 1" is resolved
- **THEN** the interval runs from December 1 at 00:00 to December 10 at 00:00

#### Scenario: Unreadable range
- **WHEN** "blue moon" is resolved as a range
- **THEN** the result is nil

### Requirement: Range year and week choice

For a range phrase that names no year or week, the upcoming preference SHALL take the first such span whose last day is on or after today, and the recent preference the last such span whose first day is on or before today.

#### Scenario: Month with the recent preference
- **WHEN** "March" is resolved as a range on December 7, 2026 with the recent preference
- **THEN** the interval is March 1 to April 1, 2026

#### Scenario: Month with the upcoming preference
- **WHEN** "March" is resolved as a range on December 7, 2026 with the upcoming preference
- **THEN** the interval is March 1 to April 1, 2027

#### Scenario: Yearless whole-month span
- **WHEN** "December to March" is resolved on December 7, 2026 with either preference
- **THEN** both intervals run from December 1, 2026 to April 1, 2027 (exclusive), including all of March

#### Scenario: Weekday as a range
- **WHEN** "fri" is resolved as a range on Monday, December 7, 2026 with the recent preference
- **THEN** the interval is Friday, December 4 to Saturday, December 5, 2026

### Requirement: Shared presets

The range presets Today, This week, Last 7 days, This month and Last 30 days SHALL come from one `DateRangePreset` implementation, and the single-date presets Today, Tomorrow, Next Monday and In a week from one `DatePreset` implementation. The resolver, the picker's chips and the library Lens SHALL all use them.

#### Scenario: Lens and chip agree
- **WHEN** the Lens's This week option and the This week chip are evaluated at the same `now` and calendar
- **THEN** they give the same interval

#### Scenario: Next Monday on a Monday
- **WHEN** the Next Monday preset is evaluated on Monday, December 7, 2026
- **THEN** it gives Monday, December 14, 2026

### Requirement: Start defaults

`DateDefaults` SHALL provide pure functions for the value a new date field starts with: `roundedDown` (the latest 5-minute boundary at or before a date, by calendar components), `meetingStart` (the linked calendar event's start, else now rounded down to 5 minutes) and `recordedDate` (the recording's own creation date, else the file's creation date, returned with which one was used, else nil).

#### Scenario: Now rounded
- **WHEN** `roundedDown` is applied to 6:44:31 PM
- **THEN** the result is 6:40:00 PM

#### Scenario: Linked event
- **WHEN** `meetingStart` gets a linked event starting at 3:00 PM and `now` 3:02 PM
- **THEN** the result is 3:00 PM

#### Scenario: Recorded date source
- **WHEN** `recordedDate` gets no recording date and a file creation date
- **THEN** it returns the file creation date with the source `.file`

### Requirement: Due dates and reminders

`DateDefaults.dueDate` SHALL be nil until a phrase resolves with the upcoming preference. `DateDefaults.reminder` SHALL be 9:00 AM local on the due day, and when that is not after `now`, the first 5-minute boundary at least 5 minutes after `now`, so a reminder is never in the past.

#### Scenario: Empty due date
- **WHEN** `dueDate` gets no phrase
- **THEN** the result is nil

#### Scenario: Reminder never in the past
- **WHEN** `reminder` gets today as the due day and `now` 6:44 PM
- **THEN** the result is today at 6:50 PM

#### Scenario: Reminder on a future day
- **WHEN** `reminder` gets Friday as the due day on a Monday
- **THEN** the result is Friday at 9:00 AM in the calendar's time zone

### Requirement: Range opening

`DateDefaults.rangeOpening` SHALL return the current range when there is one, else the last 7 days (today and the six days before, exclusive end).

#### Scenario: Range opening from All time
- **WHEN** `rangeOpening` gets no current range on December 7, 2026
- **THEN** the result is December 1 to December 8, 2026 (exclusive end)

#### Scenario: Current range kept
- **WHEN** `rangeOpening` gets November 2 to November 9, 2026
- **THEN** it returns that range unchanged
