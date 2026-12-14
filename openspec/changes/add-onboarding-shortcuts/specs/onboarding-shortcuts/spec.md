# Spec Delta: onboarding-shortcuts

## Purpose

The onboarding Shortcuts step and the Complete step's summary: choosing the dictation key with live key caps, the demonstration of hold and double-tap lock, practice of every core shortcut with immediate feedback, conflict detection with exact fixes, recording a different chord, and the summary of the chosen keys.

## ADDED Requirements

### Requirement: Shortcuts step placement

Onboarding SHALL show a numbered step named "Shortcuts" immediately after Try it and immediately before Any app, on every permission regime. The step SHALL be passable with Continue at any time, and nothing on it SHALL be required. Continue SHALL NOT add the step to the skipped steps.

#### Scenario: Order on macOS 26
- **WHEN** the flow is built for the Accessibility regime with full typing scope and nothing skipped
- **THEN** the steps are Welcome, Microphone, typing, Try it, Shortcuts, Any app, Complete

#### Scenario: Order on macOS 27.3
- **WHEN** the flow is built for the protection override regime
- **THEN** the steps are Welcome, Microphone, Input Monitoring, typing, Try it, Shortcuts, Any app, Complete

#### Scenario: Continue without doing anything
- **WHEN** the user presses Continue on the Shortcuts step without pressing any key
- **THEN** the Any app step shows, the dictation key is unchanged, and the skipped steps do not include Shortcuts

### Requirement: Dictation key cards

The step SHALL show four key cards: Fn, Right Option, Right Command, and Control and Option, with the stored key selected. Clicking a card, or pressing Space while it has keyboard focus, SHALL store that key as the dictation key at once; Return SHALL stay Continue. Pressing a key SHALL NOT change the stored key.

#### Scenario: Clicking a card stores the key
- **WHEN** the user clicks the Right Command card
- **THEN** `dictation.key` is `rightCommand`, the card shows as selected, and the practice list and demo name Right Command

#### Scenario: Space on a focused card
- **WHEN** the Right Option card has keyboard focus and the user presses Space
- **THEN** `dictation.key` is `rightOption` and the step stays on Shortcuts

### Requirement: Live key caps

A card SHALL light while its key is physically down in the onboarding window, decided by the same key test the dictation hotkey uses. Key events SHALL count only while the onboarding window is key, and reading them SHALL NOT need Input Monitoring.

#### Scenario: Right Option lights its card
- **WHEN** the step shows and the user holds Right Option
- **THEN** the Right Option card shows its down state, the other cards do not, and the stored key is unchanged

#### Scenario: Left Option does not light Right Option
- **WHEN** the user holds the left Option key
- **THEN** no card lights

#### Scenario: Another window is key
- **WHEN** the onboarding window is not key and the user holds Fn
- **THEN** no card lights and no practice row changes

### Requirement: Global shortcuts step aside during the step

While the step shows, global dictation SHALL be suspended and Halo's always-on recorded shortcuts SHALL be disabled, so that every practice chord reaches the onboarding window. A chord recorded on the step SHALL NOT become live globally while the step shows. Leaving the step by any path SHALL end the suspension and re-enable the recorded shortcuts, keeping the pause shortcut disabled outside locked sessions as before. The suspension SHALL NOT be stored.

#### Scenario: Paste Last reaches the window
- **WHEN** the step shows and the user presses Control-Command-V
- **THEN** the Paste last row is practiced and nothing is pasted into any app

#### Scenario: Recording keeps the shortcuts off
- **WHEN** the user records a new Paste last chord on the step and then presses it
- **THEN** the shortcuts are suspended again after the recording, the row is practiced, and nothing is pasted

#### Scenario: Continue restores the shortcuts
- **WHEN** the user leaves the step with Continue
- **THEN** the dictation controller is not suspended and the Toggle, Paste Last and Copy Last shortcuts are enabled

#### Scenario: Closing the window restores the shortcuts
- **WHEN** the user closes the onboarding window while the step shows
- **THEN** the dictation controller is not suspended and the recorded shortcuts are enabled

### Requirement: Demonstration with the floating bar's motion

On entry the step SHALL play, once, on the onboarding plate in place of the mark, a demonstration of hold to talk and double-tap to lock: the dictation key's cap presses, and a floating bar responds with its own listening, writing and ready motion, with a moving fill while it listens. A Replay control SHALL play it again. A practice key press SHALL stop the demonstration.

