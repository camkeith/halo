# Design: fix-key-window-tests

## Context

In service of the synthesis decisions D21 (test gates) and D22 (CI), and a follow-up to `fix-test-stability`, which turned off-Space failures into known issues.

Measured on macOS 26.1 with a small AppKit program, started while another app was in full screen (the first row is also what the runner logged in run 49350894551):

| Host state | `isActive` | Window key | On the active Space | In the AX tree |
|---|---|---|---|---|
| Regular app, not activated (as on the runner) | no | no | no | no |
| Regular app, given the activation event | yes | yes, popover too | no | no |
| Accessory app, given the activation event | yes | yes, popover too | yes | yes |

## Decisions

### D1: The bundle's principal class prepares the host

`INFOPLIST_KEY_NSPrincipalClass` names `TestHostFocus`. XCTest creates it on the main thread when it loads the bundle, before XCTest or Swift Testing runs a test, so every suite gets the same state and no test has to ask for it. Nothing is added to the app.

### D2: Activation is an event, not a request

WindowServer tells an app that it became active with an `appKitDefined` event, subtype `applicationActivated`. `TestHostFocus` sends that event to `NSApp` itself. AppKit then sets `isActive` and lets windows become key exactly as in the frontmost app, with public API only. The real focus does not move, so a person's typing stays in their app. A local event monitor drops `applicationDeactivated`, so a real change of app cannot take the key window in the middle of a test.

No test needs the real focus any more. The calls to `NSApp.activate()` are gone from the test suites, and the opt-in `SettingsWindowTests.mountedModelsChecklistTracksOffline`, which waited up to 8 s for `NSWorkspace.frontmostApplication` to be Halo, checks its own key window instead.

AppKit clears the active state once, when it takes the app's first event, so `TestHostFocus` takes one event first.

### D3: The host is an accessory app

A regular app's windows open on one of its own Spaces, which is hidden while another app is in full screen. An accessory app's windows open on the active Space. The host therefore switches its activation policy to `.accessory`, which also keeps test runs out of the Dock. `withOffSpaceKnownIssue` and `captureForCheck` stay for a window that leaves the Space while a test runs.

### D4: `FullScreenReads` is `@MainActor`

The class keeps its pending reads without a lock, and only main actor code uses it. Its async method ran off the main actor because a nested type does not inherit its suite's isolation. The other test classes with async methods were checked: each is `Sendable` through its protocol, or on the main actor.

Another compile error came in with `add-release-pipeline`: Xcode 27 rejects a `weak var` that is only initialized and asks for `weak let`, which Xcode 26.0.1 does not accept. The one such variable, in `ShippingRelocationTests`, is now declared first and then assigned, which both accept.

### D5: The timeline finds its own list

A background view gives `RailViewport` the list's scroll view, which the opening position, paging and Back read. It took the first table as tall as its own frame. On macOS 27.0.1 the canary shows the sidebar's list first: it is as tall, and it touches the timeline's leading edge, so it passed the height check. The timeline then read the sidebar's table, whose row count never matches, and skipped every step that needs its rows. The lookup now takes the scroll view that contains the whole frame. The existing `TimelineRailWindowTests` cover it on both systems.

### D6: The canary selects its Xcode for the whole system

`DEVELOPER_DIR` is not enough: `/usr/bin/python3` asks `xcrun`, which used the image's default, `/Applications/Xcode_27.1.app`, and failed with "No such file or directory". `ci.yml` already runs `xcode-select` for the same reason.

## Alternatives rejected

- **Take the `gui` slot around `make test`:** it serializes Halo's own jobs but cannot stop a person from using the Mac, and it would block snapshot runs for the length of a full suite.
- **Run the window suites only on hosted Macs, or skip them on the runner:** pull requests would lose that coverage.
- **Override `isKeyWindow` and `keyWindow`:** AppKit and SwiftUI also keep private key state, so popovers and focus would still differ from the real app.

## Risks

- Test windows are drawn over the app a person is using, full screen apps included, for as long as each test shows them. Before, `NSApp.activate()` could also take the keyboard or switch Spaces; app code under test that calls it can still do so when macOS allows it.
- `NSWorkspace.frontmostApplication` still names the real frontmost app. A test must check `isKeyWindow`, not that Halo is frontmost.
