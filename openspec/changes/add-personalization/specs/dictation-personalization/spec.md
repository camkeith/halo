# Spec Delta: dictation-personalization

## Purpose

Defines how Halo spells the user's words: the dictionary and its aliases, folding, the snap pass, CTC keyword boosting in the speech service and its model, the glossary lock with cleanup, names from the one context read at the start of a dictation, the replacement log with visible undo, how corrections interact with Retry, Restore and Undo AI edit, auto-learn from Halo's own UI, from the same field at the next dictation and from Teach Halo, and the privacy rules for all of it.

## ADDED Requirements

### Requirement: Dictionary entries and aliases are stored in the encrypted library
Halo SHALL store each dictionary entry in the encrypted library with its term (1 to 60 characters, at least one letter or digit), its source (`manual`, `learned` or `imported`), a starred flag, its creation time, its last use and a hit count, and each alias (a "sounds like" or a learned wrong spelling, 1 to 60 characters) with its source, how it was learned, its count and its last sighting.

#### Scenario: Entries survive a relaunch
- **WHEN** the user adds "Siobhan" with the alias "Shivon" and relaunches Halo
- **THEN** the Dictionary pane lists "Siobhan" with "Shivon" under Sounds like, source Added by you

### Requirement: Each dictionary entry has a unique key
Each entry SHALL have a non-empty key: the match fold for a term written in the Latin script, and a Unicode case fold for a term in any other script. Two entries SHALL NOT share a key.

#### Scenario: Adding a word that differs only in accents or spacing
- **WHEN** the dictionary holds "pgvector" and the user adds "PG Vector"
- **THEN** no second entry is created, the existing row is selected, and the pane says "Already in your dictionary as “pgvector”."

#### Scenario: Two non-Latin words
- **WHEN** the user adds two different Cyrillic names
- **THEN** both are stored as separate entries

### Requirement: Dictionary, alias and snippet edits are journaled and undoable
Every add, edit, star change, removal, import and learned pair for dictionary entries, aliases and snippets, and every Clear Learned Words and Delete All Words, SHALL be one change set in the change journal with an author, a message and the before and after value of each changed row. The journal's Undo SHALL restore the rows exactly as they were, including learn candidates and tombstones that the change removed, except what a later edit changed since (see the next requirement).

#### Scenario: Undo a removal
- **WHEN** the user removes "Siobhan" (with two aliases) and chooses Edit › Undo Remove Word
- **THEN** "Siobhan" and both aliases are back with their sources, counts and starred flag

#### Scenario: Undo an import
- **WHEN** the user imports a file of 212 words and then undoes "Import Words"
- **THEN** all 212 entries are gone and entries that existed before the import are unchanged

#### Scenario: Undo Clear Learned Words
- **WHEN** the user has learned words, a pending suggestion and an undone replacement, chooses Clear Learned Words, and then undoes it
- **THEN** the learned entries, the suggestion and the tombstone are all back, and the undone replacement is still not made again

### Requirement: Undo keeps later personalization edits
Like the note journal, a personalization Undo SHALL remove an added row and write back an edited value only while it still holds what the change wrote, ignoring usage counts. An entry SHALL stay while it has an alias the change did not add, and the Undo SHALL report what it kept.

#### Scenario: Undo a learn after a later edit
- **WHEN** a correction learns "Siobhan" with the alias "Shivon", the user then adds the alias "Shiv" in Settings, and then chooses Undo on the learned line
- **THEN** "Shivon" is removed, "Siobhan" and "Shiv" stay, the result reports the kept entry, and the later edit can still be undone

### Requirement: Folding is for matching only
Halo SHALL compare terms by a match fold that removes accents, case, spaces, hyphens and non-Latin characters, and SHALL insert the canonical spelling of the term, with its accents and casing, whenever a replacement is made.

#### Scenario: Accents restored
- **WHEN** the dictionary holds "Joaquín" and the transcript says "joaquin will review it"
- **THEN** the inserted text contains "Joaquín"

