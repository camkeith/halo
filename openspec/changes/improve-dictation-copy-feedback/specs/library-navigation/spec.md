## MODIFIED Requirements

### Requirement: Copy dictations

Edit › Copy (Command-C) and a context-menu Copy on one or more selected dictation rows SHALL copy their available text (cleaned, else raw) in row order, joined by one blank line, to the general pasteboard as a normal copy. The successfully copied rows SHALL confirm by motion without a toast. VoiceOver SHALL hear "Copied" (or "Copied <n> dictations") after the pasteboard accepts the write.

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

Copyable rows SHALL show the Copy icon at the trailing edge on hover or focused selection and expose Copy to VoiceOver. Dictation detail SHALL use the same icon. Successful copies SHALL cross-fade the icon to a checkmark for two seconds from the latest success while retaining the row's time. Command-F in collections, search results and the Dictations list SHALL focus toolbar search. Item views SHALL leave Command-F to Find in Note (add-notes-editor).

#### Scenario: Copy on hover
- **WHEN** the pointer rests on a dictation row in Home and Copy is clicked
- **THEN** the dictation's text is on the pasteboard, the trailing copy icon shows a checkmark for two seconds, and the row's time stays visible

#### Scenario: Copy existing text while retrying transcription
- **WHEN** a row's existing text is successfully copied during a retry
- **THEN** its trailing slot shows the checkmark for the confirmation interval and resumes the Writing motion if the retry is still running

#### Scenario: Copy repeatedly in dictation detail
- **WHEN** the user copies the displayed dictation twice before the first confirmation expires
- **THEN** the detail icon holds the checkmark for two seconds from the second success and then returns to Copy

#### Scenario: Command-F on Home
- **WHEN** Home Timeline has focus and Command-F is pressed
- **THEN** the toolbar search field is the first responder