#### Scenario: Demonstration on entry
- **WHEN** the step is entered
- **THEN** the demonstration plays once through hold, release, writing, ready, double-tap, locked listening, tap, writing and ready, and then stops

#### Scenario: Replay
- **WHEN** the demonstration has ended and the user activates Replay
- **THEN** it plays again from the start

#### Scenario: Practice interrupts
- **WHEN** the demonstration is playing and the user presses the dictation key
- **THEN** the demonstration stops and the bar follows the practice

### Requirement: Demonstration stage and Reduce Motion

With Reduce Motion the demonstration SHALL show its phases as stills joined by 120 ms opacity changes. The plate's step index and ledger SHALL be unchanged by the demonstration.

#### Scenario: Reduce Motion
- **WHEN** Reduce Motion is on and the demonstration plays
- **THEN** each phase change is a 120 ms opacity change between stills

#### Scenario: Plate unchanged
- **WHEN** the demonstration plays
- **THEN** the plate's step index and ledger rows are the same as on the other steps

### Requirement: Rehearsal ink

The demonstration and practice bar SHALL draw the listening fill in graphite, and the writing hourglass with its body in the border token and its streak in the on-graphite token, never in gold, because Halo is not listening. The writing body and streak SHALL contrast at 3:1 or better in light and dark, with and without Increase Contrast. The live floating bar SHALL keep its gold.

#### Scenario: No gold
- **WHEN** the demonstration or a practice session shows the bar listening or writing
- **THEN** the fill, body and streak use the graphite, border and on-graphite tokens and no gold token

#### Scenario: Readable writing streak
- **WHEN** the rehearsal writing colors are checked in light and dark, with and without Increase Contrast
- **THEN** the streak against the body is at least 3:1

### Requirement: Practice list

The step SHALL list, as key caps with the user's actual keys, hold to talk (or tap to start and stop with tap behavior), lock hands-free (not shown with tap behavior), pause or resume, cancel, paste last and copy last.

#### Scenario: Practice rows
- **WHEN** the step shows with the defaults
- **THEN** it lists hold fn, fn ×2, control shift space, esc, control command V and control command C

### Requirement: Practice through the dictation machine

Practice presses SHALL go through Halo's dictation key mapper and state machine with the stored key, behavior, Fn + Space choice and VoiceOver state, including the 300 ms minimum hold and the 500 ms double-tap window. While a practice session listens, the bar SHALL show a moving scripted level without the microphone.

#### Scenario: A hold moves the bar
- **WHEN** the user presses Fn in practice
- **THEN** within 100 ms the bar's level is above its floor and the hourglass fill shows

### Requirement: Practiced rows

A row SHALL be marked practiced when its action happens: a finished hold of at least the minimum hold, a hands-free lock, a pause or resume of a locked practice session, a cancel of a practice session, or a press of the paste last or copy last chord. A pause or cancel press with no session to act on SHALL light its caps and emphasize the row's condition caption for one second without marking it.

#### Scenario: A short tap does not count as a hold
- **WHEN** the user taps Fn for 120 ms
- **THEN** the bar hides, and the Hold to talk row is not practiced

#### Scenario: A hold counts
- **WHEN** the user holds Fn for 800 ms and releases
- **THEN** the bar shows writing and then ready, and the Hold to talk row is practiced

#### Scenario: Double-tap locks
- **WHEN** the user taps Fn and presses it again within 500 ms
- **THEN** the bar shows hands-free listening after the key is released, and the Lock row is practiced

#### Scenario: Pause while locked
- **WHEN** a practice session is locked and the user presses the pause chord
- **THEN** the bar shows paused and the Pause row is practiced; a second press shows listening again

#### Scenario: Pause with no session
- **WHEN** no practice session is locked and the user presses the pause chord
- **THEN** the pause caps light, the row's "While hands-free" caption is emphasized for one second, and the row is not practiced

#### Scenario: Esc cancels
- **WHEN** a practice session is listening and the user presses Esc
- **THEN** the bar hides at once and the Cancel row is practiced

#### Scenario: Tap behavior
- **WHEN** the stored behavior is tap
- **THEN** the first row reads "Tap to start and stop", the Lock row is not shown, and a tap followed by a second tap finishes a practice session and marks the first row

### Requirement: Practice has no side effects

