# Spec Delta: meeting-capture

## Purpose

Defines how Halo records a meeting: the Me track as a `CaptureHub` reader, the Others track as a Core Audio process tap, one host-time timeline, resilience to device changes, stalls, sleep and disk, the encrypted crash-safe journal, retention, Trash with the audio crypto-shred exception, journaled fields, taint and the meeting search path (synthesis D4, D15, D31, 2.3, 5.1 items 1 and 2, row 16; report 15 "Capture and forgetting").

## ADDED Requirements

### Requirement: Two tracks that are never mixed
A meeting SHALL record `me` from a `MeetingMicSource` supplied by the app's `CaptureHub` with role `.standard`. An online meeting SHALL add `others` from a `SystemAudioSource` only with Meeting audio granted and either an eligible call app or the explicit Include audio from all apps opt-in. Each recorded track SHALL be 16 kHz mono Float32 and kept separate through storage, transcription and search.

#### Scenario: Recording starts
- **WHEN** the owner starts an online meeting with Meeting audio granted and Halo identifies the call app
- **THEN** one mic source and one system audio source start, the meeting row is `recording`, and two `recording` rows exist with `track` `me` and `others`

#### Scenario: Meeting audio skipped
- **WHEN** the owner starts a meeting after choosing Not Now for Meeting audio
- **THEN** only the `me` track records, the meeting's `others_captured` is `no`, and no tap is created

### Requirement: In-person meetings
An in-person meeting SHALL record only the `me` track, labelled "In the room", SHALL NOT start a tap, and SHALL set `others_captured` to `no` without the my-side-only note. A manual start while no non-Halo process runs input SHALL start in person; any other start SHALL NOT. Turning In person off SHALL start an authorized tap when a scope is available, with an `othersUnavailable` gap before it. Turning it on SHALL stop the tap.

#### Scenario: Manual start in a room
- **WHEN** the owner presses Option-Cmd-R and the fake process list has no non-Halo process running input
- **THEN** the meeting is in person, no tap is created and the Me rows read "In the room"

#### Scenario: Manual start during a call
- **WHEN** the owner presses Option-Cmd-R while a non-Halo process runs input
- **THEN** the meeting is not in person and the tap starts only if Meeting audio is granted and a capture scope is available

### Requirement: The Me track is a hub reader with timed chunks
The live Me source SHALL read the microphone only through `CaptureClient.beginTimedRecording()`, which yields `TimedChunk` values carrying 16 kHz samples, the host time of the first sample and a `discontinuity` flag on the first chunk after a rebuild or overrun. The meeting reader SHALL NOT select a device. `MeetingRecorder` SHALL take the Me track only through the public `MeetingMicSource` protocol, so tests and the g0 load can pass a fixture source.

#### Scenario: Timed chunk times
- **WHEN** a synthetic hub input delivers 3 s of 48 kHz cycles to a timed reader
- **THEN** each chunk's host time equals its first sample's cycle anchor within one 16 kHz sample, and consecutive chunks are contiguous

#### Scenario: Rebuild during a meeting
- **WHEN** the hub rebuilds for a device change while a timed reader is open
- **THEN** the reader stays open and the next chunk has `discontinuity` true

### Requirement: Process tap scoped to the call app
By default `SystemAudioTap` SHALL include only Core Audio process objects with the identified call app bundle identifier or an explicit helper identifier for that app. Shared WebKit helpers SHALL require attribution to one app before becoming eligible. If Halo cannot identify a single call app, the meeting SHALL still record the microphone.

#### Scenario: App-specific capture excludes unrelated processes
- **WHEN** a call app and its helper both have Core Audio process objects, alongside another app
- **THEN** the default meeting tap includes only the call app and its helper

### Requirement: Update an active call tap when its processes change
The scoped tap SHALL listen for Core Audio process-list changes and rebuild only if its eligible process object IDs or their PIDs change. When none remain, it SHALL suspend the tap and keep its streams open for eligible processes to return. The tap SHALL never fall back to system-wide capture.

#### Scenario: The call app replaces a helper while other audio plays
- **WHEN** a helper is replaced while the main call app or unrelated apps continue to play audio
- **THEN** the scoped tap replaces the old membership and never includes unrelated processes

#### Scenario: All eligible processes leave and return
- **WHEN** the last eligible process leaves and an unrelated app is still playing
- **THEN** the tap stops capturing until an eligible process returns, and the next chunk marks a discontinuity