#### Scenario: Non-Latin terms are kept but not matched
- **WHEN** the dictionary holds a term written only in Cyrillic
- **THEN** the entry is listed in the Dictionary pane and snap and boosting never use it

### Requirement: The snap pass applies the dictionary deterministically
Halo SHALL run the snap pass on the transcript before cleanup, whether cleanup is on or off, and, when the cleanup model ran, on the model's output inside the cleanup pipeline, with exact, alias and fuzzy matches over spans of one to three words. A fuzzy match SHALL need a score of at least 0.86 for dictionary entries and 0.75 for names on screen. An alias the user entered or imported SHALL apply on any whole-word match, even when the spoken words are common words.

#### Scenario: Joined spelling restored
- **WHEN** the dictionary holds "pgvector" and the transcript says "we store it in PG vector"
- **THEN** the inserted text says "we store it in pgvector"

#### Scenario: Cleanup off
- **WHEN** cleanup is off and the transcript contains an exact dictionary match in different casing
- **THEN** the inserted text has the dictionary's casing

#### Scenario: An explicit correction of a common word
- **WHEN** the user added "SQL" with the sounds-like "sequel" and the transcript says "write the sequel query"
- **THEN** the inserted text says "write the SQL query"

### Requirement: Weekdays, months and German nouns stay as heard
Snap SHALL NOT fuzzy-match a full weekday or month name of the dictation's language or, in German, a word the spell checker knows with a capital. An exact spelling or a saved alias SHALL still apply to those words.

#### Scenario: A weekday
- **WHEN** the dictionary holds "Mundey" and the transcript says "See you on Monday"
- **THEN** the inserted text keeps "Monday"

#### Scenario: A weekday saved as an alias
- **WHEN** the person saved "Monday" as a Sounds like spelling of "Mundey" and the transcript says "ask Monday"
- **THEN** the inserted text says "ask Mundey"

#### Scenario: A German noun
- **WHEN** the dictation language is German, the dictionary holds "Kunda" and the transcript says "Der Kunde ruft an"
- **THEN** the inserted text keeps "Kunde"

### Requirement: The snap pass refuses unsafe matches
Snap SHALL NOT fuzzy-match a common word, re-case a lowercase common word into a term, apply a learned alias to a lowercase common word, absorb a neighbouring common word into a span, turn a one-word span into a multi-word term, or replace a span with a term when that pair is tombstoned. A word whose common-word answer is unknown SHALL count as common.

#### Scenario: A common word is left alone
- **WHEN** the dictionary holds "Sentry" and the transcript says "the sentry at the gate"
- **THEN** the inserted text keeps "sentry"

#### Scenario: A learned alias on a common word
- **WHEN** Halo learned the alias "sequel" for "SQL" from a correction and the transcript says "the sequel was better"
- **THEN** the inserted text keeps "sequel"

#### Scenario: No first name to full name
- **WHEN** the dictionary holds "Will Turner" and the transcript says "ask Will about it"
- **THEN** the inserted text keeps "ask Will about it"

#### Scenario: A neighbouring word is not absorbed
- **WHEN** the dictionary holds "Barclays" and the transcript says "the meeting at Barkleys"
- **THEN** only "Barkleys" may become "Barclays", and "at" is kept

### Requirement: The cleanup model never receives a glossary
The cleanup model's request SHALL contain only the pre-passed text, the control line and the deadline. Dictionary terms, aliases, screen names and screen text SHALL NOT be added to the cleanup model's prompt or control line in any form. The per-dictation boost vocabulary SHALL be the only personalization data sent to the speech service.

#### Scenario: Request fields
- **WHEN** a dictation with a non-empty dictionary and screen names is cleaned by the model
- **THEN** the request sent to the speech service has exactly the fields `text`, `control` and `deadlineMilliseconds`

### Requirement: The glossary lock protects dictionary terms from the cleanup model
When the cleanup model's output, after the second snap pass, has lost a glossary term that its input contained, the cleanup pipeline SHALL reject the model output with the guard trip `glossaryLock` and use the rule output, and the casing pass SHALL never lowercase a word whose fold is a glossary term.

