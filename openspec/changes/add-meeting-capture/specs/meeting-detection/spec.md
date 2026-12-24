# Spec Delta: meeting-detection

## Purpose

Defines call detection (built here for 16b to reuse), the record offer, auto-stop and Resume, the Calendar link and its privacy, and the first-use consent and Meeting audio window (synthesis 2.3 item 1, 5.1 item 9, 8 item 7, R14, row 16; 03-meeting-notes 4.2 and 4.13; DESIGN.md Onboarding "Meeting audio" and Screen sharing).

## ADDED Requirements

### Requirement: Call detection from Core Audio process objects
`CallDetector` SHALL observe `kAudioHardwarePropertyProcessObjectList` and each process object's `kAudioProcessPropertyIsRunningInput` and `kAudioProcessPropertyIsRunningOutput` with property listeners (no polling), exclude Halo's own process, and publish `CallActivity`: the processes running input, those running input and output, and whether the output route is headphones. It SHALL use no Accessibility read and no Screen Recording.

#### Scenario: Halo itself
- **WHEN** Halo's own process runs input for a dictation
- **THEN** `CallActivity` lists no process

### Requirement: Meeting candidates
A process using input for 5 s SHALL become a candidate if its exact bundle ID identifies a known call app or one of its known helpers. An unfamiliar process SHALL need an enabled Calendar lookup that finds a meeting link. A shared WebKit process without verified ownership SHALL produce neither an offer nor a Calendar lookup.

#### Scenario: Zoom starts a call
- **WHEN** the fake process list reports `us.zoom.xos` running input for 5 s
- **THEN** one candidate for that process is published

#### Scenario: A short mic use
- **WHEN** a browser helper runs input for 3 s and stops
- **THEN** no candidate is published

#### Scenario: Unknown app during a linked event
- **WHEN** an unfamiliar app runs input for 5 s, both call-offer settings are on, and Calendar reports a linked event in progress
- **THEN** one candidate for that app is published and the calendar was queried once

#### Scenario: Shared WebKit service uses the microphone
- **WHEN** shared WebKit uses input for 5 s and Halo cannot attribute it to one app
- **THEN** Halo neither offers to record nor queries Calendar on its behalf

### Requirement: Offer, never auto-record
For a candidate, while no meeting records and the Ask to record when a call starts setting is on, the app SHALL show a floating bar notice "<App> is using your mic." with Record and Not now for 20 s and a status menu item "Record <App> call" while the candidate lasts. Halo SHALL NOT start a meeting without an owner action. Not now SHALL suppress offers for that process until it stops running input.

#### Scenario: Record from the offer
- **WHEN** the owner clicks Record on the offer
- **THEN** a meeting starts with `source_app` set to the app's display name

#### Scenario: Offer ignored
- **WHEN** the offer times out after 20 s
- **THEN** no meeting row exists and no audio was written

#### Scenario: Setting off
- **WHEN** Ask to record when a call starts is off and a candidate appears
- **THEN** no offer is shown and no menu item appears

### Requirement: Offer timing and visibility
An offer that arrives during a dictation SHALL wait until the dictation settles. While the bar is hidden for 1 hour or until next launch, the offer notice SHALL still show; while the bar is hidden for presenting, only the status menu item SHALL appear.

#### Scenario: Offer during a dictation
- **WHEN** a candidate appears while a dictation is active
- **THEN** the offer shows only after the dictation's `settled` signal

#### Scenario: Bar hidden for an hour
- **WHEN** the bar is hidden for 1 hour and a candidate appears
- **THEN** the offer notice shows, and the bar hides again when the notice ends

#### Scenario: Presenting
- **WHEN** the bar is hidden for presenting and a candidate appears
- **THEN** no bar notice shows and the status menu has "Record <App> call"

### Requirement: Auto-stop triggers
A recording meeting SHALL stop and save automatically when the candidate process that matched it stops running input for 10 s; when its linked calendar event has ended (rule in design.md D12); after 15 minutes with no speech flag on either track while that setting is on and VAD runs; on sleep; or below 1 GB free. Each stop SHALL log `meeting autostop reason=`. No meeting SHALL be discarded automatically.

