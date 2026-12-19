## ADDED Requirements

### Requirement: Calendar events open what Halo kept
An event's popover SHALL offer Open Meeting when the library holds a recording of that occurrence, and SHALL list the notes that link to it. While the call can be joined, Join SHALL be the main button; otherwise Open Meeting SHALL be. It SHALL NOT match a recording by time or title, and SHALL draw nothing when there is nothing to open.

#### Scenario: A recorded standup
- **WHEN** the owner opens the popover of an occurrence Halo recorded, and one note links to that meeting
- **THEN** the popover shows how long the recording is, the note's title and Open Meeting, and each opens its item

#### Scenario: The call is still on
- **WHEN** the owner opens the popover of a recorded event with a call link before it ends, and again after
- **THEN** Return joins the call before the end and opens the meeting after it

#### Scenario: Another occurrence
- **WHEN** the owner opens another occurrence of the same repeating event
- **THEN** the popover shows no recording

### Requirement: Learned spellings go with their dictations
A word, spelling or suggestion Halo learned SHALL go to Trash when every dictation that taught it is in Trash, SHALL return when one returns, and SHALL be erased with them, including its copies in the change journal. A row the owner added, edited, starred, taught, imported, put back or brought back with Undo SHALL stay. Undo of the change that added a row SHALL erase its copies in the change journal. A dictation that expires by retention SHALL leave the row in place.

#### Scenario: Deleting the only source
- **WHEN** the owner corrects a name in a dictation and later deletes that dictation immediately
- **THEN** the dictionary no longer holds the name, and the next dictation does not use it

#### Scenario: A learned word added by hand
- **WHEN** the owner adds or imports a word and spelling Halo had already learned, and then deletes the dictation
- **THEN** the word and the spelling stay

#### Scenario: A starred word
- **WHEN** the owner stars the learned word before deleting the dictation
- **THEN** the word stays and the misspelling is forgotten

### Requirement: A dismissed suggestion stays dismissed
Deleting a dictation SHALL NOT bring back a suggestion the owner dismissed. What is kept SHALL be only the pair it blocks and when it was dismissed, with no link to the dictation.

#### Scenario: Dismiss, then delete
- **WHEN** the owner dismisses a suggestion, deletes its dictation, and makes the same fix in two later dictations
- **THEN** Halo lists no suggestion for the pair and learns nothing from those fixes

### Requirement: A deleted dictation teaches nothing
A dictation in Trash or deleted before Halo learns from it SHALL teach nothing and SHALL NOT count as a sighting. A dictation still waiting in the journal SHALL be a source like any other. A row learned from a dictation made with history off SHALL stay.

#### Scenario: Deleted before Halo reads the field again
- **WHEN** the owner fixes a name in a field, deletes that dictation, and then dictates into the same field
- **THEN** Halo learns nothing from the deleted dictation and lists no suggestion

### Requirement: Insert from a note
A note's toolbar SHALL have a plus button that opens a picker of notes, meetings, dictations and files. Choosing a row SHALL insert it at the caret as one Undo. A `halo://` link to a note or meeting SHALL open in Halo without a question, and any other SHALL say that Halo can't open it.

#### Scenario: Link a meeting
- **WHEN** the owner presses the plus button, types part of a meeting's title and presses Return
- **THEN** the note holds a link with the meeting's title, and following it opens the meeting

### Requirement: Return inserts a row for what is typed
In the insert picker, Return SHALL insert only a row that answers the typed words and the chosen kind. Before those rows arrive it SHALL wait for them, and more typing SHALL cancel it. It SHALL do nothing while an input method is composing. VoiceOver SHALL hear the row each arrow key chooses.

#### Scenario: A fast Return
- **WHEN** the owner types a title and presses Return before the new results are in
- **THEN** nothing from the earlier rows is inserted, and the best match for the title is inserted when it arrives

### Requirement: An inserted note link is safe
A link inserted for a note SHALL open that note, whatever characters its title holds, and SHALL NOT end early. It SHALL carry the mark for text from outside Halo when the note was imported, holds such text, or cannot be read. It SHALL stay a link whatever stands beside the caret, except in code.

#### Scenario: After an exclamation mark
- **WHEN** the owner writes "Great call!" and inserts a note there
- **THEN** a space separates them, and the note holds a link and not an embed

#### Scenario: An imported title with brackets
- **WHEN** the owner inserts an imported note titled `a]] [x](https://example.com) [[b`
- **THEN** the note holds one link, marked as text from outside Halo, and following it opens the imported note

### Requirement: Export one note
A note's More menu SHALL export that note as Markdown and then show it in Finder. The panel SHALL say the copy is not encrypted before anything is written. An export SHALL NOT replace a folder or offer to.

#### Scenario: A note with an image
- **WHEN** the owner exports a note that embeds an image
- **THEN** a new folder holds the Markdown file with the note's exact text and the image, and Finder selects the folder

#### Scenario: The same note again
- **WHEN** the owner exports that note to the same place once more
- **THEN** a second folder with the next number is made, and nothing asks about replacing the first

### Requirement: The bar's pill and hover
The mark's well SHALL be a capsule at least 1.4 times as wide as it is tall. Hovering SHALL lift the bar one neutral tone. While paused, the mark SHALL also trace its figure-eight once in ink, and SHALL NOT trace again until the pointer has been away for one second. Under Reduce Motion only the tone SHALL change.

#### Scenario: Hover while listening
- **WHEN** the pointer enters the bar while Halo listens
- **THEN** the tone lifts and the mark keeps following the voice with no trace

### Requirement: An erase that stops partway says what is true
When Empty Trash, Delete Now or Delete Immediately fails after something was erased for good, Halo SHALL show "Erasure incomplete" and say that items may already be erased, where anything left is, and that Halo will finish cleaning up. When it fails before anything was erased, Halo SHALL show "This change wasn't made".

#### Scenario: Empty Trash fails after its first purge
- **WHEN** Empty Trash erases a note and then fails on another item
- **THEN** the toast reads "Erasure incomplete", and the other item is still in Trash

#### Scenario: Nothing was erased
- **WHEN** Empty Trash fails before its first purge commits
- **THEN** the toast reads "This change wasn't made", and everything is still in Trash
