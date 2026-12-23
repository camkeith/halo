# meeting-replay

## ADDED Requirements

### Requirement: Transcript lines follow meeting playback
While a finished meeting plays, or is paused after it started, Halo SHALL show lines already spoken in ink and later lines in ink-2, for every speaker, without changing the stored transcript. At rest and after playback ends, lines SHALL keep their usual ink. Nothing about playback SHALL be gold.

#### Scenario: Lines darken
- **WHEN** a person plays a meeting from the start and the playhead passes a line's end
- **THEN** that line is in ink and lines that start later are in ink-2

#### Scenario: Both sides speak at once
- **WHEN** the playhead is inside a line from each side
- **THEN** both lines show as being spoken

#### Scenario: Playback ends
- **WHEN** the meeting plays to its end
- **THEN** every line returns to its resting ink

### Requirement: The page scrolls with playback until the person scrolls
Halo SHALL keep the line being spoken in view while the Transcript tab shows. Any scroll by the person SHALL stop following and show Jump to Playing in the player; Halo's own scrolling and a new layout SHALL NOT. Nothing SHALL scroll while the mouse button is down. Jump to Playing, in the player or in the Controls menu, and any seek SHALL start following again. Under Reduce Motion the page SHALL move without animation.

#### Scenario: Reading ahead
- **WHEN** a person scrolls the transcript while the meeting plays
- **THEN** the page stays where they put it and Jump to Playing appears

#### Scenario: Page Down
- **WHEN** the page has the keyboard focus, the meeting plays and the person presses Page Down
- **THEN** the page moves one page, following stops and Jump to Playing appears

#### Scenario: VoiceOver reads ahead
- **WHEN** the meeting plays and the VoiceOver cursor moves to a line out of view
- **THEN** the page stays at that line and following stops

#### Scenario: Window resized
- **WHEN** the window is resized while the page follows
- **THEN** following goes on and the line being spoken is in view

#### Scenario: Jump from the menu
- **WHEN** following is off and the person chooses Controls, Jump to Playing
- **THEN** the line being spoken is in view and following is on

#### Scenario: A short reply during a long line
- **WHEN** one side replies briefly while the other goes on speaking a long line, and the reply took the page away from the words being spoken
- **THEN** the page returns to those words, no sooner than 3 seconds after its last move, and does not move while they are in view

#### Scenario: Summary tab
- **WHEN** the meeting plays while the Summary tab shows
- **THEN** the page does not scroll

### Requirement: Play from a line
In a meeting with playable audio, a line's time SHALL play the meeting from that line. VoiceOver SHALL offer Play from Here on each line, and Space SHALL play or pause while the page or one of its lines has the focus, also after that line scrolled away. A focused control and edited text SHALL keep their own Space.

#### Scenario: Click a time
- **WHEN** a person clicks the time of a line
- **THEN** both sides play from the start of that line

#### Scenario: Space in a text field
- **WHEN** the person types a space in the meeting's title or in a summary line
- **THEN** the space is typed and nothing plays or pauses

#### Scenario: Tab
- **WHEN** the person moves through the page with Tab
- **THEN** focus does not stop at each transcript line

#### Scenario: No audio
- **WHEN** the meeting's audio has been deleted
- **THEN** times are plain text and the transcript reads as before

### Requirement: Words follow the audio inside the line being spoken
Halo SHALL darken words as they are spoken and mark the current word with the `sunken` fill, using word times made on the Mac from the meeting's own audio. Word times SHALL be kept in memory only and dropped when the page closes, the transcript changes, or the meeting is redacted or deleted. When the words cannot be matched to the audio, the whole line SHALL show as spoken and Halo SHALL NOT mark a word.

#### Scenario: Current word
- **WHEN** a timed line is playing
- **THEN** words through the current one are ink, later words are ink-2, and the current word sits on the fill

#### Scenario: Words that do not match
- **WHEN** fewer than half of a line's words match its audio
- **THEN** the whole line turns ink when it starts and no word is marked

#### Scenario: A dictation starts
- **WHEN** a dictation starts while a meeting plays
- **THEN** playback pauses and no timing work for the meeting runs until it is played again

#### Scenario: A dictation starts while the meeting is paused
- **WHEN** Halo is timing words because a person clicked or pointed at the paused player, and a dictation starts
- **THEN** the timing work is cancelled

#### Scenario: Redact
- **WHEN** a line is redacted
- **THEN** no word times of that meeting remain in memory

### Requirement: Play from a word
While a meeting plays, a click on a word SHALL continue from that word. While it is idle or paused, a click SHALL move only the playhead and a double-click SHALL select the word as usual. Play from Here in the context menu SHALL play from the clicked word. If the word has no time, playback SHALL start at its line. Redact… SHALL stay in the same menu.

