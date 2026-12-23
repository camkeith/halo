# Tasks: add-calendar-editing

Read `design.md` first. D numbers refer to it. Base: `3b5e97e42`.

Rules for every slice:

- Each slice is its own branch and pull request from `develop`. It merges when `make lint`, `make build`, `make smoke`, `make test` and `make docs-check` pass, and for website files `make site-check`.
- Tests use `FakeCalendarBackend`. No test opens the real calendar or asks for access.
- Only `App/Calendar/EventKitBackend.swift` imports EventKit (lint guard 19).
- Clock times use `CalendarTimeText` (guard 15). No destructive button in a system dialog (guard 16): use `HaloDestructiveConfirmation` or the sheet in 1.7.
- Never log or show in a toast an event's title, place, notes, link or people.
- Sample people are Cameron or Jon. No em dashes.
- No database table, no migration, no package.

State on 2026-12-22: ticked items ran in package suites or in a scratch SwiftPM harness that compiled the named
`App/Calendar` files with their `AppTests` (no app build). 1.1, 1.8, 1.8a, 1.9, 1.13, 1.15, 1.16, 1.17 and 1.19 are
partly built and stay open; see design L6. The error mapping table of 1.5 is in `CalendarStoreWriteTests`.

## Slice 1. Add and delete events

Useful alone: a person can put an event in their calendar from Halo, and remove one, with Undo.

### The check of EventKit itself

- [ ] 1.1 Add a Debug launch argument `-HaloCalendarWriteProbe <absolute output file>` in `App/Calendar/CalendarWriteProbe.swift` (`#if DEBUG`). It refuses to run unless exactly one writable calendar is named "Halo Sync Test", writes only there, deletes what it made, and writes a JSON file of codes and booleans. It answers:
  - the `endDate` of a saved one-day and two-day all-day event;
  - whether a moved single event keeps `calendarItemIdentifier` and `occurrenceDate`;
  - what `.futureEvents` from occurrence 4 does to the ids, and whether an exception at occurrence 2 survives a `.futureEvents` save from occurrence 1 and its inverse;
  - whether `rollback()` restores a changed event;
  - whether a new event gets a default alert;
  - whether an event's identifier changes when its calendar changes;
  - whether a changed occurrence keeps its series' `calendarItemIdentifier` and external identifier (D8's series removal matches on them);
  - whether each kind of event the editor makes can be found, undone, deleted and made again through `CalendarStore`, and whether a repeat that ends on a day has its event on that day (design L15, L18);
  - whether the later part of a series moved with "All Future Events" can be found, changed and deleted, and its first day too (case (i) in design.md).

  Verify: a person runs it (P1) and the builder records the answers in `design.md` under "Probe results". If the exception is lost, the first-occurrence case in D10 becomes "can't be undone". Building does not wait for the answers. Without them slice 1 merges switched off: one constant, `CalendarEditing.isAvailable = false`, hides New Event, Delete and the Settings switch, and the Privacy Policy and Terms keep the old sentences. The answers, the constant and the legal text then go in together.

### Values (HaloCore)

- [x] 1.2 `Packages/HaloCore/Sources/HaloCore/Calendar/CalendarEventDraft.swift`:
  - `CalendarEventDraft: Hashable, Sendable`: `title`, `calendarID`, `start`, `end`, `isAllDay`, `timeZone: TimeZone?`, `location: String?`, `url: URL?`, `notes: String?`, `alerts: [CalendarAlert]`, `availability: CalendarAvailability`, `recurrence: CalendarRecurrence?`; `init(occurrence:detail:)`; `validate() -> CalendarDraftProblem?` (`.endsBeforeStart`).
  - `CalendarEventChange: Hashable, Sendable`: `from`, `to`, `changedFields: Set<Field>`, `isEmpty`, `inverse`, and `conflicts(with current: CalendarEventDraft) -> Set<Field>`. Start, end, all-day and zone count as one field, `.time`.
  - `CalendarSpan: String, Sendable { case this, future }`.

  Verify: `CalendarEventDraftTests` (HaloCore): inverse of the inverse is the change, an unchanged field never conflicts, an empty change is empty. `make test-core`.
