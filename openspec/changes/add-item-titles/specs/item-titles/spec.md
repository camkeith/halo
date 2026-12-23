## ADDED Requirements

### Requirement: Dictations get short titles
When Write short titles is on and the main language model is already loaded, Halo SHALL write a title of two to seven words and at most 48 characters for a transcribed dictation whose text is longer than 40 characters. The Dictations list and detail SHALL show it, and the words SHALL stay visible.

#### Scenario: A long dictation
- **WHEN** Cameron dictates a sentence about moving a dentist appointment while a language model is loaded
- **THEN** the row later shows a short title with the words under it

#### Scenario: A short dictation
- **WHEN** the dictation is "On my way"
- **THEN** its row shows those words and Halo writes no title

### Requirement: Titles use the item's own words
A title SHALL have at least one content word, and every word in it SHALL be in the dictation, except a short list of connecting words such as "the" and "for". A title SHALL be refused when a sentence of the dictation holds all its content words and only one of the two denies them with a word the check knows, such as "not", "no", "never" or "cancel". A refused title SHALL NOT be shown or asked for again. Titles SHALL NOT be used by Ask, the graph, search by meaning or exports.

#### Scenario: A name that was not said
- **WHEN** the model's title holds a name that is not in the dictation
- **THEN** the row stays as it was

#### Scenario: The opposite of what was said
- **WHEN** Cameron dictates that there is no dentist appointment on Thursday and the model writes "Dentist appointment on Thursday"
- **THEN** the row stays as it was

### Requirement: Titles can be removed and turned off
Write short titles SHALL be off until the person turns it on, and Reset Settings SHALL turn it off again. A person SHALL be able to remove one title, with Undo, and Halo SHALL NOT write another for that dictation. Undo SHALL NOT bring a title back after the words changed, or while Write short titles is off. Turning off Write short titles SHALL stop the writing and remove the titles Halo wrote.

#### Scenario: Turning it off
- **WHEN** Cameron turns off Write short titles
- **THEN** Dictations shows the words again

#### Scenario: A new library
- **WHEN** Cameron has never changed Write short titles and a language model is loaded
- **THEN** Halo writes no titles

#### Scenario: Undo with the setting off
- **WHEN** Cameron removes a title, turns off Write short titles and chooses Edit › Undo
- **THEN** the title does not come back

### Requirement: Titles go with their dictations
A title SHALL be erased when its dictation is deleted or its words change, and no copy SHALL be kept in the change history.

#### Scenario: A dictation expires
- **WHEN** retention deletes a dictation
- **THEN** its title is gone with it

### Requirement: Writing titles stays out of the way
Halo SHALL NOT load a model to write titles. It SHALL NOT write them while dictation holds the guard, while a meeting records, in Low Power Mode or under memory pressure. Dictations older than 24 hours SHALL be titled only while the Mac is plugged in and has had no input for 5 minutes.

#### Scenario: No model loaded
- **WHEN** no language model is resident
- **THEN** Halo writes no titles

#### Scenario: On battery with old dictations
- **WHEN** a model is loaded for Ask on battery and the untitled dictations are a week old
- **THEN** Halo does not title them
