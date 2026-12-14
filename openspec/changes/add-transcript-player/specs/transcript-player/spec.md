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
- **THEN** the chip reads "1,5×" and the VoiceOver value is "1,5x"

### Requirement: Speed chip
The speed SHALL be shown as a compact chip with the exact speed, a bare label with the soft rounded hover fill and no outline. Clicking it SHALL open the speed popover anchored to it with an arrow. `[` and `]` SHALL step one notch without opening the popover. Option-click on the chip SHALL reset the speed to 1× without opening the popover.

#### Scenario: Option-click resets
- **WHEN** the speed is 2× and the user Option-clicks the chip
- **THEN** the speed becomes 1× and no popover opens

### Requirement: Notched speed slider
The speed popover SHALL hold a horizontal slider with eight detents evenly spaced by step index, labels under 0.5×, 1×, 2× and 3× only, and the exact value on the thumb. Dragging SHALL snap the thumb to the nearest notch and apply each speed live while dragging, with pitch kept. Each notch crossing SHALL play one light alignment haptic. Under Reduce Motion the thumb SHALL jump between notches without a glide.

#### Scenario: Snap to a notch
- **WHEN** the user drags the thumb and releases it between the 1.25× and 1.5× notches, nearer 1.5×
- **THEN** the thumb rests on 1.5×, the thumb and the chip read "1.5×", and playback runs at 1.5×

#### Scenario: Live rate while dragging
- **WHEN** a dictation is playing at 1× and the user drags the thumb across the 1.25× and 1.5× notches without releasing
- **THEN** playback runs at 1.25× and then 1.5× during the drag, with no gap and the pitch unchanged

#### Scenario: Haptic tick per notch
- **WHEN** the user drags the thumb from 1× to 2× on a Force Touch trackpad
- **THEN** four alignment haptics play, one per notch crossed (1.25×, 1.5×, 1.75×, 2×)

### Requirement: Speed control keyboard and VoiceOver
In the speed popover ← and → SHALL step one notch, Home and End SHALL go to the ends, and Esc and Return SHALL close it and return focus to the chip. Nothing else the player row does SHALL move the keyboard focus. The chip SHALL be an adjustable VoiceOver element "Playback speed" with a value such as "1.5x" that steps one notch per increment or decrement.

#### Scenario: Keyboard in the popover
- **WHEN** the popover is open at 1× and the user presses → twice and then Esc
- **THEN** the speed is 1.5×, the popover closes and focus is on the chip

#### Scenario: VoiceOver adjusts by notch
- **WHEN** VoiceOver focuses the chip at 1.25× and the user swipes up
- **THEN** the speed becomes 1.5× and VoiceOver reads "Playback speed, 1.5x"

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
- **THEN** the player is paused at 0:00, the text fades back to plain ink, and the next Play starts from the start

### Requirement: Position at every speed
The position SHALL count recording time, not output time, at every speed, verified against the real player node and time pitch graph in offline manual rendering, SHALL follow what is heard (less what the time pitch unit reads ahead and the output device's latency, and holding at the start of a segment until it is heard), and SHALL be kept as a cached value while paused and after an output configuration change.

#### Scenario: Position at 3x
- **WHEN** the player graph renders 1 s of output at 3× after a seek to 0:02 in offline manual rendering
- **THEN** the reported position is 0:05 within one render quantum

#### Scenario: Seek after a speed change
- **WHEN** the speed changes from 3× to 1× while playing and the user then seeks to 0:05
- **THEN** 2 s later the reported position is 0:07, and nothing from before the seek is heard

#### Scenario: Bluetooth output
- **WHEN** playback starts on an output with 200 ms of latency
- **THEN** the playhead waits about 200 ms and then moves with the sound, and never runs ahead and steps back

#### Scenario: Paused position
- **WHEN** playback is paused at 0:07 and the engine has stopped rendering
- **THEN** the position still reads 0:07

### Requirement: Waveform envelope
The player SHALL draw the recording as a mirrored filled contour, never bars, computed from the decrypted samples as 100 peaks per second, reduced to the view's width (the maximum of a column's peaks when the column spans 1 s or less, the 90th percentile when it spans more), with heights on a decibel scale and a minimum 1 pt line. Unplayed audio SHALL be ink-3, played audio ink, and the playhead a 1.5 pt ink line. Nothing in the player SHALL be gold.

#### Scenario: Silence
- **WHEN** part of the recording is silent
- **THEN** that part draws as a 1 pt line, not as an empty gap