#### Scenario: Call ends
- **WHEN** Zoom stops running input during a meeting started from its offer and 10 s pass
- **THEN** the meeting stops with reason `callEnded`

#### Scenario: Silence setting off
- **WHEN** Stop after 15 minutes without speech is off and both tracks have no speech flag for 20 minutes
- **THEN** the meeting keeps recording

#### Scenario: No VAD
- **WHEN** the voice detector is not installed and both tracks are silent for 20 minutes
- **THEN** the meeting keeps recording

### Requirement: Resume after an automatic stop
After an automatic stop, Resume SHALL be available for 2 minutes (for sleep, from the wake) and SHALL continue the same meeting with recordings at the next `start_offset_ms` and a `paused` span over the stopped time.

#### Scenario: Resume within two minutes
- **WHEN** the owner clicks Resume 60 s after an auto-stop
- **THEN** the same meeting records again, a `paused` span covers the 60 s from the previous duration, and its new recordings start after it (at the previous duration plus 60 s)

### Requirement: Stop toast actions keep their stop
Each automatic stop SHALL have its own identity. Its toast actions and the page's Resume SHALL act only on that stop and meeting. Toast actions SHALL expire at the coordinator's deadline even if hovered, queued or asleep. Delete SHALL move the meeting to Trash with journaled Undo. At Standard the stop toast SHALL show for 8 s. The page SHALL keep Resume for 2 minutes. Moving the meeting to Trash SHALL retire its stop and recovery toasts and withdraw Resume.

#### Scenario: A stale stop toast
- **WHEN** the owner resumes a stopped meeting, it stops again, and the first stop's Resume or Delete is chosen, or a newer meeting records and a kept button of the earlier stop is chosen
- **THEN** nothing is resumed or deleted, and the newer stop's own toast still acts on the newer stop

#### Scenario: Resume expires across wake
- **WHEN** the Mac sleeps with no meeting recording and wakes after the Resume deadline
- **THEN** the stop toast is withdrawn at wake and its Resume does nothing

#### Scenario: A dictation while the stop toast is up
- **WHEN** a meeting stops because the call ended and the owner then dictates with no text field
- **THEN** the dictation's "No text field." toast shows within 8 s of the dictation ending, after the stop toast, and the meeting page still offers Resume

#### Scenario: Deleted from its page
- **WHEN** the owner chooses Delete Meeting… on the page of a meeting whose stop or recovery toast is up
- **THEN** that toast is retired, Resume is withdrawn, and a kept Resume, Delete or Open does nothing

#### Scenario: Delete with Undo
- **WHEN** the owner chooses Delete on a silent stop's toast before the main window exists, then opens it and chooses Undo
- **THEN** the meeting goes to Trash, comes back with Undo, and gets its final transcript

### Requirement: Stop notice text
After an automatic stop a toast SHALL show the reason's notice: "Recording stopped: the call ended.", "Recording stopped: the calendar event ended.", "Recording stopped: 15 minutes without speech.", "Recording stopped: no one spoke." (silence with no speech flag in the whole meeting, with Resume and Delete), "Recording stopped: your Mac went to sleep." (after wake), or "Recording stopped: your Mac is almost out of space." (with Open, no Resume).

#### Scenario: Call ended text
- **WHEN** a meeting stops with reason `callEnded`
- **THEN** the notice reads "Recording stopped: the call ended." with Resume

#### Scenario: Silence text
- **WHEN** a meeting with speech stops with reason `silence`
- **THEN** the notice reads "Recording stopped: 15 minutes without speech." with Resume

#### Scenario: Sleep text
- **WHEN** the Mac wakes after a meeting stopped with reason `sleep`
- **THEN** the notice reads "Recording stopped: your Mac went to sleep." with Resume

#### Scenario: Calendar end
- **WHEN** a meeting stops with reason `calendarEnded`
- **THEN** the notice reads "Recording stopped: the calendar event ended." with Resume

