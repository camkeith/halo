# Spec Delta: onboarding-live-mark

## Purpose

Defines the shared live mark that the floating bar and the onboarding plate draw, the plate's live states on the Microphone and Try it steps, the Microphone status row and level verdict, and the Reduce Motion, VoiceOver, energy and snapshot behaviour.

## ADDED Requirements

### Requirement: One live mark for the bar and onboarding
`HaloUI` SHALL provide one public view, `LiveMarkView`, that draws the live hourglass from a `FloatingBarModel`, a level closure and a ribbon height, and fills the frame its caller gives it. The floating bar's well and the onboarding plate SHALL both draw the live mark through it. No other view in the bar or onboarding SHALL draw the live hourglass.

#### Scenario: The bar draws through the shared view
- **WHEN** the floating bar shows listening, writing, ready or paused
- **THEN** its well contains `LiveMarkView` with a ribbon height of 18 pt inside the bar's 28 pt frame, and the bar's existing behaviour and tests are unchanged

#### Scenario: Onboarding draws through the shared view
- **WHEN** the onboarding plate shows a live state
- **THEN** it contains `LiveMarkView` with a ribbon height of `HaloBrand.plateMarkRibbonHeight` (75 pt) inside the plate's 96 pt mark frame, and the view's bounds equal that frame

### Requirement: Any ribbon height with the same motion
The live mark SHALL scale its ribbon, layer box, fill mask, centerline and streak widths by the ribbon height divided by 18, and SHALL keep the bar's timings at every size: the 150 ms writing hold, the 1.4 s streak loop, the 240 ms ready half turn and the 180 ms paused settle. The fill fraction SHALL be the bar's mapping (0 at -60 dBFS and below, 1 at 0 dBFS and above).

#### Scenario: The plate's ribbon fills like the bar's
- **WHEN** the plate's live mark is listening at -12 dBFS
- **THEN** the gold fill mask is the same fraction of the 75 pt ribbon as the bar's fill is of its 18 pt ribbon, and the mask is 75 pt wide

#### Scenario: The live ribbon covers the glossy ribbon
- **WHEN** the glossy mark and the live mark are drawn in the plate's 96 pt frame
- **THEN** their ink bounding boxes, measured from the real view's layers and the glossy bitmap, agree within 1 pt on every edge

#### Scenario: The live ribbon has the glossy mark's weight
- **WHEN** the live mark's ribbon is taller than 32 pt, as on the plate
- **THEN** it is the thick master's silhouette (the ribbon with its inner faces, the glossy mark's base path), not the bar's 18 pt ribbon scaled up, and in the plate's 96 pt frame the pixels it covers overlap the glossy mark's by more than 95 percent (intersection over union)

#### Scenario: The bar keeps its ribbon
- **WHEN** the live mark's ribbon is 32 pt or shorter, as in the bar's 18 pt well
- **THEN** it draws the sampled ribbon exactly as before

### Requirement: The live mark follows its colour scheme
The live mark SHALL resolve its ink and gold colours from the SwiftUI colour scheme of the view that hosts it, not only from its window's appearance.

#### Scenario: Forced-dark plate in a light window
- **WHEN** the onboarding window is in the light appearance and the plate forces the dark colour scheme
- **THEN** the plate's live mark draws the Lydite ink-3 and the dark-ground matte gold

### Requirement: Try it drives the plate's mark
On the Try it step, the plate SHALL show the live mark while a recording runs and while its result or failure shows, and the glossy still otherwise. Listening SHALL fill with the recording's live level. The live view's first frame SHALL already show the mapped state.

#### Scenario: Holding the key fills the mark
- **WHEN** the user holds Fn, Control and Option, or Hold to Talk on Try it and speaks
- **THEN** the plate's glossy still crossfades in 140 ms to the live mark, whose fill follows the recording's level on the display link

#### Scenario: Idle Try it is the glossy still
- **WHEN** Try it is ready, waiting for the model, needs the Microphone or has no input device
- **THEN** the plate shows the glossy still and no live mark exists

### Requirement: Try it writes and lands like the bar
When a Try it recording ends, the plate's fill SHALL hold for 150 ms and then the ink-3 hourglass with the gold streak SHALL show until the words or a failure arrive. When the words appear, the lower lobe SHALL fill and the mark SHALL turn 180 degrees in 240 ms once, and stay there while the result shows.

#### Scenario: Release shows the streak after 150 ms
- **WHEN** the user releases and Try it is transcribing or cleaning
- **THEN** the fill holds for 150 ms, then the ribbon is ink-3 with one gold streak looping the figure-eight