- [x] 1.3 `CalendarWriteTimes.swift` in the same folder (D15): `newEvent(at:calendar:)` (rounds to the next half hour, 60 minutes), `storedDates(for draft:displayZone:fetchZone:)`, `allDay(from:to:)`. Verify: `CalendarWriteTimesTests` with display zone New York and system zone Los Angeles: a zoned event keeps its instant, a floating event keeps its wall clock, an all-day event keeps its day, across both 2027 clock changes.
- [x] 1.4 `CalendarLogLine.write(action:milliseconds:)` and `.writeFailed(action:reason:)`, where action and reason are enums. Verify: `CalendarLogLineTests` shows codes and numbers only.

### The write path

- [x] 1.5 In `App/Calendar/CalendarBackend.swift` add `protocol CalendarWriteBackend: CalendarBackend` with `defaultCalendarID()`, `create(_:)`, `apply(_:to:span:)`, `remove(_:span:)` and `enum CalendarWriteError: Error, Equatable` (`accessLost`, `gone`, `ambiguous`, `readOnly`, `changedElsewhere(CalendarEventDraft)`, `invalidDates`, `refused(code: Int)`, `unsupported`). Implement it in `EventKitBackend`:
  - map each `EKError.Code` in one function; unknown codes become `.refused`;
  - write only the fields in `changedFields`; alerts are added and removed by comparing with `alarms()`, so an `unsupported` alert is never touched;
  - on any error call `event.rollback()`;
  - `remove` returning false with no error is success.

  Verify: compiles; `CalendarMappingTests` gains the error mapping table. The calls themselves are covered by 1.1.
- [x] 1.6 In `App/Calendar/CalendarStore.swift` add `create(_ draft:) throws -> CalendarWriteResult`, `write(_ change:to occurrence:span:)` and `remove(_ occurrence:expected:span:)`, following D7's seven steps in one actor turn, with the absolute alert shift of step 6. `CalendarWriteResult` holds `occurrence: CalendarOccurrence?` and `generation: Int`. Use the private `locate(_:fetchZone:)`; add no other lookup. Give `FakeCalendarBackend` the write protocol: it changes `FakeCalendarDatabase`, splits a series for `.future`, counts writes and can fail with a chosen error. Verify: `CalendarStoreWriteTests`: right occurrence of a series, gone is never recreated, changed elsewhere writes nothing, read-only writes nothing, invitation writes nothing, an unknown calendar writes nothing, a target calendar that is read only writes nothing, a moved start moves an absolute alert and its inverse puts it back, an error leaves the fake database unchanged and calls rollback, `reset` is never called, every call runs on the `halo.calendar` queue.
- [x] 1.7 `App/Calendar/CalendarWriter.swift`, `@MainActor @Observable final class CalendarWriter`:
  - init takes the `CalendarService`, `settings: () -> CalendarSettings`, `allow: () -> Void`, `undoManager: () -> UndoManager?`, `deleteDelay: () -> Duration` (D9), `forgetRecordIntent`, `postToast`, `retireToast`, and a clock for tests;
  - `prompt: CalendarEditPrompt?` (`consent`, `changeRepeating`, `deleteRepeating`, `guests`) answered through one continuation; a second request while a sheet is open returns cancelled;
  - `create(_:) async`, `delete(_:) async`, `flush() async`;
  - `renamed: [String: String]` (D9); one target object per Undo entry (D12), `clearUndo()`; toasts from D13's table, held in `CalendarToastCopy`.

  Show the sheets from `CalendarSectionView` with `.sheet(item:)` and a view `CalendarEditPromptView` in `App/Calendar/CalendarEditPromptView.swift`, using Halo's button styles as `HaloDestructiveConfirmation` does. Verify: `CalendarWriterTests`: no write before consent, Not Now writes nothing, create then Undo then Redo, delete then Undo writes nothing, delete writes once after 10 seconds, after the write Undo recreates a simple event and is absent for a repeating one or one with guests, Undo after a change elsewhere writes nothing, two deletes where writing the first keeps the second's Undo, the toast's Undo leaves no second Undo in the menu, the wait is 20 seconds with longer notices and does not depend on the toast, an added event that gained guests is not removed by Undo, and losing access, turning editing off and closing the window each clear the Undo entries. `CalendarToastCopyTests`: no copy takes an argument that is event text.
