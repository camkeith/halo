# Spec Delta: dictation-settings

## Purpose

Defines Halo's Settings window, its General pane (open at login) and its Dictation pane: status, shortcuts, language and microphone, in Touchstone.

## ADDED Requirements

### Requirement: Settings window
Halo SHALL open one Settings window from Halo › Settings… (Command-comma) and from the status item's Settings…. It SHALL use a toolbar tab style with two tabs, General and Dictation, SHALL open on Dictation, and SHALL be titled, closable, not resizable and full-size content, with content of `HaloTokens.Layout.settingsWindowWidth` by `settingsWindowHeight` (600 by 620). Opening it again SHALL bring the same window to the front.

#### Scenario: Geometry
- **WHEN** the Settings window is created
- **THEN** its content size is 600 by 620, its style mask has `.fullSizeContentView` and not `.resizable`, and its toolbar shows the General and Dictation tabs

#### Scenario: Command-comma twice
- **WHEN** the user presses Command-comma twice
- **THEN** one Settings window exists

### Requirement: Open at login
The General pane SHALL show "Open Halo at login", bound to `SMAppService.mainApp`, with an approval line and "Open Login Items Settings" when macOS reports that approval is required. When onboarding completes for the first time, Halo SHALL register itself once; a later choice to turn it off SHALL stick. Test hosts and snapshot runs SHALL NOT register.

#### Scenario: After onboarding
- **WHEN** the user finishes onboarding for the first time
- **THEN** Halo is registered to open at login and the General toggle is on

#### Scenario: Off sticks
- **WHEN** the user turns the toggle off and later relaunches Halo
- **THEN** Halo is not registered again

### Requirement: Pane chrome
Each Settings pane SHALL be one grouped form that owns its scroll view, fills the window, paints `ground` under the toolbar in both appearances, and keeps 24 points between its content and the window's sides. It SHALL use system controls tinted by graphite and SHALL contain no gold.

#### Scenario: Ground under the toolbar
- **WHEN** the window is captured in light and in dark
- **THEN** the pixel 4 points below the window's top edge at the horizontal center has the `ground` color of that appearance

### Requirement: Shortcuts section
The pane SHALL show the dictation key picker (Fn (Globe), Right Option, Right Command), the key behavior, the Control and Option toggle with its VoiceOver note, the Fn + Space toggle only when the key is Fn, and the Globe line with Open Keyboard Settings when the key is Fn and the Globe key is not set to Do Nothing. Changes SHALL apply to the next key event without a relaunch.

#### Scenario: Change the key
- **WHEN** the user picks Right Command
- **THEN** holding Right Command starts a dictation and holding Fn does not

### Requirement: Shortcut recorders
The Shortcuts section SHALL show recorders for Toggle dictation, Pause or resume, Paste last transcript and Copy last transcript, and a fixed row "Cancel" reading "Esc, while dictating".

#### Scenario: Rebind paste last
- **WHEN** the user records Control-Option-V for Paste last transcript
- **THEN** Control-Option-V inserts the last transcript and Control-Command-V no longer does

### Requirement: Language section
The language picker SHALL list English, German, French, Spanish, Portuguese, Italian and Dutch, then a Beta group with the other 18 Parakeet Ultra languages of `DictationLanguage` (bg, hr, cs, da, et, fi, el, hu, lv, lt, mt, pl, ro, sk, sl, sv, ru, uk) followed by Japanese and Chinese, which SHALL always be listed. It SHALL show the availability line from design.md D14 when the chosen language cannot run yet.

#### Scenario: Beta language
- **WHEN** the user picks Polish
- **THEN** `dictation.language` is `pl` and the pane shows "Beta: Halo hasn't measured its accuracy in Polish yet."

#### Scenario: Japanese not installed
- **WHEN** the Apple Japanese locale is not installed and the user picks Japanese
- **THEN** the pane shows "Japanese needs Apple's on-device speech model for Japanese, which isn't on this Mac yet."

### Requirement: Microphone section
The microphone picker SHALL list Automatic with the resolved device's name, then the wired, built-in and Bluetooth inputs, then an "Other Devices" submenu with virtual and aggregate inputs, and SHALL show the missing-device, lid-closed or virtual-avoided line when it applies. While the Settings window is key, the Microphone permission is granted and no dictation runs, the section SHALL show a live input level for the resolved device, and capture for it SHALL stop when the window stops being key.

#### Scenario: Pick a device
- **WHEN** the user picks a USB microphone
- **THEN** `dictation.microphone` holds its UID, the meter follows that microphone, and the next dictation captures from it

#### Scenario: Window loses focus
- **WHEN** the user switches from Settings to another app
- **THEN** the meter's capture stops and the system microphone indicator turns off

### Requirement: Status first
The Dictation pane SHALL begin with a Status section, shown only when something changes what dictation does, with one row and one action per item: hotkey listening off, the key listener failed, no key event delivered from other apps after Halo was inactive for 10 minutes in total, Microphone not allowed, typing scope not every app, the clipboard privacy skip on macOS 27, and Secure Input naming the app that holds it. The sections after it SHALL be Shortcuts, Language and Microphone.

#### Scenario: Secure Input
- **WHEN** 1Password holds Secure Input and the dictation key is Right Command
- **THEN** the Status section says "1Password has secure input on. Holding Right Command still works; Halo won't type into password fields."

#### Scenario: Listener failed
- **WHEN** Input Monitoring reads granted and the tap could not be created
- **THEN** the Status section says "Halo couldn't start its key listener, so holding Fn in other apps won't start dictation." with Diagnostics…

#### Scenario: Microphone not allowed
- **WHEN** the Microphone permission is denied
- **THEN** the Status section says "Halo can't use the microphone, so dictation can't start." with Open System Settings

#### Scenario: Nothing to report
- **WHEN** every permission is granted and Secure Input is off
- **THEN** no Status section is shown

### Requirement: Settings window is in the snapshot registry
`settings-general`, `settings-dictation`, `settings-dictation-custom`, `settings-dictation-attention`, `settings-dictation-lower` (scrolled to the bottom) and `settings-dictation-language-missing` SHALL be registered in `App/WindowSnapshot.swift` and render in light and dark through `make snapshots`, so every section of each pane appears in at least one PNG.

#### Scenario: Snapshots
- **WHEN** `make snapshots` runs
- **THEN** the twelve Settings PNGs exist and none reports `key=false`