#### Scenario: No gold
- **WHEN** the player is drawn in any state, light or dark
- **THEN** no layer of the player uses a gold token

#### Scenario: A long recording stays readable
- **WHEN** a 45 minute recording with speech and long pauses is drawn at the default width
- **THEN** the contour is not a solid band: columns that are mostly silence draw at the 1 pt line

### Requirement: Time ruler and draw-in
A ruler under the contour SHALL show ticks and elapsed-time labels in Martian Mono 11 ink-3, with the label step chosen so labels are at least 48 pt apart. When an envelope first appears, the contour and ruler SHALL draw in left to right over 220 ms, once per load.

#### Scenario: A 12 second dictation
- **WHEN** a 12 s dictation's detail opens at the default window width
- **THEN** the ruler labels are elapsed times starting at 0:00 and at least 48 pt apart

#### Scenario: A 3 second dictation
- **WHEN** a 3 s dictation's detail opens at the default width
- **THEN** the contour fills the full width and the ruler labels are 0:00, 0:01 and 0:02

#### Scenario: Draw-in once
- **WHEN** the window is resized after the envelope appeared
- **THEN** the contour redraws at the new width without drawing in again

### Requirement: Hover read-out on the waveform
Hovering the waveform SHALL show a hover line and a label with the elapsed time at the pointer and up to six words spoken there, or the time alone when no timeline is available. The label SHALL have no stroke and SHALL follow the pointer with a lookup under 1 ms.

#### Scenario: Words at the pointer
- **WHEN** the pointer rests over 0:07 of a timed dictation
- **THEN** a label reads "0:07 · " followed by the words spoken from about that time

### Requirement: Chapter segments on the timeline
The player's timeline SHALL accept optional chapter segments (start, end, title) and marks (time, decision or action item). With no segments it SHALL draw a continuous baseline; with segments it SHALL draw one band per segment separated by small gaps. Hovering a segment SHALL show its title and its range in elapsed time, clicking a segment SHALL seek to its start, and marks SHALL be small ink ticks, never gold. Segments and marks SHALL be VoiceOver buttons that seek. Dictations pass no segments.

#### Scenario: Synthetic chapters
- **WHEN** the player is given three segments and one decision mark
- **THEN** the timeline shows three bands with gaps and one ink tick, and hovering the second band shows its title and "1:20 to 2:45"

#### Scenario: Click a chapter
- **WHEN** the user clicks the third band
- **THEN** the position moves to the third segment's start

#### Scenario: A dictation has no chapters
- **WHEN** a dictation's player is drawn
- **THEN** the ruler shows one continuous baseline and no bands

### Requirement: Word timeline from the audio
For a transcribed dictation with readable audio, the app SHALL obtain word times by running one word timing pass on the decrypted samples, through the same queue as other history passes, and never while a dictation is capturing.

#### Scenario: First open
- **WHEN** the user opens a 60 s dictation's detail on the M4 Max with Parakeet Ultra ready and waits
- **THEN** its words light during playback within 1.3 s of opening (the 300 ms dwell plus the 1 s pass)

### Requirement: When a timing pass starts
A timing pass SHALL start once its dictation has been shown for 300 ms, or at once on the first Play, hover over the waveform or word click, and SHALL NOT start on every selection. A queued pass for a dictation that is no longer shown SHALL be dropped.

#### Scenario: Moving through details
- **WHEN** the user opens five dictations one after the other, staying under 300 ms on each, and stops on the sixth
- **THEN** only the sixth dictation's timing pass starts

### Requirement: When a timing pass stops
A running pass SHALL be cancelled when its dictation is no longer shown or a dictation is about to capture, and its partial words SHALL be discarded. A pass cancelled for a capture SHALL be requested again when the dictation session settles if its dictation is still shown.

#### Scenario: Moving on cancels a running pass
- **WHEN** a timing pass of a 10 minute dictation is running and the user opens another dictation
- **THEN** the running pass is cancelled before its next window and its partial words are discarded

#### Scenario: Dictating cancels a running pass
- **WHEN** a timing pass is running and the user holds Fn to dictate
- **THEN** the pass is cancelled before its next window, and it is requested again after the dictation settles if the same dictation is still shown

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
Coverage SHALL be the share of shown words that are anchored, counting a shown word as anchored when it matches a recognized word or when it lies inside the range of a live stored replacement or snippet expansion (located in the shown text by its occurrence) whose gap holds at least one recognized word. When coverage is under one half, highlighting SHALL be off for that text, and the player SHALL still play.

