# Spec Delta: dictation-history

## Purpose

Defines what Halo keeps for each system-wide dictation, how it journals audio while you speak so a crash never loses your words, how it recovers after a crash, the Dictations view (list, search, detail, hallmark, fineness, replay, retry, Undo AI Edit, delete), the no-field notice, the retention settings, and the privacy rules that cover all of it.

## ADDED Requirements

### Requirement: Every dictation is kept in the encrypted library
Halo SHALL write each dictation session that captured audio into the encrypted library (`HaloData`), keyed by the session id, with its raw transcript, its cleaned text, the speech engine, language, mode, app name, bundle id, audio length, decode time, outcome and creation time. Until cleanup exists, the cleaned text SHALL equal the raw text and the cleanup model SHALL be empty.

#### Scenario: A dictation that is inserted
- **WHEN** the user holds Fn, says "send the report today", releases, and the words are inserted into a text field
- **THEN** the library holds a dictation with that session's id, raw text and cleaned text both "send the report today", the engine that transcribed it, outcome `inserted` or `insertedUnverified`, and state `done`

#### Scenario: A dictation with no text field
- **WHEN** a dictation ends with no focused text field, history is on, and the words go to the clipboard
- **THEN** the dictation is in the library with outcome `copied`, and the bar says "No text field. Saved to Dictations." with Open

### Requirement: One terminal history event per session
Every session that began a journal SHALL end with exactly one terminal history event: transcribed and settled, untranscribed, or discarded, so no session is left recording after it ends.

#### Scenario: Early Esc
- **WHEN** the user presses Esc within 300 ms of starting a dictation
- **THEN** no dictation and no audio for that session remain in the library

#### Scenario: Nothing heard
- **WHEN** the speech service returns no words for a session
- **THEN** that session's journal and dictation row are deleted

#### Scenario: Esc after speaking
- **WHEN** the user presses Esc while listening after 300 ms and the transcript is kept for Paste Last
- **THEN** the dictation is kept with its text, outcome `cancelled` and state `done`, and it is not offered as recovered at the next launch

#### Scenario: Held or focus changed
- **WHEN** a dictation's words are held for Paste Last, or a hands-free dictation's focus changed before insertion
- **THEN** the dictation is kept with its text, outcome `held` and state `done`

#### Scenario: Speech service fails to start
- **WHEN** the speech service cannot begin a session (no engine, or the service restarted) after the user spoke for two seconds
- **THEN** the dictation is kept as untranscribed with its audio, ready to transcribe

### Requirement: History never delays insertion
The transcribed text SHALL be handed to history before insertion starts, and insertion SHALL NOT wait for the write.

#### Scenario: Insertion does not wait for history
- **WHEN** a dictation finishes
- **THEN** every history hand-off returns without waiting for the store, performs no disk I/O on the main actor, and the words are inserted even while the store is busy

### Requirement: Audio is journaled while recording
While a dictation records, Halo SHALL append its audio to the dictation's encrypted recording from the first captured chunk, independent of the speech service, in AES-256-GCM frames of one second (16,000 samples, 16 kHz mono Float32), each sealed with that recording's own key, calling `fsync` after every frame and `F_FULLFSYNC` after every tenth frame, on the store's executor and never on the main thread or the audio thread.

#### Scenario: Frames reach the disk each second
- **WHEN** a dictation has recorded 3.5 seconds
- **THEN** the recording file holds three complete sealed frames and the remaining half second is in memory

#### Scenario: Journal runs while the speech session starts
- **WHEN** the speech service takes two seconds to begin a session
- **THEN** every chunk captured in those two seconds reaches the journal as it arrives

### Requirement: Journal rows are durable
The dictation and recording rows that hold the recording's wrapped key SHALL be committed durably (flushed with `F_FULLFSYNC`) when the journal begins and when it finishes.

#### Scenario: Power loss keeps the dictation
- **WHEN** the Mac loses power ten seconds into a dictation
- **THEN** the dictation row and its key survive, and recovery offers the dictation with at most the last ten seconds of audio missing

### Requirement: No plaintext audio on disk
Plaintext audio SHALL NOT be written to disk at any point while journaling, recovering, replaying or retrying.