#### Scenario: Model rewrites a term it cannot restore
- **WHEN** the model's input contains "pgvector" and its output contains neither "pgvector" nor a span that snap restores to it
- **THEN** the dictation inserts the rule output and the done line reports `cleanupTrip=glossaryLock`

#### Scenario: Model re-cases a term
- **WHEN** the model writes "PGVector" for "pgvector"
- **THEN** snap 2 restores "pgvector", the guard does not trip, and the model's text is used

### Requirement: The boost vocabulary is per dictation and English only
When the user has at least one boostable dictionary term, the dictation language is English and the boosting model is ready, Halo SHALL send the speech service a per-dictation vocabulary of at most 50 ASCII-folded terms (names on screen first, then starred, then most recently used) with their aliases. Halo SHALL NOT send a vocabulary for any other language.

#### Scenario: Vocabulary order and cap
- **WHEN** the dictionary holds 80 terms, 3 of them starred, and the session read 2 names on screen
- **THEN** the vocabulary has 50 terms, starting with the 2 screen names and then the 3 starred terms

### Requirement: CTC keyword boosting runs in the speech service with fixed thresholds
The speech service SHALL rescore a transcript that has a vocabulary with CTC keyword spotting at `cbw 1` and `minSimilarity 0.6`, on the CPU and Neural Engine only, inside the dictation's scheduler slot for batch dictations and on the sliding window for longer ones, and SHALL return the replacements it made with the transcript in both cases. A failure or a late vocabulary SHALL leave the plain transcript unchanged.

#### Scenario: Boosted name
- **WHEN** the dictionary holds "Siobhan", the boosting model is ready, the language is English, and the speaker says "send it to Siobhan"
- **THEN** the service receives a vocabulary containing "Siobhan" and the transcript's replacements list any change it made

#### Scenario: Long dictation
- **WHEN** a boosted dictation runs past 15 seconds and is finished by the sliding window
- **THEN** the transcript's replacements list the changes boosting made

#### Scenario: German dictation
- **WHEN** the dictation language is German and the dictionary is not empty
- **THEN** no vocabulary is sent and snap still applies the dictionary

#### Scenario: Empty dictionary
- **WHEN** the dictionary is empty, even with names read on screen
- **THEN** no vocabulary is sent, the boosting model is not loaded, and snap still uses the names on screen

#### Scenario: Vocabulary not ready at key-up
- **WHEN** the service has not finished preparing the vocabulary 30 ms after the finish request
- **THEN** the transcript is returned without boosting and the service logs `boost skipped reason=late`

### Requirement: The boosting model is pinned and downloaded only on request
Halo SHALL list the Parakeet CTC 110M Core ML model in its model registry pinned by commit, per-file size and SHA-256, verify it before loading, never bundle it, never show it in first-run onboarding, download it only when the user chooses Download in the Dictionary pane or Models, and load it only while the user has a dictionary, including right after a download finishes.

#### Scenario: Download from the Dictionary pane
- **WHEN** the user has added words and the boosting model is not installed
- **THEN** the Dictionary pane says the 103 MB model comes from Hugging Face and that downloading leaves this Mac, with a Download button

#### Scenario: Download finishes
- **WHEN** the download started from the Dictionary pane finishes and passes its check
- **THEN** the app tells the service once to load the model, and the pane reaches "Listens for up to 50 of these words in English dictation." without a relaunch

#### Scenario: First-run onboarding
- **WHEN** a new user reaches onboarding's model plate
- **THEN** the plate lists no word-boosting row

#### Scenario: Dictionary emptied
- **WHEN** the user deletes every dictionary word
- **THEN** the app tells the service to unload the boosting model

### Requirement: At most one gated context read per dictation
At the start of a dictation, Halo SHALL make at most one context read of the target app, in the same accessibility job as the target read, and only when typing is allowed, the element is not a password field or a web browser's own address or search field, the app is not a terminal or Halo itself, and a setting that uses the read is on.