#### Scenario: A dictation that is only a snippet trigger
- **WHEN** the user said only a snippet's trigger and the shown text is its expansion, with the snippet stored as a live replacement
- **THEN** coverage is 1 and the expansion's words light across the time the trigger was spoken

#### Scenario: A short dictation with a long expansion
- **WHEN** the shown text is 5 recognized words followed by a 12 word snippet expansion stored as a live replacement
- **THEN** highlighting is on for all 17 words

#### Scenario: An edited expansion
- **WHEN** the user's correction changed the words of an expansion so it no longer matches its stored replacement
- **THEN** those words count only by ordinary matching, and highlighting is off if coverage falls under one half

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

### Requirement: Engaging and disengaging fade
Engaging the highlight (the first Play, or the timeline becoming ready while playing) and disengaging it (the end of playback, including the waveform's played tint) SHALL fade over about 140 ms, and SHALL be instant under Reduce Motion. Per-word steps during playback SHALL be instant.

#### Scenario: Engaging fades
- **WHEN** the user presses Play on a timed dictation at rest
- **THEN** the unplayed words fade from ink to ink-2 over about 140 ms rather than switching in one frame

### Requirement: Current-word fill motion
The current-word fill SHALL glide for at most the lesser of 140 ms and half the word's on-screen time at the current rate, SHALL jump when that is under 50 ms, and SHALL jump or crossfade within 60 ms when the next word is on another line.

#### Scenario: Next word on a new line
- **WHEN** the current word is the last on a line and the next word starts the following line
- **THEN** the fill does not travel across the paragraph: it jumps or crossfades to the next word

#### Scenario: Fast playback
- **WHEN** a dictation plays at 3× and each word is on screen for about 100 ms
- **THEN** the fill jumps from word to word with no glide

### Requirement: Highlighting never edits the text
Highlight colors SHALL be applied without editing the text storage, so selection, replacement markers and the accessibility text are unchanged. The current-word fill SHALL never be gold and SHALL have no outline, except that Increase Contrast SHALL add a 1.5 pt ink underline to the current word.

#### Scenario: Text unchanged
- **WHEN** a dictation plays from start to end
- **THEN** the reading text's storage and its attributes are identical before and after

#### Scenario: Increase Contrast
- **WHEN** Increase Contrast is on and a word is current
- **THEN** that word has the fill and a 1.5 pt ink underline

### Requirement: Click a word to play from it
A plain click without drag on a timed word SHALL seek to that word's start, and a playing player SHALL continue from it at once. The word's context menu SHALL begin with Play from Here, which seeks and plays. Double-click and drag SHALL still select text.

#### Scenario: Click while playing
- **WHEN** a dictation is playing and the user clicks a word near the end
- **THEN** playback continues from that word's start

#### Scenario: Play from Here
- **WHEN** the user Control-clicks a word in a paused dictation and chooses Play from Here
- **THEN** playback starts from that word

#### Scenario: Selecting still works
- **WHEN** the user double-clicks a word
- **THEN** the word is selected

### Requirement: Clicking a word while not playing
For a paused or idle player, a word click SHALL be applied only after the double-click interval passes with no second click and no drag, SHALL move only the waveform's playhead and arm Play from there, and an idle player SHALL NOT engage the text highlighting until Play. A double-click or drag SHALL cancel the pending seek.

#### Scenario: Double-click while idle
- **WHEN** a dictation is at rest and the user double-clicks a word
- **THEN** the word is selected, the text stays plain ink and the playhead does not move

#### Scenario: Click while idle arms Play
- **WHEN** a dictation is at rest and the user clicks a word once
- **THEN** after the double-click interval the waveform's playhead moves to that word, the text stays plain ink, and Space plays from that word

### Requirement: The page keeps the current word in view
While playing, when the current word's line leaves the visible text area, the view SHALL scroll it to a third of the way down over 220 ms. A user scroll (trackpad, wheel, scroller, Page Up and Down, Home and End) while playing SHALL stop following and show Jump to Playing, which SHALL scroll back and resume following; any seek SHALL resume following. Reduce Motion SHALL make the scroll instant.

#### Scenario: Following
- **WHEN** a long dictation plays past the bottom of the visible text
- **THEN** the view scrolls so the current word's line sits a third of the way down below the player

#### Scenario: One scroll at a time
- **WHEN** following starts a scroll and the next frames arrive while it runs, or the current word is in the last lines of the document
- **THEN** no second scroll starts for the same place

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
- **WHEN** the pointer enters the speed chip
- **THEN** a soft neutral fill appears behind "1×" with no outline, and the tooltip reads "Playback speed ([ and ]). Option-click for 1×."

### Requirement: Controls menu
A Controls menu SHALL list Play or Pause, Skip Back 5 Seconds (⌥⌘←), Skip Forward 5 Seconds (⌥⌘→), Slower (`[`), Faster (`]`) and Jump to Playing. Play or Pause SHALL show no chord, because a bare Space menu equivalent would take Space from a focused button; Space plays or pauses in the list, the reading text and the focused waveform. The chords SHALL be registered in the library shortcut table and pass the collision tests.

#### Scenario: Menu lists the keys
- **WHEN** the user opens the Controls menu with a dictation shown
- **THEN** each item except Play or Pause and Jump to Playing shows its key, and the items that can act are enabled

### Requirement: Controls menu validation
Controls menu items SHALL be enabled only while the main window is key, a playable dictation is shown, selected in Dictations or playing, and focus is on a list, the reading text, the detail or a player control. The skips SHALL also need the recording loaded (its detail is shown, or it plays). Play SHALL act on the dictation the window shows or has selected in Dictations, never on one it does not show. A disabled item SHALL leave the key to the focused control.

#### Scenario: The list has focus
- **WHEN** a dictation with audio is selected in the Dictations list, the list has focus and the user presses `]`
- **THEN** the speed steps up from the remembered speed

#### Scenario: Home
- **WHEN** Home is shown and nothing plays
- **THEN** every transport item is disabled

#### Scenario: Space in a field
- **WHEN** the toolbar search field has focus and the user presses Space
- **THEN** a space is typed and playback does not change

#### Scenario: Space on a focused button
- **WHEN** Full Keyboard Access focuses Copy in the detail and the user presses Space
- **THEN** Copy is pressed and playback does not change

### Requirement: Keys in the reading text and on the waveform
Space in the reading text SHALL play or pause, and Page Down SHALL still page. With the waveform focused, ← and → SHALL seek 5 s, ⌥← and ⌥→ SHALL move to the previous or next timed word (and do nothing when the recording is untimed), and Home and End SHALL go to the start and end.

#### Scenario: Space after clicking a word
- **WHEN** the user clicks a word in a playing dictation and presses Space
- **THEN** playback pauses

#### Scenario: Arrow on the waveform
- **WHEN** the waveform has focus at 0:04 and the user presses →
- **THEN** the position becomes 0:09

### Requirement: Player accessibility
The player SHALL be a VoiceOver group "Playback". Play or Pause SHALL be labelled "Play dictation" or "Pause dictation" with the position in whole seconds as its value. The waveform SHALL be an adjustable element "Playback position" moving 5 s per step. The speed chip SHALL follow the speed control's VoiceOver requirement. Playback SHALL NOT announce each word.

#### Scenario: Adjust with VoiceOver
- **WHEN** VoiceOver focuses the waveform at 4 s of 12 and the user swipes up
- **THEN** the position moves to 9 s and VoiceOver reads "9 seconds of 12 seconds"

### Requirement: Reduce Motion
With Reduce Motion on, the playhead and played tint SHALL move in 250 ms steps without interpolation, the current-word fill, the engage and disengage changes, the following scroll and the speed slider's thumb SHALL change instantly, and the envelope SHALL fade in over 120 ms instead of drawing in.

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

#### Scenario: Dictating during a drag
- **WHEN** the user drags on the waveform of a playing dictation, starts to dictate, and then releases the mouse
- **THEN** playback stays paused

#### Scenario: Headphones unplugged
- **WHEN** the output device changes while playing
- **THEN** playback pauses at its position

### Requirement: Unloading
Opening another item, closing the window, locking the library, deleting the dictation or removing its audio SHALL stop playback and unload the player's audio. Leaving the detail SHALL unload the audio too, unless it is playing; audio that plays with no detail shown (a row's Play, or Back while playing) SHALL be unloaded when it pauses or ends, keeping its position.