#### Scenario: The words land with the turn
- **WHEN** Try it shows the result
- **THEN** the lower lobe is gold and the mark turns 180 degrees once in 240 ms, and re-rendering the result does not turn it again

### Requirement: A failed attempt shows no gold
When a Try it attempt ends in a message (too short, nothing heard, transcription failed), the plate's mark SHALL be the still ink-3 hourglass with no gold fill, no ghost and no streak, until the next attempt starts or the step changes.

#### Scenario: Too short
- **WHEN** Try it shows "Hold the key while you speak."
- **THEN** the plate's mark is the ink-3 ribbon with no gold layer visible and no animation running

### Requirement: Microphone step meter is the live mark
After the Microphone grant, while the step's capture runs on a present device, the plate SHALL show the live mark filling with the microphone's live level, and the column SHALL NOT show the tick ruler. The step's sentences SHALL say "Say something. The mark fills when Halo hears you." and, with no sound, "The mark hasn't moved. Check the input in Sound Settings, then say something."

#### Scenario: Speaking on the Microphone step
- **WHEN** Microphone is allowed, a device is present and the user speaks
- **THEN** the plate's live mark fills with the level and no `LevelMeterView` is in the column

#### Scenario: Before the grant
- **WHEN** Microphone is not yet allowed or no input device is present
- **THEN** the plate shows the glossy still

### Requirement: Microphone level verdict bands
`HaloPlatform` SHALL compute the level verdict beside `MicrophoneCheck`, sharing its constants. The verdict SHALL be the band of the highest smoothed level above -50 dBFS within the last 1.0 s: below `MicrophoneCheck`'s heard level (-40 dBFS) too quiet, from -40 to -12 dBFS good, above -12 dBFS too loud. Levels at or below -50 dBFS SHALL NOT change an existing verdict.

#### Scenario: Quiet speech
- **WHEN** the highest level above the gate in the last second is -45 dBFS
- **THEN** the verdict is too quiet

#### Scenario: Silence keeps the last verdict
- **WHEN** the user spoke at -24 dBFS and then is silent for 3 s
- **THEN** the verdict is still good

#### Scenario: Silence after a loud burst and softer tail
- **WHEN** the user speaks loudly, gets quieter before the loud samples leave the one-second window, and then goes silent
- **THEN** the Too loud verdict persists through the silence, and fresh speech after the loud samples expire can change it

#### Scenario: Loud input
- **WHEN** the highest level above the gate in the last second is -8 dBFS
- **THEN** the verdict is too loud

### Requirement: Quiet microphone verdict and reset
Before any level above -50 dBFS, the verdict SHALL be too quiet once a level above `MicrophoneCheck`'s sound level (-60 dBFS) has been present for 3 s, and none otherwise. The verdict SHALL reset when the capture starts or stops and on every device change.

#### Scenario: No verdict before a sound
- **WHEN** the step's capture has only read levels at or below -60 dBFS
- **THEN** there is no verdict

#### Scenario: A quiet microphone
- **WHEN** the capture reads -55 dBFS for 4 s and nothing above -50 dBFS
- **THEN** the verdict is too quiet

### Requirement: Microphone status row
The Microphone step SHALL show one status row under the device and picker, chosen in this order: the existing no-sound line with the attention glyph; "Too loud. Move back a little." with the attention glyph; "Heard you" with the ready glyph; "Too quiet. Move closer or speak up." or "Sounds good." as plain ink-2 text without a glyph; otherwise no text. Nothing in the row SHALL be gold.

#### Scenario: No sound hides the verdict
- **WHEN** the verdict is too quiet and the check reports no sound
- **THEN** the row shows only the no-sound line

#### Scenario: Heard while too loud
- **WHEN** "Heard you" is reached while the verdict is too loud
- **THEN** the row shows "Too loud. Move back a little." with the attention glyph and no "Heard you"

### Requirement: Microphone status row layout and announcements
The status row SHALL reserve its height from the moment the meter shows, and its text SHALL fade in. The verdict lines SHALL be announced to VoiceOver once they have stood for 1 s; "Heard you" and the no-sound line SHALL keep their existing announcement and SHALL NOT be announced twice.

#### Scenario: The first sound does not move the column
- **WHEN** the first verdict appears
- **THEN** the content below the row stays where it was

#### Scenario: VoiceOver hears Too loud
- **WHEN** the row has shown "Too loud. Move back a little." for 1 s
- **THEN** VoiceOver announces "Too loud. Move back a little." once

### Requirement: Too loud holds the automatic advance
The Microphone step SHALL NOT advance on its own while the verdict is too loud. Continue SHALL stay available. When the verdict leaves too loud with the check heard, the step SHALL advance once after 600 ms. A device change during that hold SHALL clear the verdict without advancing; the step SHALL wait for a verdict from the new device that is not too loud.