- [ ] 1.8 Pending overlay (D8): `CalendarService.pending: [OccurrenceKey: CalendarPending]` (`.value(CalendarOccurrence, after: Int)`, `.removed(after: Int)`; `after` is `Int.max` until the write returns), plus `pendingSeries` for `.removedFrom` (D8). Apply it in `CalendarModel.currentItems(in:)`, `todayOccurrences`, `searchEvents` and the date marks, with the draft only in the first. Observe it in `CalendarModel.observeService()`. Drop an entry by D8's generation and coverage rules, and clear the overlay in `dropEventData()`. `refetch()` after each write. Verify: `CalendarPendingTests`: a fetch that started before the write does not bring the old block back, the next one clears the entry, a failure restores the block, a pending delete is missing from Search and from the now and next line, deleting all future events hides the later ones at once and keeps the earlier ones, a newer fetch of another interval does not clear the entry, the draft is absent from Search and the now and next line, and dropping event data empties the overlay.
- [ ] 1.8a `App/AppDelegate.swift`: lift `CalendarStore(backend: EventKitBackend())` out of `makeCalendarSection()` into `private lazy var calendarStore`, so there is one store. `meeting-calendar` uses it later. A launch or onboarding still never touches EventKit. Verify: the existing calendar tests pass, and a test host creates no store.
- [ ] 1.9 Quit: `App/Calendar/CalendarTermination.swift`, modeled on `NoteTermination` without an alert. In `AppDelegate.applicationShouldTerminate` run it after Ask and before notes. It flushes, waits at most 2 seconds and continues. In `MainWindowController.windowWillClose` and when editing is turned off: flush, then `clearUndo()`. Verify: `CalendarTerminationTests`: no pending delete answers at once, one pending delete is written before the reply, a stuck write replies after 2 seconds, the notes step still runs, closing the window writes the delete and leaves no calendar Undo.

### The editor

- [ ] 1.10 `App/Calendar/CalendarEventEditor.swift`: `CalendarEventEditorModel` (`@Observable`: `base`, `draft`, `saving`, `problem`) and `CalendarEventEditorView`. Rows, in this order, 68 pt label column: title (focused, placeholder "New Event"), All-day, Starts, Ends, Calendar, Alert, Location, URL, Notes, then the footer label (D4), Cancel and Save.
  - Starts and Ends are `DateField` with `registersUndo: false` and mode `.date` when all-day. Changing Starts moves Ends by the same length.
  - Alert rows are menus: None, At time of event, 5, 10, 15 and 30 minutes before, 1 and 2 hours before, 1 and 2 days before, 1 week before; plus Add Alert and a remove button. All-day events offer 1 day, 2 days and 1 week before at 9 AM (D15). Changing All-day clears alerts of the other kind and shows it before Save.
  - Save is disabled while the end is before the start, with the line "The event ends before it starts."
  - Field style follows the composer rule: no outlines, soft rounded hover fill, the graphite focus ring only for keyboard focus.

  State: built as a sheet (design L7) with `CalendarEventEditorModel`; `CalendarEventEditorTests` covers the model. Return, Command-Return, Escape and Tab in the title are tested; the row order has no test, because SwiftUI shows its accessibility tree only to a trusted client.

  Verify: `CalendarEventEditorTests`: row order, Ends follows Starts, the label for iCloud, Google and local accounts, the disabled Save, Return saves and Escape cancels, an invalid URL keeps the text and shows "That link doesn't look right."
- [ ] 1.11 Open it through `CalendarPopoverController`: add `showEditor(beside:model:)` next to the event popover, with the outside click and keyboard rules from D5 and the nested date popover rule (add-date-picker D6). `CalendarSection.editor` owns the model; `dismissGridPopovers()` hides the popover and keeps it. Draw the draft block with the key from D6 through `pending`. Verify: `CalendarEditorPopoverTests`: an outside click with no changes closes, with changes does not, Tab moves through the text fields, covering the window and uncovering it brings the editor back with its text, a sheet that is cancelled brings it back, leaving Calendar and returning brings it back, closing the window ends it, Escape in the date popover closes only that, the draft block appears and disappears with the editor, focus returns to the grid.
- [ ] 1.12 Ways in. All call `CalendarSection.newEvent(at: Date?)`:
  - a "+" button (`plus`, help "New Event (⌥⇧⌘N)") at the trailing end of `CalendarSectionHeader`, before the view control, as a new `CalendarHeaderItem`;
  - the Event menu's first item and the Command-K palette command `.calendarNewEvent` (`CommandOverlay.swift`, only in Calendar);
  - double-click on an empty hour (`CalendarEmptySlotTarget.SlotView`), on a day header or the all-day strip (all-day event) and on a Month day; Return on the slot cursor; New Event in the empty-grid context menu (`CalendarEventActions.GridCommand.newEvent`).

  State: built, with the Command-K row (design L8) and the Month day, day header and all-day strip double-clicks (L9); `CalendarNewEventTests` covers them.

  State of 1.11: built as a sheet (design L7), with the draft block; `CalendarSectionEditingTests` covers open, save and cancel.

  With no place given: the slot cursor, else the next half hour when today is on screen, else 9:00 on the first day on screen. In Year, go to Day on today first. Verify: `CalendarNewEventTests` covers each way in and each default; `CalendarPointerTests` still passes for a single click.