#### Scenario: The window closes and comes back
- **WHEN** the user closes the window on a dictation's detail and opens it again
- **THEN** the recording was unloaded while the window was closed, and the row loads it again and Play is enabled

#### Scenario: Back while playing
- **WHEN** the user goes back to the list while a dictation plays and then pauses it
- **THEN** it plays on until the pause, and its audio is then unloaded

#### Scenario: Delete while playing
- **WHEN** the user deletes the dictation that is playing
- **THEN** playback stops and its audio is unloaded

### Requirement: Decrypted audio stays in memory
The player SHALL read and decrypt a dictation's audio into memory only when its detail is shown in the open main window or the user plays it, once per load, and SHALL NOT write audio, an envelope or word times to any file. The samples SHALL be held by one owner object, allocated once at the recording's size and decrypted into in place, whose storage also backs the PCM buffer, and SHALL be lent to the envelope pass, the timing pass and Retry by buffer pointer, never handed out as arrays.

#### Scenario: Nothing shown, nothing decrypted
- **WHEN** Halo launches, or a dictation is added or changes while the window is closed or shows no detail
- **THEN** no recording is read

#### Scenario: Play while the recording loads
- **WHEN** the user asks for Play while the detail's recording is still being read
- **THEN** Play waits for that read and no second one starts

