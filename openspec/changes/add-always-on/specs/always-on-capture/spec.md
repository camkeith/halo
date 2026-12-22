## ADDED Requirements

### Requirement: Only a person turns Always-on on
Always-on SHALL be off until a person turns it on from the menu bar, the floating bar, the notch, its shortcut or Settings, and agrees once to its notice. The notice SHALL appear again only when its text changes. No other feature SHALL turn it on.

#### Scenario: First use
- **WHEN** a person presses the shortcut for the first time
- **THEN** the notice opens and nothing is recorded until they choose Turn On Always-on

#### Scenario: Later use
- **WHEN** the person agreed before and the text is the same
- **THEN** one action turns it on and the toast says "Always-on is on"

### Requirement: Off and Pause stop recording at once
Turning Always-on off or pausing it SHALL end capture within one audio cycle, and nothing heard after the action SHALL be stored.

#### Scenario: Off while someone speaks
- **WHEN** the person turns it off in the middle of a sentence
- **THEN** the conversation ends at that moment and no later sound is in the library

### Requirement: The choice survives a restart
On, Off and Pause SHALL survive quitting, relaunching and restarting the Mac. After an exit that was not clean while On, Always-on SHALL start paused and record only after Resume.

#### Scenario: Normal relaunch
- **WHEN** Halo quits while Always-on is on and is opened again
- **THEN** it records again without asking

#### Scenario: After a crash
- **WHEN** Halo was killed while Always-on recorded
- **THEN** the next launch shows "Paused after Halo quit unexpectedly" with Resume

#### Scenario: A crash during a pause
- **WHEN** Halo was killed while a meeting had paused Always-on
- **THEN** the next launch also waits for Resume

#### Scenario: Quitting before Resume
- **WHEN** Halo waits for Resume after an unexpected quit, nobody clicks it, and Halo quits normally or the Mac restarts
- **THEN** the next launch waits for Resume again and records nothing

### Requirement: Automatic pauses
Always-on SHALL pause, show the reason, and resume by itself when the reason ends, for: a meeting recording, a call on speakers, a locked or sleeping Mac or display, a closed lid with the built-in microphone, an app with secure typing on (as password fields do), a Bluetooth microphone, no microphone, speech recognition that is not ready, low space, low battery and a closed library. A pause chosen by a person SHALL end only when that person resumes or its time ends.

#### Scenario: Meeting
- **WHEN** a meeting starts recording
- **THEN** Always-on pauses with "Paused during your meeting" and records again when the meeting ends

#### Scenario: Pause during a meeting
- **WHEN** the person pauses it while a meeting records and the meeting ends
- **THEN** it stays paused

#### Scenario: The microphone comes back
- **WHEN** the microphone was unplugged, Always-on paused, and a microphone is connected
- **THEN** it records again by itself

#### Scenario: Speech recognition is not ready
- **WHEN** nothing on the Mac can transcribe the chosen language
- **THEN** Always-on says so, stores no sound, and records once it is ready

### Requirement: Record speech, not silence
Always-on SHALL store sound only around detected speech, from 2 seconds before it, end a conversation after 5 minutes without speech or after at most 30 minutes, and delete a conversation in which no words were found.

#### Scenario: Quiet room
- **WHEN** nobody speaks for an hour
- **THEN** nothing is stored

#### Scenario: Silence after talk
- **WHEN** speech stops and does not return within 30 seconds
- **THEN** the audio ends 2 seconds after the last speech, and the silence was never written to disk

#### Scenario: Long talk
- **WHEN** people speak for 70 minutes without a stop
- **THEN** the conversations together hold every second

### Requirement: Halo does not record itself
While Halo plays its own sound, Always-on SHALL store silence, from each own-sound start to its stop plus the output latency and 100 ms, by the signals' instants in whatever order and through whichever recorder they arrive, across a Resume too, and SHALL store the speech after the stop, except speech written before the stop's signal reached Always-on, or, with no recorder running, before the start's signal did; that speech stays silent.

#### Scenario: Own sound
- **WHEN** Halo plays a recording on speakers while Always-on records
- **THEN** that time is silent in the conversation and the speech after it is stored

#### Scenario: Own-sound signals out of order
- **WHEN** an earlier sound's start reaches Always-on after a newer sound's start and stop
- **THEN** each sound's time is silent, and the speech after the newer sound's stop is stored

#### Scenario: Own sound across a Resume
- **WHEN** Halo's own sound starts before a Pause and stops after the Resume
- **THEN** the recording after the Resume is silent until the sound stops, and the speech after it is stored

### Requirement: Dictation comes first
Always-on SHALL NOT delay a dictation. It SHALL NOT keep what the owner dictates when the key-down's signal is at most 5 minutes late: a key-down whose signal comes after part of the dictation was written SHALL zero that part in the store, whether Always-on still records, stopped, or records again. Exceptions: "A late zero at quit or crash" and "A late zero on a full disk". A later signal SHALL be logged, codes only (`beyond=1`). The policy text SHALL NOT promise more (tasks 5.13, 6.2).

#### Scenario: Dictating
- **WHEN** the owner dictates while Always-on records
- **THEN** the words are in Dictations and that time is silent in the conversation

#### Scenario: Signal on a stale path while Always-on records again
- **WHEN** a dictation's signals reach the recorder that Pause stopped, while the recorder made at Resume runs
- **THEN** the running recorder zeroes the dictation too, and none of it stays in either recorder's conversations

#### Scenario: Late key-down signal
- **WHEN** the key-down's signal reaches Always-on 3 seconds after the key went down, after some of the dictation was written
- **THEN** the written part is sealed again as silence and the rest is written as silence

#### Scenario: Late key-down after Pause
- **WHEN** the owner pauses Always-on and a key-down's signal from before the pause arrives afterwards, within 5 minutes
- **THEN** the part of the dictation that was written is sealed again as silence

### Requirement: A late zero at quit or crash
A late zero the store has not made durable when Halo quits, after the quit's 2 s bound (logged `alwaysOn drain timedOut=1`), or before Halo crashes MAY be lost, and recovery MAY then keep and transcribe that part. A zero is durable once the store wrote its pending-zero marker, before the reseal (task 2.2); recovery SHALL honor every marker before it transcribes.

#### Scenario: Crash during a late zero
- **WHEN** Halo is killed after the store wrote a late zero's pending-zero marker and before the reseal finished
- **THEN** at the next launch the range is zeroed again, or that conversation's audio is discarded, before recovery transcribes it

#### Scenario: Quit with a zero not yet durable
- **WHEN** the owner quits while a late zero waits for a store that has not written its marker
- **THEN** Halo quits within 2 s and logs `alwaysOn drain timedOut=1`, and that zero may be lost

### Requirement: A late zero on a full disk
A late zero that fails SHALL leave no audio of that conversation to read. When the disk is too full to write even its pending-zero marker, words already transcribed from that part MAY stay until the zero is repeated or the conversation is erased.

#### Scenario: No room for the marker
- **WHEN** a late zero reaches a transcribed conversation and neither its marker nor the removal of the audio can be written
- **THEN** the conversation's audio files are deleted at once, and its words stay

### Requirement: Transcripts on the Mac
Halo SHALL write a conversation's transcript on the Mac after it ends, after any waiting meeting, and recover a conversation cut off by a crash.

#### Scenario: Crash
- **WHEN** Halo is killed during a conversation
- **THEN** after the next launch its transcript holds the words up to about the last second
