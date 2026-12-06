# Spec Delta: dictation-hotkeys

## Purpose

Defines how Halo hears its dictation keys in every app: the listen-only key listener, the default bindings, keys registered only during a session, the mode state machine and the guarantee that no key can stay stuck or be swallowed outside a dictation.

## ADDED Requirements

### Requirement: Listen-only key listener
Halo SHALL observe its dictation key only with `CGEventTap`s created with `.listenOnly` at the session level on a dedicated thread, and SHALL NOT create a `.defaultTap` anywhere. The listener SHALL ignore events that carry Halo's own marker in `eventSourceUserData`, re-enable itself when macOS disables it for a timeout or user input, recreate itself after wake and after the user session becomes active, and run no timer while no dictation runs.

#### Scenario: Disabled by timeout
- **WHEN** the tap receives `kCGEventTapDisabledByTimeout`
- **THEN** it is enabled again at once and the log has `hotkey tap=reenabled reason=timeout`

#### Scenario: Wake
- **WHEN** the Mac wakes from sleep
- **THEN** the tap is recreated and the log has `hotkey tap=recreated reason=wake`

#### Scenario: Halo's own paste
- **WHEN** Halo posts Command and V with its marker during an insertion
- **THEN** the listener yields no key event for them

#### Scenario: Listening unavailable
- **WHEN** tap creation returns nil
- **THEN** the log has `hotkey tap=unavailable`, dictation from the keyboard does not start, and Diagnostics and Settings report that Halo couldn't start its key listener

### Requirement: Idle listener sees modifier changes only
While no dictation key is held and no session runs, Halo SHALL have exactly one event tap, receiving modifier changes (`flagsChanged`) only. A second listen-only tap for key down and key up SHALL exist only while the dictation key or the Control and Option chord is physically held, unless the key tap's measured creation time is too slow (design.md D3, K21).

#### Scenario: Tap options
- **WHEN** the listener starts on a Mac where listening is allowed
- **THEN** exactly one event tap exists for Halo, its options are listen-only, its events of interest are modifier changes only, and the log has `hotkey tap=created`

#### Scenario: Idle never sees letters
- **WHEN** Halo is idle and the user types a sentence in another app
- **THEN** no key down or key up event reaches Halo

### Requirement: Dictation key
The dictation key SHALL be Fn by default, selectable as Right Option or Right Command. Key codes and characters SHALL NOT appear in any log line.

#### Scenario: Fn starts a dictation
- **WHEN** Fn goes down in another app with listening ready
- **THEN** a push-to-talk session starts

#### Scenario: Right Option selected
- **WHEN** the dictation key setting is Right Option and the left Option key goes down
- **THEN** no session starts

### Requirement: Control and Option fallback chord
Control and Option held together SHALL also act as the dictation key when the fallback setting is on, except while VoiceOver runs. With no stored choice, the fallback SHALL be on only when the Globe key is set to an action other than Do Nothing. Any non-modifier key pressed while the chord is held SHALL discard that session, at any point of the hold.

#### Scenario: Window manager chord
- **WHEN** the fallback is on and the user holds Control and Option for 1 s, then presses the Left Arrow
- **THEN** the session is discarded, nothing is inserted and `settled` carries `discarded`

#### Scenario: Fallback default
- **WHEN** no fallback choice is stored and the Globe key is set to Do Nothing
- **THEN** holding Control and Option starts no session

#### Scenario: Chord with VoiceOver
- **WHEN** VoiceOver is running and Control and Option go down together
- **THEN** no session starts

### Requirement: Push-to-talk
Pressing the dictation key SHALL start capture, prewarm and the speech session at key-down. Releasing it 300 ms or more after key-down SHALL end the session and insert the text. Releasing it earlier SHALL discard the session with nothing inserted. Any other key except Space pressed within the first 300 ms SHALL discard the session.

#### Scenario: Normal hold
- **WHEN** the user holds Fn for 2 s, speaks and releases
- **THEN** the state passes listening (push-to-talk), finalizing and inserted, and one `settled` signal follows the `keyDown` signal

#### Scenario: Short tap
- **WHEN** Fn is released 200 ms after it went down
- **THEN** the session is cancelled, nothing is inserted, the state returns to idle and `settled` carries `discarded`

#### Scenario: Fn and an arrow key
- **WHEN** the user presses Fn and, 100 ms later, the Up Arrow
- **THEN** the session is discarded and nothing is inserted

### Requirement: Hands-free lock
A second press of the dictation key within 500 ms of a discarded tap's release SHALL start a hands-free session that keeps listening after the key is released.

#### Scenario: Double-tap
- **WHEN** the user taps Fn for 150 ms, releases, and presses Fn again 300 ms later
- **THEN** the state is listening (hands-free) and stays so after Fn is released

### Requirement: Fn and Space lock
When the dictation key is Fn, Fn is held in a push-to-talk session and Fn+Space is on, pressing Space SHALL convert the session to hands-free and the rest of that press SHALL be ignored. The Space SHALL be taken from a Carbon hotkey registered on Space with the Carbon Fn modifier (`kEventKeyModifierFnMask`) only while Fn is down, never from the event tap. For Right Option, Right Command and the Control and Option chord, the key plus Space SHALL NOT lock and the setting SHALL NOT be offered.

#### Scenario: Fn and Space
- **WHEN** the user holds Fn for 1 s, presses Space, then releases both
- **THEN** the session continues as hands-free, the Space does not reach the frontmost app, and releasing Fn does not end the session

#### Scenario: Right Command and Space
- **WHEN** the dictation key is Right Command and the user holds it and presses Space
- **THEN** Halo registers no Space hotkey and Spotlight's Command-Space works as usual