#### Scenario: A browser's address bar
- **WHEN** the user dictates into Safari's address field
- **THEN** Halo makes no context read for that dictation

#### Scenario: Untrusted target
- **WHEN** the frontmost app is not trusted for Halo under Choose Apps
- **THEN** no context read is made, no prompt appears, and dictation inserts through the clipboard as before

#### Scenario: Password field
- **WHEN** the focused element is a secure text field
- **THEN** no context read is made

#### Scenario: Counted in the log
- **WHEN** any dictation finishes
- **THEN** its done line reports `axReads=0` or `axReads=1`, and never a higher number

### Requirement: Each field of the context read has its own conditions
The context read SHALL take cleanup's caret context only under cleanup's own conditions (cleanup and Match the text around the cursor on, not a rules-only app) and only over an empty selection, and every other field only for a target trusted for that app. A selection the app reports outside the field SHALL read no text.

#### Scenario: A selection
- **WHEN** the user dictates with three characters selected in a Notes field
- **THEN** the read takes no caret context, and cleanup fits the text without it

#### Scenario: A selection outside the field
- **WHEN** the app reports a selection starting at `NSNotFound`
- **THEN** the read takes no text from the field and Halo keeps running

### Requirement: The context read is bounded
The context read SHALL stop after a total of 60 ms, SHALL limit each accessibility call's wait to the remaining budget (at least 10 ms, so a last call can end up to 10 ms past it), and SHALL read text by ranges around the caret, never a field's whole value.

#### Scenario: A slow app
- **WHEN** an accessibility call in the target app does not answer within the remaining budget
- **THEN** the read ends, what was read so far is used, and the dictation continues

### Requirement: Names on screen are used for one dictation only
With Use names on screen on, the context read SHALL include the window title, up to 1,500 characters before and 500 after the caret, and for Mail, Messages, Slack and Teams a thread read of at most 200 elements and 30 ms. Names extracted from it SHALL be used only for that dictation and SHALL NOT be logged or stored, except as words of the dictated text and its replacement record when snap wrote them into it.

#### Scenario: Name from a Slack thread
- **WHEN** Use names on screen is on, the user replies in a Slack thread where "Oluwaseun" wrote the last message, and dictates "thanks Oluwasean"
- **THEN** the inserted text says "thanks Oluwaseun" and the name is not in the dictionary afterwards

### Requirement: Every replacement is visible in Dictations
Halo SHALL store with each dictation the replacements made by CTC boosting, snap and snippets. The Dictations detail SHALL mark each one with a neutral dotted underline and a popover that names the original words and the source, with Undo, and SHALL list them in a Changes list under the text that the keyboard can reach. Gold SHALL NOT be used for these marks.

#### Scenario: Screen name added from the popover
- **WHEN** the popover of a screen-name replacement is open and the user chooses Add to Dictionary
- **THEN** the name becomes a dictionary entry with source Added by you

#### Scenario: Keyboard only
- **WHEN** a user with Full Keyboard Access opens a dictation with two replacements
- **THEN** Tab reaches the Changes list, each replacement has Undo, and Undo All is offered

### Requirement: Undoing a replacement stops it
Undo of a replacement SHALL restore the original words in the kept text, record a tombstone for that pair (except snippets) so that it is not made again, update Paste Last Transcript when it is the last dictation, and say that the text already inserted in the other app stays as it is.

#### Scenario: Undo a snap replacement
- **WHEN** a dictation turned "Shivon" into "Siobhan", it is the last dictation, and the user chooses Undo in its popover
- **THEN** the kept text says "Shivon", the marker is gone, Paste Last Transcript pastes "Shivon", and the next dictation that says "Shivon" is not replaced

#### Scenario: Undo a tombstoned CTC replacement next time
- **WHEN** the user has undone a CTC replacement of "Neve whether" by "Bellwether" and a later transcript from the service contains that same replacement
- **THEN** Halo reverts it to "Neve whether" before snap and does not log it

