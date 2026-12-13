## MODIFIED Requirements

### Requirement: Read-only dictation view

When the App returns no item view for a dictation, the window SHALL show a read-only view with the preview as title, a metadata line (kind, date and time), the saved text resolved by the same rule as Copy in the human reading style inside the 680 pt measure, leading-aligned and selectable, and a Copy button. Notes and meetings SHALL have no built-in item view.

#### Scenario: Open a dictation
- **WHEN** a dictation is selected in Timeline and Return is pressed
- **THEN** the detail shows that dictation's saved text using the same precedence as Copy, and the toolbar shows a back button

### Requirement: Dictation previews

A dictation row SHALL be titled with the first line of its saved text using the same precedence as Copy, trimmed and cut to 120 characters, in Timeline, List, Calendar cells, search results and the item view. The library row query SHALL still select no transcript text. Previews SHALL be read separately for the rows shown.

#### Scenario: Distinct rows
- **WHEN** two dictations with different text are shown on Home
- **THEN** their rows have different titles, each the start of its own text

### Requirement: Copy dictations

Edit › Copy (Command-C) and a context-menu Copy on one or more selected dictation rows SHALL copy their available text in row order, joined by one blank line, to the general pasteboard as a normal copy. The successfully copied rows SHALL confirm by motion without a toast. VoiceOver SHALL hear "Copied" (or "Copied <n> dictations") after the pasteboard accepts the write.

#### Scenario: Copy two rows
- **WHEN** two dictation rows with available text are selected in Timeline and Command-C is pressed
- **THEN** the pasteboard holds both texts in row order separated by a blank line, and VoiceOver hears "Copied 2 dictations"

#### Scenario: Pasteboard refusal
- **WHEN** the pasteboard refuses a requested row or detail copy
- **THEN** Halo does not show or announce a new copy confirmation

#### Scenario: Selection changes before Copy runs
- **WHEN** the row selection changes after the Copy command becomes available
- **THEN** the command copies only the current selection's available dictation text in its current row order

### Requirement: Row Copy and Command-F

Copyable rows SHALL show the Copy icon at the trailing edge on hover or focused selection and expose Copy to VoiceOver. Dictation detail SHALL use the same icon. The icon SHALL cross-fade to a checkmark for two seconds from that dictation's latest successful copy while retaining the row's time. Command-F in collections, search results and the Dictations list SHALL focus toolbar search. Item views SHALL leave Command-F to Find in Note (add-notes-editor).

#### Scenario: Copy on hover
- **WHEN** the pointer rests on a dictation row in Home and Copy is clicked
- **THEN** the dictation's text is on the pasteboard, the trailing copy icon shows a checkmark for two seconds, and the row's time stays visible

#### Scenario: Copy different rows in quick succession
- **WHEN** the user successfully copies a dictation row and copies another row one second later
- **THEN** the first row's checkmark remains visible for the rest of its own two-second interval
- **AND** the second row's checkmark remains visible for two seconds from the second copy

#### Scenario: Copy existing text while retrying transcription
- **WHEN** a row's existing text is successfully copied during a retry
- **THEN** its trailing slot shows the checkmark for the confirmation interval and resumes the Writing motion if the retry is still running

#### Scenario: Copy repeatedly in dictation detail
- **WHEN** the user copies the displayed dictation twice before the first confirmation expires
- **THEN** the detail icon holds the checkmark for two seconds from the second success and then returns to Copy

#### Scenario: Command-F on Home
- **WHEN** Home Timeline has focus and Command-F is pressed
- **THEN** the toolbar search field is the first responder

## ADDED Requirements

### Requirement: Copy uses the shown dictation text

Copy SHALL use the same text as Dictations detail: a saved correction, then nonblank cleaned text unless the AI edit was undone, then nonblank raw text. Spaces, tabs, carriage returns and line feeds alone count as blank. Nonblank text SHALL keep its original bytes. A blank saved correction SHALL suppress Copy.

#### Scenario: A saved correction replaced the cleaned transcript
- **WHEN** a dictation has a saved correction
- **THEN** Copy in Home, Search and Dictations uses that correction, or leaves the pasteboard unchanged if the correction is blank

#### Scenario: Copy from an undone or legacy cleanup
- **WHEN** a dictation has no correction and the AI edit was undone or the saved cleanup is blank
- **THEN** Copy uses the same nonblank raw text shown in Dictations detail
