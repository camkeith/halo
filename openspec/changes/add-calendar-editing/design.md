# Design: add-calendar-editing

Base: `3b5e97e42`. Paths are relative to the repository root.

Sources: `halo-notes/calendar/design.md` (reviewed design, L1 to L12), `halo-notes/calendar/eventkit.md`, `halo-notes/briefs/add-calendar.txt`, the EventKit headers of the installed SDK, and `openspec/changes/add-calendar-views/`.

Where this file differs from the older notes, this file wins, and the decision says why.

## How it works

```
gesture, key, menu, editor
        |
  CalendarWriter (main actor)        asks for consent and the span, keeps Undo, posts the toast
        |            \
        |             CalendarService.pending      draws the change at once
  CalendarStore (halo.calendar queue) finds the exact occurrence, compares, writes, returns the new value
        |
  EventKitBackend                     the only EKEventStore calls
```

## Facts about EventKit that shape this

- `save(_:span:commit:)` recreates an event that was deleted elsewhere. Halo must call `refresh()` first and stop on false.
- `remove(_:span:commit:)` can return false with no error when the event is already gone.
- Saving an event object from another store raises an Objective-C exception, which Swift cannot catch. Only `CalendarStore`'s records may be saved.
- Spans are only `.thisEvent` and `.futureEvents`. An event has at most one usable repeat rule.
- `event(withIdentifier:)` returns the first occurrence of a series. `CalendarStore.locate` already avoids this and is the only lookup allowed.
- There is no trash and no undo.
- `rollback()` on one event drops its unsaved changes. `reset()` on the store would drop every object the reader holds.

## Decisions

**D1. Name, capability and reuse.** The change is `add-calendar-editing`, the name the code and the synthesis already reserve. All refs were searched for `span: .thisEvent`, `.futureEvents` and event save code: none exists. `feature/add-calendar-views`, `w1/calendar*` and `codex/calendar-*` are the merged reading half or its test proofs. The design notes are reused; the code is new.

**D2. No stored data.** No table, no migration, no change journal entry. The event's home is the person's calendar, and Halo promises not to save event details. Undo is kept in memory on the library window's `UndoManager`. The main window is kept after it closes (`isReleasedWhenClosed = false`), so its undo history would live on: the writer removes its own entries in `windowWillClose`, after writing pending deletes. That makes the Privacy Policy sentence in task 1.17 true.

**D3. Off until allowed.** People granted Calendar access under the sentence "Your calendar stays on this Mac". A write breaks that. So `CalendarSettings.editing` (key `calendar.editing`) is false for everyone, and the first attempt to add or change an event shows one sheet:

> **Let Halo change your calendar?**
> Halo saves the events you add, change or delete to the calendar you choose. That calendar's account, such as iCloud or Google, then syncs them. People invited to an event may get an update.
> [Not Now] [Allow Changes]

The question comes before the editor opens or a dragged block is saved, so nobody types an event and is then refused. Not Now changes nothing and asks again next time. The same switch is in Settings > Calendar. Turning it off writes pending deletes, then removes the calendar's Undo entries, so Undo cannot write while it is off. The New Event button, the menu items and the drag handles are visible while it is off, because otherwise nobody finds the feature.

**D4. The label.** The editor's footer names where the event goes: "Saves to iCloud · Work", or "Saves on this Mac · Home" for an account of type `local`. It updates when the calendar changes.

**D5. An editor popover with Save, not live fields.** The older notes turn the details popover's rows into controls that write as you go. This change keeps the details popover as it is, adds an **Edit** button, and opens a separate editor popover. Reasons: one write per edit on calendars other people see; one Undo step per edit; and the 2,400-line popover file stays almost untouched. Single click still shows details. Double-click opens the editor.