### Requirement: Explicit all-app capture
Settings › Meetings SHALL offer Include audio from all apps, off by default even if macOS previously granted Meeting audio. The setting SHALL disclose unrelated app sounds. Once enabled, it SHALL permit new online meetings to capture all apps except Halo.

#### Scenario: Halo's own sound is excluded from an all-app capture
- **WHEN** the owner has explicitly enabled Include audio from all apps and starts an online meeting
- **THEN** the tap excludes exactly Halo's process object, is private and is unmuted

### Requirement: Realtime tap processing
The tap SHALL use a private, non-stacked aggregate device on the current default output, with drift compensation. The tap SHALL be private and unmuted. Its IO block SHALL only copy audio and IO host time into a preallocated ring, with no lock, allocation, logging or await.

#### Scenario: The Core Audio IO block receives audio
- **WHEN** macOS delivers a cycle to the process tap
- **THEN** the IO block stages audio and its host time for the drain

### Requirement: Tap creation in one file
Only `Packages/HaloPlatform/Sources/HaloPlatform/Meeting/SystemAudioTap.swift` SHALL call `AudioHardwareCreateProcessTap` or `AudioHardwareCreateAggregateDevice`, and `make lint` SHALL enforce it with the guard `tapConfinement`.

#### Scenario: Guard
- **WHEN** a Swift file outside `SystemAudioTap.swift` contains `AudioHardwareCreateProcessTap(`
- **THEN** `make lint` fails naming the `tapConfinement` guard and the file

#### Scenario: Clean tree
- **WHEN** `make lint` runs on this change
- **THEN** it prints `ok tapConfinement`

### Requirement: One timeline with gaps as silence
`TrackTimeline` SHALL place every chunk of both tracks at sample index `round((hostTime - meetingStartHostTime) * 16000 / ticksPerSecond)`, pad a late chunk with zeros up to its index and record a gap span with a reason (`rebuild`, `stall`, `paused`, `dictation`, `othersUnavailable`), and trim an early chunk's overlap. At every whole second of a meeting the two stored tracks SHALL have equal length.

#### Scenario: A 400 ms rebuild gap
- **WHEN** the Others source delivers nothing for 400 ms and then resumes with `discontinuity`
- **THEN** the Others track holds 6,400 zero samples for that span, a `rebuild` span is stored, and both tracks have the same length at the next second

#### Scenario: Skew is trimmed
- **WHEN** a chunk arrives whose host time places it 1 ms before the track's write position
- **THEN** its first 16 samples are dropped and nothing else changes

### Requirement: Dictation mutes only the meeting's Me track
While a meeting records, the recorder SHALL write zeros to the Me track from a dictation's `keyDown` instant until its `settled` signal, converting the signal's uptime nanoseconds to host ticks through the injected timebase, store a `dictation` span, and keep recording the Others track. The dictation SHALL receive its audio from its own hub reader as before.

#### Scenario: Dictating during a call
- **WHEN** a dictation runs from second 10 to second 14 of a meeting under a 125/3 timebase, with `keyDown` sent in uptime nanoseconds
- **THEN** the zeroed Me range starts within one 16 kHz sample of 10 s and ends at the settle instant, a `dictation` span covers it, and the Others track is unchanged

### Requirement: Tap resilience
The tap SHALL be rebuilt, keeping the meeting, on a default output change, a tap format change, `kAudioHardwarePropertyServiceRestarted`, and a stall: no IO cycle for 3 s while an eligible process reports `kAudioProcessPropertyIsRunningOutput`. A second stall within 10 s SHALL stop only the Others track and show the `othersUnavailable` notice ("Halo lost the call audio. Your side is still recording."). Silence while no other process plays SHALL NOT count as a stall.

#### Scenario: Idle call audio
- **WHEN** no eligible process runs output for 60 s during a meeting
- **THEN** no rebuild happens and no stall is logged

#### Scenario: Stall while playing
- **WHEN** a fake source stops delivering for 3 s while the fake process list reports an eligible process running output
- **THEN** one rebuild with reason `stalled` happens, and a second stall within 10 s stops the Others track, keeps the Me track recording and shows "Halo lost the call audio. Your side is still recording."

### Requirement: Meeting audio permission probe
`TapProbe` SHALL decide the Meeting audio grant with a private tap on Halo's own process only, muted, while Halo plays a quiet 1 s tone into it: any non-zero sample SHALL be `granted` and all zeros `notGranted`.