#### Scenario: Continue while too loud
- **WHEN** "Heard you" is reached while the verdict is too loud and the user presses Continue
- **THEN** the step advances

#### Scenario: Device change while too loud
- **WHEN** "Heard you" is reached while the verdict is too loud and the input device changes
- **THEN** the verdict clears without showing or announcing "Heard you"; the step waits for both a verdict that is not too loud and "Heard you" from the new device, then shows and announces "Heard you" and advances after 600 ms

#### Scenario: VoiceOver does not hear Heard you while the row says Too loud
- **WHEN** "Heard you" is reached while the verdict is too loud
- **THEN** the window does not announce "Heard you"; the row announces Too loud, and "Heard you" is announced once the verdict leaves too loud

#### Scenario: Heard at a good level
- **WHEN** "Heard you" is reached while the verdict is good
- **THEN** the step advances after 600 ms as before

### Requirement: Reduce Motion
With Reduce Motion on (the system setting or the model's flag), the live mark SHALL show no streak, no turn and no eased motion, and each state change SHALL be a 120 ms opacity change. At the bar's 18 pt ribbon it SHALL show the bar's glyph stills.

#### Scenario: Bar under Reduce Motion
- **WHEN** Reduce Motion is on and the bar shows a state
- **THEN** the bar shows the same glyph still it showed before this change

### Requirement: Reduce Motion at the plate's size
With Reduce Motion on, at any ribbon height other than 18 pt the live mark SHALL NOT scale up the glyph stills. It SHALL show the live ribbon per state: listening with the level fill stepping without easing, the 150 ms hold keeping the last sampled fill, writing as the full matte gold ribbon, ready as the lower lobe gold without a turn, paused and failed as the ink-3 ribbon with no colour fade.

#### Scenario: Plate under Reduce Motion
- **WHEN** Reduce Motion is on and Try it records, writes and shows the result
- **THEN** the plate's fill steps with the level, then shows the full matte gold ribbon, then the lower lobe gold, each change by a 120 ms opacity change, with no streak, no turn and no eased fill

#### Scenario: Writing and failure differ
- **WHEN** Reduce Motion is on and the plate shows writing and then a failed attempt
- **THEN** writing is the gold ribbon and the failure is the ink-3 ribbon

### Requirement: VoiceOver for the plate's mark
The glossy still SHALL stay hidden from VoiceOver. The plate's live mark SHALL be one accessibility element labelled "Halo" with the value "Listening" while listening (on the Microphone step, "Listening, too quiet", "Listening, sounds good" or "Listening, too loud" once a verdict exists), "Writing" while writing and "Done" while ready, and no value for the failed still. The step's existing announcements SHALL be unchanged and the mark SHALL post none of its own.

#### Scenario: Writing value
- **WHEN** VoiceOver focuses the plate's mark while Try it writes
- **THEN** it reads "Halo, Writing"

#### Scenario: Microphone value
- **WHEN** VoiceOver focuses the plate's mark on the Microphone step with a too loud verdict
- **THEN** it reads "Halo, Listening, too loud"

### Requirement: No display link while idle
The live mark SHALL run its display link only while listening, with or without Reduce Motion. Writing, ready, paused, failed and every other Reduce Motion state SHALL run no display link, and the glossy still SHALL have no live view at all.

#### Scenario: Plate-size states other than listening
- **WHEN** the 75 pt live mark is in writing, ready, paused or the failed still
- **THEN** it reports no running display link

### Requirement: Snapshots of the onboarding live states
`make snapshots` SHALL render, in light and dark, the Microphone step with each verdict (quiet, good, loud), heard while too loud, and no sound after a quiet verdict, Try it writing, and the existing onboarding listening, result and failure entries with the live mark.

#### Scenario: Microphone entries
- **WHEN** `make snapshots` runs
- **THEN** `build/snapshots/onboarding-microphone-heard-loud-light.png` and `-dark.png` exist and show one status line

### Requirement: Live mark family window
`make snapshots` SHALL render, in light and dark, a Debug `live-mark-family` window that sets the bar's mark and the plate's mark side by side for listening at three levels, writing, ready, paused, failed and the Reduce Motion rendition of each, plus one notch listening row drawn by the island's own renderer.

#### Scenario: Family window
- **WHEN** `make snapshots` runs
- **THEN** `build/snapshots/live-mark-family-light.png` and `-dark.png` exist and show both sizes for every state, both sizes under Reduce Motion, and the notch row