- Return in a one-line field, Command-Return anywhere, or Save: saves. Escape or Cancel: discards.
- A click outside closes the editor only when nothing was changed. Otherwise the click is consumed and the editor stays open. This avoids both lost typing and an accidental save.
- **The editor outlives its popover.** Halo closes every grid popover when the window is covered by another app (`CalendarSection.setWindowVisible(false)`), when any sheet begins (`MainWindowController.windowWillBeginSheet`, so also the sheets of D10), when the section changes and when the block scrolls away. Copying an address from another app would lose the typed event. So `CalendarSection.editor` holds the `CalendarEventEditorModel`, and the popover only shows it. A programmatic close keeps the model. The popover opens again when Calendar is visible and no sheet is up, beside the block, or beside the header's New Event button when the block is not on screen. Only Save, Cancel, Escape, lost access, closing the window or quitting ends it.
- The presenter's `Keyboard` option must not be used: its Tab moves only between buttons. The editor opens key, focuses the title and uses the system's own Tab order; Escape, Command-Return and Command-W go through `handleKey`.
- The popover uses the same presenter, width (320 pt), maximum height and 68 pt label column as the details popover.
- Day view shows details in the ledger pane. The ledger gets the same Edit button, and the editor is a popover beside the block there too.

**D6. The draft is an ordinary block.** A new event is drawn by adding a `CalendarOccurrence` with the key `OccurrenceKey(itemID: "halo.draft", instance: .single)` to the pending overlay (D8). The grid, Month pills, all-day strip and popover anchor code then work without a second drawing path. It follows the editor's fields while they change and vanishes on Cancel. It is drawn only in the grid: it has no context menu, details or actions, and is left out of `todayOccurrences` (the now and next line), Search and the date marks.

**D7. Typed values, one write path.** In HaloCore:

- `CalendarEventDraft`: every field Halo edits.
- `CalendarEventChange`: the fields that differ between two drafts. `change.inverse` is Undo.
- `CalendarSpan`: `.this`, `.future`.

Only differing fields are written. That keeps fields Halo does not show (structured location, alerts it cannot describe, a custom repeat) as they were.

The store's `write` does this in one actor turn with no `await`:

1. Check access. Not full access: `.accessLost`.
2. `locate` the exact occurrence. None: `.gone`. Several: `.ambiguous`.
3. `refresh()`. False: `.gone`.
4. Check `allowsContentModifications` and `CalendarEventMapper.readOnlyReason`. Not writable: `.readOnly`. An event whose calendar is not in the catalog counts as not writable (`readOnlyReason` returns nil for it today). When the change names another calendar, that one must be writable too.
5. Read the current draft. For each field in the change, the current value must equal the change's `from`. If not: `.changedElsewhere(current)`.
6. Apply and save. When the start moves and alerts are not in the change, shift each absolute alert by the same amount; the inverse shifts it back. This belongs here because a drag never reads alerts. `save` returning false with no error means nothing needed saving and is success. On an error call `rollback()` on that event and map the error. Never `reset()`.
7. Map the saved record back and return it with the current `generation`.

**D8. Pending overlay.** `CalendarService.pending` holds the optimistic value or a removal for each occurrence, with the generation after which it is stale. `CalendarModel.currentItems(in:)`, `todayOccurrences`, search and the date marks all read through it. `generation` grows when a fetch starts, inside the store actor. A fetch whose generation is greater than the write's therefore started after the write, and only then is the pending entry dropped. So a fetch already running cannot make a moved block jump back. A failed write drops its entry at once and the block returns. Four more rules:

- **A series delete hides the series.** An `OccurrenceKey` names one occurrence, so "All Future Events" needs its own removal, `.removedFrom(itemID:externalID:calendarID:date:)`, which hides every occurrence of that series from that date on. Without it the later ones would stay for 10 seconds.
- **Coverage.** The cache merges fetches and keeps what a newer one did not cover. An entry is dropped only when the newer fetch covers both the old and the new interval, or when the cache no longer holds them.
- **A value entry replaces the old key.** After a save the key may differ (a moved series, another calendar). The entry hides the old key and draws the returned occurrence under its own; selection follows.
- **Memory.** `dropEventData()` (five minutes after Calendar closes, or lost access) clears the overlay too. A delete that is still waiting keeps only what the write needs. `CalendarModel.observeService()` must observe `pending`.

