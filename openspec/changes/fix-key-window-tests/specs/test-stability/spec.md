# test-stability (delta)

## ADDED Requirements

### Requirement: App tests own their key window
The app test host SHALL behave as the frontmost app for the whole test run, whichever app is frontmost on the Mac: a window that a test makes key SHALL be key, SHALL stay key until the test or the app changes it, and SHALL be on the active Space. Preparing the host SHALL NOT move the Mac's real keyboard focus, and SHALL happen before the first test without any call from a test.

#### Scenario: Another app is frontmost
- **WHEN** a test shows a window with `makeKeyAndOrderFront` while another app is frontmost, in full screen or not
- **THEN** `NSApp.isActive` is true, the window is the key window and it is on the active Space

#### Scenario: Another app comes forward during a test
- **WHEN** macOS tells the test host that it was deactivated while a test window is key
- **THEN** the window is still key

#### Scenario: Popover focus
- **WHEN** a test opens a popover from its key window and then closes it
- **THEN** the popover's window becomes key and its text field edits, and afterwards the first window is key again

### Requirement: The test suite passes with the next Xcode
Every test target SHALL compile without errors and pass with the Xcode version in `.xcode-version` and with the version the Xcode 27 canary workflow selects. The canary SHALL make that Xcode the system default, so tools that ignore `DEVELOPER_DIR` use it too.

#### Scenario: Canary on a branch
- **WHEN** the Xcode 27 canary workflow runs on a commit that contains this change
- **THEN** every test target compiles and `make test` passes
