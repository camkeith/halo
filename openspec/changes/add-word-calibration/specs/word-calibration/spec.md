# Spec Delta: word-calibration

## ADDED Requirements

### Requirement: Teach Halo your words
Halo SHALL offer a session that takes one to five words, asks the person to read them aloud in two or three short sentences, shows what was heard for each word, and saves the chosen mishearings as Sounds like spellings. Settings › Dictionary SHALL keep the entry point. Onboarding SHALL NOT gain a step.

#### Scenario: A misheard word
- **WHEN** the person reads a sentence with "kubectl" and the raw transcript has "cube cuttle" in its place
- **THEN** the review shows "cube cuttle" for kubectl, turned on, and saving adds it as a Sounds like spelling

#### Scenario: Every word is heard correctly
- **WHEN** every word comes out right
- **THEN** Halo says so, offers to add the new words and saves no spelling

### Requirement: Say It for one word
Each row of the Dictionary pane SHALL offer Say It, which runs the same takes, review, save and check for that one word with two takes.

#### Scenario: From the context menu
- **WHEN** the person chooses Say It on one row
- **THEN** the window opens on the first take for that word

### Requirement: Raw learning takes and honest checks
A learning take SHALL use the transcript without boosting, snap or cleanup. The check SHALL use the same boosting, snap and cleanup as a dictation. Halo SHALL say that a word comes out right only when the final text holds its exact spelling, and SHALL otherwise say it is still wrong, show what it wrote and offer another take.

#### Scenario: Still wrong
- **WHEN** the check's final text does not hold the word
- **THEN** Halo says so and offers another take

### Requirement: Sentences
Sentences SHALL come from a fixed set on the Mac, without a language model, for English, German, French, Spanish, Portuguese, Italian and Dutch. Every other dictation language SHALL use a prompt to say the word alone.

#### Scenario: A language without sentences
- **WHEN** the dictation language is Polish
- **THEN** each take shows one word to say

### Requirement: Nothing is learned from an unclear take
Halo SHALL find the heard form by aligning the known sentence with the transcript, and SHALL save nothing when the alignment is ambiguous, the words next to the slot are missing, the take was silent or clipped, or the word was heard correctly.

#### Scenario: A missing neighbor
- **WHEN** the fixed word before the slot is not in the transcript
- **THEN** the word is reported as unclear and no spelling is offered

#### Scenario: A possessive
- **WHEN** the word is heard as itself with a possessive or plural ending
- **THEN** it counts as heard correctly

### Requirement: Common words and undone pairs
A heard form made only of common words SHALL be off by default and SHALL say what it would change. A pair the person undid SHALL NOT be offered or saved. A form that belongs to another dictionary word SHALL NOT be offered.

#### Scenario: An ordinary word
- **WHEN** "Priya" is heard as "pre"
- **THEN** the review shows "pre" turned off and says Halo would write Priya every time it hears "pre"

#### Scenario: An undone pair
- **WHEN** the person undid a saved spelling and the next session hears it again
- **THEN** the review says it was undone and does not offer it

### Requirement: One undoable change
Each save SHALL be one change in the journal with Undo, marked as learned from Teach Halo. Undo SHALL remove what the save added and SHALL remember the pairs as undone.

#### Scenario: Undo after saving
- **WHEN** the person presses Undo after saving two words
- **THEN** both words' additions are gone and the window says the save was undone

### Requirement: Audio and privacy
Audio from a take SHALL stay in memory and SHALL be discarded when the take ends. It SHALL NOT reach the disk, the dictation history or a log. Logs SHALL hold only counts and codes.

#### Scenario: After a session
- **WHEN** a session ends
- **THEN** Dictations has no new item and no audio file exists

### Requirement: Dictation wins
The dictation keys SHALL keep working. Starting a dictation SHALL end a take at once without saving anything from it, and a take SHALL NOT start while a dictation is in progress.

#### Scenario: The hotkey during a take
- **WHEN** the person holds the dictation key during a take
- **THEN** the take ends, the dictation runs normally and the window offers to read the sentence again

### Requirement: States and access
The window SHALL have a designed state for no microphone permission, no input device, a speech model that is not ready, a closed library, nothing heard, too loud, heard correctly, misheard, a common word, an undone pair, unclear, still wrong, saved and undone. It SHALL work with the keyboard, VoiceOver and Reduce Motion in light and dark. Gold SHALL appear only in the live mark while Halo listens.

#### Scenario: No boosting model
- **WHEN** the boosting model is not installed and a word was misheard in English
- **THEN** the session works and the check result mentions the optional download

### Requirement: The Home offer
Home SHALL show one quiet row that starts a session. It SHALL NOT come back after it is dismissed or after a session is saved or finished.

#### Scenario: Dismissed
- **WHEN** the person closes the row and opens Halo again
- **THEN** the row is not shown