#### Scenario: Nobody spoke
- **WHEN** an offer-started meeting auto-stops for silence with no speech flag on either track
- **THEN** the meeting and its audio are kept and the notice reads "Recording stopped: no one spoke." with Resume and Delete

#### Scenario: Disk full
- **WHEN** a meeting stops with reason `diskFull`
- **THEN** the notice reads "Recording stopped: your Mac is almost out of space." with Open and no Resume

### Requirement: Save failure stop
When a track's encrypted journal cannot open or take a second while a meeting records, the meeting SHALL stop with reason `saveFailed`, keep what was written, and a toast SHALL show "Recording stopped: Halo couldn't save the audio." with Open and no Resume.

#### Scenario: Journal failure
- **WHEN** a track's encrypted journal cannot open or take a second while a meeting records
- **THEN** the meeting stops with reason `saveFailed`, keeps what was written, and the notice reads "Recording stopped: Halo couldn't save the audio." with Open and no Resume

### Requirement: Calendar link at start
With Calendar full access granted, at a meeting's start the app SHALL pick the event in progress (started, or starting within 10 minutes; not ended; not all-day), preferring one whose URL, location or notes contain a meeting link host, and SHALL store its title as the meeting's initial title at creation, its `calendarItemExternalIdentifier` as `calendar_series_key`, its occurrence start as `occurrence_date`, and use its end for auto-stop.

#### Scenario: Weekly sync
- **WHEN** a meeting starts during the second occurrence of a weekly event that has a `meet.google.com` link
- **THEN** the meeting's title is the event title, `calendar_series_key` equals the first occurrence's, and `occurrence_date` is the second occurrence's start

#### Scenario: All-day and far-ahead events
- **WHEN** the only events are an all-day event and one starting in 15 minutes
- **THEN** no event is linked

### Requirement: Calendar privacy
Without Calendar access, meetings SHALL record and be titled "Meeting" with the start time. Manual meeting linking SHALL query Calendar when a meeting starts or Calendar is first granted during a meeting. Settings SHALL read authorization status only. Meetings SHALL NOT store attendees.

#### Scenario: No access
- **WHEN** Calendar access is denied and a meeting starts
- **THEN** the meeting records with no calendar fields and no prompt appears

#### Scenario: No read while idle
- **WHEN** no non-Halo process runs input for 10 minutes and no meeting starts
- **THEN** the fake calendar records no query

### Requirement: Calendar-assisted call detection is opt-in
Use Calendar to recognize calls SHALL start off, even with an existing macOS Calendar grant. The call detector SHALL read Calendar only when both that setting and Ask to record when a call starts are enabled and a non-Halo process outside the known list has run input for 5 s. The detector SHALL discard the event fields after the check.

#### Scenario: Calendar granted for another feature
- **WHEN** Calendar access is granted and Use Calendar to recognize calls is off
- **THEN** the detector reads no events, and manual meeting linking remains available

### Requirement: Calendar entitlement and usage strings
The app SHALL carry `com.apple.security.personal-information.calendars` in its Debug and Release entitlements, `NSCalendarsFullAccessUsageDescription` as a generated Info.plist key, and `NSAudioCaptureUsageDescription` from `App/Info.plist` (Xcode 26.0.1 has no generated key for it), checked by a `make smoke` check.

#### Scenario: Smoke
- **WHEN** `make smoke` runs on a Debug build
- **THEN** the meeting check passes, naming both usage strings and the entitlement

### Requirement: First-use window
The first time a meeting is started, the app SHALL show one window whose first part is the consent text; Continue SHALL start the meeting at once with the Me track, and the window SHALL then show the Meeting audio row, the Calendar row and, when missing, the Silero VAD and LocalVQE downloads while the meeting records. The Others track SHALL start with confirmed Meeting audio permission and either an eligible call app or the explicit all-app audio opt-in.

