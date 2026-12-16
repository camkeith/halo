# Spec Delta: window-snapshots

## Purpose

Defines the Debug-only tool that renders Halo's windows, frame and system glass included, to PNG files in the light and dark appearances without the Screen Recording permission, so every UI change can be reviewed as whole windows, and the tests that reuse it.

## ADDED Requirements

### Requirement: Debug snapshot command
A Debug build launched with `-HaloSnapshotWindows <absolute folder>` SHALL create the folder if needed, write `<folder>/<name>-light.png` and `<folder>/<name>-dark.png` for every window in the snapshot registry, and exit with status 0. Any failure SHALL exit with status 1. The registry SHALL contain `main-window` in this change.

#### Scenario: Snapshot the main window
- **WHEN** the Debug executable runs with `-HaloSnapshotWindows <folder>` and `<folder>` does not exist
- **THEN** it exits 0, and `<folder>` contains exactly `main-window-light.png` and `main-window-dark.png`, each 2100 x 1360 pixels on a 2x display

#### Scenario: Relative folder refused
- **WHEN** the Debug executable runs with `-HaloSnapshotWindows build/snapshots`
- **THEN** it writes no file, logs `snapshot failed` and exits 1

#### Scenario: Unwritable folder
- **WHEN** the Debug executable runs with a folder it cannot create
- **THEN** it logs `snapshot failed` naming the error type, not the path, and exits 1

### Requirement: Snapshot mode starts nothing else
In snapshot mode Halo SHALL register its bundled fonts and SHALL NOT create the menu bar item or the main window controller, contact the XPC services, or touch the model store. The argument SHALL be read from the launch arguments only, never from user defaults.

#### Scenario: No services in snapshot mode
- **WHEN** the snapshot command runs
- **THEN** the unified log has no ping or model store entry from that process, and the process is gone after it exits

#### Scenario: Stored preference with the same name
- **WHEN** the Debug app's user defaults domain contains `HaloSnapshotWindows` and the app launches without the argument
- **THEN** it launches normally, the services answer their pings, and no snapshot is written

### Requirement: Snapshot and test windows leave the saved frame alone
Windows made for a snapshot or a test SHALL have no frame autosave name, and SHALL neither read nor write the saved main-window frame `HaloMainWindow`.

#### Scenario: Window made for a snapshot or a test
- **WHEN** the main window is created for a snapshot or a test
- **THEN** the window's frame autosave name is empty, and the saved frame `HaloMainWindow` is unchanged afterwards

### Requirement: Whole-window composited rendering
Each snapshot SHALL be the window as the window server composites it: frame, rounded corners, toolbar, traffic lights, system Liquid Glass and vibrancy, at the window's backing scale, with no shadow and a transparent background outside the window. The appearance SHALL be set on the window (`aqua` for light, `darkAqua` for dark), never on the system. The capture SHALL be in the sRGB color space, and the PNG SHALL carry an sRGB profile, so pixel values compare directly with the sRGB color tokens.

#### Scenario: Real glass, not a view drawing
- **WHEN** the dark main-window snapshot is viewed
- **THEN** the sidebar shows the dark system glass with the Home row and its selection, not an opaque white panel, and the detail text is visible

#### Scenario: System appearance untouched
- **WHEN** the snapshot command runs while the system is in light mode
- **THEN** the dark PNG shows the dark appearance, and the system stays in light mode

#### Scenario: No shadow
- **WHEN** a snapshot PNG is read
- **THEN** the pixels outside the window's four rounded corners have alpha 0

#### Scenario: Colors are sRGB
- **WHEN** `sips -g profile` reads a snapshot PNG
- **THEN** it names an sRGB profile, and the detail body pixel is within 2/255 per channel of the `ground` token for that appearance

### Requirement: Capture without consent, own windows only
The capture SHALL use ScreenCaptureKit's current-process shareable content, which needs no user consent, and SHALL capture only Halo's own windows. Halo SHALL NOT request the Screen Recording permission.