#### Scenario: Probe granted
- **WHEN** the fake probe runner returns samples with one non-zero value
- **THEN** the verdict is `granted`

### Requirement: Silent call audio during a meeting
During a meeting, exact zeros on the Others track SHALL trigger the probe only after at least 60 s of zeros while a call candidate runs output and the Me track has speech flags. Only a `notGranted` result SHALL show the `othersSilent` notice once and set `others_captured` to `no`. A probe-confirmed grant SHALL NOT be overwritten by the zeros rule.

#### Scenario: Zeros while a call plays, probe not granted
- **WHEN** the Others track carries 60 s of exact zeros while a candidate runs output and the Me track has speech flags, and the fake probe returns all zeros
- **THEN** a toast shows "Halo can't hear the call." with Open Settings once and the meeting's `others_captured` is `no`

#### Scenario: Zeros while a call plays, probe granted
- **WHEN** the same 60 s of zeros occurs and the fake probe returns a non-zero sample
- **THEN** no notice is shown and `others_captured` stays `yes`

#### Scenario: Short silence
- **WHEN** the Others track carries 30 s of exact zeros while a candidate runs output
- **THEN** no probe runs and no notice is shown

### Requirement: Power assertion
While a meeting records the app SHALL hold one `kIOPMAssertionTypePreventUserIdleSystemSleep` assertion named "Halo is recording a meeting" and SHALL release it on pause, stop and quit.

#### Scenario: Assertion lifecycle
- **WHEN** a meeting starts, pauses, resumes and stops, and a second meeting starts and the app quits, with a fake power assertion
- **THEN** the fake records create, release, create, release, create, release in that order

### Requirement: Forced sleep
On `kIOMessageSystemWillSleep` (through `IORegisterForSystemPower`) the coordinator SHALL stop and save the meeting with auto-stop reason `sleep` and only then acknowledge with `IOAllowPowerChange`. On wake, a meeting of the coordinator still `recording` or `paused` SHALL be recovered for that id before Resume is offered.

#### Scenario: Lid closed
- **WHEN** the fake sleep notifier sends will-sleep during a meeting
- **THEN** both journals are finished and the meeting is `processing` with `auto_stop_reason` `sleep` before the acknowledgement is sent, and after wake the bar offers Resume for 2 minutes

#### Scenario: Sleep acknowledged before the save finished
- **WHEN** will-sleep arrives while `finishMeetingJournal` is still running and the fake notifier then sends did-wake with the meeting still `recording`
- **THEN** the coordinator recovers that meeting to `interrupted`, queues its post pass and offers Resume

### Requirement: Free-space floor
Free space on the store's volume SHALL be checked at start and every 60 s. From 1 GB up to 2 GB a start SHALL proceed with the `diskLow` notice ("Only 1.5 GB free. Halo stops recording at 1 GB." with the measured figure). Below 1 GB a start SHALL be refused with "Not enough space to record. Free up space and try again.", and a recording meeting SHALL stop and save with reason `diskFull`.

#### Scenario: Low disk at start
- **WHEN** the free-space source reports 1.5 GB and the owner starts a meeting
- **THEN** the meeting starts and a toast shows "Only 1.5 GB free. Halo stops recording at 1 GB."

#### Scenario: Too little disk at start
- **WHEN** the free-space source reports 0.8 GB and the owner starts a meeting
- **THEN** no meeting row is created and a toast shows "Not enough space to record. Free up space and try again."

### Requirement: Encrypted meeting journal
Each track SHALL be journaled with `beginMeetingJournal`, `appendMeetingAudio` and `finishMeetingJournal`: one AES-256-GCM frame per 16,000 samples, each frame `fsync`ed and every tenth with `F_FULLFSYNC`, staged under `Staging/` and moved to `Audio/` at finish. Confirmed live caption segments SHALL be stored as `live` segments when they arrive.

#### Scenario: One second at a time
- **WHEN** 3 s of one track are appended
- **THEN** the staged file holds 3 frames on disk and each decrypts to its samples

### Requirement: Meeting crash recovery
`LocalStore.open()` SHALL recover every meeting left `recording` or `paused`: keep every complete frame, drop a torn tail, finish the files, set the meeting `interrupted` and count it in `lastMeetingRecoveryCount`. The same recovery SHALL be callable for one meeting id.

