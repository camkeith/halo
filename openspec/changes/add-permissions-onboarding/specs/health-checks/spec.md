# Spec Delta: health-checks

## Purpose

Defines the permission and system checks Halo shares between onboarding, the Diagnostics window, the status item and the launch log; how the control scope is detected; and the Debug probe that checks TCC grant persistence.

## ADDED Requirements

### Requirement: One health report
`HaloPlatform` SHALL build a `HealthReport` from injectable probes with the permission regime, Microphone authorization and input device name, control scope, Fn key listening, post-event preflight, Globe key action, Secure Event Input, clipboard access behavior and code signature kind (certificate or ad hoc). Onboarding, Diagnostics, the status item and the launch log SHALL read the same report.

#### Scenario: Static facts read once
- **WHEN** the report is checked many times in one process
- **THEN** the OS version and the code signature are read once and only the permission, device, Globe, secure input and clipboard probes run again

#### Scenario: Same answer everywhere
- **WHEN** Microphone is denied
- **THEN** the onboarding Microphone step, the Diagnostics Microphone row and the launch log line all report it denied

### Requirement: Control scope detection
The control scope SHALL be `notGranted` when `AXIsProcessTrusted()` is false; `full` when it is true and the `kAXTrustedCheckOptionTargetBundleIdentifier` constant is unavailable (before macOS 27.3); and, on 27.3 and later, `full` or `chosenAppsOnly` by `AXIsProcessTrustedWithOptions` with that key set to `kAXTrustedCheckTargetAllApplications`. Both constants SHALL be looked up at run time with `dlsym`. `CGPreflightPostEventAccess()` SHALL NOT decide the scope.

#### Scenario: macOS 26.1
- **WHEN** `AXIsProcessTrusted()` is true on macOS 26.1
- **THEN** the `dlsym` lookup returns nil and the scope is `full`

#### Scenario: Choose Apps on 27.3
- **WHEN** `AXIsProcessTrusted()` is true and the all-applications trust check is false
- **THEN** the scope is `chosenAppsOnly`

### Requirement: Fn key listening state
Fn key listening SHALL be ready when `IOHIDCheckAccess(kIOHIDRequestTypeListenEvent)` reports granted or `CGPreflightListenEventAccess()` is true, and, before macOS 27.3, also when the control scope is `full`.

#### Scenario: Accessibility covers listening before 27.3
- **WHEN** the regime is Accessibility, the scope is `full` and Input Monitoring is off
- **THEN** Fn key listening is ready

#### Scenario: 27.3 needs Input Monitoring
- **WHEN** the regime is System & App Protection Override, the scope is `full` and Input Monitoring is off
- **THEN** Fn key listening is off

### Requirement: When checks run and what is logged
Halo SHALL run the checks at launch, at once when it becomes active, when the Mac wakes, and every 500 ms while an onboarding permission or Try it step, the Settings guide or Diagnostics is visible. Each launch SHALL log one `.notice` line of public codes (`health regime=... mic=... typing=... hotkey=... globe=... secureInput=... clipboard=... signature=...`) with no device name, path, bundle id, transcript or audio.

#### Scenario: Launch log
- **WHEN** Halo launches
- **THEN** the unified log for subsystem `io.github.camkeith.halo` has one line starting `health regime=` and it contains no `/` character

### Requirement: Attention after onboarding
After onboarding is complete, the status item menu SHALL show "Halo Needs Attention" opening Diagnostics when the Microphone is not granted (whether or not its step was skipped), when the scope is `notGranted` and the typing step was not skipped, when Fn key listening is off where it is required and the hotkey step was not skipped, or when a checked onboarding model that the user has not removed is missing or failed after download consent. The menu bar image SHALL NOT change color.

#### Scenario: Revoked microphone
- **WHEN** onboarding is complete, the user turns Halo off under Microphone and switches back to Halo
- **THEN** the status item menu's first item is "Halo Needs Attention"

