## Why

The owner asked for this twice. On 2026-12-07: "if I speak and say i want to create a table based on the other data in the doc or something else can I do that? would that be cool? should I add actions into speaking?" And for 0.0.2: speak a command, or rewrite and act on selected text by voice. Today Halo types every word it hears, so there is no way to tell it to do something with text that is already there.

The old branch `feature/add-command-mode` never reached a usable feature: 5 of 24 tasks, with the rest blocked behind eight owner decisions and an evidence format nobody needs. Since then `add-ask` shipped streaming, cancellation, phases and an interactive model queue, which were most of what that branch was building.

## What Changes

The change is named `add-voice-commands` so that its branch, `feature/add-voice-commands`, does not collide with the old one. It is synthesis row 21 (`add-command-mode`), smaller.

- **One gesture.** Hold the dictation key and Control, say what you want, let go. The dictation key alone still types your words. Halo never guesses which one you meant.
- **In a note (slice 1).** With text selected, the command changes the selection. With nothing selected, Halo reads the note and writes something new at the cursor, for example "make a table from this note".
- **In any other app (slice 2).** The command changes the text you selected.
- **A preview, always.** The result streams into a small panel beside the text. Nothing changes until you press Return. Return replaces or inserts, Esc discards, and Undo puts the old text back.
- **A check against your own words.** A number, date or link in the result that is not in your text or your command is listed before you accept it, and so is a name in a table cell or a name of two or more words. A single made-up name in running text is not caught, so the preview still has to be read.
- **Writing from nothing, and questions (slice 3).** With no selection in another app, Halo writes a draft at the cursor. A question opens Quick Ask with your words in it. A menu item does the same by typing. Drafts and questions stay off until their prompts have passed on the models (task 3.2a).
- The dictation guard gets its planned exemption: a command's own session ends without the 1 s hold-over, so the model can start at once.

**Magic moment:** hold Fn and Control in a messy meeting note, say "make a table of who does what by when", let go, and watch the rows land one at a time in a table you can accept with Return.

## Capabilities

### New Capabilities

- `voice-commands`: the gesture, what a command reads, the preview, applying and undoing the result, the checks, privacy and settings.

### Modified Capabilities

None. `openspec/specs/` holds no dictation, notes or language model spec yet, so the guard change is specified in `voice-commands`.

## Out of scope

- Saved commands and numbered shortcuts (Wispr's Transforms, Control-Option-digit in the synthesis). Nobody asked Halo for them. README and the synthesis row stop promising them until someone does.
- Doing things rather than writing things: tasks, calendar events, web lookups (`agent-tools`, `calendar-edit`).
- Suggestions Halo offers by itself, and buttons inside an empty note (`notes-ai`, `notes-live-edit`). They can open this change's panel.
- Reading the screen or the rest of a document in another app. In other apps Halo reads only the selection.
- Commands inside a hands-free dictation, and a hover button beside selected text.
- Changing a stored transcript. Transcripts stay verbatim.
- Keeping a history of commands.

## Impact

- **Code:** `HaloCore` (new `Commands/`, `DictationGuard`), `HaloPlatform` (key mapper, machine, controller, one accessibility call in slice 2), `HaloUI` (panel view, bar, notch, Settings row, shortcut sheet row), `HaloLLMEngine` (one privacy flag), `HaloModels` (guard hold-over), `App/Commands/` (new).
- **Data:** no table, no migration. Commands, selections and results live in memory only.
- **Network:** none.
- **Dependencies:** none new.
- **Documents:** README, CLAUDE.md, four package guides, the Privacy Policy and Terms with their bundled copies, synthesis row 21. The website names no such feature today and is not changed.
- **Availability:** needs an installed language model that passed its check. No model, or a Mac with too little memory for one: the gesture explains and offers Settings. Mac App Store edition: notes only, because that edition cannot read other apps.
