# Tell meeting speakers apart

Change name: `add-meeting-speakers`. Closes task 13.1 of `add-meeting-capture` and rows 77 and 78 of the request audit.

## Why

A call transcript has two labels today: Me and Others. With three people on the call, the reader cannot see who said what, a summary cannot say who took a task, and Ask answers "Others said". The owner asked for three things: tell several speakers apart, recognize a person by voice in later meetings when that person agreed, and correct Halo when it is wrong.

## What changes

1. **Separate speakers.** After a meeting, Halo marks each line of the call as Speaker 1, Speaker 2 and so on, and the owner types their names in one sheet. An in-person meeting is separated the same way. It runs on the Mac with a 22 MB model the owner downloads.
2. **Correct it.** The owner picks a person from People, joins two speakers that are one person, or moves a line or a whole turn to another or a new speaker. Each change has Undo and survives Redo Final Transcript.
3. **Names everywhere.** Summaries, tasks, citations and Ask use the names.
4. **Recognize people.** After a consent screen, Halo makes a voiceprint of a named person from that meeting and names them in later meetings. Voiceprints are listed in Settings, deletable one by one or all together, and expire after a year without use.
5. **Recognize you.** The same for the owner, so an in-person meeting can say Me.

Each number is one slice that merges and is useful alone. Slice 1 already delivers the main request.

The Privacy Policy section "Voice recognition" is binding. Its parts move from "Planned for later releases" into the policy with the slice that ships them.

## Out of scope

- Speaker names while the meeting is still running. Live lines stay "Others"; the final transcript replaces them.
- Always-on recordings (the `always-on` plan owns them, and the old `feature/add-voice-labels` branch was written for them).
- Keeping only the owner's voice in a noisy place (always-on).
- Guessing names from the calendar. The `meeting-calendar` plan can offer attendees in the Speakers sheet later.
- Meetings longer than 4 hours: the transcript is written as today, without speakers.
- Making voiceprints for meetings whose audio is already deleted.
- Splitting one speaker into two automatically.

## Impact

- `Packages/HaloML` (FluidAudio trait, `SpeakerSeparator`, `MeetingRepass`), `Packages/HaloCore` (speech contract, registry, name lookup, summary turns), `Packages/HaloData` (two migrations, store, journal, sealed files), `Packages/HaloUI` and `App` (meeting page, Speakers sheet, Settings, notices), `docs/legal`, `App/Resources/Legal`, `LICENSING.md`, `CLAUDE.md`, `README.md`.
- One new model download, about 22 MB, CC-BY-4.0, from huggingface.co, only when the owner presses Download. No new code dependency.
