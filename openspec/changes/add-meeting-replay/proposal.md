# add-meeting-replay

## Why

You can play a meeting back today: two contours, speeds, Back 15, Forward 30, Skip Silences and a volume for each side. The transcript above the player does not react. You listen in one place and look for the words in another. Dictations already do better: the words darken as they are spoken and a click on a word plays from it.

The owner asked for "a nice way to replay a call with the audio and the transcription", for "words that appear darker if the user plays the audio recording", and for the stages of a meeting as chapters on the player's timeline. `add-transcript-player` drew the chapter bands and specified the rest as its Part B, but nothing feeds them for meetings. This change finishes B4 (the transcript follows) and B5 (chapters).

## What changes

Five slices. Each merges and is useful alone.

1. **Lines follow the audio.** While a meeting plays, spoken lines are ink and later lines ink-2. The page scrolls with the playback, stops when you scroll, and offers Jump to Playing. A click on a line's time plays from it.
2. **Words follow the audio.** Inside the line being spoken, words darken one by one and the current word sits on the soft fill used in Dictations. A click on a word plays from it. Word times are worked out on the Mac while you listen and are never stored.
3. **Chapters from the summary.** The summary's topics already cite the moments they came from. Those moments become chapters on the timeline, with a Chapters list and the current chapter's title above the transcript. Decisions and the action items you added stand on the bar as small ink ticks.
4. **Chapters without a summary.** On a Mac with no language model, long meetings get chapters at long pauses and where the talk passes between Me and the other side, titled with the first words said.
5. **Rename a chapter.** It renames the topic in the summary too, with Undo.

## Out of scope

Each was in Part B of `add-transcript-player` or is a neighbor of it. None is missing from what the owner asked for in 0.0.2, so none is built here.

- Remembering where you stopped in a meeting, across launches. It needs a column and a rule for shared state.
- Media keys and Now Playing.
- Loop a selection, play a span, the R key.
- Bookmarks and clips.
- A separate language model pass that writes chapters. See design D6 for when to reconsider.
- Adding, moving or deleting a chapter by hand.
- Chapters for a meeting whose audio is gone. The summary's topics still carry their times.

## Impact

- Capability: `meeting-replay` (new). It replaces the unbuilt Part B requirements of `add-transcript-player` that cover following, chapters and the chapter list.
- Code: `HaloCore` (chapter rules), `HaloUI` (meeting rows, player row, chapter list), `HaloData` (one read helper, one journaled field), `App` (playback controller, word times, page model, menus, fixtures).
- No migration, no new dependency, no new model, no network, no new permission, no Settings row, no new keyboard shortcut.
- Privacy Policy and Terms: no change. Word times stay in memory and are computed by the speech service that already transcribes meetings (design D3).
