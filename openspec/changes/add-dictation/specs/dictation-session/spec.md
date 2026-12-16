# Spec Delta: dictation-session

## Purpose

Defines one dictation from key-down to the result: prepared capture and the microphone choice, the speech session, pause, the caps, the focus-change rule, the last transcript with paste last and copy last, the stored language, the published state and signals, the status item, logging and privacy.

## ADDED Requirements

### Requirement: Prepared capture
While the Microphone permission is granted and no session runs, Halo SHALL keep its capture engine prepared but not started, so the system's microphone indicator is off. A key-down SHALL start the prepared engine. Halo SHALL log `dictation audio keyToAudioMs=<n>` per session, measured from the key event's timestamp to the first captured buffer, and SHALL emit the `keyToAudio` signpost. Pre-roll SHALL NOT exist.

#### Scenario: Idle indicator
- **WHEN** Halo is idle with the Microphone granted and the engine prepared
- **THEN** the process's CoreAudio object reports `kAudioProcessPropertyIsRunningInput` false

#### Scenario: Hotkey to audio
- **WHEN** `insbench capture --runs 20` measures start to first buffer on the M4 Max dev Mac
- **THEN** its p95 is at most 100 ms

#### Scenario: No grant
- **WHEN** the Microphone permission is not determined
- **THEN** Halo does not touch the input node and no permission alert appears

### Requirement: Microphone selection
The microphone setting SHALL be Automatic or one input device by its UID. With the lid open, Automatic SHALL use the system default input, except that a Bluetooth default input SHALL be replaced by the built-in input when one exists. Halo SHALL pin its capture to the chosen device without changing the system default input. A chosen device that is not connected SHALL fall back to Automatic until it returns.

#### Scenario: AirPods are the default input
- **WHEN** the setting is Automatic, the system default input is AirPods and a built-in microphone exists
- **THEN** Halo captures from the built-in microphone and the system default input is still AirPods

#### Scenario: Chosen device unplugged
- **WHEN** the setting names a USB microphone that is not connected
- **THEN** Halo captures from the Automatic choice and Settings shows "<Name> isn't connected. Halo uses Automatic until it's back."

#### Scenario: Device change between sessions
- **WHEN** the default input changes while Halo is idle
- **THEN** the engine is prepared again on the newly resolved device before the next key-down

### Requirement: Automatic avoids dead and virtual inputs
Automatic SHALL never choose a virtual or aggregate input device. With the lid closed, Automatic SHALL NOT choose the built-in input; it SHALL use a wired input when one exists, else a Bluetooth input.

#### Scenario: Lid closed with AirPods
- **WHEN** the setting is Automatic, the MacBook's lid is closed, AirPods are the default input and no wired input exists
- **THEN** Halo captures from the AirPods, not from the built-in microphone

#### Scenario: Virtual default input
- **WHEN** the setting is Automatic and BlackHole is the system default input
- **THEN** Halo does not capture from BlackHole

### Requirement: Session pipeline
At key-down Halo SHALL start capture first, then send prewarm and begin a speech session in the stored language, without either waiting for the other. Audio SHALL stream to the session in order while it listens. At stop Halo SHALL flush the last audio and finish the session. If an earlier session is still finishing, the new session SHALL begin after its reply while its audio is buffered.

#### Scenario: Language reaches the service
- **WHEN** the stored language is `de` and the user dictates
- **THEN** the session request names `de`

### Requirement: Session failures
An empty transcript SHALL end as `nothingHeard`, a missing engine as `noSpeechEngine` and a speech service error as `transcriptionFailed`, with nothing inserted.

#### Scenario: Silence
- **WHEN** the user holds Fn for 2 s without speaking
- **THEN** nothing is inserted and the state is failed with `nothingHeard`

### Requirement: Pause keeps one session
Pausing a hands-free or toggle session SHALL stop the audio unit and keep the speech session open. Resuming SHALL start capture again and append to the same session. The final text SHALL be inserted once at the end.

#### Scenario: Pause and resume join
- **WHEN** a hands-free session is paused for 20 s and resumed twice, then stopped
- **THEN** the speech service saw one `beginSession` and one `finishSession`, the state's session id never changed, and one insertion happened

