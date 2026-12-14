# Spec Delta: shortcut-reference

## Purpose

Finding the shortcuts after onboarding: one shortcut sheet model, the Keyboard Shortcuts window, the keys and subtitle in the menu bar menu, and the link from Settings › Dictation.

## ADDED Requirements

### Requirement: One shortcut sheet

Halo SHALL describe the user's shortcuts in one model, built from the dictation settings, the Globe key state, the recorded shortcuts and the shortcut table, and read by the onboarding step, the Complete summary, the Keyboard Shortcuts window and the menu subtitle. A chord's caps SHALL show the key character of the current keyboard layout, the same one the menu bar menu shows.

#### Scenario: Another layout
- **WHEN** the menu key for Paste Last is a character that differs from the key code's ANSI letter
- **THEN** the Paste last caps show the menu key's character

### Requirement: Shortcut sheet rows

The sheet's dictation rows SHALL be: hold (or tap), lock, Toggle when recorded, pause, cancel, paste last, copy last, then each other action with a recorded chord. Its window rows SHALL be the shortcut table's bound menu rows.

#### Scenario: Defaults
- **WHEN** the key is Fn with hold behavior, Fn + Space is on, Toggle is not recorded, and the defaults are stored
- **THEN** the dictation rows are hold fn, fn ×2 or hold fn then space, pause control shift space, cancel esc, paste last control command V, copy last control command C, and there is no Toggle row

#### Scenario: Recorded Toggle
- **WHEN** Toggle Dictation is recorded as Control-Option-D
- **THEN** a Toggle row with control, option, D follows the lock row

#### Scenario: Cleared shortcut
- **WHEN** Copy Last has no recorded chord
- **THEN** the Copy last row shows "Not set" instead of key caps

### Requirement: Keyboard Shortcuts window

Help › Keyboard Shortcuts, with Command-/, SHALL open one window titled "Keyboard Shortcuts" listing the sheet's Dictation and "In Halo's windows" sections as labels and key caps, with a "Change Shortcuts…" button that opens Settings on the Dictation pane. It SHALL refresh while open when a setting or recorded shortcut changes, and showing it again SHALL bring the same window forward. Command-/ SHALL be a bound row of the shortcut table.

#### Scenario: Open from Help
- **WHEN** the user chooses Help › Keyboard Shortcuts or presses Command-/
- **THEN** the Keyboard Shortcuts window shows with the user's actual keys

#### Scenario: One instance
- **WHEN** the window is open and the user opens it again
- **THEN** the same window comes forward and no second window opens

#### Scenario: Change Shortcuts
- **WHEN** the user activates Change Shortcuts…
- **THEN** Settings opens on the Dictation pane

#### Scenario: Live update
- **WHEN** the window is open and the user records a new Paste Last chord in Settings
- **THEN** the window's Paste last row shows the new chord

#### Scenario: Chrome
- **WHEN** the window is rendered in light and dark
- **THEN** its ground runs under the titlebar with a full-size content view, no band or separator, and its content sits inside the safe area

#### Scenario: Collision check
- **WHEN** the main menu is checked against the shortcut table
- **THEN** Command-/ appears once, bound to Keyboard Shortcuts, and no problem is reported

### Requirement: Keys in the menu bar menu

The menu bar menu SHALL show a key equivalent on every dictation item that has one: Start or Stop Dictation shows the recorded Toggle chord when one exists; Pause or Resume shows the pause chord; Cancel dictation shows Esc; Paste Last and Copy Last show their chords as before. The menu SHALL have a "Keyboard Shortcuts…" item after "Settings…" that opens the Keyboard Shortcuts window.

#### Scenario: Default menu
- **WHEN** the menu is built with the defaults and no recorded Toggle
- **THEN** Start Dictation has no key equivalent, and Cancel dictation shows Esc

#### Scenario: Keyboard Shortcuts item
- **WHEN** the user chooses Keyboard Shortcuts… in the menu bar menu
- **THEN** the Keyboard Shortcuts window shows

### Requirement: Start Dictation subtitle

The Start or Stop Dictation item's subtitle SHALL read, on two lines, "Hold <key>" then "double-tap to lock", or "Tap <key>" then "to start and stop" with tap behavior, naming the key the sheet names. No subtitle SHALL widen the menu.

#### Scenario: Default subtitle
- **WHEN** the menu is built with the defaults
- **THEN** the Start Dictation subtitle reads "Hold Fn" then "double-tap to lock"

#### Scenario: Right Command with tap behavior
- **WHEN** the key is Right Command with tap behavior
- **THEN** the Start Dictation subtitle reads "Tap Right Command" then "to start and stop"

#### Scenario: Longest subtitle fits
- **WHEN** the key is Control and Option with hold behavior
- **THEN** the menu with the subtitle "Hold Control and Option" then "double-tap to lock" is no wider than the menu without it

### Requirement: Settings link

Settings › Dictation's Shortcuts section SHALL have a "Show All Shortcuts…" button that opens the Keyboard Shortcuts window.

#### Scenario: From Settings
- **WHEN** the user activates Show All Shortcuts… in Settings › Dictation
- **THEN** the Keyboard Shortcuts window shows in front of Settings
