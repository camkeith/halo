# Design

## Decisions

- **D1. One toggle covers login and wake.** A running Halo keeps running through sleep and restores its key listener and capture on wake. `SMAppService.mainApp` opens the app at login only. launchd can run a missed calendar job after wake, but that is a timer, not a wake trigger. The pane explains this instead of offering a wake switch that could not be honest.
- **D2. Consent.** The checkbox on Complete sits in the pinned actions row, so a Mac with three model rows still shows it. It starts as macOS reports the login item. `OnboardingModel.openAtLoginChoice` is nil until the user changes it, so finishing setup, or running it again, never registers or unregisters on its own.
- **D3. Quiet login launch.** `LaunchRoute.openedAtLogin` reads the launch's `kAEOpenApplication` event: `keyAEPropData` equal to `keyAELaunchedAsLogInItem` (AERegistry.h). It must be read before `applicationDidFinishLaunching` returns. `showsWindow` keeps the window closed only on the main window route with the Terms accepted. The Dock icon and Open Halo open the window later through the usual paths.
- **D4. A refusal is visible.** `LoginItem.set` returns whether macOS accepted the change. The line clears when the Settings window becomes key again and the status is re-read. Complete closes as soon as the user presses Open Halo, so `LoginItem.finishSetup` keeps a refusal of its checkbox for General. That line stays each time the window comes back, until the user changes the toggle or macOS reports what was asked for (turned on in Login Items, or waiting for approval, which has its own line). Then the refusal is over: turning Halo off again in Login Items does not bring the line back. It is kept in memory: after a relaunch General shows only the status.

## Risks

- The login event flag can only be proven by a real logout and login (task 3.3). If macOS omits the flag, Halo opens its window as before.
- The quiet login route lives in the interim composition (`#if !HALO_DISTRIBUTION`). The shipping lane's
  `applicationDidFinishLaunching` calls `showMainWindow()` with no route decision, and today it never runs:
  `AppLaunch.prepareShipping()` passes no composition, so a `HALO_DISTRIBUTION` launch exits before AppKit starts.
  `add-release-pipeline` must carry `LaunchRoute.openedAtLogin` and `showsWindow` into that composition when it
  builds one, or a shipping build will open its window at login again.
