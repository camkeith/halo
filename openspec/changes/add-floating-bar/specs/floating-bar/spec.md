# Spec Delta: floating-bar

## Purpose

Defines the floating dictation bar: the panel that shows `DictationState`, the thick-ribbon hourglass for listening, writing, ready and paused, and the VoiceOver and Reduce Motion behavior.

## ADDED Requirements

### Requirement: Non-activating panel
The bar SHALL be an `NSPanel` that does not activate Halo and does not become key on its own. Its level SHALL be `.statusBar`. Its `sharingType` SHALL be `.none`. Its collection behavior SHALL include joining all Spaces and full-screen auxiliary. It SHALL NOT post a VoiceOver announcement. Dictation remains the only speaker of state changes.

#### Scenario: The bar does not take focus
- **WHEN** the panel is shown over another app
- **THEN** it uses a non-activating panel at status-bar level, with sharing type none, and it does not activate Halo

#### Scenario: No second announcement
- **WHEN** dictation changes state
- **THEN** the bar updates its label and does not post an announcement of its own

### Requirement: Listening fills from the bottom
While listening, the thick ribbon SHALL fill from the bottom. The filled fraction SHALL be 0 at -60 dBFS and below, 0.5 at -30 dBFS, and 1 at 0 dBFS and above. The unfilled ribbon SHALL remain visible at 25 percent. The mask SHALL update from the capture's already smoothed level and SHALL NOT add a second attack or release. The display link SHALL NOT run while the bar is hidden.

#### Scenario: Silence is empty
- **WHEN** the smoothed level is -60 dBFS or lower, or is not a number
- **THEN** the fill fraction is 0

#### Scenario: Loud speech crosses the waist
- **WHEN** the smoothed level is -12 dBFS
- **THEN** the fill fraction is greater than one half, so the mask has risen through the waist

### Requirement: Writing streak after 150 ms
The writing streak SHALL NOT appear until finalizing has lasted 150 ms. Before that, the bar SHALL keep the listening appearance and the fill it had. After that, the ribbon SHALL be ink-3 and one gold streak SHALL loop the figure-eight centerline in 1.4 s, linear, with a tapered tail and no glow. Reduce Motion SHALL NOT show the streak. The streak SHALL stop when the bar hides.

#### Scenario: A fast result does not flash
- **WHEN** finalizing has lasted 149 ms
- **THEN** the streak is not shown and the fill is unchanged

#### Scenario: The streak starts at 150 ms
- **WHEN** finalizing has lasted 150 ms and Reduce Motion is off
- **THEN** the bar is writing, the streak is shown, and the visible label is "Writing" when the session is labeled

#### Scenario: Reduce Motion skips the streak
- **WHEN** finalizing has lasted 150 ms and Reduce Motion is on
- **THEN** the bar is writing and the streak is not shown

### Requirement: Ready half turn
When text is inserted, the lower lobe SHALL fill and the mark SHALL turn 180 degrees once in 240 ms. The bar SHALL NOT show a success toast. Its accessibility label SHALL be "Text inserted".

#### Scenario: Insertion fills the lower lobe
- **WHEN** dictation reports inserted
- **THEN** the fill is one half, the streak is off, and there is no visible success label

### Requirement: Paused freeze
Paused SHALL keep the fill from the moment of pausing, fade that mark to ink-3 in 180 ms, and show a pause badge that is not gold. The visible label SHALL be "Paused". The accessibility label SHALL be "Dictation paused". The timer SHALL stay at the frozen elapsed. Resume SHALL continue that elapsed.

#### Scenario: The meter does not jump
- **WHEN** a listening fill pauses while a louder level is reported
- **THEN** the fill stays at the listening value and the timer does not advance

### Requirement: Labels and Reduce Motion
Every visible state SHALL have an accessibility label. Push-to-talk listening SHALL omit the visible word and SHALL still label itself "Listening" for VoiceOver. Reduce Motion SHALL use the still glyphs and 120 ms opacity, and SHALL NOT run the turn or the streak.

#### Scenario: Push-to-talk keeps the label for VoiceOver
- **WHEN** the mode is push-to-talk and the state is listening
- **THEN** the visible label is absent and the accessibility label is "Listening"

#### Scenario: Glyph stills
- **WHEN** Reduce Motion is on for listening, writing, ready or paused
- **THEN** the matching glyph still loads, and writing and ready use the processing still

### Requirement: Placement, Pause and Hide
The bar SHALL sit at the bottom center of the usable screen rect, 12 pt up, clamped inside that rect. If a supplied avoid rect would cover it, the bar SHALL move above that rect when it fits, otherwise to the top of the usable rect. Pause SHALL be available while listening and paused. Hide SHALL keep the bar hidden for that session, including its result, until a later listening session starts. Idle SHALL hide the bar.

#### Scenario: Bottom center
- **WHEN** the usable rect is placed and no field is avoided
- **THEN** the bar's bottom is 12 pt above the usable rect's bottom and its center matches the usable rect's center

#### Scenario: Hide until the next session
- **WHEN** the user hides during a session
- **THEN** the bar stays hidden for that session id and for the following idle result, and shows again when a different session id is listening

### Requirement: Failure notices
A dictation failure other than nothing heard SHALL show a notice in ink, with a status glyph that is not gold. Nothing heard SHALL hide the bar. The words SHALL match the status item for the same failure.

#### Scenario: Microphone
- **WHEN** dictation fails because the microphone is unavailable
- **THEN** the notice reads "Microphone unavailable." and uses the problem glyph

#### Scenario: Nothing heard
- **WHEN** dictation fails because nothing was heard
- **THEN** the bar hides
