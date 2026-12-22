# Spec Delta: library-navigation

## MODIFIED Requirements

### Requirement: Empty states

Empty-state copy SHALL name only visible kinds. When dictations are the only visible kind, Home SHALL say how to dictate, as Dictations does, naming the configured dictation key. Home SHALL offer one action, "Dictation Settings…", which opens Settings on the Dictation tab; its Overview SHALL show the same copy and action under the dictation key. The toolbar subtitle SHALL be empty over an empty collection and over the Overview of an empty library. Owned sections follow "Owned section states".

#### Scenario: Shipping Home empty
- **WHEN** Home is empty with dictations as the only visible kind and the dictation key is Fn
- **THEN** the title reads "No dictations yet", the sentence reads "Hold Fn in any app and speak.", it mentions neither meetings nor notes, and the subtitle is empty

#### Scenario: Overview of an empty library
- **WHEN** Home's Overview shows and the library holds nothing
- **THEN** it shows the dictation key, the title "Nothing here yet", one sentence naming the visible kinds and "Dictation Settings…", and the subtitle is empty

### Requirement: Home header

Home's Overview SHALL begin, when this build shows dictations, with a header that shows the dictation key as a keycap with "Hold to dictate in any app", and on the right this calendar week's dictation count and total length spoken in Martian Mono over "This week". The length SHALL carry its units. Timeline and List SHALL NOT show the header.

#### Scenario: Header this week
- **WHEN** Home's Overview shows two dictations from this week, of 12 and 50 seconds, and one from two weeks ago, with the key Fn
- **THEN** the header shows the Fn keycap and "2 dictations · 1 min" over "This week"

### Requirement: View modes per section

Each section SHALL offer only the view modes that apply to it: Home offers Overview, Timeline and List; Meetings, Notes and Dictations offer Timeline and List; a folder, a tag and Trash offer List. The toolbar picker SHALL be hidden when a section has one mode. Board and Graph SHALL NOT appear in the picker or the View menu.

#### Scenario: Home modes
- **WHEN** Home is selected
- **THEN** the picker shows Overview, Timeline and List and no Board or Graph

### Requirement: View mode chords and memory

Option-Command-0, Option-Command-1 and Option-Command-2 SHALL select Overview, Timeline and List. Option-Command-3 to Option-Command-6 SHALL stay reserved. The last mode SHALL be remembered per section. The default SHALL be Overview on Home, Timeline where it applies elsewhere, otherwise List.

#### Scenario: Remembered mode
- **WHEN** Home is switched to List, the user goes to Notes and back to Home
- **THEN** Home shows List and Notes shows its own last mode

#### Scenario: Not applicable
- **WHEN** Notes is selected
- **THEN** the picker shows Timeline and List, and the View menu item "as Overview" is disabled

#### Scenario: Owned section has its modes
- **WHEN** the owned Dictations section is selected
- **THEN** the picker shows Timeline and List by name, and View › as Overview is disabled

#### Scenario: Single mode
- **WHEN** Trash is selected
- **THEN** no view-mode picker is shown
