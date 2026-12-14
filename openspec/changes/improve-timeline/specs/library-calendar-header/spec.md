# Spec Delta: library-calendar-header

## Purpose

The layout of the Calendar mode's header for the Week and Month periods: navigation beside the title on the leading edge, the period control on the trailing edge, and the keyboard and palette paths that keep working.

## ADDED Requirements

### Requirement: Leading navigation beside the title

The Calendar header SHALL place the previous chevron, Today and the next chevron as one fixed-width group on the leading edge, followed by the period title, for both Week and Month. The group SHALL NOT move when the title's width changes. The chevrons SHALL keep their labels and help text ("Previous week", "Next week", "Previous month", "Next month").

#### Scenario: Month header order
- **WHEN** Calendar shows December 2026 as a month
- **THEN** reading from the leading edge the header shows the previous chevron, Today, the next chevron, then "December 2026"

#### Scenario: Buttons stay put
- **WHEN** the user steps from May 2026 to September 2026
- **THEN** the chevrons and Today keep the same horizontal position

#### Scenario: Week across two months
- **WHEN** Calendar shows the week of November 30 to December 6
- **THEN** the title reads the week's days after the navigation group and nothing overlaps or truncates at the default window width

### Requirement: Period control on the trailing edge

The Week and Month segmented control SHALL sit on the trailing edge of the Calendar header at the small control size, so it reads as subordinate to the toolbar's view mode picker. It SHALL keep the period that holds the current anchor when switched.

#### Scenario: Trailing period control
- **WHEN** Calendar is shown
- **THEN** the Week and Month control is the last element on the trailing edge of the header and is drawn at the small control size

#### Scenario: Switching period
- **WHEN** the Lens range is the week of December 7 and the user picks Month
- **THEN** Calendar shows December 2026

### Requirement: Calendar keyboard and accessibility paths

The Calendar header SHALL bind no Command-Left or Command-Right equivalent, which stay reserved for `add-time-views`. The palette SHALL keep Previous Period, Next Period and Today in Calendar, and SHALL be the header's keyboard path. The header's accessibility elements SHALL follow the visual order: previous, Today, next, the title, then the period control; Tab SHALL follow the same order when the system's Keyboard navigation setting is on. VoiceOver SHALL read the title with the header trait.

#### Scenario: Reserved chords stay free
- **WHEN** the shortcut collision check runs
- **THEN** Command-Left and Command-Right are still reported as reserved and unbound

#### Scenario: Header reading order
- **WHEN** VoiceOver reads the Calendar header
- **THEN** it reads the previous button, Today, the next button, the title as a heading, then the Week and Month control
