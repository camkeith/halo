# Spec Delta: transcript-player

## Purpose

Defines the shared transcript player (waveform envelope, time ruler, playback, speeds, the word timeline and its alignment to the shown text, reading-text highlighting, keyboard, VoiceOver, Reduce Motion, expired audio and the privacy of decrypted audio), its use in the Dictations detail (Part A), and the meeting replay (Part B, built after add-meeting-capture merges). It supersedes add-dictation-history's Replay requirement.

## ADDED Requirements

### Requirement: One player for transcripts
Halo SHALL provide one transcript player: a HaloUI view that draws from a value state and a position closure and reports intents through closures, and one app-side controller that owns the audio, the position, the speed and the word timeline. Only one recording SHALL play at a time in the app; starting one SHALL stop any other.

#### Scenario: Starting another recording
- **WHEN** a dictation is playing and the user plays another item's audio
- **THEN** the first stops before the second starts

### Requirement: Playback speeds
The player SHALL offer exactly the speeds 0.5×, 0.75×, 1×, 1.25×, 1.5×, 1.75×, 2× and 3×, SHALL keep the voice's pitch at every speed, and SHALL change speed while playing without a gap or a restart. `[` SHALL step one speed down and `]` one up, stopping at the ends.

#### Scenario: Faster keeps pitch
- **WHEN** a dictation is playing at 1× and the user presses `]` twice
- **THEN** playback continues at 1.5× from the same position with the voice at its original pitch, and the speed control reads "1.5×"

#### Scenario: Clamped at the ends
- **WHEN** the speed is 3× and the user presses `]`
- **THEN** the speed stays 3×

### Requirement: Speed labels and memory
Speed labels SHALL use the locale's decimal separator and the multiplication sign. The speed SHALL be remembered per kind (dictation, meeting) as a plain setting with default 1×, and Reset Settings SHALL restore 1×.

#### Scenario: Remembered per kind
- **WHEN** the user sets 1.75× on one dictation and opens another dictation
- **THEN** the second plays at 1.75×, and a meeting still plays at the meeting speed

#### Scenario: Locale
- **WHEN** the Mac's region is Germany and the speed is 1.5
- **THEN** the control reads "1,5×" and VoiceOver reads the value as 1.5 times

### Requirement: Seeking and position
The player SHALL seek by clicking or dragging on the waveform, by clicking a timed word and by keyboard, and SHALL report the position in recording time at every speed, shown as elapsed time ("0:04 / 0:12", or `h:mm:ss` from one hour), never as a time of day. At the end the player SHALL return to the start, paused, with highlighting off.

#### Scenario: Seek while playing
- **WHEN** a dictation is playing at 0:03 and the user clicks the waveform at 0:09
- **THEN** playback continues from 0:09 within one audio buffer and the position reads "0:09 / 0:12"

#### Scenario: Drag to scrub
- **WHEN** the user drags across the waveform while playing
- **THEN** audio pauses during the drag and resumes from the release point

#### Scenario: End of recording
- **WHEN** playback reaches the end
- **THEN** the player is paused at 0:00, the text is plain ink, and the next Play starts from the start

### Requirement: Waveform envelope
The player SHALL draw the recording as a mirrored filled contour, never bars, computed from the decrypted samples as 100 peaks per second, reduced to the view's width, with heights on a decibel scale and a minimum 1 pt line. Unplayed audio SHALL be ink-3, played audio ink, and the playhead a 1.5 pt ink line. Nothing in the player SHALL be gold.

#### Scenario: Silence
- **WHEN** part of the recording is silent
- **THEN** that part draws as a 1 pt line, not as an empty gap

#### Scenario: No gold
- **WHEN** the player is drawn in any state, light or dark
- **THEN** no layer of the player uses a gold token

### Requirement: Time ruler and draw-in
A ruler under the contour SHALL show ticks and elapsed-time labels in Martian Mono 11 ink-3, with the label step chosen so labels are at least 48 pt apart. When an envelope first appears, the contour and ruler SHALL draw in left to right over 220 ms, once per load.