- [ ] 1.13 Delete: the Delete key in `DayStripScrollView` and Month with an event selected, the Event menu, the block's context menu, a Delete button in the event popover and the Day ledger, and an accessibility action. Add `CalendarAction.deleteEvent(OccurrenceKey)` and `Command.deleteEvent`; the router shows it only for events that can be changed (D11). Verify: `CalendarRouterTests` and `CalendarEventMenuTests`: shown for an own event, absent for a subscribed calendar, birthday, holiday, invitation, dictation and meeting.
- [ ] 1.14 Shortcuts in `LibraryShortcuts.swift`: change New Event (⌥⇧⌘N) and Delete Event (⌫, view scope) from `.reserved` to `.bound`. Leave ⌘D and the arrows reserved. Update `LibraryShortcutsTests` (the block that expects all seven reserved). Verify: `LibraryShortcutsTests`, `ShortcutCollisionTests`.

  State: Delete is in the popover, the Day ledger, the context and Event menus, the Delete key in Day, Week and Month, and an accessibility action.

### Settings, words and review

- [ ] 1.15 `CalendarSettings.editing: Bool = false`, key `calendar.editing`, in `CalendarSettingsStore`, covered by Reset Settings. In `CalendarSettingsPane` add a section after Show Calendar Events, header "Change Calendar Events", with one checkbox **Add and change events** and the footer: "Halo saves your changes to the calendar you choose. That calendar's account, such as iCloud or Google, then syncs them. People invited to an event may get an update." The checkbox is disabled without full access. Verify: `CalendarSettingsTests`.
- [ ] 1.16 Permission sentence in `project.yml`, `INFOPLIST_KEY_NSCalendarsFullAccessUsageDescription`: "Halo shows events, names meetings and, if you connect Calendar in Sources, reads invitations in selected calendars. It changes events only if you allow that in Halo." In `MeetingAudioStepView.calendarDetail` replace "Your calendar stays on this Mac." with "It changes nothing in it." Verify: `make smoke`; `CalendarPrivacyTests` checks the built value and that no string in the app or HaloUI says "Your calendar stays on this Mac".
- [ ] 1.17 `docs/legal/privacy.md`, then copy it byte for byte to `App/Resources/Legal/`:
  - In the paragraph that starts "**Calendar.** Halo reads your calendar while", replace "and nothing from your calendar leaves your Mac through Halo" with "and Halo sends nothing from your calendar to us or anyone else".
  - Add after it: "Halo changes your calendar only if you allow it, and only when you add, change or delete an event in Halo's Calendar. Halo saves the change on your Mac to the calendar you chose. macOS then syncs it with that calendar's account, such as iCloud, Google or Exchange, and that account may tell the people invited to the event. To undo a change, Halo keeps the old details in memory until you close the window or quit. It does not save them to the library. You can turn changes off in Settings › Calendar."
  - In "## What leaves your Mac", "### Only when you act", add after Links: "- **Calendar changes.** Off until you allow them. When you add, change or delete an event in Halo's Calendar, Halo saves it on your Mac to the calendar you chose, and macOS syncs it with that calendar's account, such as iCloud, Google or Exchange. That account receives the event's details and may tell the people invited to it. Halo names the account before you save. Offline does not stop this, because macOS does the syncing."
  - In "**Calendar:** to display your events", add at the end: "If you allow changes in Halo, it also saves the events you add, change or delete."

  `docs/legal/terms.md`, same copy rule, in the paragraph with "If you allow Calendar, it reads your calendar": replace "or send them off your Mac" with "or send them to us or anyone else" and add after that sentence: "If you also allow changes, Halo saves the events you add, change or delete to the calendar you choose, and that calendar's account syncs them."

  In both files update the date the way the last change to them did. Verify: `make lint` (guard 12), `make smoke` check 16, `make site-check`; an independent reviewer compares each sentence with the code before merge and records the result in the pull request.
