# Spec Delta: personalization-settings

## Purpose

Defines the Dictionary and Snippets panes in Settings, import from other tools, Undo of every edit, the learning and screen-name switches, the boosting model line, the Teach Halo shortcut row, the Privacy, Models and About rows, the Settings window width, and how each new screen is rendered for review.

## ADDED Requirements

### Requirement: The Dictionary pane manages every word
Settings SHALL have a Dictionary pane after Dictation laid out as a header, a table and a footer, with the table as its only scroll view. The header SHALL show, in every state, a search field, an All and Learned filter, Add, Import… and a menu with Clear Learned Words… and Delete All Words…, each confirmed. The table SHALL list each entry's star, word, aliases under Sounds like, source and use count, sorted by use by default, with Remove and inline editing.

#### Scenario: Search
- **WHEN** the user types "sio" in the search field
- **THEN** the list shows entries whose word or alias contains "sio", ignoring case and accents

#### Scenario: Star
- **WHEN** the user stars "Siobhan"
- **THEN** the star's hint says "Starred words are listened for first.", the change is journaled, and "Siobhan" is placed before unstarred entries in the next dictation's boost vocabulary

#### Scenario: Explicit alias on a common word
- **WHEN** the user saves the sounds-like "sequel" for "SQL"
- **THEN** the row says "Halo will write “SQL” every time you say “sequel”."

### Requirement: The Learned filter shows suggestions and what Halo learned
The Learned filter SHALL list learn candidates first, each with Add and Dismiss, then learned entries newest first with the date and how each was learned.

#### Scenario: Suggestion dismissed
- **WHEN** the Learned filter lists the suggestion "Shivon → Siobhan, seen once" and the user chooses Dismiss
- **THEN** the suggestion leaves the list and is never learned

### Requirement: The Dictionary pane has a real empty state
With no entries, the Dictionary pane SHALL keep its header and show a title, one sentence, an Add Word action and a footnote naming the Add to Halo Dictionary Service.

#### Scenario: Empty dictionary
- **WHEN** the dictionary has no entries
- **THEN** the pane shows the header with Import…, "Teach Halo your words.", the sentence "Halo spells the names and terms you add here, in every app.", and an Add Word button, and no table rows

### Requirement: Learning and screen-name switches
Settings › Dictation SHALL have a Learning section with "Learn from my corrections" (on by default) and "Use names on screen" (on by default), each with a footnote that says exactly what Halo reads and that nothing read is kept unless it ends up in the dictated text, and Reset Settings SHALL restore both defaults without deleting dictionary words or snippets.

#### Scenario: Screen names off
- **WHEN** the user turns off Use names on screen
- **THEN** the next dictation's context read requests no window title, nearby text for names or thread

#### Scenario: Reset Settings
- **WHEN** the user resets settings in Advanced
- **THEN** both switches are on again and every dictionary word and snippet is still there

### Requirement: The boosting model line states its state and its download leaves the Mac
When the dictionary has at least one entry, the Dictionary pane's footer SHALL show the word-boosting model's state from the model store and the speech service (not downloaded, downloading with percent, checking, failed, starting, ready, could not start), and its Download action SHALL say that the 103 MB download comes from Hugging Face and leaves this Mac.

#### Scenario: Ready
- **WHEN** the boosting model is installed and loaded
- **THEN** the line says "Listens for up to 50 of these words in English dictation."

#### Scenario: Service failed
- **WHEN** the speech service reports the boosting model failed to load
- **THEN** the line says "Word boosting could not start. Spelling still applies." and Diagnostics reports `boosting=failed`

### Requirement: The Snippets pane manages every snippet
Settings SHALL have a Snippets pane with the same header, table and footer layout: a list of triggers, the first line of each expansion and use counts, Add, Remove, an edit sheet with a trigger field, an expansion editor with a character count, an Insert Variable menu for Date, Time and Clipboard, a live preview and a duplicate-trigger check that uses the same key as the store, Import…, and a real empty state with an Add Snippet action.

#### Scenario: Preview
- **WHEN** the expansion is "Booked for {date}"
- **THEN** the sheet previews the text with today's date

#### Scenario: Expansion too long
- **WHEN** the expansion passes 4,000 characters
- **THEN** the count shows the overflow and Save is disabled

### Requirement: Editable settings rows support one-click editing
An eligible Dictionary or Snippets entry SHALL show a neutral hover highlight. One plain click on the row or Return on one selected entry SHALL open its existing editor. Dictionary editing SHALL stay inline and Snippets editing SHALL open in a sheet. Modifier selection, context actions and embedded controls SHALL retain their own behavior. Merely opening an editor SHALL make no storage write.

#### Scenario: Open the correct editor after sorting or filtering
- **WHEN** the user sorts or filters the table, hovers over an editable entry and clicks it once
- **THEN** the visible row highlights and the existing editor opens with that entry's values

#### Scenario: Selection and row controls remain independent
- **WHEN** the user uses Command-click or Shift-click, opens a context menu, or clicks Star, Add or Dismiss
- **THEN** the requested selection, menu or button action occurs without opening an editor

#### Scenario: Click while a dictionary edit is in progress
- **WHEN** a dictionary draft or inline edit is open and the user clicks another entry
- **THEN** the open draft remains available with its current text until it is saved or cancelled