#### Scenario: Indicator while paused
- **WHEN** a session is paused
- **THEN** the process reports `kAudioProcessPropertyIsRunningInput` false

### Requirement: Caps
A session SHALL stop and insert when it has listened for 60 minutes, not counting paused time. A pause longer than 30 minutes SHALL end the session without inserting and keep the text for Paste Last as `notInserted(pausedTooLong)`. Sleep during a session SHALL end it without inserting as `notInserted(interrupted)`. A microphone lost during a session SHALL end it and insert what was captured.

#### Scenario: Sixty minutes with a pause
- **WHEN** a hands-free session listens 40 minutes, pauses 10 minutes and resumes
- **THEN** it stops and inserts 20 minutes after the resume

#### Scenario: Long pause
- **WHEN** a session stays paused for 30 minutes
- **THEN** it finalizes, nothing is inserted and Paste Last Transcript inserts its text

#### Scenario: Microphone unplugged
- **WHEN** the USB microphone in use is unplugged 5 s into a hands-free session in which the user spoke
- **THEN** the session finalizes and inserts the captured words

### Requirement: Focus-change rule
Push-to-talk SHALL insert into the field focused at release. A hands-free or toggle session SHALL NOT paste when the frontmost app or the focused element at stop differs from the one at start; its text SHALL be kept for Paste Last and the outcome SHALL be `notInserted(focusChanged)` with the original app's name. Halo SHALL NOT activate another app to insert.

#### Scenario: Switched apps while hands-free
- **WHEN** a hands-free session starts in Notes and the user switches to Mail before stopping
- **THEN** nothing is pasted into Mail, the state is failed with `notInserted(focusChanged, Notes)`, and Paste Last Transcript inserts the text into Mail

### Requirement: What counts as a focus change
When no text element was focused at the start of a hands-free or toggle session, the session SHALL insert into the focus at stop. For web content and Chromium or Electron apps, the focused element SHALL count as unchanged while the app and its window are the same.

#### Scenario: Click the field after starting
- **WHEN** the user double-taps Fn with no text field focused, then clicks into a Notes note, speaks and taps Fn
- **THEN** the text is inserted into the note

#### Scenario: Slack re-renders
- **WHEN** a hands-free session runs in Slack's message field and Slack's AX tree replaces the field's element while the user stays in it
- **THEN** the text is inserted into the field

### Requirement: A secure field at key-down
Capture SHALL start at key-down without waiting for the focused element to be read. When that read reports an `AXSecureTextField`, the session SHALL stop capture, drop the captured audio, cancel the speech session and end as `notInserted(secureField)`.

#### Scenario: Password field
- **WHEN** the user holds Fn in a password field
- **THEN** nothing is recorded, inserted or copied, and the state is failed with `notInserted(secureField)`

### Requirement: Last transcript
Halo SHALL keep the most recent transcript in memory only, replaced by each new transcript (including one kept after Esc) and gone when Halo quits. Paste Last Transcript SHALL insert it into the current field through the insertion engine. Copy Last Transcript SHALL put it on the clipboard as a plain string. With no transcript, both SHALL do nothing and their menu items SHALL be disabled.

#### Scenario: Paste last
- **WHEN** a transcript exists and the user presses Control-Command-V in TextEdit
- **THEN** the transcript is inserted at the caret with the same routes and clipboard rules as a dictation

#### Scenario: Nothing yet
- **WHEN** Halo has just launched and the user opens the status item menu
- **THEN** Paste Last Transcript and Copy Last Transcript are disabled

#### Scenario: Not on disk
- **WHEN** a dictation finishes
- **THEN** no file under Halo's containers or defaults contains the transcript

### Requirement: Stored dictation language
The dictation language SHALL be stored in defaults as `dictation.language`, default `en`, and SHALL be used for every session. Halo SHALL NOT detect the language.

#### Scenario: Default
- **WHEN** no language is stored
- **THEN** sessions use `en`