#### Scenario: No Screen Recording permission
- **WHEN** the snapshot command runs for an app that has no Screen Recording permission
- **THEN** no permission prompt appears and both files are written

### Requirement: Snapshot log line
The command SHALL try to make each window key, and SHALL log one `ui` line per file with its file name, whether the window was key and its pixel size, and SHALL print the same line to standard output so the key state is visible where the command ran. The line SHALL NOT include the folder path.

#### Scenario: Log line per file
- **WHEN** the command writes a file
- **THEN** the `ui` log category and standard output each have one line `snapshot wrote <file name> key=<true|false> size=<w>x<h>` for it, and neither contains the folder path

### Requirement: Snapshot run outcome
After the last file the command SHALL print `snapshot done`. A failure SHALL print `snapshot failed` with the error type to standard output as well as the log. A run that has not finished after 120 seconds SHALL fail.

#### Scenario: Finished run
- **WHEN** the command has written every file
- **THEN** standard output ends with the line `snapshot done` and the process exits 0

#### Scenario: Stuck capture
- **WHEN** a capture has not returned 120 seconds after launch
- **THEN** the command prints and logs `snapshot failed: timeout` and exits 1

### Requirement: Make target for snapshots
`make snapshots` SHALL build the Debug app, remove `build/snapshots`, launch the app through LaunchServices so it is activated and its windows are key, run the snapshot command into `build/snapshots`, fail unless the command printed `snapshot done`, fail when any window was captured with `key=false`, and list the written files. It SHALL refuse `CONFIG=Release`.

#### Scenario: Default run
- **WHEN** `make snapshots` runs on the dev Mac
- **THEN** it exits 0, `build/snapshots` holds the light and dark PNG of every registered window, and every printed line says `key=true`

#### Scenario: Window not key
- **WHEN** a window is captured while another app holds focus
- **THEN** `make snapshots` prints the `key=false` line and exits non-zero

#### Scenario: Release refused
- **WHEN** `make snapshots CONFIG=Release` runs
- **THEN** it exits non-zero with a message that snapshots are Debug only, before building

### Requirement: Release contains no snapshot tool
Release builds SHALL NOT contain the snapshot argument or link ScreenCaptureKit.

#### Scenario: Release binary
- **WHEN** `make build CONFIG=Release` has run
- **THEN** `otool -L` on the app executable lists no ScreenCaptureKit, and `strings` finds no `HaloSnapshotWindows`

### Requirement: Chrome regression tests
`make test` SHALL run a structural main-window test everywhere, CI included, and a capture test in light and dark through the same capture as the snapshot command. The capture test SHALL be skipped only when `HALO_SKIP_CAPTURE_TESTS` is `1` in the test process. A blank capture SHALL fail with its own message, not a pixel mismatch.

#### Scenario: Capture test compares chrome with ground
- **WHEN** the capture test runs in either appearance
- **THEN** it compares the toolbar region and the area beside the sidebar's top-right corner with the detail body, the detail body with the `ground` token, and requires alpha 0 just outside the top-left rounded corner

#### Scenario: Local skip
- **WHEN** a developer runs `TEST_RUNNER_HALO_SKIP_CAPTURE_TESTS=1 make test`
- **THEN** the capture test is reported as skipped and the structural test runs

#### Scenario: Local test run
- **WHEN** `make test` runs on the dev Mac without `CI`, with the display awake and the session unlocked
- **THEN** the structural test and both capture test cases run and pass

#### Scenario: CI test run
- **WHEN** `make test` runs with `CI=true`
- **THEN** xcodebuild runs with `TEST_RUNNER_HALO_SKIP_CAPTURE_TESTS=1`, the capture test is reported as skipped, and the structural test runs

#### Scenario: Blank capture
- **WHEN** the capture returns an image that is fully transparent or uniformly black, for example with the screen locked or the display asleep
- **THEN** the capture test fails with a message saying the capture is blank and the GUI session must be awake and unlocked

#### Scenario: Regression caught
- **WHEN** the detail view is a non-scrolling view again
- **THEN** the structural test fails, and locally the capture test fails in both appearances
