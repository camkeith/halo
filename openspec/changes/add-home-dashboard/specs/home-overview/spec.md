# Spec Delta: home-overview

## ADDED Requirements

### Requirement: Home opens on Overview

Home SHALL offer Overview, Timeline and List, and SHALL show Overview when no choice is stored. The first launch with this change SHALL forget a stored Home mode once. ⌥⌘0 SHALL show Overview and the chords of the other modes SHALL not change.

#### Scenario: First launch after the update
- **WHEN** `library.mode.home` holds `list` and this build opens for the first time
- **THEN** Home shows Overview

#### Scenario: A choice is kept
- **WHEN** the person then picks Timeline and opens Halo again
- **THEN** Home shows Timeline

### Requirement: Parts with nothing to say are not drawn

Overview SHALL draw, in this order, the dictation key with this week's count, Now, Needs attention, Due, Since yesterday and Today so far, and SHALL leave out any part with no content, heading included. Text SHALL wrap. Lengths of time SHALL carry units.

#### Scenario: Quiet day
- **WHEN** nothing is on now, due or wrong and nothing was made today or yesterday
- **THEN** Overview shows the key and one sentence naming the last dictation

#### Scenario: Empty library
- **WHEN** the library holds nothing
- **THEN** Overview shows the key, the empty Home's title and sentence, and Dictation Settings…

### Requirement: Now

Now SHALL show the meeting being recorded or paused with the time it began, and the calendar's now and next line when Halo has full calendar access. Overview SHALL never ask for calendar access.

#### Scenario: Calendar not allowed
- **WHEN** calendar access was never asked for or was denied
- **THEN** Overview has no calendar line and no prompt appears

#### Scenario: Nothing left today
- **WHEN** calendar access is allowed and no event is on now or still to come today
- **THEN** Overview has no calendar line

#### Scenario: First visit to Calendar
- **WHEN** the person clicks an event in the line before Calendar was ever shown
- **THEN** Calendar opens with that event selected and scrolled into view

### Requirement: Needs attention

Overview SHALL list each cause that makes the status menu say "Halo Needs Attention", with one button that leads to the fix.

#### Scenario: Microphone never asked for
- **WHEN** the person chose Not Now for the microphone in setup, so macOS never asked
- **THEN** the row says Halo doesn't have microphone access yet and its button, Allow Microphone, makes macOS ask

#### Scenario: Skipped step
- **WHEN** the person skipped the typing step in setup
- **THEN** neither place mentions typing

### Requirement: Due

Due SHALL list open and waiting action items whose due day is today or earlier, oldest due day first, at most five, then the number left. Opening one SHALL show its line without playing the recording.

#### Scenario: Home drawn before meetings open
- **WHEN** Halo launches and Home is on screen before the library's meetings are ready
- **THEN** Due appears once they are, without leaving Overview

#### Scenario: No due day
- **WHEN** an open action item has spoken due words and no day
- **THEN** it is not in Due

### Requirement: Since yesterday and Today so far

Since yesterday SHALL be drawn before noon until hidden, with yesterday's counts and recovered dictations. Today so far SHALL count today's dictations, meetings and notes, leaving out a kind with none, and list at most five of the newest.

#### Scenario: Only dictations today
- **WHEN** there are 3 dictations and no meetings today
- **THEN** the figures name dictations and do not mention meetings

#### Scenario: Hide Until Tomorrow
- **WHEN** the person hides Since yesterday, quits Halo and opens it again the same morning
- **THEN** Since yesterday is not drawn, and it is drawn the next morning

#### Scenario: The rest of today
- **WHEN** the Timeline was left on an earlier range, a tag or one kind, and the person presses the button under Today so far
- **THEN** the Timeline shows all kinds for all time, at now

#### Scenario: Back
- **WHEN** the person opens an item from Overview and goes back
- **THEN** Overview is shown at the scroll position it had