### Requirement: Published dictation state
`DictationController` SHALL publish one observable `DictationState` on the main actor: `idle`, `listening(mode, sessionID)`, `paused(mode, sessionID)`, `finalizing(sessionID)`, `inserted(verification, appName)` or `failed(DictationFailure)`. `inserted` and `failed` SHALL return to `idle` after 1.5 s or at the next key-down and SHALL remain readable as `lastOutcome`.

#### Scenario: Copied instead
- **WHEN** typing into apps is off and a dictation finishes
- **THEN** the state is `failed(copiedInstead(typingOff, appName))` and then `idle` 1.5 s later

### Requirement: Dictation signals
`DictationController.signals()` SHALL return a new stream per subscriber that delivers, in order on the main actor, `keyDown(sessionID, uptimeNanoseconds)` when a session starts and exactly one `settled(sessionID, outcome, endToInsertMilliseconds, engine)` for that session whatever its end, including discarded taps, cancels and failures. A verified insertion SHALL be `settled` with `inserted(verified)`.

#### Scenario: Every key-down settles
- **WHEN** a test drives a short tap, a cancel, a failure, a copied result and a verified insertion
- **THEN** a subscriber receives five `keyDown` signals and five `settled` signals with matching session ids, in order

#### Scenario: Two subscribers
- **WHEN** two subscribers call `signals()` before a dictation
- **THEN** both receive the same signals

### Requirement: Status item reflects dictation
While a session is listening, the status item SHALL show the listening template image (the mark with its capture dot, never gold) and the accessibility label "Halo, listening"; while paused, "Halo, paused"; otherwise the plain mark and "Halo".

#### Scenario: Listening
- **WHEN** a session is listening
- **THEN** the status item image is `halo-menubar-listening-18` as a template image and its menu shows Stop Dictation

### Requirement: Status item menu
The status item menu SHALL offer Start Dictation or Stop Dictation, Pause Dictation or Resume Dictation for a locked session, the last failure's or kept cancel's notice for 2 minutes, Paste Last Transcript, Copy Last Transcript, a disabled engine line, Open Halo, Settings… and Quit Halo, keeping the existing attention item and Diagnostics… rule. Recorded chords SHALL be shown through `HaloPlatform`, without the app importing `KeyboardShortcuts`.

#### Scenario: Start from the menu
- **WHEN** the user chooses Start Dictation
- **THEN** a toggle session starts into the app that was frontmost

#### Scenario: Notice
- **WHEN** the last dictation was copied because typing is off
- **THEN** the menu shows the disabled line "Copied. Press ⌘V to paste." for 2 minutes

### Requirement: Status item engine line
The status item menu's engine line SHALL name the ready speech engine with "On this Mac", or read "Speech model not ready" while no engine is ready.

#### Scenario: Engine line
- **WHEN** Parakeet Ultra is ready and the user opens the menu
- **THEN** the menu shows the disabled line "Parakeet Ultra · On this Mac"

### Requirement: VoiceOver announcements
Halo SHALL announce "Listening", "Paused", "Text inserted into <App>" and "Couldn't type here. Copied instead." when the state changes to listening, paused, inserted or copied. `DictationController` SHALL be the single source of these announcements; views that render the dictation state SHALL NOT announce the same changes again.

#### Scenario: Inserted
- **WHEN** VoiceOver is on and a dictation inserts into Notes
- **THEN** VoiceOver announces "Text inserted into Notes"

### Requirement: Dictation logging and privacy
Each session SHALL log one `dictation done` line with public codes only (mode, outcome, reason, route, class, verify, restore, receipt, engine, audioMs, endToInsertMs, pauses) and SHALL emit the `endOfSpeechToInserted` signpost. No log line SHALL contain transcript text or its length, clipboard contents, key codes, characters, app names, bundle ids or device names. Dictation SHALL make no network request.

#### Scenario: Log line
- **WHEN** a push-to-talk dictation pastes into Safari and verifies
- **THEN** the log has `dictation done mode=pushToTalk outcome=inserted reason=none route=paste class=web verify=verified` followed by the restore, receipt, engine and timing fields, and no other text

#### Scenario: Wi-Fi off
- **WHEN** Wi-Fi is off and the models are installed
- **THEN** dictation works and inserts