#### Scenario: No plaintext on disk
- **WHEN** a journal is written and finished in a test with a known sample pattern
- **THEN** no file under the store root or the test's temporary directory contains that pattern's bytes in plaintext

### Requirement: History failure never breaks dictation
A failure to journal or store a dictation SHALL NOT change how the dictation is transcribed and inserted.

#### Scenario: History failure never breaks dictation
- **WHEN** the store is not open, or a frame write fails
- **THEN** the dictation is transcribed and inserted exactly as without history, and a log line with a reason code is written

### Requirement: Crash recovery
On launch, Halo SHALL mark interrupted dictations untranscribed and recovered. It SHALL keep verified frames and drop a torn tail after a verified frame. A journal with only a valid header SHALL be deleted. An unreadable first frame SHALL preserve the record and its journal. Halo SHALL transcribe readable recovered audio in the background once its speech engine is ready. Recovered text SHALL never be inserted or become the last transcript.

#### Scenario: Force quit mid-dictation
- **WHEN** Halo is killed with SIGKILL 6.4 seconds into a dictation and relaunched
- **THEN** Dictations lists one item marked "Recovered" whose detail says "Recovered after Halo quit unexpectedly", with at least 6 seconds of audio, its text is transcribed in the background, and nothing is typed into any app

#### Scenario: Torn last frame
- **WHEN** a journal file ends in the middle of a frame after at least one earlier frame authenticates
- **THEN** recovery keeps every earlier frame, the samples equal the input up to the last complete frame, and the file is rewritten to exactly its header and complete frames

#### Scenario: Power loss leaves several unwritten frames
- **WHEN** a journal of nine seconds has its last three frames zero-filled, as when the file size reached the disk but the data did not
- **THEN** recovery keeps the first six seconds as a torn tail, not as corruption

#### Scenario: One journal cannot be finalized
- **WHEN** one interrupted journal's file cannot be moved or truncated at launch
- **THEN** the library still opens, the other journals are recovered, and that one is tried again at the next launch

#### Scenario: A file moved but not committed is kept
- **WHEN** recovery moved a journal's file to `Audio/` and its commit then failed in the same launch
- **THEN** the launch's sweep of unreferenced files keeps that file, because it is named for a recording the library still holds, and the next launch points the row at it and recovers it

#### Scenario: Corruption before the last frame
- **WHEN** a frame fails authentication and a later frame authenticates
- **THEN** the dictation is kept as untranscribed and its detail says "Audio can't be read." with no Play, no Retry and no Transcribe

#### Scenario: The first frame cannot be read
- **WHEN** a recording journal has data after its valid header and its first frame cannot be read or authenticated
- **THEN** recovery keeps the dictation and its encrypted journal, and the detail reports that the audio cannot be read

#### Scenario: Crash before the first second
- **WHEN** Halo is killed and the journal contains only its valid header
- **THEN** the empty dictation is deleted and the launch log line counts it as empty

#### Scenario: Recovery and the user do not overwrite each other
- **WHEN** recovery is transcribing a dictation
- **THEN** its row and detail show the Writing motion, the detail's Transcribe, Retry and Delete stay in place dimmed and the row menu omits them, and when the user's own transcription stored text first, recovery's late result is dropped

#### Scenario: No engine is coming
- **WHEN** a recovered dictation's language has no ready engine and none is loading
- **THEN** it stays untranscribed with Transcribe offered, and recovery moves on to the next item

#### Scenario: The user is told
- **WHEN** a launch recovered at least one dictation and its background transcription finished
- **THEN** the bar (or the island) shows "Recovered 1 dictation." once with Open, the status item menu shows "Recovered Dictations" until the Dictations section is next shown, both open Dictations with the newest recovered item selected, and no window opens without the user's action

#### Scenario: Dictations is shown during launch recovery
- **WHEN** the user shows Dictations while the library opens or before recovery transcription finishes
- **THEN** the Recovered Dictations menu item stays cleared for that launch, and a successful recovery still posts the one notice with Open

