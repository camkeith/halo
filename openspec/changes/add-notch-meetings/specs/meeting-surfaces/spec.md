# Spec Delta: meeting-surfaces

## MODIFIED Requirements

### Requirement: Meeting bar visibility
A meeting that starts while the bar is the surface and hidden for 1 hour or until next launch SHALL bring the bar back, but not while hidden for presenting. While the notch is the surface, the bar SHALL NOT show the meeting; the notch shows it (notch-meetings).

#### Scenario: Hidden bar
- **WHEN** the bar is the surface, hidden for 1 hour, and a meeting starts
- **THEN** the bar appears in meeting mode

#### Scenario: Presenting
- **WHEN** the bar is hidden while presenting and a meeting starts
- **THEN** the bar stays hidden, the status item shows its capture dot and its menu header reads "Recording" with the timer

#### Scenario: Notch is the surface
- **WHEN** the notch is the surface and a meeting starts
- **THEN** the notch shows the meeting and the bar stays out

### Requirement: Meeting announcements
Every meeting state change and meeting notice SHALL post one accessibility announcement: the meeting announcer posts state changes, and the notice center announces each meeting toast, the call offer included, once when it shows. Stops, "Halo can't hear the call." and "Microphone unavailable." are high priority; "Recording started", "Recording paused", the offer, the lost call audio and the disk notices are medium. Live captions SHALL NOT be announced one by one.

#### Scenario: Auto-stop announced
- **WHEN** a meeting auto-stops because the call ended
- **THEN** the notice center announces "Recording stopped: the call ended." once with high priority when its toast shows, and the meeting announcer posts nothing for it

#### Scenario: Offer announced
- **WHEN** Halo offers to record a Zoom call
- **THEN** the notice center announces "Zoom is using your mic. Record from the Halo menu or press Option-Command-R." once, and the meeting announcer posts nothing for it

### Requirement: Meeting notices
Every meeting notice, the call offer included, SHALL be a P1 toast through `NoticeCenter.postToast`, never a card on the bar or at the notch, with the texts of design.md D5, D12 and D15 of add-meeting-capture, predefined copy and counts only (the offer also names the call app), and one toast key per kind.

#### Scenario: Recovered after a crash
- **WHEN** the app opens a store that recovered one meeting
- **THEN** a toast shows "Recovered 1 meeting." with Open, which opens that meeting

#### Scenario: Toast copy
- **WHEN** the call audio is silent, Halo recovers meetings, or the first call is recorded
- **THEN** the toasts read "Halo can't hear the call." with Open Settings, "Recovered <n> meetings." with Open, and "Presenting? Choose Hide While Presenting in Halo's menu." (or "Presenting? <chord> hides Halo while you share.")

#### Scenario: One surface each
- **WHEN** the coordinator shows each meeting notice in turn
- **THEN** each reaches only a toast, the same whether the notch or the bar is the surface, and no toast moves the key window's first responder

#### Scenario: The reminder and the hint queue
- **WHEN** the first call is recorded with the consent reminder on
- **THEN** the reminder's toast keeps its full 6 s and the presenting hint's toast shows after it closes

### Requirement: Status menu
The status menu SHALL show a disabled header "Recording <h:mm:ss>" or "Paused <h:mm:ss>" in Martian Mono while a meeting is open, Record Meeting or Stop Recording Meeting with the shortcut, Pause Meeting or Resume Meeting, Open Meeting, Mark Moment while recording, Show Live Captions or Hide Live Captions while a meeting is open, and "Record <App> call" during an offer; the status item SHALL show its capture dot (never gold) while recording.

#### Scenario: Menu header
- **WHEN** a meeting has recorded for 12 minutes and 4 seconds
- **THEN** the status menu's first item reads "Recording 0:12:04" and is disabled

#### Scenario: Paused meeting
- **WHEN** a meeting is paused
- **THEN** the menu has Resume Meeting and no Mark Moment

### Requirement: Meetings Settings pane
Settings SHALL show a Meetings pane with Record meeting and Mark moment (shortcut recorders), Show live captions while recording (default off), Ask to record when a call starts (default on), Stop after 15 minutes without speech (default on), Remind me to tell people I'm recording (default on), a Meeting audio row (state with Turn On or Open System Settings), a Calendar row (state with Allow or Open System Settings), and Set Up Meetings….

#### Scenario: Defaults
- **WHEN** Settings opens on a fresh defaults suite
- **THEN** Ask to record, Stop after 15 minutes and Remind me are on, Show live captions is off, and the shortcuts read Option-Cmd-R and Option-Cmd-B

