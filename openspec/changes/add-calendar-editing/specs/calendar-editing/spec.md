# Spec Delta: calendar-editing

## Purpose

Defines how Halo adds, changes, moves and deletes events in the Mac's calendars: the choice a person makes first, what is asked, what can be undone, and what Halo never changes.

## ADDED Requirements

### Requirement: A typed event is not lost
An editor with unsaved changes SHALL keep them when the window is covered, a question is cancelled, or the person leaves Calendar and returns, until Save, Cancel, lost access or the window closes.

#### Scenario: Copy an address from another app
- **WHEN** the person types a title, switches to another app that covers Halo and comes back
- **THEN** the editor shows again with the title, and nothing was written

### Requirement: Changes are off until allowed
Halo SHALL NOT write to any calendar until the person has chosen Allow Changes in the one-time sheet or turned on "Add and change events" in Settings › Calendar. The sheet SHALL say that the calendar's account syncs the change and that invited people may get an update.

#### Scenario: First new event
- **WHEN** editing is off and the person chooses New Event
- **THEN** the sheet appears before the editor, and nothing is written

#### Scenario: Not Now
- **WHEN** the person chooses Not Now after dropping a moved event
- **THEN** the block returns to its place, the calendar is unchanged and editing stays off

### Requirement: The editor names where the event is saved
The editor SHALL show the account and calendar a save goes to, or that it stays on this Mac for a local account, and SHALL update it when the calendar changes.

#### Scenario: iCloud calendar
- **WHEN** the person picks the iCloud calendar Work
- **THEN** the footer reads "Saves to iCloud · Work"

### Requirement: Add an event
Halo SHALL offer New Event from the header, the Event menu, ⌥⇧⌘N, the Command-K palette and a double-click on empty time. A draft block SHALL follow the fields. The event SHALL be written only on Save.

#### Scenario: Cancel
- **WHEN** the person fills the editor and presses Escape
- **THEN** the draft block disappears and no write was made

#### Scenario: Save
- **WHEN** the person saves "Lunch" at noon on a writable calendar
- **THEN** the event is in that calendar, the block stays in place without a jump, and a toast offers Undo

### Requirement: Delete waits for Undo
Deleting SHALL hide the event at once and SHALL write the removal after 10 seconds (20 when notices are set to stay longer or until closed), or earlier when the window closes, editing is turned off or Halo quits. Undo before the write SHALL leave the event untouched.

#### Scenario: Undo a repeating event with guests
- **WHEN** the person deletes one and chooses Undo after 5 seconds
- **THEN** the event shows again and the calendar never received a change

#### Scenario: Delete all future events
- **WHEN** the person deletes the third occurrence of a weekly event with All Future Events
- **THEN** the third and every later occurrence disappear at once, the first two stay, and Undo within the wait brings them all back

#### Scenario: Quit
- **WHEN** the person quits 3 seconds after deleting
- **THEN** the removal is written before Halo ends

#### Scenario: Delete right after a nudge
- **WHEN** the person presses ⌃⌥↓ and deletes the event before the move is saved
- **THEN** the move is dropped, the event stays hidden and only the removal is written

### Requirement: Change only what was changed
A save SHALL write only the fields the person changed, to exactly the occurrence shown. Alerts, repeat rules and other values Halo cannot show SHALL keep their values.

#### Scenario: Title of the third occurrence
- **WHEN** the person renames the third occurrence of a weekly event for Only This Event
- **THEN** only that occurrence has the new title

#### Scenario: Location alert
- **WHEN** an event with an alert Halo cannot describe gets a new title
- **THEN** that alert is still there

### Requirement: Repeating events ask
Changing or deleting a repeating event SHALL ask "Only This Event" or "All Future Events" ("All Events" on the first occurrence). When the choice cannot be undone, the question SHALL say so.

#### Scenario: Split a series
- **WHEN** the person moves the fourth occurrence and the sheet is open
- **THEN** choosing All Future Events is described with "This can't be undone in Halo." and adds no Undo entry

### Requirement: Never overwrite a newer change
Before every write, Undo and Redo, Halo SHALL re-read the event. If a field it is about to write has changed, or the event is gone, Halo SHALL write nothing and say so. It SHALL never recreate an event that was deleted elsewhere by saving it.

#### Scenario: Edited on another device
- **WHEN** the event's time changed elsewhere while its editor was open and the person saves another time
- **THEN** the editor stays open and offers Use Newer Version and Keep Mine