#### Scenario: No second copy
- **WHEN** a dictation's audio is loaded for playback
- **THEN** the PCM buffer's channel data is the owner's storage, and no sample array outlives the owner

#### Scenario: Nothing on disk
- **WHEN** a dictation is played from start to end
- **THEN** the player opens no file for writing

### Requirement: A Retry outlives its detail
A Retry or Transcribe started from the detail SHALL finish when the user opens another dictation: when the lent recording was unloaded it SHALL read its own copy, zeroed when the pass ends.

#### Scenario: Moving on during a Retry
- **WHEN** the user presses Retry and opens another dictation before it finishes
- **THEN** the Retry still finishes and replaces that dictation's transcript

### Requirement: Decrypted audio is zeroed
The store's reader SHALL zero each frame's plaintext after decoding it. On unload the owner's storage SHALL be overwritten with zeros, and each data chunk built for the timing pass SHALL be zeroed after it is sent. Copies Halo cannot reach (inside CryptoKit, the XPC transport and the speech service, and AVFoundation's render path) are outside this guarantee and SHALL be listed in the design.

#### Scenario: Unload zeroes buffers
- **WHEN** the user opens another dictation after playing one
- **THEN** the first dictation's owner storage reads as zeros, and a lend from it returns nothing

#### Scenario: Timing chunks
- **WHEN** a timing pass sends a window of samples to the speech service
- **THEN** the chunk it built reads as zeros after the send

### Requirement: Expired audio
When a dictation's audio was removed by retention, the detail SHALL show its transcript and, in place of the player, the line "Audio deleted. The text stays." The line SHALL NOT name a window or a date, because the store keeps neither once the audio is gone and the setting may have changed since.

#### Scenario: Removed after the window
- **WHEN** a dictation's audio was removed by the audio window
- **THEN** the detail shows the transcript and "Audio deleted. The text stays." and no player

### Requirement: Unreadable and untimed audio
Audio found damaged, or that cannot be read when the detail opens, SHALL show the line "Audio can't be read." with no player, never a row that stays in its loading state. A dictation whose language no engine can time SHALL play with the waveform and plain ink text, and no error SHALL be shown.

#### Scenario: The recording cannot be read
- **WHEN** a dictation's detail opens and its recording fails to decrypt or is missing
- **THEN** the player row goes away and the detail says "Audio can't be read.", and opening the dictation again tries again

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

### Requirement: Meeting chapters are produced locally (Part B)
After a meeting is done, Halo SHALL produce chapters with one local language model pass (titles and starts snapped to sentence or speaker-turn boundaries, shaped by the meeting type), or, with no language model or on an 8 GB Mac, by cutting at long pauses and speaker changes titled by their first words. The transcript SHALL stay verbatim.

#### Scenario: Chapters after a standup
- **WHEN** a finished standup is opened with a language model installed
- **THEN** the timeline shows chapters such as Updates, Blockers and Next steps, and clicking one seeks to it

#### Scenario: No language model
- **WHEN** a finished meeting is opened on a Mac with no language model
- **THEN** chapters are cut at long pauses and speaker changes and titled by their first words

### Requirement: Meeting chapters on the page (Part B)
The meeting page SHALL feed chapters, decisions and action items to the player's timeline, show the current chapter's title above the transcript updated at boundaries, and offer a Chapters popover listing every chapter with its start time for one-click seeking. Chapter titles SHALL be renamable with Undo.

#### Scenario: Current chapter title
- **WHEN** playback crosses from one chapter into the next
- **THEN** the title above the transcript changes to the next chapter's title

#### Scenario: Rename with Undo
- **WHEN** the owner renames a chapter and chooses Undo
- **THEN** the chapter's previous title returns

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
