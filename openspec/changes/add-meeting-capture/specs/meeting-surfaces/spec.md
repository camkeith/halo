# Spec Delta: meeting-surfaces

## Purpose

Defines what the owner sees and touches for meetings: the floating bar's meeting mode, notices and announcements, the meeting view and its hosts, the library seam and the develop main window, the global shortcut and menus, the Settings rows, the Privacy Policy text, the snapshot fixtures and the `make g0` meeting load (DESIGN.md floating bar states, Screen sharing, Transcript, Meeting detail and Empty states; synthesis 2.8, 2.9, 5.2, 5.4, 5.5, 6.3, 6.5, D21, row 16).

## ADDED Requirements

### Requirement: Bar meeting mode
While a meeting records, the floating bar SHALL show the Meeting recording state at 300 by 36 pt: the thick hourglass in the 28 pt well, a solid 8 pt gold dot, the label "Recording", an `h:mm:ss` timer in Martian Mono, Pause and Stop buttons, and a body that opens the meeting.

#### Scenario: Move the recording bar
- **WHEN** the owner drags the body during recording or pause
- **THEN** the bar SHALL move within the chosen display without opening the meeting or changing recording state
- **AND** the bar SHALL keep that position through timer updates and pause or resume for this meeting

#### Scenario: Timer format
- **WHEN** a meeting has recorded for 1 hour, 2 minutes and 3 seconds
- **THEN** the bar's timer reads `1:02:03`

### Requirement: Meeting bar level motion
The meeting bar's hourglass SHALL use the Listening fill from the bottom, driven by the louder of the two tracks' smoothed levels, with no pulse or breathing, and the still glyph under Reduce Motion.

#### Scenario: Fill follows the louder track
- **WHEN** the Me level is 0.2 and the Others level is 0.6
- **THEN** the glyph's fill is the fill for 0.6

#### Scenario: Reduce Motion
- **WHEN** Reduce Motion is on during a meeting
- **THEN** the hourglass is the still glyph

### Requirement: Dictation inside a meeting on the bar
A dictation during a meeting SHALL show the dictation's own states on the bar, and the bar SHALL return to meeting mode when the dictation settles.

#### Scenario: Dictation in a meeting
- **WHEN** the owner dictates during a meeting
- **THEN** the bar shows the dictation's states and returns to Meeting recording when the dictation settles

### Requirement: Paused meeting and accessibility on the bar
A paused meeting SHALL freeze the glyph in ink-3 per the Paused rule, show the dot in ink-3 with the pause badge, the label "Paused", the frozen timer and Resume. VoiceOver labels SHALL be "Recording meeting", "Meeting paused", "Pause recording", "Resume recording" and "Stop recording".

#### Scenario: Paused
- **WHEN** the owner pauses a meeting
- **THEN** the dot is ink-3, the label reads "Paused" and VoiceOver reads "Meeting paused"

### Requirement: Meeting announcements
Every meeting state change and meeting notice SHALL post one accessibility announcement: the meeting announcer posts state changes and the call offer, and the notice center announces each meeting toast once when it shows. Stops, "Halo can't hear the call." and "Microphone unavailable." are high priority; "Recording started", "Recording paused", the offer, the lost call audio and the disk notices are medium. Live captions SHALL NOT be announced one by one.

#### Scenario: Auto-stop announced
- **WHEN** a meeting auto-stops because the call ended
- **THEN** the notice center announces "Recording stopped: the call ended." once with high priority when its toast shows, and the meeting announcer posts nothing for it

### Requirement: Meeting bar visibility
A meeting that starts while the bar is hidden for 1 hour or until next launch SHALL bring the bar back, but not while hidden for presenting. The notch island SHALL NOT show meeting states.

#### Scenario: Hidden bar
- **WHEN** the bar is hidden for 1 hour and a meeting starts
- **THEN** the bar appears in meeting mode

