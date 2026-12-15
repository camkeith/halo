# Spec Delta: notes-daily

## Purpose

Defines the daily note, templates, the Notes settings, and how a dictation with no text field reaches the Today note.

## ADDED Requirements

### Requirement: Daily note
⌘T, File › Today and the status item's Open Today SHALL open the daily note for the current local date, creating it from the daily note template when it does not exist. A daily note SHALL be identified by its date, not its title, and there SHALL be at most one per date. Its title SHALL follow Settings › Notes › "Daily note title" (default `YYYY-MM-DD`).

#### Scenario: First ⌘T of the day
- **WHEN** no daily note exists for 2026-12-07 and the owner presses ⌘T
- **THEN** a note titled "2026-12-07" opens, filled from the chosen template

#### Scenario: Format changed later
- **WHEN** the owner changes the title format after today's note exists and presses ⌘T
- **THEN** the same note opens and no second daily note is created

### Requirement: Daily notes from links
A note created from a link (following it, Create in the Links tab, or a create row) whose title parses under the current daily note title format SHALL be created as that date's daily note, from the daily template, and such a link SHALL resolve to the existing daily note for that date.

#### Scenario: Tomorrow from a mention
- **WHEN** on 2026-12-07 the owner inserts `@tomorrow`, follows the link, and on 2026-12-08 presses ⌘T
- **THEN** both open the same note "2026-12-08", created from the daily template, and no note "2026-12-08 2" exists

### Requirement: Open Today shortcut
Settings › Notes SHALL offer a recordable global Open Today shortcut, unset by default. When recorded, pressing it from any app SHALL bring Halo forward with today's note open, creating it when needed.

#### Scenario: Open Today from another app
- **WHEN** the owner has recorded an Open Today shortcut and presses it while another app is frontmost
- **THEN** Halo comes forward with today's note open and the caret at its end

### Requirement: Templates are journaled notes
Templates SHALL be notes flagged as templates, edited in the same editor, versioned and undoable like any note, hidden from the Notes list, Home, search and the switcher, and managed from File › Templates. Insert Template… and New Note from Template… SHALL expand the chosen template (notes-markdown, Templates without code).

#### Scenario: Template hidden from Notes
- **WHEN** the owner creates a template named "Weekly review"
- **THEN** it appears in File › Templates and not in the Notes list or search results

#### Scenario: Template edit is a version
- **WHEN** the owner edits a template and waits 2 seconds
- **THEN** the template's History lists the edit

### Requirement: Dictation with no text field goes to Today
When a dictation ends with no text field and non-empty text, and Settings › Dictation › "Also add to Today" is on, Halo SHALL append `- <time> <text>` at the end of today's daily note, the time in the hour cycle of the Mac's locale and 24-hour setting, creating the note when needed, as a first-party owner edit in one change set, after the dictation outcome is shown and never on the insertion path.

#### Scenario: Saved to both
- **WHEN** dictation history is on, "Also add to Today" is on, and a 14:02 dictation "call the bank" ends with no text field
- **THEN** on a Mac with a 12-hour locale today's note ends with `- 2:02 PM call the bank` (`- 14:02 call the bank` with a 24-hour locale), the notice reads "No text field." with "Saved to Dictations and Today.", and its Open Today shows the Today note

#### Scenario: Setting off
- **WHEN** "Also add to Today" is off and a dictation ends with no text field
- **THEN** no note changes and the notice does not mention Today

#### Scenario: Multi-line dictation
- **WHEN** the dictated text is "first line" and "second line" on two lines
- **THEN** the note ends with `- 14:02 first line` and a next line `  second line`

### Requirement: Also add to Today default
"Also add to Today" SHALL default to on, except that while Settings › Privacy › Keep dictations is Don't keep and the owner has never set it, it SHALL read as off. Its row SHALL say "Words also go into today's note, which keeps them until you delete them, whatever Keep dictations says."

#### Scenario: Don't keep dictations
- **WHEN** Keep dictations is Don't keep, the owner never changed "Also add to Today", and a dictation ends with no text field
- **THEN** no note changes and the notice does not mention Today

### Requirement: No-field notice names the destinations
The notice (a toast, add-app-notification-toasts) SHALL say where the words went, with destinations computed before it is shown, and SHALL be posted again as the variant without Today if the append then fails. Its action SHALL be Open Today, which goes to the Today note, when the words were saved there.

#### Scenario: Append fails after the notice
- **WHEN** the library is writable when the notice is shown but the Today append then fails
- **THEN** the notice is posted again as "No text field." with "Saved to Dictations." or "Copied. Press ⌘V to paste."

#### Scenario: Library locked
- **WHEN** the library cannot be written and a dictation ends with no text field
- **THEN** the text is still copied, the notice does not mention Today, and the log line is `today append failed reason=` with a code and no text

### Requirement: Notes settings
Settings SHALL have a Notes pane with Daily note title (with a live preview), Daily note template (None or a template), Open Today shortcut and Keep formatting when pasting (on by default; Paste and Match Style always pastes plain text). The Dictation pane SHALL have "Also add to Today" with its line, and the Privacy pane SHALL have "Allow Writing Tools, Look Up, Translate and Services in Halo's text" (off by default).

#### Scenario: Live preview of the title format
- **WHEN** the owner types `dddd D MMM` in Daily note title on 2026-12-07
- **THEN** the preview under the field reads "Monday 7 Dec"

### Requirement: Privacy Policy for notes
The Privacy Policy SHALL state what notes, versions and attachments store, that attachments are in backups, that Remove from History also deletes attachments only removed versions used, the click-to-load rule, and the Today rule for no-field dictation. It SHALL no longer say that notes, version history or Remove from History are not in this build, that the transcript is not written into a note, or that Halo has no switch that sends its text to Apple.

#### Scenario: Legal copy matches
- **WHEN** `make lint` and `make smoke` run
- **THEN** the bundled Privacy Policy is a byte copy of `docs/legal/privacy.md`, mentions notes, attachments, remote images and today's note, and does not contain "Halo has no switch that sends its text to Apple"
