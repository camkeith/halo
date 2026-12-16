# Spec Delta: dictation-snippets

## Purpose

Defines voice snippets: a saved trigger phrase that Halo replaces with saved text, how triggers match in every script, the variables an expansion can use, the limits, and how expansions reach the field.

## ADDED Requirements

### Requirement: Snippets are stored with limits
Halo SHALL store each snippet in the encrypted library with a trigger of 1 to 60 characters that contains at least one letter or digit, unique by a key that keeps every script, an expansion of 1 to 4,000 characters, creation and update times, and a use count, and every snippet change SHALL be a journaled, undoable change set.

#### Scenario: Duplicate trigger
- **WHEN** a snippet with the trigger "my address" exists and the user types "My Address" as a new trigger
- **THEN** the sheet says "Another snippet uses this phrase." and Save is disabled

#### Scenario: Two Japanese triggers
- **WHEN** the user saves the triggers "住所" and "署名"
- **THEN** both are stored as separate snippets

### Requirement: Triggers are spoken words, not typed shortcuts
A snippet trigger SHALL NOT start with punctuation or end with punctuation other than `.`, `!`, `?` or `,`, because Halo hears words, not punctuation, and such a trigger would expand the bare word in ordinary speech. The snippet editor SHALL refuse it, an import SHALL skip it as a typed shortcut and count it, and snippets already stored SHALL be kept.

#### Scenario: Typed shortcut in the editor
- **WHEN** the user types the trigger ";email" in the snippet sheet
- **THEN** the sheet says "A trigger can't start or end with punctuation. Halo hears words, not punctuation." and Save is disabled

#### Scenario: Typed shortcuts in Text Replacements
- **WHEN** the user imports Text Replacements with the shortcuts ";email" and "omw"
- **THEN** the sheet offers one snippet, "omw", and says 1 is a typed shortcut that starts or ends with punctuation, which Halo would expand in ordinary speech

### Requirement: Triggers match whole phrases, longest first
A trigger SHALL match when its words equal the text's words case-insensitively by the snippet key and neither side of the match touches a letter or digit. For a trigger written in a script without spaces between words, a script change, punctuation, whitespace or the text's edge SHALL count as a boundary. When triggers overlap, the longest SHALL win.

#### Scenario: Trigger inside a sentence
- **WHEN** the user says "you can book here calendar link thanks"
- **THEN** the trigger words are replaced by the expansion and the other words stay

#### Scenario: Longest wins
- **WHEN** snippets "address" and "work address" both exist and the user says "my work address"
- **THEN** "work address" is expanded

#### Scenario: No partial words
- **WHEN** the snippet trigger is "sig" and the user says "signature"
- **THEN** nothing is expanded

#### Scenario: Japanese trigger inside a sentence
- **WHEN** the snippet "住所" exists and a Japanese dictation contains "住所を送ります"
- **THEN** "住所" is replaced by its expansion

### Requirement: Triggers survive cleanup
Halo SHALL find triggers in the snapped text before cleanup. When the trigger is the whole dictation, Halo SHALL skip cleanup and insert the expansion alone. When cleanup changed a trigger so that it no longer matches, Halo SHALL expand the trigger in the text before the cleanup model's edit.

#### Scenario: Whole-dictation trigger
- **WHEN** the snippet "calendar link" expands to "https://cal.example.com/30" and the user says "calendar link"
- **THEN** the inserted text is exactly "https://cal.example.com/30" and cleanup does not run

#### Scenario: Cleanup hyphenates a trigger
- **WHEN** the snippet "sign off" exists, the user says "thanks again sign off", and the cleanup model writes "Thanks again, sign-off."
- **THEN** the inserted text has the expansion of "sign off"

### Requirement: Expansions support date, time and clipboard variables
An expansion SHALL replace `{date}` with the current date in the medium date style of the current locale, `{time}` with the current time in the short time style, and `{clipboard}` with the plain text on the clipboard, read once before expansion through insertion's clipboard policy and only when an expansion uses it, or nothing when the policy skips the read or the item is marked concealed or transient. `{{` and `}}` SHALL write literal braces, and any other braced name SHALL stay as written.

#### Scenario: Date variable
- **WHEN** the snippet "sign off" expands to "Best, Cam ({date})" and the user says "sign off"
- **THEN** the inserted text contains today's date in the medium style

#### Scenario: Clipboard unavailable
- **WHEN** an expansion uses `{clipboard}` and the clipboard policy skips the read
- **THEN** the variable is replaced by nothing and the snippet's popover in Dictations says the clipboard was not available

### Requirement: Expansions are inserted verbatim through the insertion engine
Snippet expansions SHALL NOT pass through cleanup, snap or casing, SHALL be inserted by the same insertion engine as any dictation, and in terminals SHALL be pasted, never typed and never followed by Return, with their lines joined by spaces as for any dictation into a terminal. No control character other than a line break or a tab SHALL be stored in an expansion, and none SHALL be pasted into a terminal. Snippets SHALL work in every app and dictation language.

#### Scenario: Multi-line expansion in a terminal
- **WHEN** a snippet with two lines is expanded while a terminal is frontmost
- **THEN** the text is pasted as one line with the two lines joined by a space, and no Return key is posted

#### Scenario: Expansion shown and undoable in Dictations
- **WHEN** a dictation expanded the snippet "calendar link"
- **THEN** the Dictations detail marks the expansion, its popover says it came from the snippet "calendar link", and Undo restores the spoken trigger words in the kept text