#### Scenario: Presenting
- **WHEN** the bar is hidden while presenting and a meeting starts
- **THEN** the bar stays hidden, the status item shows its capture dot and its menu header reads "Recording" with the timer

### Requirement: Meeting notices
The bar SHALL show only the call offer `meetingOffer`, at 360 by 56 pt with no notice text truncated. Every other meeting notice SHALL be a P1 toast through `NoticeCenter.postToast`, never also on the bar, with the texts of design.md D5, D12 and D15, predefined copy and counts only, and one toast key per kind.

#### Scenario: Recovered after a crash
- **WHEN** the app opens a store that recovered one meeting
- **THEN** a toast shows "Recovered 1 meeting." with Open, which opens that meeting

#### Scenario: Toast copy
- **WHEN** the call audio is silent, Halo recovers meetings, or the first call is recorded
- **THEN** the toasts read "Halo can't hear the call." with Open Settings, "Recovered <n> meetings." with Open, and "Presenting? Choose Hide While Presenting in Halo's menu." (or "Presenting? <chord> hides Halo while you share.")

#### Scenario: One surface each
- **WHEN** the coordinator shows each meeting notice in turn
- **THEN** the call offer reaches only the bar and every other notice only a toast, and no toast moves the key window's first responder

#### Scenario: The reminder and the hint queue
- **WHEN** the first call is recorded with the consent reminder on
- **THEN** the reminder's toast keeps its full 6 s and the presenting hint's toast shows after it closes

### Requirement: Meeting hosts
The meeting's host SHALL be the main window's detail column: the meeting page is pushed as `.item(.meeting, id)` in the Meetings section, and Open note, Open Meeting, every notice's Open and a Meetings row SHALL show the meeting there. The library's lists SHALL refresh when a meeting starts, stops, is renamed, trashed or restored.

#### Scenario: Open the same meeting twice
- **WHEN** Open note is clicked twice for the same meeting
- **THEN** the main window shows Meetings with that meeting's page pushed once

#### Scenario: Rename refreshes the list
- **WHEN** a meeting is renamed on its page
- **THEN** the Meetings list row shows the new title

### Requirement: Meeting header and controls
`MeetingView`'s header SHALL show the editable title in Archivo 28, the date, time and duration in Martian Mono 11, the source app, a language menu, and an In person switch, with Pause, Resume and Stop while the meeting is open and Resume for 2 minutes after a stop. Its toolbar menu SHALL offer Rename Call Audio… (hint "Best for one-to-one calls"), Redo Final Transcript (enabled while the meeting's audio is kept) and Delete Meeting….

#### Scenario: Rename Others
- **WHEN** the owner renames the call audio label to "Dana"
- **THEN** every Others turn label reads "Dana", the change is journaled, and Edit › Undo restores "Others"

#### Scenario: Delete
- **WHEN** the owner chooses Delete Meeting… and confirms "Delete this meeting? It stays in Trash for 30 days with its audio and transcript, and Restore puts it back."
- **THEN** the meeting moves to Trash with its audio still encrypted and playable, and the meeting's host closes it

#### Scenario: Language change after a stop
- **WHEN** the owner picks German in the language menu of a stopped English meeting
- **THEN** `meeting.language` is German and the view offers "Redo Final Transcript in German"

### Requirement: Others label hint
The Others turn label SHALL carry the help tag and VoiceOver hint "Everyone you heard through your Mac." It SHALL NOT claim that Halo keeps audio to tell voices apart, because no diarization is built.

#### Scenario: Hint present
- **WHEN** a meeting with Others rows is shown
- **THEN** the Others label's help and accessibility hint read that sentence

### Requirement: Transcript rows and live captions
The transcript SHALL follow DESIGN.md Transcript: a 64 pt timestamp gutter in Martian Mono 11 ink-3, a 96 pt speaker gutter in SF Pro 11 semibold ink-2 shown only when the speaker changes, and text in SF Pro 14/20 with Me text in ink and Others text in ink-2; below 560 pt of width the gutters collapse to an inline "Speaker 12:04" line per turn.

