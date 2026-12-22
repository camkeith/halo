# Spec Delta: writing-styles

## ADDED Requirements

### Requirement: Style by kind of writing
Halo SHALL write each dictation in the style of its kind of writing: Email, Work chat, Personal messages or Everywhere else, chosen from the app the text goes to at release. Apps in Keep my wording in SHALL keep the owner's wording whatever their kind.

#### Scenario: A text to a friend
- **WHEN** the owner dictates one sentence into Messages with default settings
- **THEN** the text ends without a period

#### Scenario: An email
- **WHEN** the owner dictates the same sentence into Mail with default settings
- **THEN** the text ends with a period

#### Scenario: A code editor added to a kind
- **WHEN** an app is in Keep my wording in and in Work chat
- **THEN** no style is applied to it and Settings says it keeps the owner's wording

#### Scenario: Cleanup off
- **WHEN** Clean up dictation is off
- **THEN** no style is applied

### Requirement: Final period
Halo SHALL drop at most one final "." and SHALL NOT drop "?", "!" or an ellipsis, the period of an abbreviation, a period with text after the cursor on the same line, or the last period of a list whose other items keep theirs. The same rules SHALL hold in every style, Very casual included, and on every route.

#### Scenario: A question
- **WHEN** a dictation into Messages ends with "?"
- **THEN** the question mark stays

#### Scenario: A second dictation in the same message
- **WHEN** Halo dropped the final period and the owner dictates again at the end of the same text, with Match the text around the cursor on
- **THEN** Halo puts the period back before the new sentence

#### Scenario: Very casual
- **WHEN** the kind's style is Very casual and the owner dictates two sentences one after the other in the same field
- **THEN** Halo puts a period between them and none at the end

#### Scenario: Very casual before text on the same line
- **WHEN** the kind's style is Very casual, the text after the cursor is " Then we go." and the owner dictates "Sounds good."
- **THEN** Halo inserts "sounds good."

#### Scenario: An abbreviation at the end
- **WHEN** a dictation into Messages ends with "etc."
- **THEN** the period stays

#### Scenario: The owner typed in between
- **WHEN** the text before the cursor no longer ends with what Halo inserted
- **THEN** Halo adds no period

### Requirement: Email layout
In an email in English, Halo SHALL put a greeting at the start and a sign-off at the end on their own lines, whatever the length of the dictation, without a period after the signed name, and SHALL NOT change, add or remove a word. It SHALL leave the text as it is when it cannot tell where the greeting ends.

#### Scenario: A long email
- **WHEN** an email of more than 40 words starts "Hi Jon," and ends "Thanks, Cameron"
- **THEN** the greeting and the sign-off stand on their own lines

#### Scenario: Thanks is not always a sign-off
- **WHEN** an email ends "Thanks so much."
- **THEN** that sentence stays in the body

#### Scenario: A name without a comma
- **WHEN** an email starts "Hi Jon can you send it"
- **THEN** the text has no added line break

#### Scenario: A comma after the greeting word
- **WHEN** an email starts "Hi, Jon, can you send the deck?"
- **THEN** "Hi, Jon," stands on the first line and the body starts "Can you"

#### Scenario: A capitalized word that may be no name
- **WHEN** an email starts "Hi, May I ask you something?" or "Hi, Slack, Zoom and Teams are down."
- **THEN** the text has no added comma and no added line break

#### Scenario: A day after the greeting word
- **WHEN** an email starts "Hi, Friday I'll be out of the office."
- **THEN** "Hi," stands on the first line and the body starts "Friday I'll"

#### Scenario: A name after a finished greeting
- **WHEN** an email starts "Good morning. Jon, the deck is in." or "Good morning. Jon and Cameron, the deck is in."
- **THEN** the text has no added line break

#### Scenario: A title and two names
- **WHEN** an email starts "Dear Dr. Smith," or "Hi Jon and Cameron,"
- **THEN** the whole greeting stands on the first line

#### Scenario: Not a greeting
- **WHEN** an email starts "Hi there is a problem with the build"
- **THEN** the text has no added line break

### Requirement: The owner controls each style
Settings SHALL show every kind with its apps and style, let the owner change the style and move an app to another kind, and restore the defaults. A style chosen before this change SHALL stay in effect in every kind.

#### Scenario: An existing choice
- **WHEN** the owner had chosen Very casual before updating
- **THEN** every kind starts as Very casual

#### Scenario: Moving an app
- **WHEN** the owner adds an app to Personal messages
- **THEN** the next dictation into it uses that style

### Requirement: A style says what it does in each language
Settings SHALL say which parts of a style work in the owner's languages other than English: only the final period and capitals, and nothing in Japanese and Chinese, where no style SHALL be applied and no sign recorded. Those languages SHALL keep the rules route.

#### Scenario: German
- **WHEN** the owner dictates in English and German
- **THEN** the Writing style section says that in German a style changes only the final period and capitals

#### Scenario: A Latin word in Japanese
- **WHEN** Personal messages is Very casual and the owner dictates "Zoom" and then Japanese into Messages
- **THEN** the text starts with "Zoom"

### Requirement: Learned habits
With Learn from my corrections on, Halo SHALL learn, per kind of writing except Everywhere else, whether the owner keeps the final period and whether sentences start in lowercase, from edits to text Halo wrote. A habit SHALL need at least 3 of the newest 5 signs to agree, from at least 2 different days, and SHALL differ from the default. Text the owner left alone SHALL count for the style already in use.

#### Scenario: A habit forms
- **WHEN** the owner puts back the final period in Slack three times on two days
- **THEN** Halo keeps it in work chat

#### Scenario: Left alone
- **WHEN** the owner leaves five one-sentence Slack messages as Halo wrote them, on five days
- **THEN** there is no habit and no notice, and longer Slack messages keep their final period

#### Scenario: One busy day
- **WHEN** the same edit happens five times on one day
- **THEN** nothing changes yet

#### Scenario: A reworded sentence
- **WHEN** the owner rewrites the sentence
- **THEN** no sign is recorded

#### Scenario: Learning off
- **WHEN** Learn from my corrections is off
- **THEN** no sign is recorded, and habits already learned stay until undone

### Requirement: The owner decides about habits
Halo SHALL say when a habit changes the style, with Undo. An owner's choice SHALL always win over a habit.

#### Scenario: The notice
- **WHEN** a habit changes the style of work chat
- **THEN** Halo posts one notice with Undo and Show

#### Scenario: Undo
- **WHEN** the owner chooses Undo
- **THEN** the earlier style returns as the owner's choice, the signs behind the habit are deleted, and Halo does not learn it again unless the owner restores the defaults

### Requirement: Evidence holds no words
Stored evidence SHALL hold codes, a day and the dictation's id, never text, an app name, an address or a time of day. Beside a habit, Settings SHALL say how many of the last dictations Halo could check agree with it. Settings SHALL offer Restore Defaults, which deletes a kind's evidence, as soon as there is any. Deleting a dictation SHALL delete its evidence. A dictation that reaches its keep time, or that was made while dictations are not kept, SHALL leave only the code and the day.

#### Scenario: Deleting the dictations behind a habit
- **WHEN** the owner deletes every dictation a habit came from
- **THEN** the habit no longer applies

#### Scenario: A dictation that was not kept
- **WHEN** the owner edits a text dictated with Don't keep
- **THEN** the sign holds a code and the day, and nothing says at what time or from which dictation

#### Scenario: Evidence that is no habit yet
- **WHEN** a kind has one sign, no habit and no choice of the owner's
- **THEN** Restore Defaults is enabled in its sheet and deletes that sign
