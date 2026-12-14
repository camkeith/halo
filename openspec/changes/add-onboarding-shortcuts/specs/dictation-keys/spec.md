# Spec Delta: dictation-keys

## Purpose

Control and Option as a fourth dictation key, its effect on the key mapper, settings, Settings pane, Diagnostics and the hotkey step, the starting key on a first run, and Try it following the key.

## ADDED Requirements

### Requirement: Control and Option as a dictation key

The dictation key SHALL be one of Fn, Right Option, Right Command, and Control and Option (stored as `controlOption` in `dictation.key`). With Control and Option chosen, pressing both SHALL start dictation as the chord does today, Fn alone SHALL NOT start dictation, and VoiceOver running SHALL keep the chord from starting dictation. An unknown stored key SHALL read as Fn.

#### Scenario: Chord starts a session
- **WHEN** the key is Control and Option and the user holds Control and Option for 800 ms and releases
- **THEN** the key mapper reports a chord key-down and a key-up, and the dictation controller runs a push-to-talk session that finishes

#### Scenario: Fn ignored
- **WHEN** the key is Control and Option and the user holds Fn
- **THEN** the key mapper reports no input

#### Scenario: VoiceOver
- **WHEN** the key is Control and Option and VoiceOver is running
- **THEN** holding Control and Option reports no input

#### Scenario: Unknown stored value
- **WHEN** `dictation.key` holds a value this build does not know
- **THEN** the key reads as Fn

### Requirement: One key test

Whether a dictation key is down SHALL be decided by one public test over the event flags, shared by the dictation hotkey and the onboarding key caps: Fn by the function flag, Right Option and Right Command by their device bits, and Control and Option when both flags are set.

#### Scenario: Left Option
- **WHEN** only the left Option device bit is set
- **THEN** the test reports Right Option up

### Requirement: Settings with Control and Option chosen

While the key is Control and Option, the "also start dictation" fallback SHALL read as on, and Settings SHALL NOT show its toggle or the Fn + Space toggle.

#### Scenario: Settings picker
- **WHEN** Settings › Dictation shows with the key Control and Option
- **THEN** the "Hold to dictate" picker shows Control and Option, the "Control and Option also start dictation" toggle is hidden, and Fn + Space is hidden

### Requirement: Diagnostics and the hotkey step follow the key

Diagnostics SHALL name the available key and identify the macOS Globe action when that key is Fn. When VoiceOver reserves selected Control and Option, Diagnostics SHALL distinguish the conflict from permission and listener status and omit Secure Input advice to press it. The onboarding hotkey step SHALL name the instructed key when available and describe listener permission while VoiceOver reserves it.

#### Scenario: Diagnostics with Control and Option
- **WHEN** the key is Control and Option, the Globe key opens Emoji & Symbols, and VoiceOver is off
- **THEN** the hotkey row is named "Control and Option keys listening" and the Globe row reads ready with "Not used by Halo"

#### Scenario: A ready listener with a shortcut reserved by VoiceOver
- **WHEN** Control and Option is selected, VoiceOver is running, and the listener is permitted and listening
- **THEN** Diagnostics reports the listener's real state and the VoiceOver conflict. Its Secure Input advice does not claim that the reserved chord works.

#### Scenario: Hotkey step with Right Option
- **WHEN** the key is Right Option and Input Monitoring is not granted
- **THEN** the hotkey step's headline reads "Let Halo notice the Right Option key."

### Requirement: Starting key on a first run

When no dictation key was ever stored, onboarding SHALL store a starting key before Try it: Control and Option when the Globe key does something or when no keyboard with an Fn key is attached, and Fn otherwise. It SHALL NOT replace a stored key. Detecting keyboards SHALL read device properties only and SHALL NOT need a permission.

#### Scenario: Globe key opens Emoji on a first run
- **WHEN** no key is stored and the Globe key opens Emoji & Symbols
- **THEN** the stored key becomes Control and Option and Try it reads "Hold Control and Option and say hello." when VoiceOver is off

#### Scenario: Third-party keyboard only
- **WHEN** no key is stored, the Globe key is Do Nothing, and the only keyboard is a non-Apple external keyboard
- **THEN** the stored key becomes Control and Option

#### Scenario: Built-in keyboard
- **WHEN** no key is stored, the Globe key is Do Nothing, and the built-in keyboard is present
- **THEN** the stored key becomes Fn

#### Scenario: A stored key is kept
- **WHEN** the stored key is Right Command and setup runs again
- **THEN** the stored key stays Right Command

### Requirement: Try it follows the stored key

Try it's in-window key handling SHALL use the stored dictation key, the fallback chord setting and the VoiceOver state. When available, its headline SHALL name the instructed key: Control and Option when Fn is stored, the fallback is on and the Globe key does something; otherwise the stored key. If VoiceOver blocks the instructed chord, the step SHALL guide users to the existing Hold to Talk control when the test is ready and keep Skip available. It SHALL NOT change the stored key.

#### Scenario: Right Option on a second run
- **WHEN** the stored key is Right Option and Try it shows
- **THEN** the headline reads "Hold Right Option and say hello." and holding Right Option in the onboarding window starts the test recording

#### Scenario: Fn with the Globe key at Do Nothing
- **WHEN** the stored key is Fn and the Globe key is Do Nothing
- **THEN** the headline reads "Hold Fn and say hello."

#### Scenario: Fn with an acting Globe key and the fallback off
- **WHEN** the stored key is Fn, the Globe key opens Emoji & Symbols, and the fallback is off
- **THEN** the headline reads "Hold Fn and say hello."

#### Scenario: VoiceOver reserves the instructed chord
- **WHEN** Try it is ready, the instructed key is Control and Option, and VoiceOver is running
- **THEN** the step explains the conflict and offers Hold to Talk and Skip, and activating Hold to Talk records without changing the stored key