#### Scenario: Tone by speaker
- **WHEN** a Me row and an Others row are laid out
- **THEN** the Me text uses ink, the Others text uses ink-2, and both gutter labels use ink-2

### Requirement: Live captions in the transcript
While recording, live rows SHALL follow a gold-ink "now" rule, "Nothing said yet." with the live dot SHALL show when there is no row, Jump to live SHALL show when scrolled away from the end, and gap rows SHALL read "Paused", "You dictated here" or "Halo couldn't hear the call here". After the pass the view SHALL show "Writing the final transcript" with the writing glyph, then one hallmark ("on this Mac · <engine> · <seconds> s · <time>").

#### Scenario: Live captions while recording
- **WHEN** live segments arrive for both tracks
- **THEN** they appear in time order within one second, the speaker label shows only at a change of speaker, and the view stays at the end unless the owner scrolled away

#### Scenario: Empty recording
- **WHEN** a meeting has recorded for 3 s with no segment
- **THEN** the transcript shows "Nothing said yet." with the live dot

### Requirement: Transcript accessibility
Each transcript row SHALL be one accessibility element ("<speaker>, <time>, <text>"), and a "Read latest caption" rotor action SHALL read the newest confirmed row.

#### Scenario: Row element
- **WHEN** an Others row at 12:04 is shown
- **THEN** its accessibility label is "Others, 12:04, <text>"

#### Scenario: Long meeting
- **WHEN** a fixture meeting with 3,000 segments is opened
- **THEN** its first rows show within `timingBudget(.milliseconds(500))` and rows are instantiated only for the visible range plus the lazy stack's margin

### Requirement: Meeting notes and error states
The view SHALL show, when they apply: "Only your side was recorded. Turn on Meeting audio." with Turn On; the two language notes of design.md D9; "Echo wasn't removed: the echo remover isn't downloaded." with Download (20 MB, "Downloads from huggingface.co") and then Redo Final Transcript; and, when the final pass failed, "Transcription stopped at <time>. Audio is safe." with Retry.

#### Scenario: Final pass failed
- **WHEN** the fake service fails the repass of a meeting at 18:42 of meeting time
- **THEN** the meeting is `failed`, its live segments remain, and the view shows "Transcription stopped at 18:42. Audio is safe." with Retry, which reruns the pass

### Requirement: Library seam
When `App/Library/LibraryOwnerViews.swift` exists, `LibraryOwnerViews.make()` SHALL return the meeting view for `.item(.meeting, id)`, `LibrarySectionRegistry.shipping` SHALL contain `.meetings`, the library's meeting search and list statements SHALL be this change's, and meetings in Trash SHALL appear in the Trash view with their kind. The Meetings section SHALL stay hidden in any build without this change.

#### Scenario: Open from the library
- **WHEN** the owner selects a meeting in the Meetings section
- **THEN** the detail column pushes that meeting's page

### Requirement: Meetings section empty state
With the seam on the branch, an empty Meetings section SHALL show DESIGN.md's empty state, "Your next call lands here. Halo notices when Zoom, Meet or Teams starts using the mic and asks before it records.", with Record Now (Option-Cmd-R) wired to `MeetingCoordinator.toggle()`.

#### Scenario: Record from the empty state
- **WHEN** the owner clicks Record Now in an empty Meetings section
- **THEN** the coordinator's `toggle()` is called

### Requirement: Record meeting shortcut
Option-Cmd-R (configurable, a `KeyboardShortcuts` name in `HaloPlatform`) SHALL start a meeting when none records and stop the recording one otherwise; Option-Cmd-P SHALL pause or resume only while the meeting's host is key.

#### Scenario: Shortcut collision
- **WHEN** the owner records Option-Cmd-R for the dictation toggle
- **THEN** the recorder refuses it as already used by Record meeting

