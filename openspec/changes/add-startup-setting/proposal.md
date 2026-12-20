# Change: add-startup-setting

## Why

People want their dictation keys ready after a restart and after sleep. Halo already has "Open Halo at login" in Settings › General, but finishing setup turned it on without asking, a login launch opened the main window in front of whatever the user was doing, a change macOS refused showed nothing, and nothing said what happens on wake. App Review Guideline 2.4.5(iii) also forbids opening at login without consent, so a Mac App Store or TestFlight build could not ship it.

## What Changes

- Setup no longer registers Halo. The Complete step shows an "Open Halo at login" checkbox, off on a first setup, and only a changed checkbox touches the login item.
- When macOS opens Halo as a login item, Halo starts without its window. The Dock icon, the menu bar item and the dictation keys work. Unfinished setup or unaccepted Terms still show their window.
- Settings › General says when macOS refused a change, with Open Login Items Settings.
- The footer explains login, sleep and wake, and quitting.

## Out of scope

- Opening a quit Halo on wake. macOS has no supported trigger for it, and a helper that reopens an app the user quit would go against their choice (design D1).
- A second setting for starting with the window.

## Impact

- Affected specs: `dictation-settings` (MODIFIED "Open at login").
- Affected code: `App/LaunchRoute.swift`, `App/AppDelegate.swift`, `App/Settings/`, `App/Onboarding/`, HaloUI's Complete step and General pane. `DictationSettings.loginItemOffered` is removed; a Mac already registered stays registered.