- [ ] 1.18 Snapshots in `App/WindowSnapshot.swift`, light and dark: `calendar-editor-new`, `calendar-editor-new-filled`, `calendar-editor-all-day`, `calendar-editor-problem`, `calendar-editing-consent`, `calendar-delete-repeating`, `calendar-delete-guests`, `calendar-popover-event-delete`, `calendar-toast-deleted`, `settings-calendar-editing-on`. Fixtures in `App/Calendar/CalendarFixtures.swift`. Verify: `make snapshots ONLY=calendar-,settings-calendar`, then look at every image.

  State: on 2026-12-22 the twelve entries were drawn in the test host, light and dark, and looked at; the second "All-day" and the clipped focus ring of the title were fixed. `make snapshots` itself has not run on them.
- [ ] 1.19 Docs. `README.md`: the Calendar lines (it says Halo cannot change your calendar yet), the privacy line about Calendar, the chords, the snapshot counts. `CLAUDE.md`: an Exists line, the Calendar row of section 3, the logging list (`calendar write`), the snapshot counts. `Packages/HaloCore/CLAUDE.md` and `Packages/HaloUI/CLAUDE.md`. `DESIGN.md`: the Calendar section gets the editor, the draft block and the Decisions Log entry. `docs/research/00-synthesis.md` row 15h (D21). `openspec/changes/add-calendar-views/specs/calendar-actions/spec.md` ("No action SHALL edit, move or delete a calendar event") and `calendar-popovers/spec.md` ("The event popover SHALL be read only"), each pointing here, and the permission sentence in `calendar-sync/spec.md`. `website/src/components/Calendar.astro` and `Tour.astro`: say events can be added. `Privacy.astro`: in the paragraph "Your words also go where you put them", add "An event you add or change goes to that calendar's account, if you allow it." It does not join the list of requests, which Offline stops. Verify: `make docs-check`, `make site-check`.

## Slice 2. Edit events

Useful alone: every field of an existing event can be changed.

- [ ] 2.1 `CalendarWriter.save(_ change:to:) async -> CalendarSaveOutcome` with the span question, the guests question and D10's rules for what can be undone. Verify: `CalendarWriterTests`: this occurrence, all future from the first (undoable), all future from a later one (no Undo entry, the sheet says so), guests ask once even when the event also repeats, Cancel writes nothing.
- [ ] 2.2 Open the editor for an existing event: an **Edit** button in `CalendarEventPopoverView` and the Day ledger, Edit Event in the Event menu and context menu (`CalendarAction.editEvent`, `Command.editEvent`), an accessibility action, and a double-click on a block or Month pill. Replace the `keepOpeningDoubleClick` swallow: the second click closes the details and opens the editor. The title and times are ready at once; Notes and Alert show skeleton lines until `CalendarService.detail` answers, and Save waits for it. Verify: `CalendarEditorPopoverTests`, `CalendarPopoverActionTests`, `CalendarPointerTests` (one click still shows details with no delay added).
- [ ] 2.3 Fields an existing event adds: Show as (Busy, Free, and Tentative or Out of Office only when the calendar supports them), alerts Halo cannot describe as a fixed row "Other alert", and a Calendar menu limited to what the event may move to. `EventKitCalendarFields` and `CalendarInfo` gain `supportedAvailabilities`, read from `supportedEventAvailabilities`; with none supported the row is hidden and the field is never written. The Repeat row shows `RecurrenceSummary` as text until slice 4. Verify: `CalendarEventEditorTests`; `CalendarStoreWriteTests`: an unsupported alert survives a title change.
- [ ] 2.4 Conflicts (D14): the line, Use Newer Version and Keep Mine. If the event is deleted while the editor is open, show "This event was deleted in another app." and only Close. If access is lost, use the popover's existing access message. Verify: `CalendarEditorConflictTests`, all three cases, and Keep Mine after a second change elsewhere asks again.
- [ ] 2.5 Update the hidden, today and search views through `pending` when the calendar or day changes. Verify: `CalendarPendingTests`: an event moved to a hidden calendar leaves the grid and the toast says so.
- [ ] 2.6 Snapshots: `calendar-editor-edit`, `-edit-repeating`, `-edit-loading`, `-conflict`, `-deleted`, `calendar-span-question`, `calendar-span-question-split`, `calendar-guests-question`, `calendar-popover-event-edit`. Docs: README, CLAUDE.md, DESIGN.md. Verify: `make snapshots ONLY=calendar-`, then look at every image; `make docs-check`.

  State: Use Newer Version, Keep Mine and the deleted line are built; the model halves are tested.

  State: Show as and the kept "Other alert" row are built. The Calendar menu lists every writable calendar.

  State: Edit is in the popover, menus, double-click and an accessibility action.