### Requirement: Status menu
The status menu SHALL show a disabled header "Recording <h:mm:ss>" or "Paused <h:mm:ss>" in Martian Mono while a meeting is open, Record Meeting or Stop Recording Meeting with the shortcut, Pause Meeting or Resume Meeting, Open Meeting, and "Record <App> call" during an offer; the status item SHALL show its capture dot (never gold) while recording.

#### Scenario: Menu header
- **WHEN** a meeting has recorded for 12 minutes and 4 seconds
- **THEN** the status menu's first item reads "Recording 0:12:04" and is disabled

### Requirement: Record Meeting commands
The status item's Record Meeting item, the app menu's Record Meeting, the palette's Record Meeting and Option-Cmd-R (through `DictationController.onRecordMeeting`) SHALL start a meeting when none records and stop the recording one otherwise. The notch dial has no meeting tool.

#### Scenario: Dead control fixed
- **WHEN** the owner chooses Record Meeting in the status menu while no meeting records
- **THEN** a meeting starts (or the first-use window opens)

#### Scenario: Shortcut reaches the coordinator
- **WHEN** the owner presses Option-Cmd-R while dictation is idle and no meeting records
- **THEN** `DictationController.onRecordMeeting` runs and a meeting starts (or the first-use window opens)

### Requirement: Meetings Settings pane
Settings SHALL show a Meetings pane with Record meeting (shortcut recorder), Ask to record when a call starts (default on), Stop after 15 minutes without speech (default on), Remind me to tell people I'm recording (default on), a Meeting audio row (state with Turn On or Open System Settings), a Calendar row (state with Allow or Open System Settings), and Set Up Meetings….

#### Scenario: Defaults
- **WHEN** Settings opens on a fresh defaults suite
- **THEN** the three switches are on and the shortcut reads Option-Cmd-R

### Requirement: Meeting models in Settings
The Meetings pane SHALL show a ledger of the two meeting models (name and role, state, size, Download labelled "Downloads from huggingface.co", the hallmark once installed). While the voice detector is missing, the silence switch's footnote SHALL read "Needs the voice detector (1 MB). Download".

#### Scenario: Models missing
- **WHEN** neither meeting model is installed
- **THEN** both ledger rows offer Download with "Downloads from huggingface.co" and the silence footnote reads "Needs the voice detector (1 MB). Download"

#### Scenario: Models installed
- **WHEN** both meeting models are installed
- **THEN** both rows show size and hallmark and the footnote is absent

### Requirement: Meeting models stay out of the first-run checklist
The meeting models SHALL NOT appear in the onboarding ledger, `DownloadChoice` or the Settings › Models checklist.

#### Scenario: Checklists unchanged
- **WHEN** the onboarding ledger, `DownloadChoice` and the Models pane state are built
- **THEN** none lists `silero-vad-coreml` or `localvqe-coreml`

### Requirement: Privacy and About rows for meetings
Privacy SHALL show Keep my meeting audio (default 30 days), Keep call audio (default 7 days) and Delete All Meeting Audio, which asks first and keeps transcripts. About SHALL list Silero VAD (MIT) and LocalVQE (Apache-2.0). Links that leave the Mac SHALL open the browser and say so.

#### Scenario: Two windows
- **WHEN** Privacy is shown
- **THEN** each window offers Until transcribed, 7 days, 30 days, 90 days and Forever, Keep call audio reads "Other people's voices from the call.", and Until transcribed shows "Deletes a meeting's audio once its final transcript is written, so it can't be replayed or transcribed again."

#### Scenario: Shorten retention
- **WHEN** the owner changes Keep my meeting audio from 30 days to 7 days
- **THEN** a confirmation names how many meetings lose their audio now ("Delete your audio of 3 meetings older than 7 days now? Transcripts stay."), and on confirm the sweep runs on the Me track only