#### Scenario: Click while playing
- **WHEN** a person clicks a word while the meeting plays
- **THEN** playback continues from that word

#### Scenario: Click while paused
- **WHEN** a person clicks a word while the meeting is paused
- **THEN** the playhead moves to it, nothing plays, and Play starts there

#### Scenario: The last click wins
- **WHEN** a person clicks two words before the first one's time is known
- **THEN** playback goes to the second word only

### Requirement: Line actions
Beside each line of a finished meeting, Halo SHALL show one line actions button whose menu holds Remember Line… (while Memory is offered) and Redact…. The button SHALL be invisible at rest, SHALL show under the pointer and while it has the keyboard focus, and SHALL be one Tab stop per line; the line's words SHALL end before it. VoiceOver SHALL read the line as one element and offer Remember Line… and Redact… as the line's own actions; the button SHALL be hidden from VoiceOver.

#### Scenario: Redact from the keys
- **WHEN** a person with Keyboard navigation on presses Tab to a line's actions button, presses Space and chooses Redact…
- **THEN** the button shows while it has the focus, and Halo asks before it erases anything

#### Scenario: VoiceOver
- **WHEN** a VoiceOver user reaches a line of a finished meeting while Memory is offered, or moves the keyboard focus to its button
- **THEN** VoiceOver reads the line once, and it offers Play from Here (while the audio is ready), Remember Line… and Redact…

### Requirement: Chapters from the summary
When a meeting's current summary has topics with available citations, Halo SHALL show them as chapters on the player's timeline, in time order, each starting at a cited moment and titled with the topic's heading. Halo SHALL NOT run a language model to make chapters, and SHALL NOT store them. With fewer than two chapters Halo SHALL show none from the summary.

#### Scenario: Chapters appear
- **WHEN** a meeting with a summary that has several topics is opened
- **THEN** the timeline shows one band per chapter, and pointing at a band shows its title and time range

#### Scenario: A topic comes back
- **WHEN** a topic is cited at 4:00 and 31:00 with another topic between
- **THEN** it appears as two chapters with the same title

#### Scenario: A late first topic
- **WHEN** the first citation in a 10 minute meeting is later than 60 seconds
- **THEN** the first chapter is titled Start and begins at 0:00

#### Scenario: One side's audio is gone
- **WHEN** the audio that is left ends before the meeting did
- **THEN** no chapter or tick lies past the end of the timeline

#### Scenario: Summary undone
- **WHEN** the person summarizes again and then chooses Undo
- **THEN** the chapters match the summary that is shown

### Requirement: Chapter list and current chapter
With chapters, the player SHALL have a Chapters button that lists every chapter with its start time and marks the current one. Choosing a chapter SHALL play from it. While the meeting plays, or is paused after it started, the current chapter's title SHALL show above the transcript.

#### Scenario: Choose a chapter
- **WHEN** a person opens Chapters and chooses one
- **THEN** the meeting plays from its start and the transcript follows

#### Scenario: Crossing a boundary
- **WHEN** playback passes the start of the next chapter
- **THEN** the title above the transcript and the mark in the list change to it

#### Scenario: Keyboard and VoiceOver
- **WHEN** the list is open
- **THEN** the arrow keys move, Return plays, Escape closes, and VoiceOver reads the title, the start time and whether it is current

### Requirement: Decisions and action items on the timeline
Halo SHALL draw a small ink tick at the first cited moment of each decision and of each action item the person added. Suggested action items SHALL NOT have one.

#### Scenario: A suggestion is added
- **WHEN** a person adds a suggested action item
- **THEN** its tick appears on the timeline, and Undo removes it

### Requirement: Chapters without a summary
For a meeting of at least 5 minutes whose summary gives no chapters, Halo SHALL make chapters at long pauses and where the talk passes between Me and the other side, titled with the first words said, in the typeface used for people's words.

#### Scenario: A Mac with no language model
- **WHEN** a 40 minute meeting is opened on a Mac with no language model
- **THEN** the timeline shows chapters titled with words from the transcript

#### Scenario: The summary arrives
- **WHEN** a summary with two or more chapters is written
- **THEN** its chapters replace them

### Requirement: Rename a chapter
A person SHALL be able to rename a chapter that came from the summary, from the Chapters list or from the topic in the Summary tab. The new name SHALL show in both places and one Undo SHALL restore the old name.

#### Scenario: Rename and undo
- **WHEN** a person renames a chapter whose topic has three lines and then chooses Undo
- **THEN** all three lines, the chapter and the topic show the old name

#### Scenario: Empty name
- **WHEN** the person clears the name and commits
- **THEN** nothing changes
