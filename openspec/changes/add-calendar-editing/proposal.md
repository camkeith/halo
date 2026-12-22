# Proposal: add-calendar-editing

Plan key: `calendar-edit`. Written against `next-base` at `3b5e97e42`.

## Why

Halo's Calendar shows every event on the Mac but changes none. To add a lunch, move a call or delete an old event, a person has to open Apple's Calendar. The owner asked to add and change events like Apple Calendar.

The reading half shipped in `add-calendar-views`: Day, Week, Month and Year, the now line, live updates and the event popover. That change reserved this name and the write chords. This change is the writing half.

## What changes

1. **Add and delete events.** New Event opens a small editor beside a draft block on the grid. Save writes the event to the calendar the person picks. Delete hides the event at once and writes after 10 seconds, so Undo is exact.
2. **Edit events.** Every field of an ordinary event can be changed. Repeating events ask "Only This Event" or "All Future Events", the two choices EventKit has. If the event changed in another app meanwhile, Halo says so and does not overwrite it.
3. **Drag on the grid.** Drag empty hours to create, drag a block to move it, drag its edge to change its length.
4. **Repeats.** Make an event repeat, change the repeat, or end it.
5. **Faster entry.** Type "Lunch with Jon tomorrow at noon" in the title, duplicate an event, and nudge it with the keyboard.

Each is a slice that merges alone, in that order.

**Undo.** Every change posts a toast with Undo and registers with Edit > Undo and Redo. The few changes EventKit cannot take back say so before they happen.

**Choice and label.** A calendar syncs to its account, such as iCloud or Google, so a change made in Halo leaves the Mac. Halo writes nothing until the person chooses Allow Changes, once. The editor always names the account it saves to. Settings > Calendar has the switch.

## What exists already and is not rebuilt

The time grid in `calendar-time-grid.txt` (hour gutter, columns, all-day strip, overlap layout, now line, zoom, keyboard, VoiceOver) is done. No branch holds any EventKit write code, so nothing is ported.

## Out of scope

- Inviting people, replying to invitations, travel time and attachments. EventKit has no API for them on macOS. Open in Calendar stays the way.
- New, renamed or recolored calendars; Reminders; ICS files; printing.
- Copy and paste of events (Duplicate covers it) and Option-drag to copy.
- Default duration and default alert settings. A new event is 60 minutes with no alert, and the editor shows both.
- Ask or an agent changing events (`agent-tools`). It can call `CalendarWriter` later with its own approval.
- Record When It Starts and one shared event store with meetings (`meeting-calendar`).

## Impact

- **Code:** `App/Calendar/`, `Packages/HaloCore/Sources/HaloCore/Calendar/`, the shortcut table, the Event menu, Settings > Calendar, quit handling in `AppDelegate`.
- **Data:** no table and no migration. Undo lives in memory. Event text is never written to the library or a log.
- **Privacy text:** the calendar permission sentence, the Privacy Policy (with a new entry under "What leaves your Mac"), the Terms, the meeting setup step and the website now say that Halo changes events when allowed.
- **Dependencies:** none added. No model, no GPU.