**D9. Delete waits 10 seconds.** Delete hides the event and posts "Event deleted" with Undo. Nothing is written for 10 seconds. The writer has its own clock: a toast's life is not a timer, because toasts queue, pause under the pointer and can stay until closed. When "Keep notices on screen" is Longer or Until I Close Them, the wait is 20 seconds. Undo in that time is exact for every kind of event, including one with guests or a repeat, which EventKit could never restore.

- The removal is written at 10 seconds, when the window closes, when the editing switch is turned off, and before Halo quits. A crash leaves the event in place, which is the safe side.
- On quit, `CalendarTermination` runs after Ask's question and before notes. It never blocks quitting: it writes, waits at most 2 seconds, and answers yes.
- After the write, Undo recreates an event only if it did not repeat and had no guests. Others lose their Undo entry, and the toast is retired with it. After a written removal the writer performs `.forgetRecordIntent(key)`, which `meeting-calendar` relies on.
- A recreated event is a new event to the account. `CalendarWriter.renamed` maps the old item id to the new one, so earlier Undo steps still find it.

Alternative rejected: write at once and recreate on Undo. It loses guests, attachments, the series and the link to a recorded meeting.

**D10. Questions before a change.** One sheet at a time, from `CalendarEditPrompt`:

| Case | Sheet | Buttons |
|---|---|---|
| Change a repeating event | "Change only this event, or this and all future events?" | Cancel, All Future Events, Only This Event |
| Delete a repeating event | "Delete only this event, or this and all future events?" | Cancel, Delete All Future Events, Delete Only This Event |
| Event has guests and the person organizes it | "People invited to this event may get an update." | Cancel, Save Changes (or Delete Event) |

On the first occurrence "All Future Events" reads "All Events". First means `seriesStart` is known and equals `occurrenceDate`; when `seriesStart` is nil Halo treats it as a later one. "Has guests" means `hasInvitees` and not `isInvitation`. A repeating event with guests gets one sheet with both sentences. Changing the calendar or the repeat applies to the series, so only that choice is shown. When "All Future Events" is picked from a later occurrence, EventKit splits the series. The sheet then adds "This can't be undone in Halo." and no Undo entry is made. From the first occurrence, Undo saves the old values over the series.

**D11. What cannot be changed.** Read-only calendars, birthdays, holidays, Siri suggestions and invitations have no handles, no Edit and no Delete. Their footer reason and Open in Calendar stay. Dictations, meetings and notes on the grid are Halo's own items and are never draggable here.

**D12. Undo and Redo.** The writer registers on `library.undoManager()`, each entry with its own target object as `LibraryWindowModel.UndoToken` does, because one entry must be removable alone (a written delete, D9). `PaneUndo` shares one target and cannot do that. The toast's Undo first removes the matching menu entry, as `undoNotice()` does, so the two never both run. Action names are "Add Event", "Change Event", "Move Event", "Delete Event". The inverse is registered synchronously inside the undo handler so AppKit files it as Redo. Undo goes through the same `write` with the same compare step. If the event changed elsewhere since, the toast says "The event changed in another app. Nothing was undone." Undo of an added event also stops when the event has gained guests since, because removing it could tell them. Losing access, turning editing off and closing the window remove every calendar entry.

**D13. Toasts.** One key, `calendar.change`, through `postToast`, 10 seconds. Copy never holds an event title or a person's name:

| Result | Title | Action |
|---|---|---|
| Added | Event added | Undo |
| Added to a hidden calendar | Event added / That calendar is hidden in Halo. | Undo |
| Changed | Event changed | Undo |
| Moved or resized | Event moved | Undo |
| Deleted | Event deleted | Undo |
| Changed elsewhere | The event changed in another app. Nothing was saved. | none |
| Undo refused | The event changed in another app. Nothing was undone. | none |
| Gone | The event was deleted in another app. | none |
| `startDateCollidesWithOtherOccurrence` | Another event in this series is already on that day. | none |
| `durationGreaterThanRecurrence`, `alarmGreaterThanRecurrence` | The event or its alert is longer than the time between repeats. | none |
| Account refused | Your calendar account didn't accept the change. | none |
| Access lost | Halo can't change your calendar anymore. | none |