#### Scenario: A 12 second dictation
- **WHEN** a 12 s dictation's detail opens at the default window width
- **THEN** the ruler labels are elapsed times starting at 0:00 and at least 48 pt apart

#### Scenario: Draw-in once
- **WHEN** the window is resized after the envelope appeared
- **THEN** the contour redraws at the new width without drawing in again

### Requirement: Hover read-out on the waveform
Hovering the waveform SHALL show a hover line and a label with the elapsed time at the pointer and up to six words spoken there, or the time alone when no timeline is available. The label SHALL have no stroke and SHALL follow the pointer with a lookup under 1 ms.

#### Scenario: Words at the pointer
- **WHEN** the pointer rests over 0:07 of a timed dictation
- **THEN** a label reads "0:07 · " followed by the words spoken from about that time

### Requirement: Word timeline from the audio
For a transcribed dictation with readable audio, the app SHALL obtain word times by running one word timing pass on the decrypted samples, through the same queue as other history passes, and never while a dictation is capturing. A queued pass for a dictation that is no longer shown SHALL be dropped.

#### Scenario: First open
- **WHEN** the user opens a 60 s dictation's detail on the M4 Max with Parakeet Ultra ready
- **THEN** its words light during playback within 1 s of opening

#### Scenario: Retry waits for a timing pass
- **WHEN** a timing pass is running and the user chooses Retry
- **THEN** the retry starts after the timing pass ends, and neither cancels the other

#### Scenario: Browsing away
- **WHEN** a timing pass for one dictation is queued and the user opens another dictation before it starts
- **THEN** the first pass is dropped and only the second runs

### Requirement: Word times are never stored
Word times SHALL be kept only in memory, for at most 64 dictations, least recently used out first, and cleared at quit, on library lock or close, on memory pressure, and per dictation on delete or audio removal. No word time SHALL be written to the store or any file, and no migration SHALL be added for it.

#### Scenario: Nothing persisted
- **WHEN** the user plays a dictation and quits Halo
- **THEN** the library database and the app's files hold no word time for it

### Requirement: Alignment to the shown text
The word timeline SHALL be aligned to the text the detail shows (corrected, cleaned or raw) by a pure aligner: word tokens from the dictation's language tokenizer, compared case-, diacritic- and width-insensitively without surrounding punctuation, matched in order. Entry starts SHALL never decrease.

#### Scenario: Cleaned text skips fillers
- **WHEN** the spoken words were "um so send the report today" and the shown cleaned text is "So send the report today."
- **THEN** "So" lights when "so" was spoken, nothing is current while "um" plays, and the period stays with "today"

#### Scenario: Dictionary spelling
- **WHEN** the recognizer heard "kubernetes" and the shown text has the dictionary spelling "Kubernetes"
- **THEN** "Kubernetes" lights for the time "kubernetes" was spoken

### Requirement: Unmatched words
Shown words with no match SHALL take the time of the recognized words they replaced, spread by character share, or share the silence between their neighbors when nothing was replaced. Recognized words with no shown counterpart SHALL light nothing.

#### Scenario: Snippet expansion
- **WHEN** the user said "my address" and the shown text holds its two-line expansion
- **THEN** the expansion's words light across the time "my address" was spoken

#### Scenario: Number written as digits
- **WHEN** the recognizer heard "twenty five" and the shown text has "25"
- **THEN** "25" lights for the time "twenty five" was spoken

### Requirement: Coverage floor
When fewer than half of the shown words are matched, highlighting SHALL be off for that text, and the player SHALL still play.

#### Scenario: Mostly rewritten text
- **WHEN** a correction replaced most of the words so that under half of the shown words match
- **THEN** the text is plain ink during playback and the waveform player still works

