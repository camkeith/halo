# Spec Delta: library-navigation

## Purpose

The main window's information architecture: which sections exist and when they appear, how the keyboard reaches them, how a collection is viewed (Timeline, List, Calendar) through the shared Lens, how an item opens and who may supply its view, the load and empty states, keyboard and VoiceOver access, the command palette and quick switcher, the shortcut collision check, and the whole-window chrome and snapshots.

## MODIFIED Requirements

### Requirement: Shared Lens

The Lens SHALL share one range, tags and query across the window. Range and tags SHALL filter every Timeline, List, Calendar and search. Kinds SHALL be per section, with All kinds the Home default when multiple kinds are visible. The range menu SHALL offer All time, Today, This week, Last 7 days, This month, Last 30 days and Custom…. Presets SHALL stay relative to today. Custom… SHALL open the shared range picker from the range control and always yield ordered dates.

#### Scenario: Shared range
- **WHEN** the Lens range is set to This week in Timeline and the mode is switched to Calendar
- **THEN** Calendar shows that week and the Lens range is unchanged

#### Scenario: Range in List
- **WHEN** the Lens range is Today and the mode is switched to List
- **THEN** List shows only today's items and the Lens bar shows the range

#### Scenario: Range over search results
- **WHEN** the Lens range is Today and a query has results
- **THEN** the Lens bar with the range and Clear stays above the results, and the subtitle counts the results ("2 results"), not the collection

#### Scenario: Kinds per section
- **WHEN** Home's kinds are set to dictations only in a fixture registry with notes, and the user goes to another section and back
- **THEN** Home still shows dictations only, and the other section's kinds were not changed

#### Scenario: Tag in the Lens
- **WHEN** the Lens holds the tag `project`
- **THEN** Timeline shows only notes tagged `project` or a descendant such as `project/halo`

#### Scenario: Filtered empty
- **WHEN** the library has items and the Lens range is a day with none
- **THEN** the collection shows "Nothing in this range", a sentence naming the day, and one action Show All Time, and not the library-empty copy

#### Scenario: Custom range error
- **WHEN** the user picks the later day first and then the earlier day in the custom range picker
- **THEN** the preview shows the dates in chronological order and Apply remains available for the ordered range

#### Scenario: Custom range picker
- **WHEN** Custom… is chosen with the Lens at All time on December 7, 2026
- **THEN** the shared `date-entry` range picker opens anchored to the range control with December 1 to 7 selected, using a month grid, range chips, typed range preview, drag and keyboard selection, Cancel and Apply, with no From or To steppers

#### Scenario: Preset in one click
- **WHEN** the user chooses Last 30 days from the range menu
- **THEN** the Lens range is the last 30 days including today, and the menu's label and checkmark both name Last 30 days