**D14. Conflicts in the editor.** `.changedElsewhere` keeps the editor open with a line above Save: "This event changed in another app." and two buttons: **Use Newer Version** (reloads the fields) and **Keep Mine** (saves again with the newer values as the base). A drag just snaps back and posts the toast.

**D15. Times.**

- Moving keeps the absolute length of a timed event. Moving by days uses calendar days, so 9:00 stays 9:00 across a clock change.
- A zoned event keeps its own time zone. A new timed event gets the calendar's display zone. A new all-day event has no zone.
- Grid values are in the display zone. Floating and all-day events must be turned back to the fetch zone with `CalendarTimeRules.wallClockDate` before a write, or they move by the zone difference. `CalendarWriteTimes` is the one place that does it.
- Dragging snaps to 15 minutes. The shortest event is 15 minutes by drag and 0 minutes by typing, which EventKit allows.
- Timed to all-day keeps the day. All-day to timed makes a 60 minute event at the drop time.
- Absolute alerts move with the event, inside the store's write (D7 step 6). Relative alerts do not need to.
- Alerts Halo offers are at or before the start. The EventKit header asks for a negative offset, so an all-day event gets 1 day, 2 days or 1 week before at 9 AM. "On the day at 9 AM" is a positive offset: Halo shows and keeps one made elsewhere, and does not create it.
- The all-day strip has no height in a week without all-day events. The day header row above it is therefore also a target, for a double-click and for a drop.

**D16. Where a new event goes.** The calendar is EventKit's `defaultCalendarForNewEvents` if it is writable, else the first writable one. If there is none, New Event says "None of your calendars can be changed in Halo." The picker lists all writable calendars grouped by account and marks hidden ones "(hidden)". No setting for a default calendar: the Mac already has one.

**D17. Drag uses one gesture, proven first.** Today `CalendarEventPointerView.HitView` ends a press when the mouse moves, and the strip owns horizontal swipes. Slice 3 starts with a spike of SwiftUI `DragGesture(minimumDistance: 3)` on blocks and empty hours inside `DayStripScrollView`. While a drag runs, the moving block is local overlay state in the grid. It does not go through `pending` on each step, because that runs the whole diff and its motion; `pending` gets the result on drop. If it fights the scroll view or the double-click, use `mouseDown`, `mouseDragged` and `mouseUp` in the existing AppKit views. The math is pure and the same for both.

**D18. Keyboard.** Delete, Command-D, Control-Option-arrows and Shift-Option-Command-N are already reserved for this change. Command-D and the four moves are menu-scope rows in `LibraryShortcuts`, and `ShortcutCollisionTests` fails a bound menu row without a menu item, so the Event menu gets Duplicate, Move Earlier, Move Later, Move a Day Back and Move a Day On. Delete is view scope and needs no chord in the menu. When Control and Option is the dictation key, the arrow cancels the dictation the chord began (`DictationMachine.otherKey`), so the move works. Nudges are joined into one save 600 ms after the last press and one Undo step. VoiceOver uses Control-Option, so while it runs the nudge chords do nothing, and every block offers the accessibility actions Edit, Delete, Move Earlier, Move Later, Move a Day Back and Move a Day On.

**D19. Typed sentences.** `QuickEventParser` in HaloCore finds one date phrase and one time or range in the title, using `DateResolver` for the meaning. The editor shows what it understood under the title ("Tomorrow, 12:00 PM to 1:00 PM") and applies it only on Tab, Return or a click on that line. It never changes a time silently. English only, like `DateResolver`. No model.

**D20. The link to a recorded meeting.** `CalendarEventLinks.reader` finds a meeting by series key alone for a single event, so moving one keeps its meeting. Moving one occurrence keeps its original date, so that works too. Moving a whole series moves the dates its earlier recordings were stored under, and those events lose the Open Meeting row (the meeting itself is untouched). Splitting from a later occurrence avoids this. Accepted: the same happens today when Calendar moves the series.

**D21. Changes to older decisions.** Synthesis row 15h lists "default duration, alert and calendar": amended to none (D16). `add-calendar-views` says no action edits events (`calendar-actions`) and the popover is read only (`calendar-popovers`): both are amended in place, the way `add-small-requests` did, because that change is not archived yet. `calendar-sync` in the same change quotes "Your calendar stays on this Mac." and is amended too.

