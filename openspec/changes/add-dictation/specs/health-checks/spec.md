# Spec Delta: health-checks

## Purpose

Adds the app holding Secure Input and the key listener's own state to the health report, Diagnostics and Settings.

## ADDED Requirements

### Requirement: Secure Input holder
The health report SHALL include `secureInputApp`, the localized name of the process whose pid is `kCGSSessionSecureInputPID` in the IORegistry `IOConsoleUsers` entry for the current session, or nil when Secure Input is off or the process is unknown. The health log line SHALL NOT contain it.

#### Scenario: Holder known
- **WHEN** Secure Input is on and the IORegistry names the pid of 1Password
- **THEN** `secureInputApp` is "1Password" and the `health` log line contains no app name

#### Scenario: Parsing
- **WHEN** the `IOConsoleUsers` array has no `kCGSSessionSecureInputPID`
- **THEN** the holder is nil

### Requirement: Secure Input row in words
Diagnostics' Secure input row SHALL read "Off", or "<App> has secure input on. Holding <Key> still works; Halo won't type into password fields.", where <Key> is the configured dictation key and "An app" stands for an unknown holder. It SHALL NOT say that typing into apps is paused.

#### Scenario: Unknown holder
- **WHEN** Secure Input is on and the holder is nil
- **THEN** the row begins with "An app has secure input on."

### Requirement: Key listener state
Diagnostics' Fn key listening row SHALL add the listener's own state: listening, off, or "Halo couldn't start its key listener." when the tap could not be created while the permission reads granted.

#### Scenario: Tap failed
- **WHEN** Input Monitoring reads granted and tap creation returned nil
- **THEN** the row shows "Halo couldn't start its key listener."

### Requirement: First delivered event is logged
For each created tap, Halo SHALL log `hotkey delivered=first` when the first key event from any app arrives, as evidence that macOS delivers events to the listener.

#### Scenario: First Fn after launch
- **WHEN** the user presses Fn in TextEdit after Halo launches
- **THEN** the log has one `hotkey delivered=first` line for that tap
