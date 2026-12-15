# Change: fix-key-window-tests

## Why

Since pull request CI moved to the self-hosted runner (#178), app tests that need a key window fail there while the same commits pass on hosted Macs (issue #190). The runner shares its desktop with a person and with other jobs. Only the frontmost app's windows can become key, and macOS refuses `NSApp.activate()` while someone works in another app. When that app is in full screen, the tests' windows also open on a Space that is not shown, so AppKit leaves them out of the accessibility tree: the pull request run 49350894551 failed `NotchAccessibilityTests` and recorded 19 known issues in `LibraryAccessibilityTests` that way.

The Xcode 27 canary also fails on every push to develop: `AppTests/NotchPresentingTests.swift` awaits a method of a nonisolated, non-Sendable test class from the main actor, which Xcode 27.2 rejects as a possible data race. That error hid two more canary failures on macOS 27.0.1. The timeline took the sidebar's list for its own, so it skipped the steps that need its rows, such as keeping its place while older days load and placing the row Back returns to. And `/usr/bin/python3`, which the benchmark report tests run, failed because the runner image's default Xcode is missing.

## What changes

- The app test bundle gets a principal class, `TestHostFocus`, that puts the test host in the state of the frontmost app before the first test, without taking the Mac's real focus.
- Tests for that state: a window is key whichever app is frontmost, another app coming forward does not take it, and a popover takes the keyboard and gives it back.
- The opt-in `SettingsWindowTests.mountedModelsChecklistTracksOffline` no longer waits for Halo to be the frontmost app.
- `FullScreenReads` in `NotchPresentingTests` is isolated to the main actor.
- The timeline looks for the list that contains its whole frame, not only its height.
- The canary workflow makes the Xcode it tests the system default, as `ci.yml` already does.

## Out of scope

- The pull request workflow: the runner, its slots and its labels stay as they are.
- What `NSWorkspace` reports as the frontmost app. The host does not change that answer.

## Magic moment

On macOS 27, the timeline keeps its place when older days load and when you go Back, as it does on macOS 26. For a contributor, a red check means a real failure, whoever is using the Mac.