Practice SHALL NOT start the microphone, open a speech session, write a dictation, paste, or change the clipboard.

#### Scenario: Copy last does not touch the clipboard
- **WHEN** the user presses Control-Command-C on the step
- **THEN** the Copy last row is practiced and the pasteboard change count is unchanged

#### Scenario: No capture
- **WHEN** the user practices a hold and a hands-free lock
- **THEN** no capture client starts and no speech session opens

### Requirement: Globe key conflict

While the key is Fn and the Globe key is set to anything but Do Nothing, the step SHALL show the conflict with the System Settings paths "Keyboard › Press 🌐 key to › Do Nothing" and the Dictation shortcut path, an Open Keyboard Settings control, and, when VoiceOver is off, a Use Control and Option control that switches the key in one click. The check SHALL run on entry and again when Halo becomes active.

#### Scenario: Globe key opens Emoji
- **WHEN** the key is Fn and the Globe key is set to Emoji & Symbols
- **THEN** the step shows "Your Globe key opens Emoji & Symbols." with the two System Settings paths and Open Keyboard Settings, with Use Control and Option available while VoiceOver is off

#### Scenario: One click around the Globe key
- **WHEN** the user activates Use Control and Option
- **THEN** the stored key is `controlOption`, the Control and Option card is selected, and the Globe conflict no longer shows

#### Scenario: Globe fixed in System Settings
- **WHEN** the user sets the Globe key to Do Nothing and returns to Halo
- **THEN** the Globe conflict no longer shows

### Requirement: VoiceOver conflict

While the key is Control and Option and VoiceOver is running, the step SHALL say that VoiceOver uses those keys and keep the other cards available.

#### Scenario: VoiceOver and Control and Option
- **WHEN** the key is Control and Option and VoiceOver is running
- **THEN** the step says VoiceOver uses Control and Option so they won't start dictation while it runs, and the other cards stay available

### Requirement: Chord conflicts

The step SHALL mark a stored chord that macOS uses, or whose global registration another app refuses, with the attention glyph, a sentence and a Change control on its row. A macOS conflict SHALL name the path System Settings › Keyboard › Keyboard Shortcuts…. Another app's hold SHALL be decided by a registration probe made while Halo's own registrations of that chord are off, so a check on entry, on activation or after a recording SHALL NOT report Halo's own shortcuts as taken.

#### Scenario: Chord taken by macOS
- **WHEN** the stored Paste Last chord is one macOS uses
- **THEN** the Paste last row shows the attention glyph, "macOS uses this shortcut.", the Keyboard Shortcuts path and Change

#### Scenario: Chord held by another app
- **WHEN** another app holds the stored Copy Last chord exclusively
- **THEN** the Copy last row shows "Another app uses this shortcut." and Change

#### Scenario: Re-check while suspended
- **WHEN** the step shows with the shortcuts suspended and Halo becomes active again
- **THEN** no row reports "Another app uses this shortcut." unless another app holds that chord

### Requirement: Recording a different chord in the step

The Pause, Paste last and Copy last rows SHALL each offer Change, which shows Halo's shortcut recorder for that action in place of the key caps, with the same duplicate and in-app refusals as Settings. A recorded chord SHALL be used at once by the row, the practice, the conflict check, the Complete summary and the Keyboard Shortcuts window, and the row's practiced mark SHALL clear.

#### Scenario: Record a new pause chord
- **WHEN** the user activates Change on Pause and records Control-Option-P
- **THEN** the Pause row shows control, option, P, the practiced mark is cleared, and pressing Control-Option-P in a locked practice session pauses it

### Requirement: Practice while the recorder edits

While a recorder edits, practice SHALL pass key events to it untouched. When editing ends, by a saved chord, Esc or a click away, the row SHALL show key caps again and practice SHALL resume.

#### Scenario: Duplicate refused
- **WHEN** the user records Control-Command-V for Pause
- **THEN** the recorder receives the chord and refuses it with "Halo already uses this shortcut for Paste last transcript."

#### Scenario: Recording does not practice
- **WHEN** the recorder is editing and the user presses Esc
- **THEN** no practice session or row changes, the row shows key caps again, and the next Fn press practices

### Requirement: Key cap labels