### Requirement: Snapshots of the bar and the meeting view
`App/WindowSnapshot.swift` SHALL register fixed-content windows for the bar in Meeting recording at a mid level and Meeting paused, a `notification-toast-meeting-*` toast for every meeting notice, the call offer included, and for the meeting window while recording, empty, after the final pass, my-side-only, interrupted with the post pass running, final pass failed, restored after delete, a language note and the echo note. `make snapshots` SHALL write each in light and dark.

#### Scenario: Snapshot run
- **WHEN** `make snapshots` runs on this change
- **THEN** every new entry has a light and a dark PNG under `build/snapshots/`, no line reports `key=false`, and the run reports done

### Requirement: The meeting bar in its production panel
The live `FloatingBarPanel`, which is never key, SHALL draw the bar's material with AppKit behind the content and the stone tint as a plain fill, so the bar reads the same over any window. `App/WindowSnapshot.swift` SHALL register Meeting recording and Meeting paused in that panel over a plain window, in light and dark.

#### Scenario: The live bar stays legible over any window
- **WHEN** the meeting bar records in the production `FloatingBarPanel`, in light or dark, over a light or a dark window
- **THEN** its "Recording" label and its timer measure at least 4.5:1 against the bar

### Requirement: Record Meeting commands
The status item's Record Meeting item, the app menu's Record Meeting, the palette's Record Meeting, the notch dial's Record Meeting and Option-Cmd-R (through `DictationController.onRecordMeeting`) SHALL start a meeting when none records and stop the recording one otherwise. Each SHALL act only in the state it showed when chosen: a control that showed Stop SHALL never start a meeting, one that showed Record SHALL never stop one, Pause Meeting SHALL never resume and Resume Meeting SHALL never pause, and a "Record <App> call" item SHALL record only that call while it is still offered. Option-Cmd-R SHALL decide at the key press from whether a meeting shows as recording or paused. While the status menu is open its meeting items SHALL keep the titles and actions they had when it opened, and each item, a copy in the notch's More included, SHALL act on what it showed. The floating bar's Pause and Resume and the library's Record and Stop Recording SHALL ignore the second click of a double-click and any press made in the 300 ms after the control changed. A click handled less than the double-click interval after it was made SHALL be timed when it was made, so such a click handled late behind a busy main thread is still ignored; a click handled later is timed when it is handled. A keyboard press SHALL be timed when it is handled. A press with no event of its own, such as VoiceOver's, SHALL be timed by the last click Halo handled when that click is less than the double-click interval old (for the bar, only a click in the bar's panel), and otherwise when it is handled. Outside those 300 ms, a VoiceOver or keyboard press SHALL act, even after an earlier double-click.

#### Scenario: Dead control fixed
- **WHEN** the owner chooses Record Meeting in the status menu while no meeting records
- **THEN** a meeting starts (or the first-use window opens)

#### Scenario: Shortcut reaches the coordinator
- **WHEN** the owner presses Option-Cmd-R while dictation is idle and no meeting records
- **THEN** `DictationController.onRecordMeeting` runs and a meeting starts (or the first-use window opens)

#### Scenario: A stale Stop starts nothing
- **WHEN** the status menu, the app menu, the palette or the library toolbar showed Stop Recording Meeting and the meeting stopped before the owner chose it
- **THEN** no meeting starts

#### Scenario: Double-click on the bar's Pause
- **WHEN** the owner double-clicks Pause on the floating bar during a meeting
- **THEN** the meeting pauses and stays paused

#### Scenario: Double-click on the library's Stop Recording
- **WHEN** the owner double-clicks Stop Recording in the Meetings toolbar
- **THEN** the meeting stops and no new meeting starts

#### Scenario: A click handled late is still held
- **WHEN** with the default double-click speed (an interval above 300 ms), the owner clicks Stop Recording in the Meetings toolbar 100 ms after it turned from Record, and Halo handles the click 400 ms after that change
- **THEN** the meeting keeps recording

#### Scenario: A stale Pause resumes nothing
- **WHEN** the status menu showed Pause Meeting and the meeting was paused before the owner chose it
- **THEN** the meeting stays paused

### Requirement: Meetings section empty state
With the seam on the branch, an empty Meetings section SHALL show DESIGN.md's empty state, "Your next call lands here. Halo notices when Zoom, Meet or Teams starts using the mic and asks before it records.", with Record Now (Option-Cmd-R) wired to the coordinator's start through `LibraryWindowModel.Host.recordMeeting`.

#### Scenario: Record from the empty state
- **WHEN** the owner clicks Record Now in an empty Meetings section
- **THEN** the host's `recordMeeting` runs with `stop` false and the coordinator starts a meeting (or opens the first-use window)
