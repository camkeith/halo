# Spec Delta: notch-meetings

## Purpose

Defines how a meeting shows at the notch: its shapes, its controls in the dial, the live captions card, marks, and the rule that keeps the notch in step with the floating bar and the status menu.

## ADDED Requirements

### Requirement: A meeting shows at the notch
While a meeting records or is paused and the notch is Halo's surface, the notch SHALL draw the meeting and the floating bar SHALL NOT. The full form SHALL show the live mark and a solid 8 pt dot in the leading wing and the `h:mm:ss` timer in the trailing wing. The dot SHALL be gold while recording and ink-3 while paused, and a paused mark SHALL be frozen with the pause badge.

#### Scenario: Start on a notched Mac
- **WHEN** a meeting starts while the notch is the surface
- **THEN** the notch shows the mark, the gold dot and "0:00:00", and no floating bar appears

#### Scenario: Start without a notch
- **WHEN** a meeting starts while the floating bar is the surface
- **THEN** the bar shows the meeting as before and the notch draws nothing

### Requirement: The meeting settles to a dot
The full form SHALL settle to a 24 pt wing holding only the dot (a pause symbol while paused) 10 seconds after the meeting starts, pauses or resumes. It SHALL NOT settle while the pointer holds the notch open or aware, or while Halo's status item is hidden behind the housing.

#### Scenario: Settled
- **WHEN** 10 seconds pass after a meeting started with the pointer elsewhere
- **THEN** only the gold dot shows beside the housing and the status item still shows the timer

#### Scenario: Status item hidden
- **WHEN** Halo's status item is hidden behind the housing
- **THEN** the mark, dot and timer stay for the whole meeting

#### Scenario: Hover
- **WHEN** the pointer reaches the housing while the meeting is settled
- **THEN** the full form shows, and the dial opens after the usual dwell or a click

### Requirement: The settled dot is idle and click-through
While the meeting is settled, Halo SHALL run no display link, repeating timer, mouse monitor or window list read for the notch, SHALL redraw it at most once a minute, and clicks beside the housing SHALL reach the menu bar. The housing SHALL keep opening the dial for as long as the meeting lasts.

#### Scenario: Click beside the housing
- **WHEN** the user clicks a menu title next to the settled dot
- **THEN** that menu opens

#### Scenario: Open the dial later
- **WHEN** the meeting has been settled for 20 minutes, the user has switched apps, and the user clicks the housing
- **THEN** the meeting dial opens

### Requirement: VoiceOver reads the meeting
The island's VoiceOver value SHALL be "Recording meeting" with the whole minutes recorded, or "Meeting paused", and SHALL be at most one minute old. The notch SHALL post no announcement of its own for a meeting.

#### Scenario: Twelve minutes in
- **WHEN** VoiceOver inspects the notch 12 minutes into a settled meeting
- **THEN** it reads "Recording meeting, 12 minutes"

### Requirement: Dictation inside a meeting at the notch
A dictation during a meeting SHALL take the wings, and the meeting's dot SHALL stay outside the dictation's mark. When the dictation ends, the meeting's form SHALL return. The hotkey path SHALL read nothing it did not read before this change.

#### Scenario: Dictate in a meeting
- **WHEN** the user holds the dictation key while a meeting records
- **THEN** the first frame shows the dictation's mark with the gold meeting dot beside it

### Requirement: The meeting's surface is steady
While a meeting is open, its surface SHALL change only when the meeting starts, pauses, resumes or stops, a dictation starts or ends, "Show Halo in" changes, or the notch becomes available or unavailable.

#### Scenario: Pointer visits another display
- **WHEN** "Show Halo in" is Automatic and the pointer moves to an external display during a meeting
- **THEN** the meeting stays at the notch

#### Scenario: Lid closed
- **WHEN** the lid closes during a meeting with an external display connected
- **THEN** the meeting moves to the floating bar

#### Scenario: Lid opened
- **WHEN** the lid opens again with the pointer on the built-in display
- **THEN** the meeting returns to the notch