#### Scenario: Skipped microphone
- **WHEN** onboarding is complete with `microphone` skipped and the Microphone is not granted
- **THEN** the status item menu's first item is "Halo Needs Attention"

#### Scenario: Skipped typing
- **WHEN** onboarding is complete with `typing` skipped and the scope is `notGranted`
- **THEN** the status item menu shows no attention item for typing

#### Scenario: Removed model
- **WHEN** onboarding is complete with download consent and the user removes Parakeet TDT v2 in Settings › Models
- **THEN** the missing model does not make the status item menu show "Halo Needs Attention"

### Requirement: Status item menu keeps Open Halo
After onboarding is complete, "Halo Needs Attention" SHALL lead the status item menu in place of "Diagnostics…", which it opens, and "Open Halo" SHALL stay in the menu, so no two items open the same window and the main window is always one click away.

#### Scenario: Open Halo stays
- **WHEN** onboarding is complete and a check needs attention
- **THEN** the status item menu lists "Halo Needs Attention", "Open Halo" and Quit Halo, and no second item opens Diagnostics

### Requirement: Diagnostics window
The Help menu item "Halo Diagnostics" and the status item item "Diagnostics…" SHALL open a Diagnostics window whose single scroll view paints `ground` under the safe areas and lists every check with its state, a one-line consequence when it is not ready, and at most one fix. It SHALL refresh live while visible and show the time of the last check in Martian Mono.

#### Scenario: Fix from Diagnostics
- **WHEN** the typing row is "Clipboard only" on a system before 27.3 and the user presses Open System Settings
- **THEN** the typing pane opens with the Settings guide, and the row changes within 0.5 seconds of the grant

#### Scenario: Chosen apps in Diagnostics
- **WHEN** the direct edition has a chosen-apps grant on macOS 27.3 or later
- **THEN** Diagnostics reports "Chosen apps only" as ready and offers a picker to add another app

#### Scenario: Rows taller than the window
- **WHEN** the rows do not fit the window at rest
- **THEN** they run under the footer through the system's soft scroll edge effect, and no opaque band cuts a row

### Requirement: Diagnostics rows in plain words
A ready model's Diagnostics row SHALL show the same SHA-256 hallmark the onboarding ledger shows. Launch-cached values (post-event access) SHALL appear only in Copy Report, not as rows.

#### Scenario: Ready model
- **WHEN** Parakeet Ultra is installed and verified
- **THEN** its row reads "Ready" with the hallmark "on this Mac · SHA-256 315ba01f", and no row names post-event access

#### Scenario: Model not downloaded
- **WHEN** an onboarding model is not downloaded
- **THEN** its row reads "Not downloaded" with the line "Download fetches <size> from Hugging Face." and the Download fix

### Requirement: Diagnostics report
Diagnostics SHALL offer Copy Report, which puts a plain-text report of states and codes on the general pasteboard without transcript text, audio, user names or file paths.

#### Scenario: Copy Report
- **WHEN** the user presses Copy Report
- **THEN** the pasteboard holds text that starts with "Halo Diagnostics" and contains each check's code, and no home folder path

### Requirement: Debug permission probe
A Debug build launched with `-HaloPermissionProbe <absolute file>` SHALL write a JSON object with `microphone`, `accessibilityTrusted`, `listenEventPreflight` and `postEventPreflight`, print `probe done` and exit 0 without starting the status item, the services or the model store, and without requesting any permission. The argument SHALL be read from launch arguments only. Release builds SHALL NOT contain the probe.

#### Scenario: Probe
- **WHEN** the Debug app is opened through LaunchServices with `-HaloPermissionProbe /tmp/x/probe.json`
- **THEN** `/tmp/x/probe.json` holds the four keys, the process prints `probe done` and exits 0

#### Scenario: Relative path
- **WHEN** the probe argument is not an absolute path
- **THEN** nothing is written, the process prints `probe failed: relativePath` and exits 1

#### Scenario: Release build
- **WHEN** the Release app binary is searched for the string `HaloPermissionProbe`
- **THEN** it is not found
