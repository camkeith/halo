# Change: fix-key-window-tests

## Why

Since pull request CI moved to the self-hosted runner (#178), app tests that need a key window fail there while the same commits pass on hosted Macs (issue #190). The runner shares its desktop with a person and with other jobs. Only the frontmost app's windows can become key, and macOS refuses `NSApp.activate()` while someone works in another app. When that app is in full screen, the tests' windows also open on a Space that is not shown, so AppKit leaves them out of the accessibility tree: the pull request run 49350894551 failed `NotchAccessibilityTests` and recorded 19 known issues in `LibraryAccessibilityTests` that way.

The Xcode 27 canary also fails on every push to develop: `AppTests/NotchPresentingTests.swift` awaits a method of a nonisolated, non-Sendable test class from the main actor, which Xcode 27.2 rejects as a possible data race.

## What changes

- The app test bundle gets a principal class, `TestHostFocus`, that puts the test host in the state of the frontmost app before the first test, without taking the Mac's real focus.
- Tests for that state: a window is key whichever app is frontmost, another app coming forward does not take it, and a popover takes the keyboard and gives it back.
- `FullScreenReads` in `NotchPresentingTests` is isolated to the main actor.

## Out of scope

- The app itself: no file outside `AppTests/` and the test target's settings changes.
- The CI workflow: the runner, its slots and its labels stay as they are.
- Tests that ask `NSWorkspace` which app is frontmost. The host does not change that answer.

## Magic moment

None: no user-facing change. For a contributor, a red check means a real failure, whoever is using the Mac.
