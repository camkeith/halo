## ADDED Requirements

### Requirement: Recording is always visible
While Always-on records, the menu bar SHALL show it in a way that differs from dictation and meetings, and the floating bar or the notch SHALL show it unless the owner hid them. The display SHALL be still, without a level meter. Paused and Off SHALL look different from recording without relying on color alone.

#### Scenario: Bar hidden
- **WHEN** the owner hides Halo's bar while Always-on records
- **THEN** the menu bar still shows that it records

### Requirement: The same control everywhere
The menu bar, floating bar, notch, Settings and two changeable shortcuts (⌃⇧⌘O on or off, ⌃⇧⌘A pause or resume) SHALL offer the same actions and the same words for each state.

#### Scenario: State changes in one place
- **WHEN** the owner pauses from the menu bar
- **THEN** every other place shows Paused and offers Resume

#### Scenario: Pause shortcut while off
- **WHEN** Always-on is off and the owner presses the pause shortcut
- **THEN** nothing is recorded

### Requirement: Spoken state
VoiceOver SHALL announce each change between on, paused and off with its reason.

#### Scenario: Automatic pause
- **WHEN** a meeting starts while VoiceOver runs
- **THEN** it says that Always-on is paused during the meeting