### Requirement: Raw text keeps the user's spelling
Halo SHALL keep the dictionary spellings and snippet expansions in a dictation's raw text, so Undo AI edit never removes them. While a dictation has corrected text, Undo AI edit SHALL NOT be offered, and the detail SHALL say "Corrected by you."

#### Scenario: Undo AI edit keeps the dictionary
- **WHEN** cleanup changed a dictation that snap had also changed from "joaquin" to "Joaquín", and the user chooses Undo AI edit
- **THEN** the detail shows the text before cleanup with "Joaquín"

### Requirement: Retry and Restore replace corrections
Retry and the first transcription of a recovered dictation SHALL apply the current dictionary and snippets, clear the corrected text and replace the stored replacements, asking first when corrected text exists. A retry SHALL keep the replaced transcript's corrected text and replacements with the previous transcript, and Restore previous transcript SHALL swap them back with the rest of that transcript, so the dictation shows the corrected text and the markers it showed before the retry (QA F2).

#### Scenario: Retry after a correction
- **WHEN** the user corrected a dictation and then chooses Retry with another engine
- **THEN** Halo asks "Retry replaces your corrected text.", and on Retry shows the new transcript with its own replacements

#### Scenario: Restore after a retry of a corrected dictation
- **WHEN** the user corrected a dictation, retried it with another engine, and then chooses Restore previous transcript (or Edit › Undo Retry)
- **THEN** the detail shows the corrected text with "Corrected by you." and the replacements it showed before the retry, and the retried transcript becomes the previous transcript with its own replacements

### Requirement: Halo learns from corrections made in Dictations
With Learn from my corrections on, saving a corrected dictation in Dictations SHALL learn at most three pairs of one to three words each, only when at least half of the inserted words survive, only when the corrected side looks like a name or term, never from a lowercase common word, never a tombstoned pair; each learned pair SHALL be applied at once as one journaled change, shown under the text with Undo.

#### Scenario: One correction
- **WHEN** the user corrects "Shivon" to "Siobhan" in a dictation and saves
- **THEN** "Siobhan" is a learned entry with the learned alias "Shivon", and the detail says "Halo will write “Siobhan” for “Shivon”." with Undo

#### Scenario: A capital that starts a sentence is grammar
- **WHEN** the user capitalizes only the first word of a sentence, such as "so" to "So" at the start or after a period, or lowercases a common word, and saves
- **THEN** the corrected text is kept and nothing is learned; an accent or spacing fix such as "cafe" to "café" or "note book" to "notebook" is still learned

#### Scenario: A rewrite is not a correction
- **WHEN** the user replaces most of a dictation's words and saves
- **THEN** the corrected text is kept and nothing is learned

#### Scenario: Learning off
- **WHEN** Learn from my corrections is off and the user saves a correction
- **THEN** the corrected text is kept and nothing is learned

### Requirement: Halo keeps one insertion record in memory for learning
After a verified insertion, Halo SHALL keep in memory only one record of that insertion (app, element, inserted text and anchors), for at most 10 minutes, and SHALL drop it on sleep, when another app becomes active (whether or not the user dictates there), when the screen locks or when learning is turned off. The record SHALL NOT be written to disk or logged.

#### Scenario: Record expires
- **WHEN** the user dictates into the same field 11 minutes after the previous insertion
- **THEN** the field is not read

### Requirement: Halo learns from the same field at the next dictation
At the next dictation into the same element, and only when the context read is made, Halo SHALL read the field's text around the caret once as part of the same read, compare the inserted text with what the field now holds, and record each learnable pair as a candidate. A candidate SHALL become a learned entry after it is seen twice or when the user adds it from the Learned filter, and a promotion SHALL be shown with Undo.

#### Scenario: Edited email draft
- **WHEN** Halo inserted "ask Owen Marid" into a Mail draft, the user changed it to "ask Eoin Mairéad", and later dictates into the same draft twice with the same change found
- **THEN** after the second sighting "Eoin" and "Mairéad" are learned entries with their aliases, the bar shows that Halo learned them with Undo, and the Learned filter lists them first with "From the same field"