#### Scenario: Killed mid-meeting
- **WHEN** a store with a meeting journaled for 30 s on both tracks is closed without finishing and reopened
- **THEN** both recordings hold at least 29 s of complete frames, the meeting is `interrupted`, its live segments are kept, and `lastMeetingRecoveryCount` is 1

#### Scenario: Torn tail
- **WHEN** the last frame of a recovered track was cut mid-write
- **THEN** the torn frame is dropped, every earlier frame decrypts, and open does not fail

### Requirement: Meeting columns
Migration `v6-meeting-capture.sql` SHALL add to `meeting` the columns `state` (`recording`, `paused`, `processing`, `done`, `interrupted`, `failed`), `source_app`, `in_person`, `calendar_series_key`, `occurrence_date`, `others_captured`, `auto_stop_reason`, `trashed_at`, `language`, `duration_ms`, `final_engine`, `final_ms`, `final_stopped_ms` and `speaker_others`, and to `recording` the columns `track` and `start_offset_ms`.

#### Scenario: Migration from v3
- **WHEN** a v3 store with dictations is opened by this build
- **THEN** the migration runs once, the dictations are unchanged, and `migrationIdentifiers()` lists the new identifier last

### Requirement: Transcript tables and the migration pin
The migration SHALL add the tables `meeting_span` and `transcript_segment`, the FTS5 table `transcript_fts` with `secure-delete` on, and the trigger `meeting_journal_ad`. Its SHA-256 SHALL be pinned in `LocalStore` and `MigrationTests`, and no earlier migration file SHALL change.

#### Scenario: Earlier files unchanged
- **WHEN** `git diff develop -- Packages/HaloData/Sources/HaloData/Migrations/v1.sql Packages/HaloData/Sources/HaloData/Migrations/v2.sql Packages/HaloData/Sources/HaloData/Migrations/v3.sql` runs
- **THEN** it prints nothing

#### Scenario: Secure delete
- **WHEN** a migrated store deletes a transcript segment and the FTS shadow tables are scanned
- **THEN** the deleted text is not found

### Requirement: Meeting search and lists
`LocalStore`'s `.meeting` search and library rows SHALL exclude meetings with `trashed_at` set, and search SHALL match meeting titles and transcript text (final segments, or live segments while a track has no final). There SHALL be one meeting search path.

#### Scenario: Spoken words are found
- **WHEN** a meeting's final Others segment contains "quarterly roadmap" and the owner searches meetings for "roadmap"
- **THEN** that meeting is returned

#### Scenario: Trashed meeting is hidden
- **WHEN** a meeting is trashed
- **THEN** `search(.meeting, <its title>)` and `libraryRows(.meeting)` no longer return it

### Requirement: Retention of meeting audio
Each track's audio SHALL expire after its own window (owner decision 2026-12-07): the Me track after Keep my meeting audio (default 30 days) and the Others track after Keep call audio (default 7 days); each offers Until transcribed, 7 days, 30 days, 90 days and Forever. Transcript text is kept. The retention sweep SHALL never shred a recording that is still journaling, or one whose final pass has not finished while its meeting is outside Trash.

#### Scenario: Default windows
- **WHEN** retention runs 8 days after a finished meeting with the default settings
- **THEN** the Others recording is shredded, the Me recording is kept, and the meeting and its final segments remain

#### Scenario: Thirty days
- **WHEN** retention runs 31 days after a finished meeting with the default settings
- **THEN** both recordings are shredded and the meeting and its final segments remain

#### Scenario: Not yet transcribed
- **WHEN** retention runs past the window for an `interrupted` meeting whose final pass has not run
- **THEN** its audio is kept