### Requirement: Realign when the text changes
When the shown text changes (Undo AI Edit, Redo AI Edit, Correct…, a replacement's Undo, Retry, Transcribe, Restore Previous Transcript), the timeline SHALL be realigned from the cached words without another timing pass, keeping the position.

#### Scenario: Undo AI Edit shows the fillers
- **WHEN** the user chooses Undo AI Edit while paused mid-way
- **THEN** the raw text is shown with "um" timed at its spoken time, the played prefix is recomputed at the same position, and no timing pass runs

### Requirement: Reading text follows playback
While a dictation is playing, or paused after its start, played words SHALL be ink, unplayed words ink-2, and the current word SHALL sit on a soft rounded neutral fill that moves from word to word. At rest the text SHALL be plain ink with no fill.

#### Scenario: Words darken as they play
- **WHEN** a timed dictation plays past its third word
- **THEN** the first three words are ink, the third has the neutral fill, and the rest are ink-2

#### Scenario: At rest
- **WHEN** a dictation's detail opens and nothing has played
- **THEN** every word is ink and no word has a fill

### Requirement: Highlighting never edits the text
Highlight colors SHALL be applied without editing the text storage, so selection, replacement markers and the accessibility text are unchanged. The current-word fill SHALL never be gold and SHALL have no outline, except that Increase Contrast SHALL add a 1.5 pt ink underline to the current word.

#### Scenario: Text unchanged
- **WHEN** a dictation plays from start to end
- **THEN** the reading text's storage and its attributes are identical before and after

#### Scenario: Increase Contrast
- **WHEN** Increase Contrast is on and a word is current
- **THEN** that word has the fill and a 1.5 pt ink underline

### Requirement: Click a word to play from it
A plain click without drag on a timed word SHALL seek to that word's start: a playing player SHALL continue from it, and a paused or idle player SHALL move there and show it as current. The word's context menu SHALL begin with Play from Here, which seeks and plays. Double-click and drag SHALL still select text.

#### Scenario: Click while playing
- **WHEN** a dictation is playing and the user clicks a word near the end
- **THEN** playback continues from that word's start

#### Scenario: Play from Here
- **WHEN** the user Control-clicks a word in a paused dictation and chooses Play from Here
- **THEN** playback starts from that word

#### Scenario: Selecting still works
- **WHEN** the user double-clicks a word
- **THEN** the word is selected

### Requirement: The page keeps the current word in view
While playing, when the current word's line leaves the visible text area, the view SHALL scroll it to a third of the way down over 220 ms. A user scroll while playing SHALL stop following and show Jump to Playing, which SHALL scroll back and resume following; any seek SHALL resume following. Reduce Motion SHALL make the scroll instant.

#### Scenario: Following
- **WHEN** a long dictation plays past the bottom of the visible text
- **THEN** the view scrolls so the current word's line sits a third of the way down below the player

#### Scenario: The user scrolls away
- **WHEN** the user scrolls up while it plays
- **THEN** the view stops following and Jump to Playing appears over the bottom edge

### Requirement: Player in the Dictations detail
The Dictations detail SHALL show the player between the header and the text for every dictation with a recording: Play or Pause, the waveform with its ruler, the position and the speed, in one row within the reading measure. The footer SHALL no longer have a Play button; Play SHALL stay in the row's context menu and on Space in the list.

#### Scenario: Player shown
- **WHEN** the user opens a dictation with audio
- **THEN** the player row is under the header and the footer has no Play button

### Requirement: Pinned player without a band
The player row SHALL stay pinned under the toolbar on the ground color when the page scrolls past it, with no rule line, shadow or second scroll view, and SHALL keep its height from the moment the detail opens so nothing moves when the envelope arrives.

#### Scenario: Sticky player
- **WHEN** the user scrolls a long dictation down
- **THEN** the player row stays under the toolbar, the text scrolls under it, and the detail still has exactly one scroll view

#### Scenario: No layout jump
- **WHEN** a detail opens and its envelope arrives 200 ms later
- **THEN** no view in the detail changes position

### Requirement: Controls without outlines
The player's bare controls (the speed control, and in Part B the skip, Skip Silences and Volume controls) SHALL have no stroke at rest and SHALL show a soft rounded neutral hover fill fading in over about 120 ms, a deeper pressed fill and the pointing-hand cursor, instant under Reduce Motion. Play or Pause SHALL be a filled graphite circle. Every icon-only control SHALL have a tooltip naming its action and key and an accessibility label.

#### Scenario: Hover the speed control
- **WHEN** the pointer enters the speed control
- **THEN** a soft neutral fill appears behind "1×" with no outline, and the tooltip reads "Playback speed ([ and ])"

### Requirement: Controls menu
A Controls menu SHALL list Play or Pause (Space), Skip Back 5 Seconds (⌥⌘←), Skip Forward 5 Seconds (⌥⌘→), Slower (`[`), Faster (`]`) and Jump to Playing. The chords SHALL be registered in the library shortcut table and pass the collision tests.

#### Scenario: Menu lists the keys
- **WHEN** the user opens the Controls menu with a dictation shown
- **THEN** each item shows its key and is enabled

### Requirement: Controls menu validation
Controls menu items SHALL be enabled only while the main window is key, a playable dictation is shown or selected, and focus is on the Dictations list, the reading text, the detail or a player control. A disabled item SHALL leave the key to the focused control.

#### Scenario: Space in a field
- **WHEN** the toolbar search field has focus and the user presses Space
- **THEN** a space is typed and playback does not change

#### Scenario: Space on a focused button
- **WHEN** Full Keyboard Access focuses Copy in the detail and the user presses Space
- **THEN** Copy is pressed and playback does not change

### Requirement: Keys in the reading text and on the waveform
Space in the reading text SHALL play or pause, and Page Down SHALL still page. With the waveform focused, ← and → SHALL seek 5 s, ⌥← and ⌥→ SHALL move to the previous or next timed word, and Home and End SHALL go to the start and end.

#### Scenario: Space after clicking a word
- **WHEN** the user clicks a word in a playing dictation and presses Space
- **THEN** playback pauses

#### Scenario: Arrow on the waveform
- **WHEN** the waveform has focus at 0:04 and the user presses →
- **THEN** the position becomes 0:09

### Requirement: Player accessibility
The player SHALL be a VoiceOver group "Playback". Play or Pause SHALL be labelled "Play dictation" or "Pause dictation" with the position in whole seconds as its value. The waveform SHALL be an adjustable element "Playback position" moving 5 s per step. The speed SHALL be "Playback speed" with a value such as "1.5 times". Playback SHALL NOT announce each word.

#### Scenario: Adjust with VoiceOver
- **WHEN** VoiceOver focuses the waveform at 4 s of 12 and the user swipes up
- **THEN** the position moves to 9 s and VoiceOver reads "9 seconds of 12 seconds"

### Requirement: Reduce Motion
With Reduce Motion on, the playhead and played tint SHALL move in 250 ms steps without interpolation, the current-word fill and following scroll SHALL change instantly, and the envelope SHALL fade in over 120 ms instead of drawing in.

#### Scenario: Reduce Motion
- **WHEN** Reduce Motion is on and a dictation plays
- **THEN** the playhead steps every 250 ms with no eased motion and the current-word fill jumps between words

### Requirement: Player energy
The player's display link SHALL run only while playing and the window is visible. No timer, display link or animation SHALL run for the player while it is paused or idle, and pausing SHALL release the audio output device.

#### Scenario: Idle costs nothing
- **WHEN** a dictation is paused in the detail
- **THEN** no display link or repeating timer is running for the player

### Requirement: Interruptions keep the position
A dictation about to capture SHALL pause playback before the microphone starts and keep the position, and no audio SHALL play while a dictation captures. An output device change and system sleep SHALL pause and keep the position. Within one app session, reopening a dictation SHALL show the position it was left at.

#### Scenario: Dictating while replaying
- **WHEN** a dictation is playing at 0:06 and the user holds Fn to dictate
- **THEN** playback pauses before capture starts, and Play afterwards resumes from 0:06

#### Scenario: Headphones unplugged
- **WHEN** the output device changes while playing
- **THEN** playback pauses at its position

### Requirement: Unloading
Opening another item, closing the window, locking the library, deleting the dictation or removing its audio SHALL stop playback and unload the player's audio.

#### Scenario: Delete while playing
- **WHEN** the user deletes the dictation that is playing
- **THEN** playback stops and its audio is unloaded

### Requirement: Decrypted audio stays in memory and is zeroed
The player SHALL read and decrypt a dictation's audio into memory when its detail opens and SHALL NOT write audio, an envelope or word times to any file. On unload the app SHALL overwrite with zeros every sample buffer it owns: the samples array, the PCM buffer and the data chunks it built for the timing pass.

#### Scenario: Unload zeroes buffers
- **WHEN** the user opens another dictation after playing one
- **THEN** the first dictation's samples array and PCM buffer read as zeros before they are released

#### Scenario: Nothing on disk
- **WHEN** a dictation is played from start to end
- **THEN** the player opens no file for writing

### Requirement: Expired audio
When a dictation's audio was removed by retention, the detail SHALL show its transcript and, in place of the player, one line naming the removal date and the window: "Audio removed on December 8, after 7 days. The transcript stays.", or for audio kept until transcription, "Audio removed after transcription on December 1. The transcript stays."

#### Scenario: Removed after the window
- **WHEN** a dictation from December 1 has its audio removed by a 7 day window
- **THEN** the detail shows the transcript and "Audio removed on December 8, after 7 days. The transcript stays." and no player

### Requirement: Removal date
The removal date SHALL be the creation date plus the current audio window, or the creation date when audio is kept until transcription, formatted for the Mac's locale with the year only when it is not the current year.

#### Scenario: Last year
- **WHEN** the removal date is in a previous year
- **THEN** the line includes the year

### Requirement: Unreadable and untimed audio
Unreadable audio SHALL keep the line "Audio can't be read." with no player. A dictation whose language no engine can time SHALL play with the waveform and plain ink text, and no error SHALL be shown.

#### Scenario: Untimed but playable
- **WHEN** no engine can time the dictation's language
- **THEN** the player plays with the waveform, the text stays plain ink, and no error is shown

### Requirement: Player snapshots
Every Part A player state SHALL have whole-window snapshot entries in light and dark (design.md D17), built from fixtures generated in code. No recorded or synthesized audio file SHALL be committed.

#### Scenario: Snapshot review
- **WHEN** `make snapshots` runs
- **THEN** each listed state renders in light and dark with no truncated text and no outlined bare control

### Requirement: Meeting replay bar (Part B)
After add-meeting-capture merges, the meeting page SHALL show the player as a bar docked at the bottom when the meeting is done, interrupted or failed with audio on either track, and no player while the meeting is live. The bar SHALL hold Play or Pause, Back 15 s, Forward 30 s, the speed (remembered as the meeting kind), Skip Silences, Volume and the position.

#### Scenario: Replay a finished call
- **WHEN** the owner opens a finished meeting and presses Space
- **THEN** both tracks play in step and the bar shows the position

#### Scenario: Live meeting
- **WHEN** a meeting is recording
- **THEN** its page shows no player

### Requirement: Two lanes and per-track volume (Part B)
The meeting waveform SHALL have two lanes, Me above and Others below, aligned by each track's start offset. Volume SHALL set Me and Others separately, and both tracks SHALL stay in step at every speed.

#### Scenario: Quiet the other side
- **WHEN** the owner sets Others to 30 percent in Volume
- **THEN** the Others track plays at 30 percent and Me is unchanged

### Requirement: Skip Silences shows its work (Part B)
Skip Silences SHALL jump over every stretch of 2 s or more with no transcript segment on either track, keeping 0.5 s on each side, and its label SHALL say how much time it saves, rounded to the minute ("saves 6 min", or "under 1 min").

#### Scenario: Skipping a pause
- **WHEN** Skip Silences is on and playback reaches a 40 s stretch with no segment
- **THEN** playback continues 0.5 s before the next segment

### Requirement: Meeting transcript follows playback (Part B)
The playing segment SHALL light by word from a per-segment timing pass aligned to the stored verbatim segment text, run lazily for the playing segment and the next two and kept in memory only; without word times the playing segment SHALL light as a whole. Following and Jump to Playing SHALL behave as in the Dictations detail.

#### Scenario: Words in a long call
- **WHEN** a 50 minute meeting plays at 34:10
- **THEN** the row holding 34:10 is in view, its words light as spoken, and only it and the next two segments are timed ahead

### Requirement: Meeting transcript stays verbatim (Part B)
Following playback SHALL keep the speaker inks (Me played ink and unplayed ink-2; Others played ink-2 and unplayed ink-3) and SHALL never change the stored transcript for display.

#### Scenario: Stored text untouched
- **WHEN** a meeting is replayed from start to end
- **THEN** every stored segment's text is unchanged

### Requirement: Meeting seeking, replay and loop (Part B)
Clicking any word or a row's timestamp SHALL seek there, and the row context menu SHALL offer Play from Here. R SHALL replay the current segment, and a second R within 1 s SHALL go to the segment before. Loop Selection SHALL repeat the selected span until Esc or a seek outside it.

#### Scenario: Replay a segment
- **WHEN** the owner presses R in the middle of a segment
- **THEN** playback restarts from that segment's start

### Requirement: Play a span (Part B)
A caller asking to play a span (a citation, action item or search hit) SHALL open the meeting, start 2 s before the span and underline the span's words in ink as they play.

#### Scenario: Play a cited span
- **WHEN** a caller asks to play the span 12:04.0 to 12:09.5
- **THEN** playback starts at 12:02.0 and the span's words are underlined in ink as they play

### Requirement: Meeting resume (Part B)
The last position of each meeting SHALL be kept in the encrypted store, never UserDefaults, written on pause, unload and every 10 s of playback. Reopening a meeting whose position is more than 30 s from either end SHALL offer "Resume at 34:12". If the lead declines a store column, the position SHALL be kept in memory for the app session only.

#### Scenario: Pick up where you left off
- **WHEN** the owner stopped a meeting at 34:12 yesterday and opens it today
- **THEN** the bar shows "Resume at 34:12" and Play continues from 34:12

### Requirement: Media keys and Now Playing (Part B)
While a meeting holds playback, Halo SHALL answer play, pause, toggle, skip back 15 s, skip forward 30 s and position changes from media keys and headphones, and Now Playing SHALL show "Halo replay" unless Settings › Meetings "Show meeting titles in Now Playing" (off by default) is on. Dictations SHALL NOT register media commands.

#### Scenario: AirPods pause
- **WHEN** a meeting is playing and the owner taps an AirPod
- **THEN** playback pauses and Now Playing shows "Halo replay"

### Requirement: Long recordings decrypt by range (Part B)
Meeting audio SHALL be decrypted on demand by frame range into a bounded ring about 10 s ahead of the playhead, each buffer zeroed when played or dropped, and the envelope SHALL be built by one streaming pass that zeroes each chunk. Both 16-bit and 32-bit float frames SHALL be read.

#### Scenario: Three hour meeting
- **WHEN** a three hour meeting plays
- **THEN** at most about 10 s of decrypted audio per track is held beyond the buffer being played

### Requirement: Expired meeting tracks (Part B)
With one track's audio removed by retention, the player SHALL play the other track, draw the removed lane as a flat line and show one line naming the removed track and its date. With both removed, the bar SHALL be replaced by "Audio removed on <date>. The transcript stays."

#### Scenario: Others expired first
- **WHEN** a meeting is 10 days old with Others kept 7 days and Me kept 30 days
- **THEN** the bar plays the Me track and says "Others' audio removed on <date>, after 7 days. Your track still plays."