#### Scenario: Chat composer after Send
- **WHEN** the previous insertion was into a Slack composer that has since been sent and cleared
- **THEN** nothing is learned and no extra accessibility call is made

#### Scenario: Suggestion added by the user
- **WHEN** a candidate has been seen once and the user chooses Add on its row in the Learned filter
- **THEN** it becomes a learned entry and is no longer a suggestion

### Requirement: Learning never watches other apps
Halo SHALL NOT use accessibility observers, polling or keystroke watching of other apps for learning.

#### Scenario: Editing without dictating
- **WHEN** Halo inserted text into a field and the user edits that field without dictating again
- **THEN** Halo makes no accessibility call to that app

### Requirement: Teach Halo adds a selected word on request
Halo SHALL offer a recordable Teach Halo shortcut, a status menu item and an "Add to Halo Dictionary" system Service. Outside a dictation, the shortcut and menu item SHALL read the focused element's selected text once. Teach Halo SHALL accept 1 to 60 characters and at most three words, add the text as a dictionary entry, add a learned alias when the last dictation holds a near miss for it, and show a notice with Undo on the floating bar or the island.

#### Scenario: Teach a name after a miss
- **WHEN** the last dictation inserted "Shivon", the user selects "Siobhan" in Notes and uses Teach Halo
- **THEN** the notice says "Halo will write “Siobhan” for “Shivon”." with Undo, and the entry and alias are stored as one change

#### Scenario: Nothing selected
- **WHEN** the user uses Teach Halo with nothing selected in a readable app
- **THEN** the notice asks the user to select a word, nothing is added, and the clipboard is not read

### Requirement: Teach Halo reads the clipboard only as a confirmed fallback
When Halo cannot read the frontmost app, Teach Halo SHALL read the clipboard's plain text once, SHALL NOT read an item marked concealed or transient, and SHALL ask before adding clipboard text.

#### Scenario: Clipboard in an app Halo cannot read
- **WHEN** the frontmost app is not trusted for Halo and the clipboard holds "Siobhan"
- **THEN** the notice asks "Add “Siobhan” to your dictionary?" and nothing is stored until the user chooses Add

#### Scenario: A copied password
- **WHEN** the frontmost app is not trusted for Halo and the clipboard item is marked concealed by a password manager
- **THEN** Halo does not read it and the notice asks the user to copy the word first

### Requirement: Personalization never logs or keeps what it reads
Halo SHALL NOT log any term, alias, snippet, trigger, expansion, screen name, field text, selection, clipboard text or replacement text, or their lengths; logs SHALL contain counts and codes only. Screen names, field text and the in-memory insertion record SHALL NOT be written to disk, except as words of a dictation's text.

#### Scenario: Done line
- **WHEN** a dictation with boosting, snap and a snippet finishes
- **THEN** its done line contains `boosted=`, `ctcHits=`, `snapHits=`, `snippets=`, `axReads=` and `learnRead=` with numbers and no words

### Requirement: Term recall is measured on real speech
The repository SHALL include an opt-in harness that transcribes the Earnings-22 contextual dev split with Parakeet Ultra, with and without CTC boosting, and scores spoken-name recall, exact-casing recall and distractor false alarms with and without snap, using the app's common-word source. With snap, recall SHALL be at least 64.0% and false alarms at most two more than Ultra's. The harness SHALL NOT run in CI or without its opt-in variable.

#### Scenario: Opt-in run
- **WHEN** the prepared clips and the boosting model are present, `TEST_RUNNER_HALO_MODEL_TESTS=1 make test` has written the hypotheses, and the scoring suite runs with `HALO_MODEL_TESTS=1`
- **THEN** `build/eval/personalization-report.json` lists the six rows and the snap row meets the gate

#### Scenario: Default test run
- **WHEN** `make test` runs without the opt-in variable
- **THEN** the harness is skipped and nothing is downloaded