### Requirement: Import from plain text, CSV, TSV and Text Replacements
The Dictionary and Snippets panes SHALL import plain text, CSV or TSV files of at most 3 MiB (3,145,728 bytes) and 1,000 rows, and the Snippets pane SHALL also import the Text Replacements property list from System Settings. Any other format SHALL be refused with a message naming the formats Halo can import. Halo SHALL read only regular files and enforce the file size limit on the file it opens, including if the file grows during the read.

#### Scenario: File exceeds the byte limit
- **WHEN** the selected file exceeds 3,145,728 bytes at open or during the read
- **THEN** the pane reports the file size limit and writes nothing to the library

#### Scenario: Text Replacements from System Settings
- **WHEN** the user imports a "Text Substitutions.plist" with the shortcut "omw" and the phrase "On my way!"
- **THEN** the sheet offers one snippet, and Import adds the trigger "omw" with that expansion

#### Scenario: Too many rows
- **WHEN** the file has 1,500 rows
- **THEN** the sheet says Halo imports up to 1,000 at a time and that importing the file again adds the rest, and nothing is written until the user confirms the first 1,000; the 1,000 counts only rows that are new, so a second import of the same file adds the next 500

### Requirement: Import format follows the file extension
Halo SHALL read a `.csv` file as CSV and a `.tsv` or `.tab` file as TSV. Any other dictionary file SHALL be a plain-text list with one entry per line, commas kept, unless a line has a tab. A plain-text snippet file SHALL be read as CSV, because a snippet needs two columns.

#### Scenario: Plain-text word list with a comma
- **WHEN** the user imports a `.txt` dictionary file whose line is "Acme, Inc."
- **THEN** the sheet offers one word, "Acme, Inc.", and no sounds-like spelling

### Requirement: Import is confirmed and undoable
Import SHALL recognize an optional header row, treat two dictionary columns as a wrong spelling and its right spelling, skip duplicates, empty rows and over-length rows with counts, show a confirmation sheet with those counts before writing, and write one undoable change set per import.

#### Scenario: Wispr-style CSV
- **WHEN** the user imports a CSV whose header is "word" followed by 120 words, 3 of which are already in the dictionary
- **THEN** the sheet says 117 words will be added and 3 are already in the dictionary, and Import adds 117 entries with source Imported

#### Scenario: Corrections CSV
- **WHEN** the user imports a two-column CSV row "c thirty, calendly.com/call/30-mins"
- **THEN** "calendly.com/call/30-mins" is an entry with the alias "c thirty"

#### Scenario: An import preview is replaced or its window closes
- **WHEN** an old Dictionary or Snippets import confirmation is handled after its preview was replaced or the Settings window closed
- **THEN** the old action neither writes rows nor dismisses a replacement preview, and only the current preview can confirm its own rows

#### Scenario: A file picker finishes after its import request is stale
- **WHEN** a Dictionary or Snippets file picker returns after Settings closes or after a newer picker starts in the same pane
- **THEN** the old picker cannot create or replace a preview

#### Scenario: A refusal replaces an earlier refusal
- **WHEN** an earlier import refusal is dismissed after a replacement refusal is presented, even with the same text
- **THEN** the replacement refusal remains visible until its own dismissal

### Requirement: Every edit in the panes can be undone
Each committed change in the Dictionary and Snippets panes SHALL register an action with the window's undo manager that undoes its change set through the journal, named by the change ("Undo Add Word", "Undo Import Words", "Undo Edit Snippet").

#### Scenario: Command-Z after a remove
- **WHEN** the user removes a snippet and presses Command-Z in the Settings window
- **THEN** the snippet is back

### Requirement: Shortcut and Privacy rows
Settings › Dictation SHALL list "Teach Halo the selected word" among the recordable shortcuts with no default chord. Settings › Privacy SHALL state that dictionary words, snippets and learned spellings are kept in the encrypted library, and that names and text read on screen are used for that dictation only and not kept unless they end up in the dictated text.

#### Scenario: Privacy line
- **WHEN** the user opens Settings › Privacy
- **THEN** the On this Mac list includes the personalization line

### Requirement: Models and About rows
Settings › Models SHALL list the word-boosting model with its size, revision and verified hallmark, unchecked until the user chooses it, and About SHALL show its CC-BY-4.0 attribution.

#### Scenario: Not downloaded
- **WHEN** the user opens Settings › Models and the boosting model is not downloaded
- **THEN** its row is labelled "Word boosting (Parakeet CTC 110M)" and its checkbox is unchecked

### Requirement: Every Settings tab fits the window
The Settings window SHALL be wide enough to show every toolbar tab without an overflow menu, with its width taken from the design tokens. Today it shows eight tabs (General, Dictation, Dictionary, Snippets, Models, Privacy, Advanced, About); Always-on gets its pane only when its feature ships (QA DIAG-7), and the 720 point width still fits that ninth tab.

#### Scenario: Toolbar
- **WHEN** the Settings window opens
- **THEN** every tab is visible in the toolbar

### Requirement: New screens render for review in light and dark
Every new pane, sheet, alert, state, marker and notice of this change SHALL be registered as a whole-window snapshot entry, with sheets and alerts attached to their parent window, and render in light and dark through `make snapshots`, with the ground running under the toolbar with no band, no hairline the system would not draw, generous side insets, and nothing gold except a verified hallmark.

#### Scenario: Snapshot run
- **WHEN** `make snapshots` runs on an awake, unlocked session
- **THEN** it writes light and dark PNGs for every entry this change registers and reports every window as key
