## Approach

Keep the existing synchronous inverse registration so the window's `UndoManager` puts it on the reciprocal stack. Record each committed inverse in execution order. A thrown write ends the loop and leaves the recorded IDs available to that registration. The reciprocal action consumes those IDs in reverse. Remove its registration when the group records no IDs.

Capture the direction while `UndoManager` is executing the command. Reuse the Library's dismissible alert and reload path for the outcome. The alert names the stopped command and reports whether its reciprocal command is available. The journal can supply an inverse for a kept field even when that field has no visible change. Existing store outcomes for unavailable changes and later edits retain their current handling.

The regression uses a temporary SQLite trigger on the fixture store's writer. A three-note group lets it check the committed member, the member whose write fails, and the member the group never reaches. A hidden Library window exercises the normal window-owned undo manager and its bound state.