## Slice 3. Drag on the grid

Useful alone: creating, moving and resizing by hand, the way Apple Calendar works.

- [ ] 3.1 Spike (D17): `DragGesture` on blocks and empty hours in a Debug build. Check a horizontal swipe, a vertical scroll, a single click, a double-click and the context menu. Record the choice in `design.md`. Verify: the note is there; no spike code remains.
- [x] 3.2 `Packages/HaloCore/Sources/HaloCore/Calendar/CalendarDragMath.swift`, pure: `create(from:to:)`, `move(_:byMinutes:days:)`, `resize(_:edge:to:)`, `toAllDay`, `toTimed(at:)`, all snapping to 15 minutes and following D15. Verify: `CalendarDragMathTests`: both clock changes, an event over midnight, a drag up creates the same range as a drag down, resizing past the other edge stops at 15 minutes, a multi-day all-day event keeps its length.
- [ ] 3.3 Drag empty hours to create: the draft grows with the pointer and the editor opens on release. A drag under 3 pt is a click. Verify: `CalendarDragTests`.
- [ ] 3.4 Move: drag the block across hours and days, and to and from the all-day strip; in the strip, drag by days; a drop on the day header makes it all-day when the strip has no height; in Month, drag a pill to another day and keep its time. The moving block is overlay state, not `pending` (D17). The original stays at half tint, the moving block shows the new time range. At the top and bottom edges the grid scrolls by itself. Days off screen are reached with the keyboard or the editor, not by dragging to the side. Escape cancels. Verify: `CalendarDragTests`: one drag is one write, no diff runs while the pointer moves, a drop on the same slot writes nothing, protected events do not move, Escape writes nothing.
- [ ] 3.5 Resize: 6 pt zones at the top and bottom of a block at least 24 pt tall, with the resize pointer; shorter blocks get the bottom edge only. The date cannot leave the day by resizing except past midnight at the bottom edge. Verify: `CalendarDragTests`.
- [ ] 3.6 A change from another device during a drag: keep the drag, then D7's compare decides on drop. Under Reduce Motion the snap back has no movement. Verify: `CalendarDragTests`, `CalendarMotionTests`.
- [ ] 3.7 Snapshots: `calendar-week-drag-create`, `-drag-move`, `-drag-resize`, `-drag-all-day`, `calendar-month-drag`. Docs: README, CLAUDE.md, DESIGN.md. Verify: look at every image; run the opt-in `CalendarPerformanceTests` on an idle Mac and record that a drag step stays under 8 ms at p95.

## Slice 4. Repeats

Useful alone: events that repeat can be made and changed in Halo.

- [x] 4.1 `Packages/HaloCore/Sources/HaloCore/Calendar/CalendarRepeatChoice.swift`: the seven choices and three ends of the spec, to and from `RecurrenceRuleValue`; anything else is `.custom`. Verify: `CalendarRepeatChoiceTests`: each choice there and back, the last weekday of the month stays custom.
- [ ] 4.2 `EventKitBackend`: make one `EKRecurrenceRule` from a `RecurrenceRuleValue`; replace rules only when `.recurrence` is in `changedFields`. Add the case to the probe in 1.1. Verify: `CalendarMappingTests`.
- [ ] 4.3 Repeat and End Repeat rows in the editor (End Repeat only when it repeats). On an existing event a repeat change skips the question and applies to the series (D10). On a single event there is no question and Undo removes the repeat. Verify: `CalendarEventEditorTests`, `CalendarWriterTests`.
- [ ] 4.4 Snapshots: `calendar-editor-repeat`, `-repeat-end`, `-repeat-custom`. Docs: README, CLAUDE.md. Verify: look at every image.

  State: built; model tested.