**D22. Every place that makes the old promise.** The sentence is not only in the permission text. These change in slice 1: `project.yml`; `MeetingAudioStepView.calendarDetail` ("Your calendar stays on this Mac."); the Privacy Policy's Calendar paragraph, its permission list and **What leaves your Mac**, which says it lists the only ways data leaves; the Terms paragraph that says event details are not sent off the Mac; and the website's `Privacy.astro`, whose list follows the policy.

## Risks

| Risk | Handling |
|---|---|
| A write to the wrong occurrence | `locate` only; tests give a series where the first occurrence would be wrong |
| Overwriting an edit from another device | compare before save (D7), `refresh()` first |
| EventKit behaves differently than the header says | task 1.1, a person's check on a throwaway calendar before the writer is trusted |
| A whole-series Undo drops exceptions made earlier | task 1.1 checks it; if it does, that case becomes "can't be undone" (D10) |
| Guests are told or not told, depending on the account | the sheet says "may"; Halo promises nothing |
| Drag fights swiping or double-click | spike first, AppKit fallback (D17) |
| `meeting-calendar` edits the same files | whichever lands second rebases `CalendarEventPopoverView`, `CalendarLinkRouter`, the privacy text and the line in `makeCalendarSection` that creates the store (this change lifts `CalendarStore` to a property, 1.8a) |

## Build order (2026-12-19)

`../BUILD-ORDER.md` joins the 15 plans. Where it changed this one:

- **Place.** slice 1: wave 7, branch `feature/calendar-add`; slices 2, 3: wave 9, branch `feature/calendar-edit-record`; slices 4, 5: wave 14, branch `feature/calendar-repeats`.
- **Slice 1 lifts `CalendarStore` to `AppDelegate.calendarStore`.** `meeting-calendar` uses it.
- **`.forgetRecordIntent` after a delete** has an effect once `meeting-calendar` section 2 lands, in the same branch as slices 2 and 3.
- **The check on a throwaway calendar (1.1) is a person's** and comes before anything else in the branch.
- **The probe (P1) holds the feature, not the wave.** The owner's rule of 2026-12-14 is that a person's test never stops a release. Writing to real calendars without the answers is not safe, so slice 1 may merge with `CalendarEditing.isAvailable = false` and is switched on after P1. Slices 2 to 5 stay behind the same constant. This replaces "comes before anything else in the branch" and "a condition for merging slice 1".

## Review

An independent reviewer read this plan against `3b5e97e42`, the EventKit headers and the older notes on 2026-12-19. Nothing was built or run. The named files and types exist, and no ref holds EventKit write code. Changed, with the reason:

1. **Typed events could be lost.** Halo closes grid popovers when another app covers the window and when a sheet begins, so the consent, repeat and guest sheets would have closed the editor. The editor now outlives its popover (D5).
2. **The privacy text was incomplete.** "What leaves your Mac" claims to be the full list and had no entry for calendar changes. The meeting setup step, the Terms and the website repeat the old promise. All are in D22 and tasks 1.16, 1.17 and 1.19.
3. **Undo would have outlived the window.** The main window is not released on close, so "until you close the window" was false. The writer now clears its entries (D2).
4. **Deleting a whole series hid one occurrence.** The overlay was keyed by occurrence (D8).
5. **The overlay could drop too early, and stayed in memory** after the event cache was cleared. Both fixed (D8).
6. **One shared Undo target** would have removed every calendar Undo when one delete was written. Each entry has its own target (D12).
7. **The delete wait was tied to the toast**, whose life depends on a setting, a queue and the pointer. It has its own clock (D9).
8. **Absolute alerts had no owner.** A drag never reads alerts, so the store moves them (D7).
9. **"On the day at 9 AM"** needs an offset EventKit's header does not allow for. Not offered (D15).
10. **The all-day strip is absent** in a week without all-day events, so nothing could be dropped there (D15).
11. **Shortcuts needed menu items** or `ShortcutCollisionTests` fails (D18).
12. **Show as** needs the calendar's supported values, which no Halo type carries. Added to task 2.3.
13. **The legal text was gated on the owner.** The standing rule is that independent reviewers decide, so one checks it. The EventKit probe stays a person's check, because it needs a real account and a macOS permission.