#### Scenario: First meeting
- **WHEN** the owner presses Option-Cmd-R for the first time
- **THEN** the window opens with the consent text, no audio is recorded before Continue, and after Continue the Me track records while the other rows are shown

#### Scenario: Grant lands later
- **WHEN** Meeting audio is confirmed granted 40 s after Continue and the meeting has an eligible tap scope
- **THEN** the Others track starts and an `othersUnavailable` span covers its first 40 s

### Requirement: First-use window after the first use
After the first use the window SHALL NOT appear at a meeting start again, its rows SHALL be in Settings › Meetings, and Settings › Meetings › Set Up Meetings… SHALL open it without starting a meeting.

#### Scenario: Second meeting
- **WHEN** a second meeting starts
- **THEN** no window appears and a toast shows the consent reminder if that setting is on

#### Scenario: Set up ahead of time
- **WHEN** the owner chooses Set Up Meetings… in Settings › Meetings
- **THEN** the window opens with Done in place of Continue and no meeting starts

### Requirement: Consent text
The window's consent text SHALL say that Halo records your microphone and the call's audio on this Mac, that some places, including several US states, require everyone's consent before a call is recorded, and that you should let people know, with Continue and Don't Record (also Escape). It SHALL be shown until the owner continues.

#### Scenario: Shown once
- **WHEN** the owner continues past the consent text
- **THEN** `meetings.consentShown` is true and the text is not shown at later starts

#### Scenario: Decline consent
- **WHEN** the owner chooses Don't Record (or presses Escape) on the consent text
- **THEN** the window closes, nothing records, `meetings.consentShown` stays false and the next start shows the consent text again

### Requirement: Meeting audio row
The Meeting audio row SHALL show not requested, waiting, granted, not granted or skipped. Allow SHALL start the self-probe, recheck every 1 s while the window is visible or when the app becomes active, and show "Allowed" only after a non-zero sample. Not Now SHALL record your side only.

#### Scenario: Previous denial
- **WHEN** the owner opens meeting setup or continues past recording consent after a previous denial
- **THEN** the stored denial is shown and no probe starts until the owner chooses Allow

#### Scenario: Skip Meeting audio
- **WHEN** the owner chooses Not Now on the Meeting audio row
- **THEN** the meeting records the Me track only and its view shows "Only your side was recorded. Turn on Meeting audio." with Turn On

### Requirement: Meeting audio row while waiting
While the probe reads zeros the row SHALL read waiting, and after 10 s it SHALL add "If you chose Don't Allow, turn on Halo in System Settings." with Open System Settings, which opens `SystemSettingsPane.systemAudio` and names "System Audio Recording Only".

#### Scenario: Never Allowed without proof
- **WHEN** the owner clicks Allow and the fake probe keeps returning zeros for 12 s
- **THEN** the row never reads "Allowed", it reads waiting, and it offers Open System Settings with the Don't Allow sentence

#### Scenario: Granted
- **WHEN** the fake probe returns a non-zero sample after Allow
- **THEN** the row reads "Allowed" and the Others track starts

### Requirement: Consent reminder
When Remind me to tell people I'm recording is on (default on), each meeting start after the first SHALL show a toast "Let everyone know you're recording." with Copy Message for 6 s, while recording has already started and the bar and the status item already show the recording. Copy Message SHALL put "I'm recording this call on my Mac for my notes." on the clipboard.

#### Scenario: Reminder off
- **WHEN** the setting is off and a meeting starts
- **THEN** the bar goes straight to meeting mode

#### Scenario: Copy Message
- **WHEN** the owner clicks Copy Message on the reminder
- **THEN** the test pasteboard holds "I'm recording this call on my Mac for my notes."

### Requirement: Presenting hint
The first time Halo records a call while share detection is manual, a toast SHALL show once "Presenting? <chord> hides Halo while you share." naming the Hide while presenting chord, or "Presenting? Choose Hide While Presenting in Halo's menu." when no chord is set.

#### Scenario: Shown once
- **WHEN** a second call is recorded
- **THEN** the presenting hint does not show again