### Requirement: Ending a locked session
A press of the dictation key, the Toggle Dictation chord or Stop Dictation in the menu SHALL end a hands-free or toggle session and insert, and the rest of that press SHALL be ignored.

#### Scenario: Ending a locked session
- **WHEN** a hands-free session is listening and the user presses and releases Fn
- **THEN** the session finalizes and inserts once, and the release does not start a new session

### Requirement: Toggle
The user SHALL be able to record a Toggle Dictation chord (no default) and to set the dictation key's behavior to "Tap to start, tap again to stop". A toggle session SHALL listen until it is stopped.

#### Scenario: Tap behavior
- **WHEN** the key behavior is tap and the user taps Fn for 150 ms
- **THEN** a toggle session starts and keeps listening after the release

#### Scenario: Recorded chord
- **WHEN** the user has recorded Control-Option-D for Toggle Dictation and presses it twice, 5 s apart
- **THEN** a toggle session starts at the first press and finalizes and inserts at the second

### Requirement: Cancel with Esc
While a session is listening, paused or finalizing, Esc SHALL cancel it: capture stops, nothing is inserted, the state returns to idle at once and `settled` carries `cancelled`. Esc SHALL be registered only while such a session exists.

#### Scenario: Esc during a session
- **WHEN** the user presses Esc 3 s into a hands-free session
- **THEN** nothing is inserted and the frontmost app does not receive the Esc

#### Scenario: Esc at rest
- **WHEN** no session exists and the user presses Esc in another app
- **THEN** Halo does nothing and the app receives the Esc

### Requirement: Esc keeps the words
When a session cancelled with Esc had listened for 300 ms or more, or was finalizing, Halo SHALL finish its transcript in the background and keep it as the last transcript, marked cancelled and never inserted automatically. A session cancelled earlier SHALL be dropped.

#### Scenario: Recover after Esc
- **WHEN** the user presses Esc 3 s into a hands-free session and then presses Control-Command-V
- **THEN** the words spoken before the Esc are inserted at the caret

#### Scenario: Esc right away
- **WHEN** the user presses Esc 100 ms after the session started
- **THEN** no transcript is kept

### Requirement: Pause and resume chord
The pause chord (Control-Shift-Space by default, chosen by design.md spike S1 because Option-Space could not be consumed) SHALL pause a listening hands-free or toggle session and resume a paused one, and SHALL be registered only while such a session is listening or paused. In a push-to-talk session the chord SHALL do nothing.

#### Scenario: Pause and resume
- **WHEN** a hands-free session is listening and the user presses the pause chord, waits 10 s and presses it again
- **THEN** the state is paused, then listening with the same session id

#### Scenario: Chord at rest
- **WHEN** no session exists and the user presses Control-Shift-Space in a text field
- **THEN** the app receives it unchanged

### Requirement: Session-only keys are never left registered
The set of temporary keys (Space during a hold, Esc, the pause chord) SHALL be a function of the current dictation state only, recomputed after every transition. Space SHALL be registered only while the dictation key is Fn, Fn is physically down and Fn+Space is on. In the idle state the set SHALL be empty. Registering and unregistering SHALL be synchronous, so no temporary key stays registered after the transition that removed it.

#### Scenario: Idle
- **WHEN** the state is idle, inserted or failed
- **THEN** no temporary key is registered

#### Scenario: Space after release
- **WHEN** the user holds Fn for 1 s and releases it without pressing Space
- **THEN** a Space typed 5 ms later reaches the frontmost app

### Requirement: Stuck keys cannot hold a session
After every key event, and every 250 ms while a push-to-talk session is listening, Halo SHALL compare the keys it believes are held with `CGEventSource.flagsState(.combinedSessionState)` and SHALL treat a held key that the system reports released as released. A tap disabled event SHALL trigger the same reconcile.

#### Scenario: Lost key-up
- **WHEN** a push-to-talk session is listening and the Fn key-up event never arrives, while the system reports Fn released
- **THEN** within 250 ms the session finalizes as if Fn had been released

#### Scenario: Randomized sequences
- **WHEN** the regression test drives the key mapper, machine and session keys with 10,000 random key events from a fixed seed, including dropped key-ups
- **THEN** after the last event and one reconcile, no temporary key is registered and the state is not listening with the key believed held

### Requirement: Back-to-back dictations
A key-down while an earlier session is finalizing SHALL start a new session at once. Results SHALL be inserted in session order, one at a time.

#### Scenario: Second hold during finalizing
- **WHEN** the user releases Fn and presses it again 50 ms later, speaks and releases
- **THEN** the first transcript is inserted before the second, and each session gets one `keyDown` and one `settled`

### Requirement: Paste and copy last shortcuts
Paste Last Transcript (default Control-Command-V) and Copy Last Transcript (default Control-Command-C) SHALL be recorded shortcuts registered at all times and SHALL be changeable in Settings. A shortcut already used by another Halo action SHALL be refused by the recorder.

#### Scenario: Defaults
- **WHEN** Halo starts with no recorded shortcuts stored
- **THEN** Control-Command-V triggers Paste Last Transcript and Control-Command-C triggers Copy Last Transcript

#### Scenario: Duplicate
- **WHEN** the user records Control-Command-V for Toggle Dictation
- **THEN** the recorder refuses it with "Halo already uses this shortcut for Paste last transcript."

### Requirement: Suspension during onboarding's Try it
While the onboarding Try it step is visible, global dictation SHALL be suspended: key events SHALL start no session and no temporary key SHALL be registered.

#### Scenario: Fn on Try it
- **WHEN** the Try it step is visible and the user holds Fn
- **THEN** only Try it's in-window test runs and no global `keyDown` signal is sent