### Requirement: Failed and trashed meeting audio
A meeting in Trash SHALL follow its audio windows whatever its state, because no final pass writes to it. A meeting whose final pass failed SHALL keep its audio until its window has passed and at least 7 days have passed since it ended, so the pass can be tried again, and its page SHALL name the day the audio goes (#193). Delete All Meeting Audio SHALL erase the audio of every meeting except those recording, paused, or waiting for their final pass outside Trash.

#### Scenario: Failed final pass
- **WHEN** a meeting's final pass failed, its 1 day window has passed, and it ended 3 days ago
- **THEN** its audio is kept, and its page says "Transcription stopped at 12:04. Halo keeps the audio until <the day 7 days after it ended>, so you can try again."
- **WHEN** retention runs more than 7 days after it ended
- **THEN** its audio is shredded and its transcript remains

#### Scenario: Waiting in Trash
- **WHEN** a meeting still `processing` is moved to Trash and its window passes
- **THEN** retention shreds its audio, and Delete All Meeting Audio would have too

### Requirement: Trash first, with the audio kept until purge
Deleting a meeting SHALL move it to Trash through the change journal (`trashed_at` set, hidden from search and lists) and SHALL keep every recording of that meeting encrypted and playable. Restoring SHALL return the meeting, its transcript and the audio its window still keeps. A meeting's audio SHALL be crypto-shredded only by Empty Trash, Delete now, the 30-day Trash purge, or its audio window, which SHALL also apply in Trash.

#### Scenario: Delete then restore
- **WHEN** the owner deletes a meeting and restores it
- **THEN** its recordings' wrapped keys and files are still there while it is in Trash and its audio reads back, and the restored meeting shows its transcript and plays its audio

#### Scenario: Restore before the final transcript
- **WHEN** the owner deletes a meeting whose final pass is queued or running and later restores it, or undoes the delete
- **THEN** its final pass is queued again and the restored meeting gets its final transcript

#### Scenario: Undo and Redo meeting Trash changes
- **WHEN** the owner chooses Edit › Undo after deleting a meeting from its page or restoring it from Trash
- **THEN** Halo reverses that visibility change without modifying its transcript or audio, and Edit › Redo reapplies it

#### Scenario: Audio window while in Trash
- **WHEN** a meeting's audio window passes while the meeting is in Trash
- **THEN** the next sweep crypto-shreds that audio while the meeting stays in Trash, and Restore returns the title and transcript without it

#### Scenario: Purge from Trash
- **WHEN** the owner chooses Delete now or Empty Trash for a trashed meeting
- **THEN** its recordings' wrapped keys are gone from every decrypted page after a full WAL truncate, and then its audio files are unlinked

### Requirement: Meeting purge
Purge at 30 days or Delete now SHALL remove the meeting, its segments, spans and FTS rows through a registered `DerivedDataHandler`, and the `meeting_journal_ad` trigger SHALL null the meeting's journaled values and tombstone their change sets.

#### Scenario: Purge leaves no content
- **WHEN** a renamed, trashed meeting is purged and the decrypted database pages are scanned
- **THEN** no title, old title, speaker label or transcript text of that meeting is found, and journal tombstones without values may remain

### Requirement: Journaled meeting fields
The meeting title, the Others speaker label and the in-person flag SHALL be written through the change journal (`object_kind` `meeting`, message keys `meeting.rename`, `meeting.renameSpeaker` and `meeting.inPerson`) and SHALL be undoable.

#### Scenario: Rename and undo
- **WHEN** the owner renames a meeting and then undoes the change set
- **THEN** the title returns byte for byte and `meeting_fts` matches the old title again

### Requirement: Taint per segment
Every transcript segment SHALL carry a taint label: Others segments `mixed`; Me segments `first-party` unless the meeting is in person or the segment was captured while the output route was speakers, then `mixed`.

#### Scenario: Speakers mid-meeting
- **WHEN** the route changes from headphones to speakers at minute 5
- **THEN** Me segments before minute 5 are `first-party` and Me segments after it are `mixed`

### Requirement: Meeting activity events
`MeetingCoordinator.activity` SHALL publish `idle`, `recording(id)`, `paused(id)` and `processing(id)` on every state change, from the main actor, in order.

#### Scenario: Start and stop
- **WHEN** a meeting starts and stops
- **THEN** an observer sees `recording(id)`, then `processing(id)`, then `idle`

### Requirement: No logging of meeting content
Meeting log lines SHALL contain only codes and numbers in the shapes listed in design.md D21, never transcript text or its length, a title, an app name, a bundle id, a calendar field, a device name or audio.

#### Scenario: Log line shapes
- **WHEN** every `HaloLog` line in the meeting sources is listed and the allowed shapes are filtered out
- **THEN** nothing remains

### Requirement: No network in meeting code
The meeting sources SHALL NOT use `URLSession`, `Network`, `NWConnection` or `ModelHub`, and `make lint` SHALL enforce it with the guard `meetingOffline`.

#### Scenario: Offline guard
- **WHEN** a file under `Packages/HaloPlatform/Sources/HaloPlatform/Meeting/` contains `URLSession`
- **THEN** `make lint` fails naming `meetingOffline`