Key caps SHALL use Martian Mono for their labels and show the words printed on Mac keys (fn, control, option, command, shift, esc, space, letters in capitals), with "right option" and "right command" for the side-specific keys, and a double-tap SHALL be one cap followed by "×2". A cap's letter SHALL follow the current keyboard layout, as the menu bar menu shows it.

#### Scenario: Right Option double-tap
- **WHEN** the key is Right Option
- **THEN** the lock row shows one cap "right option" followed by "×2", and VoiceOver reads "Right Option, twice"

### Requirement: Key cap states

A cap that is down SHALL fill with graphite. No cap, row or mark on the step SHALL be gold. VoiceOver SHALL read a cap group as its key names.

#### Scenario: Pause caps
- **WHEN** the pause chord is Control-Shift-Space
- **THEN** its row shows three caps labelled control, shift and space, and VoiceOver reads "Control, Shift, Space"

#### Scenario: A pressed cap
- **WHEN** the user holds the pause chord
- **THEN** its caps fill with graphite and no gold token is used

### Requirement: Complete summary of the chosen keys

The Complete step SHALL show a compact "Your shortcuts" block in place of the listener row: the hold or tap caps and the lock caps of the key Halo tells the user to press, the hold cell carrying the listener's Ready or Off status, and a "Keyboard Shortcuts" button that opens the Keyboard Shortcuts window. Complete SHALL fit the onboarding window without scrolling. The plate's model ledger SHALL be unchanged by this requirement.

#### Scenario: Right Option chosen
- **WHEN** the user chose Right Option and finishes onboarding
- **THEN** the Complete block shows "right option" for hold to talk with Ready, and "right option ×2" for lock

#### Scenario: Control and Option chosen
- **WHEN** the key is Control and Option
- **THEN** the Complete block shows control and option caps for hold to talk

#### Scenario: Keyboard Shortcuts from Complete
- **WHEN** the user activates Keyboard Shortcuts on Complete
- **THEN** the Keyboard Shortcuts window shows

### Requirement: One key named everywhere

Try it, the Shortcuts step's practice list, Any app, Complete, the menu bar menu, the Keyboard Shortcuts window, Diagnostics and the hotkey step SHALL name the same key when giving dictation instructions: Control and Option when the stored key is Fn, the fallback chord is on and the Globe key does something; otherwise the stored key. When the selected card differs from that key, the Globe conflict SHALL be showing.

#### Scenario: Globe opens Emoji and the user moves on
- **WHEN** the stored key is Fn, the fallback chord is on, the Globe key opens Emoji & Symbols, VoiceOver is off, and the user presses Continue on the Shortcuts step without acting on the conflict
- **THEN** Any app, Complete, the menu subtitle and the Keyboard Shortcuts window all name Control and Option

### Requirement: Recovery when VoiceOver reserves the shortcut

When VoiceOver reserves the instructed chord, Any app SHALL explain the conflict and keep Skip available when ready. A missed key event alone SHALL NOT trigger Input Monitoring recovery. Actual permission and readiness requirements still apply. When the listener is ready, Complete SHALL show the conflict instead of Ready. Complete SHALL explain how to choose another key in Halo Settings. These steps SHALL preserve the stored key.

#### Scenario: Home with a shortcut reserved by VoiceOver
- **WHEN** Control and Option is selected and VoiceOver starts
- **THEN** both empty and populated Home explain the conflict and identify Dictation Settings. Turning VoiceOver off restores the ordinary shortcut instructions.

#### Scenario: VoiceOver reserves the shortcut while using Halo
- **WHEN** Control and Option is selected and VoiceOver starts
- **THEN** the menu and Island explain the reservation and keep Start Dictation and Dictate available. The Keyboard Shortcuts sheet shows the chosen caps with unavailable Hold, Tap or Lock guidance as applicable. Turning VoiceOver off restores the ordinary instructions without changing Settings.

#### Scenario: Fn stays selected while VoiceOver owns the fallback
- **WHEN** Fn is selected, the Globe key has a macOS action, and VoiceOver prevents the optional Control and Option fallback
- **THEN** Home and Diagnostics name Fn, Diagnostics shows the Globe key's macOS action, and Halo preserves the selected key and fallback setting.

#### Scenario: The user keeps a shortcut reserved by VoiceOver
- **WHEN** VoiceOver is running and the user keeps Control and Option on the Shortcuts step
- **THEN** Any app explains the conflict and can be skipped, Complete explains how to choose another key, and neither rewrites the preference