### Requirement: Dictations list
The Dictations section SHALL list dictations newest first, grouped under day headers (Today, Yesterday, then the localized weekday and date), in rows 48 pt tall showing the start of the shown text, the localized time, the app and the duration, with one marker where it applies ("Recovered", "Not transcribed", "Copied", "Not inserted", "Cancelled", or the compact fineness when below 100%), never in gold.

#### Scenario: Grouped by day
- **WHEN** the library holds two dictations from today and one from yesterday
- **THEN** the list shows "Today" with two rows and "Yesterday" with one row, newest first within each

#### Scenario: Outcome visible in the row
- **WHEN** a dictation was copied because there was no text field
- **THEN** its row shows "Copied" without opening the detail

#### Scenario: Home lists dictations by their words
- **WHEN** Home lists the library and it holds dictations
- **THEN** each dictation row shows the start of its shown text ("Audio only" before it is transcribed) with its timestamp, a dictation still recording is not listed, and clicking a Timeline or List row once opens that dictation over Home. Back restores the same Home row and scroll position

### Requirement: Row context menu
Each Dictations row SHALL have a context menu with Copy, Play, Retry, Undo AI Edit when it applies, and Delete, offering only actions that can act on that row.

#### Scenario: Row menu
- **WHEN** the user opens the context menu of a dictation whose audio has expired
- **THEN** it offers Copy and Delete, and no Play or Retry

### Requirement: Dictations search
The main window's toolbar search field SHALL search Dictations with the library's search (add-library-views D9, D18): while a query is active the library's results for dictations, with its operators, problem lines, marked excerpts and Lens range, replace the Dictations list, and clearing the query returns to the list with its selection.

#### Scenario: Search
- **WHEN** the user presses ⌘F in the list and types a word from one dictation
- **THEN** only the dictations containing that word are listed as results, and a word in none shows "No matches for 'word' in dictations."

#### Scenario: Operators in Dictations
- **WHEN** Dictations is shown and the query is `has:audio`
- **THEN** only the dictations with a stored recording are listed as results, and no dictation is matched for the literal text "has:audio"

### Requirement: Localized dates and times
Day headers, row times, the hallmark and the detail title SHALL follow the user's locale and 12 or 24 hour setting.

#### Scenario: Locale formats
- **WHEN** the user's Mac uses a 12-hour clock
- **THEN** row times, the hallmark and the detail title use the 12-hour form

### Requirement: Dictations keyboard
The Dictations list SHALL support ↑ and ↓ to move, Return to open the dictation's detail, ⌘C to copy, Space to play or pause, Delete to delete after confirmation and ⌘F to search, while the list has focus. In the detail, Space and Return SHALL press the focused control as macOS does, and neither SHALL act while the reading text has focus.

#### Scenario: Keyboard
- **WHEN** the list has focus and the user presses ↓ then ⌘C
- **THEN** the next dictation is selected and its shown text is on the clipboard

#### Scenario: Delete asks first
- **WHEN** the list has focus and the user presses Delete
- **THEN** a confirmation is shown and nothing is deleted until it is confirmed