### Requirement: Hidden and presenting
While Halo is hidden for 1 hour or until relaunch, the notch SHALL show the settled meeting (the full form while Halo's status item is hidden behind the housing) with no sensor and no dial. While hidden for presenting, or on a locked screen, it SHALL draw nothing.

#### Scenario: Presenting
- **WHEN** Hide While Presenting is on during a meeting
- **THEN** nothing shows at the notch or on the bar, and the status item shows the timer

### Requirement: The meeting dial
While a meeting is open and no dictation captures, the dial SHALL offer Pause or Resume as its primary control, Stop recording, Open meeting, Start dictation, Quick Ask while Ask is available, and More. Each SHALL do what the status menu item of the same name does, once: a second click or a stale Return SHALL never undo it. The recent dictations shelf SHALL NOT open in this dial.

#### Scenario: Stop from the notch
- **WHEN** the user opens the dial during a meeting and clicks Stop recording
- **THEN** the meeting stops and saves as it does from the status menu

#### Scenario: Double-click on Pause
- **WHEN** the user double-clicks Pause recording in the dial
- **THEN** the recording pauses and stays paused

#### Scenario: Return on a pinned dial
- **WHEN** the user presses Show Halo Controls and then Return during a recording
- **THEN** the recording pauses and is not stopped

#### Scenario: Show Halo Controls twice
- **WHEN** recent dictations are on and the user presses Show Halo Controls twice during a meeting
- **THEN** no dictation's words show over the recording

### Requirement: Record from the notch
The dial at rest SHALL offer Record Meeting once the library is open. While a call is offered its label SHALL name the app and it SHALL record that call. A first recording SHALL still open the consent window.

#### Scenario: Offered call
- **WHEN** Zoom is using the microphone and the dial is open
- **THEN** the control reads "Record Zoom call"

### Requirement: Summary ready toast
When a summary that Halo started by itself is stored, Halo SHALL post one toast "Meeting summary ready" with Open, without the meeting's title. It SHALL NOT post it while that meeting shows in the key main window, and SHALL withdraw it when the meeting is opened or deleted.

#### Scenario: Summary finishes in the background
- **WHEN** a summary is written while another app is frontmost
- **THEN** the toast shows and Open shows the meeting

#### Scenario: Summary finishes while the person is away
- **WHEN** the toast showed and closed while nobody used the Mac
- **THEN** it shows once more when the person is back, and its Open works

#### Scenario: Summary asked for
- **WHEN** the user chose Summarize Again
- **THEN** no toast shows

### Requirement: Notch parity
Every floating bar state, every property of the bar's model and every status menu item SHALL have a notch form or a written reason for having none, and an automated test SHALL fail when one has neither.

#### Scenario: New menu item
- **WHEN** a change adds a status menu item without adding it to the parity table
- **THEN** the parity test fails and names the item

### Requirement: Live captions card
When Show live captions is on and a meeting is open, Halo SHALL show the latest words of each side in one card under the notch or beside the bar. Each row SHALL carry the speaker's name. The card SHALL never take focus or clicks, SHALL be off by default, and SHALL follow the hidden, presenting and locked rules.

#### Scenario: Captions at the notch
- **WHEN** captions are on and the other side speaks
- **THEN** the card under the notch shows "Others" and their latest words

#### Scenario: Captions off
- **WHEN** captions are off
- **THEN** no caption text is collected for the card

#### Scenario: Language without captions
- **WHEN** the meeting's language has no live captions
- **THEN** the card says that live captions aren't available in that language

#### Scenario: New language or In person switch
- **WHEN** the meeting's language or its In person switch changes while the card shows
- **THEN** the card forgets its words, and nothing said before the change shows on it afterwards

### Requirement: Caption rows keep their places
The caption rows SHALL NOT swap while both sides talk. Only a side that said nothing for 3 seconds SHALL move last when it speaks again, by the times of its words and not by when they arrive.

#### Scenario: Both sides talk
- **WHEN** both sides talk at the same time, for however long, and their words arrive in blocks of 11 seconds at different moments
- **THEN** each keeps its row

#### Scenario: A new turn
- **WHEN** one side speaks again after 3 seconds of silence
- **THEN** its row is the last

### Requirement: The call is never captioned as the person
Words of the call that the microphone picked up from the speakers SHALL NOT show as the person's own. What the microphone heard on speakers SHALL show only after the call's own track was transcribed past it, and only when it does not repeat the call. A phrase too short to compare SHALL be left out while the call talks over it.

#### Scenario: Call on speakers
- **WHEN** the call plays through the speakers and the microphone hears it
- **THEN** the card shows those words once, under "Others"

#### Scenario: Echo confirmed first
- **WHEN** the call plays through the speakers and the microphone's copy of its words is confirmed before the call's own
- **THEN** the card never shows them as the person's

#### Scenario: The call joins later
- **WHEN** the call's track starts after the microphone's, because Meeting audio was allowed or In person was turned off during the call
- **THEN** no words of the call show as the person's, neither those said before nor those said after

#### Scenario: Short phrase on speakers
- **WHEN** the call says "Sounds good." through the speakers
- **THEN** the card shows it once, under "Others"

#### Scenario: One word heard differently
- **WHEN** the call says "we can ship it on Friday" through the speakers and the microphone's copy reads "we can chip it on Friday"
- **THEN** the card shows the sentence once, under "Others"

#### Scenario: A hole in the call's audio
- **WHEN** the call's track misses a moment, or starts again after a pause or a change of speakers
- **THEN** what the user said before and after it, while the call was recorded, still shows, and what was said during it does not

#### Scenario: Call audio not recorded
- **WHEN** the call plays through the speakers and Halo does not record its audio, or cannot caption it
- **THEN** the card shows no words and says "On speakers, your words show only while Halo records and captions the call's audio too."

### Requirement: Captions stay private
Caption text for the card SHALL stay in memory on this Mac, SHALL be cleared when the meeting stops, and SHALL NOT be logged or announced.

#### Scenario: Stop
- **WHEN** the meeting stops
- **THEN** the card closes and its text is gone from memory

### Requirement: Mark Moment
While a meeting records, Mark Moment SHALL store the current time of the recording and confirm it with a toast that offers Undo. The transcript SHALL show the mark before the words being said then, and the mark SHALL be removable with Undo. While paused, no mark SHALL be made. A second press within 2 seconds SHALL be ignored.

#### Scenario: Mark and find
- **WHEN** the user marks a moment at 12:04 and opens the meeting after it ended
- **THEN** the final transcript shows "Marked 12:04" before the words said then

#### Scenario: Press right before Stop
- **WHEN** the user marks a moment and stops the meeting at once
- **THEN** the mark is stored

#### Scenario: Deleted meeting
- **WHEN** a meeting is erased from Trash
- **THEN** its marks are erased too

#### Scenario: Shortcut outside a meeting
- **WHEN** no meeting records, or the meeting is paused, and the user presses Option-Command-B in another app
- **THEN** that app receives the shortcut