#### Scenario: Shorten call audio
- **WHEN** the owner changes Keep call audio to Until transcribed
- **THEN** the confirmation says "Delete the call audio of 1 transcribed meeting now? Transcripts stay.", and on confirm only the Others recordings are shredded

### Requirement: Privacy Policy covers meetings
`docs/legal/privacy.md` SHALL describe meeting capture: both tracks on the Mac, encrypted; System Audio Recording and Calendar and their uses (design.md D13); the default audio windows with text kept; and deleting. `App/Resources/Legal/privacy.md` SHALL be a byte copy.

#### Scenario: What the policy says
- **WHEN** the policy is read
- **THEN** it says your side's audio is kept 30 days and the call's 7 days by default, that a deleted meeting keeps its audio, encrypted and playable, in Trash and Restore puts it all back, that the audio windows still apply in Trash, that Delete Now and Empty Trash erase a trashed meeting's title, transcript, search entries and audio at once, and that Settings › Meetings only checks Calendar access

#### Scenario: Copies match
- **WHEN** `make lint` and `make smoke` run
- **THEN** guard 12 and smoke check 16 pass

### Requirement: Snapshots of the bar and the meeting view
`App/WindowSnapshot.swift` SHALL register fixed-content windows for the bar in Meeting recording at a mid level, Meeting paused and the call offer, a `notification-toast-meeting-*` toast for every other meeting notice, and for the meeting window while recording, empty, after the final pass, my-side-only, interrupted with the post pass running, final pass failed, restored after delete, a language note and the echo note. `make snapshots` SHALL write each in light and dark.

#### Scenario: Snapshot run
- **WHEN** `make snapshots` runs on this change
- **THEN** every new entry has a light and a dark PNG under `build/snapshots/`, no line reports `key=false`, and the run reports done

### Requirement: The meeting bar in its production panel
The live `FloatingBarPanel`, which is never key, SHALL draw the bar's material with AppKit behind the content and the stone tint as a plain fill, so the bar reads the same over any window. `App/WindowSnapshot.swift` SHALL register Meeting recording, Meeting paused and the offer in that panel over a plain window, in light and dark.

#### Scenario: The live bar stays legible over any window
- **WHEN** the meeting bar records in the production `FloatingBarPanel`, in light or dark, over a light or a dark window
- **THEN** its "Recording" label and its timer measure at least 4.5:1 against the bar

### Requirement: Snapshots of meeting dialogs and the library host
`App/WindowSnapshot.swift` SHALL register the Delete Meeting confirmation and the Rename Call Audio sheet and, when the seam is on the branch, the main window with a meeting selected (ground under the floating sidebar and toolbar), each in light and dark.

#### Scenario: Dialog snapshots
- **WHEN** `make snapshots` runs
- **THEN** the delete confirmation and rename sheet each have a light and a dark PNG

### Requirement: Snapshots of the first-use window and Settings
`App/WindowSnapshot.swift` SHALL register the first-use window in its consent, not requested, waiting (with the Don't Allow sentence), granted, skipped, Calendar and model-ledger states, Settings › Meetings with the models missing and installed, Settings › Privacy with the meeting rows, and the Shorten retention confirmation, each in light and dark.

#### Scenario: Step states
- **WHEN** `make snapshots` runs
- **THEN** seven first-use PNG pairs and four Settings PNG pairs exist

### Requirement: Meeting load for make g0
When the `make g0` harness (`App/G0/`, `G0Load`) is on the branch, a Debug-only `MeetingLoad` SHALL run a meeting through the real recorder with a fixture `MeetingMicSource` fed by g0's fixture feed as the Me track and fixture playback looping the 10 s fixture as the Others track, with live captions through the real speech service, and SHALL report each `meetingLive` window's decode duration as a step; `G0_LOAD=meeting` SHALL select it.

#### Scenario: Selecting the load
- **WHEN** a g0 plan names the load `meeting`
- **THEN** the runner starts `MeetingLoad` before the paired runs and stops it after, and the report includes its step durations
