# Spec Delta: onboarding

## Purpose

Adds to first-run onboarding: the "Any app" step that proves dictation in another app, the microphone picker on the Microphone step, Try it's stored language, and the hotkey step's listener start on macOS 27.3.

## ADDED Requirements

### Requirement: Any app step order
Onboarding SHALL show the step `anywhere` after Try it and before Complete on every permission regime: before macOS 27.3 `welcome, microphone, typing, [hotkey], tryIt, anywhere, complete`; on 27.3 and later `welcome, microphone, hotkey, typing, tryIt, anywhere, complete`. The plate's step index SHALL label it "Any app". Resumption SHALL return to it when it was the stored step.

#### Scenario: macOS 26.1 with full typing
- **WHEN** the regime is Accessibility, the scope is full and nothing is skipped
- **THEN** the steps are welcome, microphone, typing, tryIt, anywhere, complete

#### Scenario: Resume
- **WHEN** Halo quits on the Any app step and launches again
- **THEN** onboarding opens on the Any app step

### Requirement: Any app proves dictation in another app
The Any app step SHALL follow the global dictation state and signals and SHALL NOT listen for keys itself. It SHALL show ready (headline "Now try it in any app."), listening with the target app's name, writing, typed with a hallmark "on this Mac · <engine> · <seconds> s" from the measured end of speech to insertion, and copied when Halo put the words on the clipboard. Its primary action SHALL be Skip until a dictation was typed or copied, then Continue.

#### Scenario: Typed into Notes
- **WHEN** the user holds Fn in Notes, says a sentence and releases, and the insertion verifies in 0.21 s
- **THEN** the step shows "Typed into Notes." with the hallmark "on this Mac · Parakeet Ultra · 0.21 s" and the primary action is Continue

### Requirement: Practice note
The Any app step SHALL offer a secondary action "Open a Practice Note" that opens a temporary empty document in TextEdit and deletes the file when the step is left or the onboarding window closes.

#### Scenario: Practice note
- **WHEN** the user chooses Open a Practice Note
- **THEN** TextEdit opens a new empty document window with the caret in its body, and the file is gone after the user continues

### Requirement: A way back to Halo
While the Any app step is visible and Halo is not the active app, Halo SHALL show its guide panel in an Any app mode that mirrors the step's phase and offers "Back to Halo", which activates Halo from the user's click. The panel SHALL hide when Halo becomes active or the step is left.

#### Scenario: Back after typing
- **WHEN** a dictation typed into Notes and the user clicks Back to Halo on the panel
- **THEN** Halo is active and the Any app step shows "Typed into Notes." with Continue

### Requirement: Any app messages and waiting states
The Any app step SHALL show the design.md D14 messages (no text field, Halo's own window, password field, app not allowed, could not type, too short, nothing heard, transcription failed), an unverified caption when the app could not be read back, hotkey off with the Input Monitoring guide, and Try it's microphone and model waiting states.

#### Scenario: Halo's own window
- **WHEN** the user holds Fn while the onboarding window is frontmost
- **THEN** nothing is inserted into Halo and the step shows "That was Halo's own window. Switch to another app, click into a text field, then hold Fn."

#### Scenario: Typing skipped
- **WHEN** typing into apps was skipped and the user dictates in Mail
- **THEN** the step shows "Copied for Mail." with Allow Typing, and the words are on the clipboard

#### Scenario: Listening off
- **WHEN** hotkey listening is not ready
- **THEN** the step shows "Let Halo notice the Fn key." with Open System Settings

### Requirement: Any app notices a key that never arrives
The Any app step SHALL show "not noticed" when it is ready, Halo has been inactive for 15 s in total during the step, and no key event of any kind has arrived from another app.

#### Scenario: Key never delivered
- **WHEN** listening reads ready but macOS delivers no key event while the user spends 15 s in Notes
- **THEN** the step shows "Halo didn't notice the Fn key." with Open System Settings

### Requirement: Complete shows the Any app result
The Complete step SHALL show a row "Any app" with "Tested · <seconds> s", "Copied, not typed" or "Not tried".

#### Scenario: Not tried
- **WHEN** the user skipped the Any app step
- **THEN** the row reads "Not tried"

### Requirement: Try it suspends global dictation
While the Try it step is visible, global dictation SHALL be suspended; on every other step, and after onboarding, it SHALL run.

#### Scenario: Leaving Try it
- **WHEN** the user continues from Try it to Any app
- **THEN** holding Fn in another app starts a global dictation

### Requirement: Try it uses the stored dictation language
Try it's language picker SHALL read and write `dictation.language`. When no language is stored on entering Try it, Halo SHALL store Try it's default (the system language when it is one of the seven full languages, else English). This replaces the earlier rule that Try it's choice is not stored.

#### Scenario: German system
- **WHEN** the system language is German and no language is stored
- **THEN** entering Try it stores `de`, and a later dictation in another app uses `de`

#### Scenario: Changed on Try it
- **WHEN** the user picks French on Try it
- **THEN** `dictation.language` is `fr`

### Requirement: Microphone picker on the Microphone step
The Microphone step's granted, no-sound and Bluetooth states SHALL show a "Microphone" picker with Automatic (the resolved device's name) and each input device. Virtual and aggregate inputs SHALL be listed under "Other Devices". Choosing a device SHALL restart the step's capture on it and store `dictation.microphone`. When Automatic avoids a Bluetooth default, the Bluetooth line SHALL read "Halo uses the built-in mic while <device> is connected, so your audio stays at full quality."

#### Scenario: AirPods connected
- **WHEN** AirPods are the default input and the setting is Automatic
- **THEN** the picker shows "Automatic (MacBook Pro Microphone)" and the meter follows the built-in microphone

#### Scenario: Device missing
- **WHEN** the stored device is not connected
- **THEN** the step shows "<Name> isn't connected. Halo uses Automatic until it's back."

### Requirement: Hotkey step privacy line
The hotkey step and the Any app step's hotkey states SHALL say "When you're not dictating, Halo sees only modifier keys like Fn, never the letters you type." while the idle listener receives modifier changes only.

#### Scenario: Hotkey step
- **WHEN** the hotkey step is shown
- **THEN** its does / does not line is "When you're not dictating, Halo sees only modifier keys like Fn, never the letters you type."

### Requirement: Hotkey step starts the listener on macOS 27.3
On macOS 27.3 and later, the hotkey step's primary action SHALL also start the key listener, so Halo can appear under Input Monitoring.

#### Scenario: Primary action
- **WHEN** the user presses Open System Settings on the 27.3 hotkey step
- **THEN** the listener is started before the pane opens

### Requirement: New onboarding screens are in the snapshot registry
Every Any app phase, the Any app guide panel, the microphone missing-device state and the Complete row's copied value SHALL be registered in `App/WindowSnapshot.swift` as the 16 `onboarding-` entries listed in design.md D17, each onboarding window fitting without scrolling.

#### Scenario: Snapshots
- **WHEN** `make snapshots` runs
- **THEN** each of `onboarding-anywhere-ready`, `-chord`, `-listening`, `-writing`, `-typed`, `-unverified`, `-copied`, `-message`, `-hotkey-off`, `-not-noticed`, `-microphone-needed`, `-waiting-for-model`, `-panel-ready`, `-panel-typed`, `onboarding-microphone-device-missing` and `onboarding-complete-copied` renders in light and dark with its actions visible