Kept after a second look: the pending delete, the compare before each write, the separate editor, the five slices, and the probe as a condition for merging slice 1.

Still open: the probe's answers, and whether accounts tell guests. Neither stops tasks 1.2 to 1.18.

## Lead decisions 2026-12-21

Every question this plan left open has a default adopted now, so nothing waits on an answer. Each says what would
change it.

**L1. The legal text is written but not applied.** Task 1.17's sentences are written out in full below, and
`docs/legal/`, its byte copy in `App/Resources/Legal/` and `website/src/components/Privacy.astro` keep the sentences
they had. Reason: this slice merges with `CalendarEditing.isAvailable = false`, so the build changes no calendar and
nothing leaves the Mac through it. A policy that described calendar writes, and named a Settings switch that is not
drawn, would describe a build that does not exist. Task 1.1 says the same ("the Privacy Policy and Terms keep the old
sentences. The answers, the constant and the legal text then go in together"). What changes it: the probe (P1) runs,
the constant flips, and the text below goes in with it, after an independent reviewer has compared each sentence with
the code. The sentences the build already makes false are changed now (1.16): the permission string and
`MeetingAudioStepView.calendarDetail` no longer promise "Your calendar stays on this Mac", because the code that
breaks that promise is on this branch even while it is switched off.

**L2. An all-day event is stored with the midnight after its last day.** The reading half decides this, not the probe:
`CalendarTimeRules.allDaySpan` reads the start of the last day as one day short for anything over a day, and
`CalendarEventMapper.end` returns the exclusive midnight, so that is the value a write must round-trip.
`CalendarWriteTimes.allDayEndIsExclusiveMidnight` is the one place it is spelled. What changes it: probe answer (a),
if EventKit normalizes a saved all-day event to something else.

**L3. A new event takes no default alert and no default duration setting.** D16 and the proposal already say so; the
editor shows 60 minutes and None, and the probe's "whether a new event gets a default alert" only tells Halo whether
to clear one EventKit added.

**L4. Whether accounts tell guests stays unanswered, and the sheet keeps saying "may".** Halo promises nothing it
cannot check. What changes it: P5, with the owner's own test addresses.

**L5. A whole-series Undo that would drop an earlier exception is treated as undoable until the probe says it is not.**
D10's first-occurrence case stands. If probe answer (c) shows the exception is lost, that case becomes "can't be
undone" and loses its Undo entry, which is one branch in `CalendarWriter`.

**L6. What the first build of the write path does differently.** The probe leaves answer (f), whether a calendar
change keeps an identifier, as `notTested`: it would need a second calendar, and the probe writes only to "Halo Sync
Test". The question sheets stack their buttons, so the three long titles of a repeating delete never truncate.
`CalendarWriter` keeps one record per event, so earlier Undo steps find a recreated event without the `renamed` map
of D9. None of the write path can be reached while `CalendarEditing.isAvailable` is false.

**L7. The editor is a sheet, not a popover (changes D5 and the placement part of D6).** A sheet on the library window
stays up when another app covers the window, keeps the system's Tab order, and takes no outside clicks, so none of
D5's work to keep a popover's text alive is needed, and `CalendarPopoverController` needs no second presenter. The
repeat, guest and conflict questions draw inside the same sheet. The draft block is still drawn behind it. Reason: the
popover wiring could not be compiled or clicked through without an app build. What changes it: a person finds the
sheet too far from the block and a builder who can run the app moves the same `CalendarEventEditorModel` into a
popover.

**L8. The Command-K "New Event" row** is listed in Calendar only while an event can be added: this build may change
calendars and Halo has full access (`PaletteContext.canAddEvents`).

**L9. Double-clicks.** On an empty Month day a new event starts at 9 AM, or at the next half hour today. On a day
header or an empty all-day row it is an all-day event. The slot cursor places a new event only while its day is on
screen: it outlives a change of week, and an event would otherwise be added where nobody sees it.

## Decisions 2026-12-22 (builder)

**L10. One toast, one Undo entry.** The toast on screen belongs to the Undo entry it offers. Using either one ends the
other, and a delete that is written takes only its own toast with it, never the toast of a later change.

**L11. Undo after a written delete.** The toast can outlive the 10 seconds, because the pointer over it keeps it up.
Its Undo then makes the event again, as Edit > Undo does. An event that repeats or has guests loses its Undo when the
write starts, not when it ends. If the account refuses the delete, an Undo pressed meanwhile adds nothing, because the
event was never removed.

**L12. Quitting waits for more than deletes.** `CalendarTermination` also waits for a save under way and for arrow
presses not yet saved, for at most 2 seconds in all. It runs inside `QuitAfterInsertions.questions`, after Ask and
before notes. When the window closes or the switch is turned off, an open question is answered with Cancel, and arrow
presses that would ask one go back.

**L13. The order of the now and next line and of Search** is the fetch's own order while nothing waits, and events that
start together keep one order while something does. Both are read in every build, so this holds with the switch off.

**L14. All-day events ignore minutes.** Control-Option-Up and Down do nothing on one: 15 minutes would store it on two
days.

**L15. The probe also runs Halo's own writes.** Answer (h) takes nine kinds of event through `CalendarStore`, as
`CalendarWriter` does: add, change, undo the change, delete, and make it again. They are timed, floating, with two
alerts, one and two days all-day, daily until a day (timed and all-day), weekly and every weekday. After each step the
event is found and read as the grid reads it, and the report names the fields that come back unlike they were saved.
"none" everywhere, `leftAfterDelete` 0 and `occurrences` "3 of 3" mean Undo works. Any other answer names a field for
which Undo would say "changed in another app", or a step that failed, and has to be fixed before
`CalendarEditing.isAvailable` is true. `CalendarWriteProbeTests` runs this half over the fake backend. At the end the
probe removes every event named "Halo probe" from the throwaway calendar and counts what is left.

**L16. Slices 2 to 5 are partly here.** Editing an event (slice 2) is part of the first slice by the lead's decision.
Repeat rows (slice 4), typed times, Duplicate and arrow moves (slice 5) were built with the editor and stay behind the
same constant. No drag on the grid (slice 3) is built.

## Decisions 2026-12-22 (after the first audit)

**L17. Arrow presses belong to one event.** A press goes to the selected event, or for VoiceOver to the block it is on.
When presses on another event still wait, they are saved first, with their question. Delete drops the waiting presses
of its event and deletes it where the calendar has it. A delete chosen while a write on that event is under way follows
that write, so the write cannot draw the event again or put its toast over the delete's. New Event, Edit, Duplicate and
Delete save the waiting presses of any event first, with their question, which would otherwise come up over the editor.
Edit and Duplicate compare with what they opened on, so Cancel in a question about the same event opens nothing.

The presses have their own step in Edit > Undo from the first one that moves the event. Until they are saved, Undo takes
the block back, writes nothing and leaves nothing to redo. The save goes on with the same step, so it keeps its place
among the others; presses that end without a change take it out. The first press also ends the toast on screen, whose
Undo belongs to the change before it.

**L18. A repeat ends at the last second of the day that was picked.** EventKit takes the end as the moment after which
nothing repeats, so midnight at the start of that day would leave the day out. For an all-day or floating event the end
keeps its wall clock between the display zone and the Mac's, as its times do (D15). An end before the start stops Save.

**L19. The order of alerts is not a change.** EventKit gives alerts back in its own order, and `setAlerts` adds a changed
one at the end, so D7's compare counts them and ignores the order.

**L20. Undo steps.** A step is registered outside the undo manager's grouping by event, because removing a written
delete's step before the next event would otherwise leave an empty one in the menu. A written delete that Halo cannot
undo also takes the earlier steps on that event, or on the rest of the series removed with it: they have nothing left to
act on.

Every change has its step from the moment it is drawn, not from the moment it is written. Command-Z during a write takes
back that change and not the one before it: the inverse is written right after it, and no toast offers Undo a second time.
When the account refuses the write, the step goes, and an Undo or Redo of it that was already pressed writes nothing. A
delete that waits keeps its event hidden also when an earlier write on it ends.

**L21. What a typed title offers.** An "am" or "pm" at the end of a range counts for its start too, unless the other half
of the day is nearer: "6-7am" starts at 6 AM, "11-1pm" at 11 AM. Nothing is offered when the title still needs the date:
after "for", "to", "until", "by", "every" and the like, as in "Prep for Monday" or "Trip Dec 20 to Dec 24". Spans of days
are not read. After a day alone, a dash joins the day and one time: "Dentist Jan 5 - 2pm" is January 5 at 2 PM, and
"Trip Dec 9 - 12" and "Closed Dec 9 until 3pm" offer nothing. The day may follow a range: "Dinner 7-9pm Friday". A month
alone names no day, so "Lunch with May" is a title.

**L22. Known gap: an event made again has no map place and no alert Halo cannot describe.** `CalendarEventDraft` carries
neither, so Undo after a delete was written (L11) loses both. Undo inside the 10 seconds loses nothing.

**L23. The end of a repeat is not compared before a delete.** "All Future Events" from a later day ends the events before
it. Undo of the added series, or a delete of one of its first days that still waits, would then say that the event
changed in another app. Any other change of the repeat still stops the delete.

## Probe results

Not yet run. `-HaloCalendarWriteProbe <absolute file>` is built (1.1) and `CalendarEditing.isAvailable` stays false
until a person has run it on a throwaway calendar named "Halo Sync Test" (P1). The answers belong here, under the
letters of task 1.1, with (h) from L15 and (i): "All Future Events" from the second of four days, where the later part has
to be found and changed again, and the first day deleted. (i) should read `occurrences` "4 of 4",
`laterReadsBackDifferently` "none", `leftOfLater` and `leftAfterDelete` 0. `laterIsANewItem` is not a condition.

What the code cannot answer is how a server reads what was saved, first of all the end of an all-day repeat, stored as
11:59:59 PM local time (L18). So the throwaway calendar belongs to an account the lead uses, such as iCloud, not to
"On My Mac", and P2 looks at an all-day event that repeats until a day on another device.

## The legal text, ready to apply with the constant (L1)

`docs/legal/privacy.md`, then the byte copy in `App/Resources/Legal/`:

1. In the paragraph that starts "**Calendar.** Halo reads your calendar while", replace "and nothing from your
   calendar leaves your Mac through Halo" with "and Halo sends nothing from your calendar to us or anyone else".
2. Add after it: "Halo changes your calendar only if you allow it, and only when you add, change or delete an event in
   Halo's Calendar. Halo saves the change on your Mac to the calendar you chose. macOS then syncs it with that
   calendar's account, such as iCloud, Google or Exchange, and that account may tell the people invited to the event.
   To undo a change, Halo keeps the old details in memory until you close the window or quit. It does not save them to
   the library. You can turn changes off in Settings › Calendar."
3. In "## What leaves your Mac", "### Only when you act", after Links: "- **Calendar changes.** Off until you allow
   them. When you add, change or delete an event in Halo's Calendar, Halo saves it on your Mac to the calendar you
   chose, and macOS syncs it with that calendar's account, such as iCloud, Google or Exchange. That account receives
   the event's details and may tell the people invited to it. Halo names the account before you save. Offline does not
   stop this, because macOS does the syncing."
4. In "**Calendar:** to display your events", at the end: "If you allow changes in Halo, it also saves the events you
   add, change or delete."

`docs/legal/terms.md`, same copy rule: in the paragraph with "If you allow Calendar, it reads your calendar", replace
"or send them off your Mac" with "or send them to us or anyone else", and add after that sentence: "If you also allow
changes, Halo saves the events you add, change or delete to the calendar you choose, and that calendar's account syncs
them."

`website/src/components/Privacy.astro`: in the paragraph "Your words also go where you put them", add "An event you
add or change goes to that calendar's account, if you allow it." It does not join the list of requests, which Offline
stops. `Calendar.astro` and `Tour.astro` then say events can be added.

Both legal files take the date bump the last change to them used.