## Slice 5. Faster entry

Useful alone: most events can be added without touching a date field.

- [x] 5.1 `Packages/HaloCore/Sources/HaloCore/Calendar/QuickEventParser.swift`: `parse(_:now:resolver:) -> QuickEvent?` with `title`, `start`, `end`, `isAllDay` and `phrases: [Range<String.Index>]`. It takes one date phrase and one time, range ("3 to 4:30", "6-7pm") or length ("for 30 min"). Meaning comes from `DateResolver`; nothing is duplicated from it. Verify: `QuickEventParserTests`, at least 40 phrases, with these not read as times: "Sprint 4 to 5 review", "Room 12", "Version 2.1", "1:1 with Jon", "May the fourth plan".
- [ ] 5.2 The line under the title of a new event (D19), read out by VoiceOver, applied by Tab, Return or a click. After applying, a second Return saves. Verify: `CalendarEventEditorTests`: nothing changes without accepting.
- [ ] 5.3 Duplicate (⌘D, Event menu, context menu): a copy at the same time, as a draft in the editor, without guests and without the repeat. Verify: `CalendarWriterTests`.
- [ ] 5.4 Nudges (⌃⌥ arrows; 15 minutes, a day) joined into one save (D18), and the four accessibility actions. For a repeating event the question comes once, after the last press. Verify: `CalendarNudgeTests`: four presses make one write and one Undo step, no effect while VoiceOver runs, Escape before the save cancels.
- [ ] 5.5 Bind ⌘D and the arrows in `LibraryShortcuts`, and add their five Event menu items (D18), off with no changeable event selected and while a text field has focus; no reserved row for this change remains. Verify: `LibraryShortcutsTests`, `ShortcutCollisionTests`.
- [ ] 5.6 Snapshots: `calendar-editor-quick`, `calendar-week-nudge`. Docs: README chords, CLAUDE.md, the website line about typing an event. Verify: look at every image; `make site-check`.

  State: built; the rows are bound and the items exist only when `CalendarEditing.isAvailable`.

  State: built; `CalendarSectionEditingTests` covers one write for four presses, VoiceOver and presses that cancel out, `CalendarUndoOrderTests` Undo, Redo and Delete before the save.

  State: built; no test of its own.

  State: built; the model, Return and Tab are tested.

## Checks a person must do

Use a signed build and a throwaway iCloud calendar named "Halo Sync Test". Never test on real events. Delete the calendar afterwards.

- [ ] P1 (slice 1, before editing is switched on) Run the probe of 1.1 with "Halo Sync Test" in an account you use, not "On My Mac": `open build/DerivedData/Build/Products/Debug/Halo.app --args -HaloCalendarWriteProbe /tmp/halo-calendar-probe.json`.
- [ ] P2 (slice 1) Add, delete, undo and redo in Halo. Apple's Calendar on the Mac and on an iPhone show the same. Delete and quit at once: the event is gone in Calendar. An all-day event that repeats every day until a day has its last event on that day on the iPhone too.
- [ ] P3 (slice 1) A Mac that granted Calendar to an older Halo is not asked by macOS again, and Halo shows its own sheet before the first change.
- [ ] P4 (slice 2) Edit one occurrence, then all future ones, of a weekly event; compare with Calendar. Edit the same event on the iPhone while Halo's editor is open: Halo reports it.
- [ ] P5 (slice 2) With test addresses the owner supplies only: change and delete an event with a guest on iCloud and on Google. Record whether the guest was told.
- [ ] P6 (slices 2 and 3) Wi-Fi off: change and move an event, then Wi-Fi on: it syncs. Remove Calendar access during an edit: Halo says so and writes nothing.
- [ ] P7 (slices 3 and 5) Drag with a trackpad and a mouse, including swiping between weeks. Full VoiceOver pass: add, edit, move and delete without a pointer. With Control and Option as the dictation key, nudge an event: it moves and no dictation is kept.

P1 is the only one that editing waits for. None of them holds a merge or a release: a release without P1 ships with the calendar read only. The rest follow the release as a list.