### Requirement: Dictations states
The Dictations section SHALL show a real state for every condition, with no placeholder and no dead control: empty, history off, library locked, list unreadable and loading (no search matches is the library's no-result state). With no list to show (empty, history off, library locked, list unreadable) the state SHALL fill the section root, with no empty column.

#### Scenario: Empty
- **WHEN** the library holds no dictations and history is on
- **THEN** the section shows "No dictations yet", one sentence naming the active dictation hotkey and the retention window, and "Open Privacy Settings", with no other control

#### Scenario: Name the available dictation key
- **WHEN** the empty state names the hotkey for a user who selected Fn
- **THEN** it names Control and Option only while Globe has another action, the fallback chord is enabled and VoiceOver is off, and otherwise names Fn
- **AND** selecting Right Option or Right Command always shows the selected key's name.

#### Scenario: The explicitly selected chord is used by VoiceOver
- **WHEN** the empty Dictations section is open, Control and Option is the selected dictation key, and VoiceOver is on
- **THEN** the section explains that VoiceOver uses the chord, keeps the retention description, and offers Open Dictation Settings to choose another key.

#### Scenario: VoiceOver changes while Dictations is open
- **WHEN** VoiceOver is turned on or off while the empty Dictations section is open
- **THEN** the hint updates in place using the new VoiceOver state.

#### Scenario: History off
- **WHEN** "Keep dictations" is "Don't keep" and no recovered or untranscribed dictation is kept
- **THEN** the section shows "History is off" and "Open Privacy Settings"

#### Scenario: History off with recovered items
- **WHEN** "Keep dictations" is "Don't keep" and a recovered dictation is kept
- **THEN** the list shows it under the line "History is off. These dictations are kept for 24 hours."

#### Scenario: Library locked
- **WHEN** the encrypted library cannot be opened
- **THEN** the section shows "Couldn't open your library" with "Try Again", which opens the library again (QA RES-1), or "Your Mac is out of space" with "Try Again" when the library's disk is nearly full (QA RES-3)

#### Scenario: List unreadable
- **WHEN** the library is open but the first read of the dictation list fails
- **THEN** the section shows "Couldn't open your library" and "Your dictations are still on this Mac." with "Try Again", which reads the list again (QA F12), never a skeleton that stays
- **AND** a list already shown stays when a later read fails

#### Scenario: Hostable
- **WHEN** the library window hosts the list view as the Dictations section root and the detail view as a pushed dictation
- **THEN** both render from the same `DictationsViewState` and actions

### Requirement: Dictations views follow the window chrome rules
The Dictations list SHALL be the root of the main window's navigation stack on Dictations, and the detail SHALL be pushed over it (add-library-views D18). Each SHALL own exactly one scroll view that fills the detail column and paints `ground` under the floating sidebar and the toolbar, with its content inside the safe area and the content inset, and SHALL add no divider, band, toolbar background or blur of its own.

#### Scenario: Whole-window snapshot
- **WHEN** `make snapshots` renders the Dictations list and detail in light and dark
- **THEN** the ground runs under the sidebar and the toolbar with no seam or band in every PNG

#### Scenario: One scroll view under the toolbar
- **WHEN** the main window shows the Dictations list or a pushed dictation
- **THEN** one scroll view lies under the toolbar beside the sidebar, so the system draws its soft edge and no band

#### Scenario: One scroll view in the detail
- **WHEN** the detail is laid out with a long text
- **THEN** its column contains exactly one scroll view, and the reading text is inside it

### Requirement: Dictation detail
The detail SHALL show the localized date as the title on one line, the localized time in Martian Mono followed by the app, duration and language as the subtitle, the outcome when it was not a clean insertion, the shown text in a selectable TextKit 2 view within a 680 pt reading measure leading-aligned to the title, the hallmark "on this Mac · <engine> · <decode seconds> s · <time>", and the fineness line unless it is turned off.

#### Scenario: Gold only in the hallmark
- **WHEN** any dictation detail is rendered with no transcription running
- **THEN** the only gold element is the hallmark

### Requirement: Detail controls
The detail SHALL offer Play, Retry, Copy and Delete, Undo AI Edit only when it applies, and Restore Previous Transcript only after a retry. A control that cannot act SHALL be absent, not disabled; only while a transcription runs do Transcribe, Retry, Restore Previous Transcript and Delete stay in place, dimmed, so keyboard and VoiceOver focus does not jump.

#### Scenario: No dead control
- **WHEN** a dictation has no audio
- **THEN** Play and Retry are absent and Copy and Delete remain

#### Scenario: A transcribed dictation
- **WHEN** the user selects a dictation transcribed by Parakeet Ultra in 0.21 s at 14:02 on a Mac with a 24-hour clock
- **THEN** the hallmark reads "on this Mac · Parakeet Ultra · 0.21 s · 14:02" and the fineness line reads "100% your words"

#### Scenario: Long text
- **WHEN** a dictation's text is 5 MB
- **THEN** the detail opens and scrolls without the SwiftUI `TextEditor`, through an `NSTextView` that uses TextKit 2 and lays out only what is visible

#### Scenario: Untranscribed
- **WHEN** the selected dictation has readable audio but no text
- **THEN** the detail says "Not transcribed yet. The audio is safe." and offers Transcribe and Play, with no hallmark and no fineness line

#### Scenario: Audio expired
- **WHEN** the dictation's audio was deleted by the audio retention setting
- **THEN** Play and Retry are absent and the line "Audio deleted. The text stays." says the audio is gone, without naming a window (the window that deleted it is not stored, and the setting may have changed since; QA F8), and the text stays

### Requirement: Dictations accessibility
Every Dictations row, control and reading SHALL have an accessibility label or value computed from state: each row reads its time, app, duration, marker and preview; the fineness line is focusable and its value includes the per-mille reading; Play and Pause are labelled as verbs; the playback position value is read in whole seconds, so it changes at most once a second during playback; a running transcription is announced as "Transcribing".

#### Scenario: Fineness without hover
- **WHEN** a VoiceOver or keyboard user focuses the fineness line of a dictation with fineness 962
- **THEN** VoiceOver reads the line once with the value "fineness 962", and Return (or Space) opens the popover

#### Scenario: Row label
- **WHEN** VoiceOver reads a row for a 12-second dictation into Notes at 14:02 that was copied
- **THEN** it reads "14:02, Notes, 12 seconds, Copied" followed by the preview

### Requirement: Fineness measure
Halo SHALL compute fineness as the share of output words that came from the raw transcript unchanged, where words are runs of non-whitespace characters compared exactly and unchanged words are those a word-level diff of output against raw keeps, expressed per mille and rounded down. Identical word sequences SHALL measure 1000 without a diff. When the differing span on either side exceeds 2,000 words, fineness SHALL be unknown and no line SHALL be shown.

#### Scenario: Unchanged
- **WHEN** raw and output are both "send the report today"
- **THEN** fineness is 1000

#### Scenario: Cleaned
- **WHEN** raw is "um send the the report today" and output is "Send the report today."
- **THEN** unchanged words are "the" and "report" (2 of 4) and fineness is 500

#### Scenario: Empty output
- **WHEN** raw has words and output is empty
- **THEN** fineness is 0

#### Scenario: Too large to measure
- **WHEN** raw and output differ in words spread across more than 2,000 words
- **THEN** fineness is unknown and neither the line nor the popover is shown

### Requirement: Fineness display
The fineness line SHALL read "100% your words" only when every output word is unchanged and otherwise "N% your words, M% cleaned up" with N rounded down, at most 99, and M = 100 - N. A list row SHALL show the compact "N% your words" only when fineness is below 1000. The per-mille reading "fineness NNN" SHALL appear only in the popover and the line's accessibility value. Settings › Advanced "Show how much Halo changed" SHALL hide the line, the compact row figure and the popover.

#### Scenario: Unchanged line
- **WHEN** fineness is 1000
- **THEN** the line is "100% your words" and the row shows no fineness

#### Scenario: Cleaned line
- **WHEN** fineness is 500
- **THEN** the line is "50% your words, 50% cleaned up", the row shows "50% your words", and the popover reads "fineness 500"

#### Scenario: Almost unchanged
- **WHEN** 999 of 1,000 output words are unchanged
- **THEN** the line reads "99% your words, 1% cleaned up", never 100%

#### Scenario: Hidden
- **WHEN** "Show how much Halo changed" is off
- **THEN** no list row and no detail shows a fineness figure, line or popover

### Requirement: Undo AI Edit
When a dictation has no saved correction and its cleaned text is nonblank and differs from its raw text, the detail SHALL offer "Undo AI Edit", which shows the nonblank raw text byte for byte and persists that choice, and then "Redo AI Edit", which shows the cleaned text again. When that dictation is the most recent transcript, Paste Last Transcript SHALL follow the text the user chose.

#### Scenario: Before cleanup exists
- **WHEN** a dictation's cleaned text equals its raw text
- **THEN** the detail shows no Undo AI Edit control

#### Scenario: Undo restores the exact raw text
- **WHEN** raw is "um, ship it" and cleaned is "Ship it." and the user chooses Undo AI Edit
- **THEN** the detail text and Copy produce exactly "um, ship it", the choice survives a relaunch, and the fineness line reads "100% your words"

#### Scenario: Paste Last follows the choice
- **WHEN** the undone dictation is the most recent transcript and the user chooses Paste Last Transcript
- **THEN** "um, ship it" is pasted

### Requirement: Shown dictation text
The detail and Copy SHALL use the saved correction when present, then the nonblank cleaned text unless Undo AI Edit was chosen, then the nonblank raw text. A value made up of spaces, tabs, carriage returns or line feeds is blank. Nonblank text SHALL retain its original bytes. A blank saved correction SHALL leave the transcript empty and prevent a Copy write.

#### Scenario: Whitespace-only legacy cleanup
- **WHEN** an older uncorrected dictation has a tab-only cleanup result and a nonblank raw transcript
- **THEN** the row preview, the detail and Copy use its raw words, and the Undo AI Edit control is absent

#### Scenario: Explicit empty correction
- **WHEN** a dictation with older raw and cleaned text has an explicitly saved blank correction
- **THEN** the shown transcript is empty and Copy leaves the pasteboard unchanged without confirming a write

### Requirement: Copy from Dictations
Copy from Dictations (the button, ⌘C and the row menu) SHALL write the shown text as plain text with normal pasteboard behavior, without the concealed or transient markers that insertion uses, and SHALL confirm a successful write.

#### Scenario: Deliberate copy
- **WHEN** the user copies a dictation
- **THEN** the pasteboard holds its shown text and no concealed or transient type, the Copy button reads "Copied" for about a second, and VoiceOver hears "Copied"

### Requirement: Replay
Halo SHALL play a dictation's audio from decrypted samples held in memory, through `AVAudioEngine`, without writing audio to any file. Playback SHALL stop when the selection changes, the window closes or a new dictation is about to start. The position SHALL be shown in Martian Mono and updated only while playing.

#### Scenario: Play
- **WHEN** the user selects a dictation with audio and presses Space
- **THEN** the audio plays from the start and the position advances

#### Scenario: A new dictation interrupts
- **WHEN** audio is playing, or a play is still reading its audio, and the user starts a dictation with Fn
- **THEN** playback stops before capture starts recording, and no audio starts while the dictation captures

#### Scenario: The selection moves while audio is read
- **WHEN** the user presses Play and selects another dictation before the audio was read
- **THEN** nothing plays

### Requirement: Retry with another model
Halo SHALL let the user re-transcribe a dictation's stored audio with any ready speech engine other than the one that produced its current text and that can serve the dictation's language. When no other engine can serve it, Retry SHALL be absent. Retry SHALL work with no network.

#### Scenario: Retry with Parakeet TDT v2
- **WHEN** Parakeet TDT v2 is installed, the dictation is English, its text came from Parakeet Ultra, and the user chooses Retry › Parakeet TDT v2
- **THEN** the text is replaced by v2's transcript, the hallmark names Parakeet TDT v2, and Restore Previous Transcript (or ⌘Z) restores the previous text and engine

#### Scenario: Only other installed engines
- **WHEN** only Parakeet Ultra and Apple Speech can serve English and the dictation's text came from Parakeet Ultra
- **THEN** Retry offers only Apple Speech

#### Scenario: Offline
- **WHEN** the Mac has no network and the user retries
- **THEN** the retry completes with a local engine

#### Scenario: No other engine
- **WHEN** only the engine that produced the text can serve the dictation's language
- **THEN** the detail shows no Retry control

### Requirement: Retry keeps the previous transcript
A retry SHALL replace the transcript and SHALL keep the whole previous transcript (raw and cleaned text, cleanup model and time, the Undo AI Edit choice, corrected text, engine, decode time and replacements) so that Restore Previous Transcript, and Edit › Undo while the window is open, bring back exactly what the dictation showed, including after the window closes or Halo relaunches (QA F2).

#### Scenario: Undo and Redo
- **WHEN** the user retries a dictation, chooses Edit › Undo Retry, then Edit › Redo Retry
- **THEN** Undo brings back the earlier text with Redo offered, and Redo brings back the retried text

#### Scenario: Previous text survives
- **WHEN** the user retries a dictation, closes the window and relaunches Halo
- **THEN** Restore Previous Transcript still brings back the earlier text

#### Scenario: Restore keeps the cleaned text
- **WHEN** cleanup changed a dictation's words and the user retries it, then chooses Restore Previous Transcript
- **THEN** the detail shows the cleaned text it showed before the retry, with Undo AI Edit offered, not the raw words

### Requirement: Retry progress and failure
While a retry or a recovery transcription runs, the item SHALL show the Writing motion and keep its text; a failure SHALL leave the text unchanged and say so. A retry or transcription the user starts SHALL be announced to VoiceOver when it starts ("Transcribing") and when it ends ("Transcribed" or the failure line).

#### Scenario: Retry fails
- **WHEN** a retry with Parakeet TDT v2 fails
- **THEN** the detail says "Couldn't transcribe with Parakeet TDT v2. The text is unchanged." and the stored text is unchanged

### Requirement: Retry never interferes with dictation
A retry SHALL run through a speech session of kind `history` whose Core ML work is scheduled after dictation finals and is never dropped, and SHALL NOT cancel, replace or precede a live dictation's session. Retry and recovery timings SHALL NOT be recorded as dictation latency (`endOfSpeechToText`).

#### Scenario: Dictation during a retry
- **WHEN** a retry is running and the user dictates into another app
- **THEN** the live dictation is inserted, and the retry finishes after it

#### Scenario: Not dictation latency
- **WHEN** a retry finishes
- **THEN** no `endOfSpeechToText` interval is recorded for it

### Requirement: No-field notice tells the truth
When a dictation finds no text field, the bar, the island and the status line SHALL say "No text field. Saved to Dictations." with an Open action only when the dictation is kept (history on and the library open), and "No text field. Copied instead." otherwise; the island's VoiceOver line SHALL match. Open SHALL bring up the main window on Dictations with that dictation selected.

#### Scenario: Kept
- **WHEN** history is on and a dictation finds no text field
- **THEN** the bar says "No text field. Saved to Dictations." and Open shows that dictation selected

#### Scenario: Not kept
- **WHEN** "Keep dictations" is "Don't keep" and a dictation finds no text field
- **THEN** the bar says "No text field. Copied instead." with no Open, and VoiceOver hears "Listening, no text field, copying instead"

### Requirement: Delete
Delete SHALL ask for confirmation, then crypto-shred the dictation: delete its row (with its previous transcript), its index entries and its wrapped audio key in one transaction, truncate the WAL checkpoint, and only then unlink the audio file. "Delete All Dictations…" in Settings › Privacy SHALL do the same for every dictation except one recording at that moment, including a dictation left recording by a recovery or finish that could not write its file.

#### Scenario: Delete one
- **WHEN** the user deletes a dictation and confirms
- **THEN** a full-text search for its words returns nothing, its audio file is gone, and a copy of that audio file taken before deletion cannot be decrypted with any key left in the library

#### Scenario: Delete all
- **WHEN** the user chooses Delete All Dictations and confirms
- **THEN** the library holds no dictation and no dictation audio, and meetings and notes are unchanged

#### Scenario: Delete all with a stale journal
- **WHEN** a dictation was left recording because its transcription failed after a failed audio write and its audio could not be moved, another dictation is recording, and the user chooses Delete All Dictations and confirms
- **THEN** the stale dictation and its audio are deleted, and the dictation recording now keeps its journal and is stored when it finishes

#### Scenario: A single delete is refused before commit
- **WHEN** the library refuses a confirmed deletion of one dictation
- **THEN** the dictation stays available and one dismissible toast announces that it was kept

#### Scenario: Delete All is refused before commit
- **WHEN** the library refuses Delete All Dictations
- **THEN** Settings › Privacy explains under the Delete All Dictations button that the dictations are still on this Mac

### Requirement: Retention choices
Settings › Privacy SHALL offer "Keep dictations" (24 hours, 7 days, 30 days, Forever, Don't keep; default 30 days) and "Keep dictation audio" (Until transcribed, 24 hours, 7 days, 30 days, Same as dictations; default Same as dictations), each ordered shortest to longest, where the audio picker shows only the choices shorter than the dictation window plus Until transcribed and Same as dictations. Audio SHALL never be kept longer than its dictation. Reset Settings SHALL restore the defaults.

#### Scenario: Audio shorter than text
- **WHEN** "Keep dictation audio" is 24 hours and a dictation is two days old
- **THEN** its text stays and its audio is deleted

#### Scenario: No dead option
- **WHEN** "Keep dictations" is 24 hours
- **THEN** "Keep dictation audio" offers only Until transcribed and Same as dictations

#### Scenario: Until transcribed
- **WHEN** "Keep dictation audio" is "Until transcribed" and a dictation finishes with text, live, by Transcribe or by recovery
- **THEN** its audio is deleted as the text is stored, while an untranscribed dictation keeps its audio

#### Scenario: Don't keep
- **WHEN** "Keep dictations" is "Don't keep" and a dictation is inserted
- **THEN** the dictation and its audio are deleted when the session settles, and the journal still protected the audio while recording

#### Scenario: Don't keep and a failed transcription
- **WHEN** "Keep dictations" is "Don't keep" and a dictation's words could not be transcribed, or it was recovered after a crash
- **THEN** it keeps its audio for 24 hours, as the Privacy Policy says, so that it can be transcribed

#### Scenario: Forever
- **WHEN** "Keep dictations" is Forever
- **THEN** no sweep deletes a dictation, whatever its age

### Requirement: Retention sweep
Expired dictations and audio SHALL be crypto-shredded by a sweep that runs at launch, after a settings change, on wake and every hour, and that never touches a dictation that is recording now (its journal open in this process). A dictation left recording by a recovery or finish that could not write its file SHALL expire like any other. The windows SHALL be recomputed only at launch and after a settings change, and only rows whose window changes SHALL be written.

#### Scenario: Default window
- **WHEN** a dictation was created 30 days ago and the settings are the defaults
- **THEN** the next sweep deletes it and its audio

#### Scenario: Recording is never swept
- **WHEN** a sweep runs while a dictation is recording under "Don't keep"
- **THEN** the recording dictation and its journal are untouched

#### Scenario: A stale journal expires
- **WHEN** a dictation left recording by a failed recovery is older than a shortened "Keep dictations" window
- **THEN** the sweep deletes it and its audio, while a dictation recording now is untouched

### Requirement: Shortening retention asks first
A settings change that would delete existing dictations or audio SHALL first state how many and ask, and Cancel SHALL restore the previous choice and delete nothing.

#### Scenario: Shortening asks first
- **WHEN** the user changes "Keep dictations" from 30 days to 7 days while 12 dictations are older than 7 days
- **THEN** Halo asks "Delete 12 dictations older than 7 days now?", and Cancel restores 30 days and deletes nothing

#### Scenario: Shortening audio asks first
- **WHEN** the user changes "Keep dictation audio" to 24 hours while 12 dictations older than 24 hours have audio
- **THEN** Halo asks "Delete the audio of 12 dictations older than 24 hours now? The text stays."

#### Scenario: Reset Settings from Forever
- **WHEN** "Keep dictations" is Forever, 4 dictations are older than 30 days, and the user chooses Reset Settings
- **THEN** Settings › Privacy asks "Delete 4 dictations older than 30 days now?", and Cancel keeps Forever and deletes nothing

### Requirement: Privacy of history
Logs SHALL contain codes and counts only for every history operation (journal, recovery, retention, retry, playback) and SHALL NOT contain transcript text, its length, word counts, app names, bundle ids or audio. The Privacy Policy and the Terms bundled in Halo and published from `docs/legal/` SHALL state what this build keeps for dictations, for how long, and what deletion does.

#### Scenario: Log content
- **WHEN** an automated test runs a dictation sequence carrying a unique marker word through journaling, retention, a retry and deletion, and reads the unified log for its process
- **THEN** no entry contains the marker, and every history and retention entry matches the documented code-and-count forms

#### Scenario: Policy matches the build
- **WHEN** the change is merged
- **THEN** `docs/legal/privacy.md` and `docs/legal/terms.md` are byte-identical to their copies in `App/Resources/Legal/`, and neither says that dictation text is not written into the library
