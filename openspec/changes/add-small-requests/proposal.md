## Why

The owner asked for several small things in December that were never finished. Some were planned in briefs whose change never ran, and some were built but stayed hidden.

## What Changes

1. A calendar event's popover opens the meeting recorded from it and the notes that link to that meeting.
2. Deleting a dictation forgets the spellings that only it taught. Words the owner added or confirmed stay.
3. A plus button in a note opens a picker of notes, meetings, dictations and files to insert.
4. A More menu in a note exports that one note and shows the file in Finder. The save panel says the copy is not encrypted.
5. The floating bar's mark sits in a wider, fully rounded pill, and the bar answers the pointer.
6. The entries of the December 7 small-bug sweep that were still broken are fixed, and the rest are recorded.

## Capabilities

### New Capabilities

- `small-requests`: the behavior above.

### Modified Capabilities

- `calendar-actions`: the default router shows Open Meeting and Open Note.

## Impact

App, HaloUI, HaloData and HaloPlatform change. The library gains migration `v43-learned-sources`. The Privacy Policy describes the new deletion rule. No new dependency and no network use.

## Out of Scope

- Notes a person did not link to a meeting. Halo does not guess which note belongs to which event.
- The first line of a meeting's summary in the popover (`add-meeting-notes` owns summaries).
- People, projects and folders in the insert picker, and embeds of transcript spans.
- Keeping a folder of plain Markdown copies in step with the library.