#### Scenario: Undo after a change elsewhere
- **WHEN** the person undoes a move and the event was moved in Calendar since
- **THEN** nothing is written and the toast says nothing was undone

### Requirement: Undo and Redo
Every change except a split series SHALL be undoable from its toast and from Edit › Undo, and redoable, until the window closes, access is lost or editing is turned off. A written delete SHALL be undoable only for an event without a repeat and without guests.

#### Scenario: Move, undo, redo
- **WHEN** the person drags an event an hour later, undoes and redoes
- **THEN** the event is at the old time and then at the new time, with one menu step each

#### Scenario: Undo right after a change
- **WHEN** the person adds "Lunch", presses ⌃⌥↓ and chooses Undo before the move is saved, or while it is
- **THEN** the event is where it was before the press, and "Lunch" is still in the calendar

#### Scenario: Undo an added series that Halo shortened
- **WHEN** the person adds a daily event, deletes All Future Events from its third day and then chooses Undo
- **THEN** the first two days go too, and nothing says that another app changed the event

### Requirement: Protected events
Events on read-only calendars, birthdays, holidays, Siri suggestions, invitations and Halo's own items SHALL offer no Edit, Delete, drag or resize.

#### Scenario: Invitation
- **WHEN** the person drags an event someone else organizes
- **THEN** it does not move, and its details still offer Reply in Calendar

### Requirement: Drag to create, move and resize
Dragging empty hours SHALL create a draft of that length. Dragging a block SHALL move it, and dragging its top or bottom edge SHALL resize it, in 15 minute steps, with the new time shown. Escape SHALL cancel. One drag SHALL make at most one write.

#### Scenario: Across a clock change
- **WHEN** a 9:00 to 10:00 event is moved from the day before a clock change to the day after
- **THEN** it runs 9:00 to 10:00 there

#### Scenario: Escape
- **WHEN** the person presses Escape while dragging
- **THEN** the block returns and nothing is written

### Requirement: Make and change a repeat
The editor SHALL offer Never, Every Day, Every Weekday, Every Week, Every 2 Weeks, Every Month and Every Year, with an end of never, on a date or after a number of times. A rule Halo cannot offer SHALL show as its summary and be kept unless the person picks another.

#### Scenario: Last day
- **WHEN** a 10:00 event repeats every day and ends on December 12
- **THEN** the last event is at 10:00 on December 12

#### Scenario: Custom rule kept
- **WHEN** an event repeats on the last weekday of the month and the person changes only its title
- **THEN** its repeat rule is unchanged

### Requirement: Typed sentences are confirmed
Halo SHALL show the date and time it read in a new event's title and SHALL apply them only when the person accepts. It SHALL NOT use a model or the network.

#### Scenario: Lunch tomorrow at noon
- **WHEN** the person types "Lunch with Jon tomorrow at noon" and presses Tab
- **THEN** the title is "Lunch with Jon" and the event is tomorrow, 12:00 PM to 1:00 PM

#### Scenario: A title that needs its date
- **WHEN** the person types "Prep for Monday" and presses Tab
- **THEN** nothing was offered and the title is unchanged

#### Scenario: A day and a time joined by a dash
- **WHEN** the person types "Dentist Jan 5 - 2pm"
- **THEN** Halo offers January 5, 2:00 PM to 3:00 PM

### Requirement: Keyboard and VoiceOver
Delete, ⌘D and ⌃⌥ arrows SHALL delete, duplicate and nudge the selected event. Nudges in quick succession SHALL be one write and one Undo step. While VoiceOver runs, the ⌃⌥ chords SHALL do nothing and each changeable block SHALL offer Edit, Delete and the moves as actions.

#### Scenario: Four nudges
- **WHEN** the person presses ⌃⌥↓ four times quickly
- **THEN** the event is one hour later after one write

#### Scenario: Another event
- **WHEN** the person nudges one event, selects another and presses ⌃⌥↓ at once
- **THEN** each event moves 15 minutes

#### Scenario: New event after a nudge
- **WHEN** the person nudges a repeating event and presses ⌥⇧⌘N at once
- **THEN** the question about the repeating event comes first, and the new event opens after the answer

### Requirement: Event text stays out of the library, toasts and logs
Halo SHALL NOT store event details it writes in its library, and SHALL NOT put titles, places, notes, links or names in a toast or a log line.

#### Scenario: Failed save
- **WHEN** an account refuses an event
- **THEN** the log holds an action and a reason code only
