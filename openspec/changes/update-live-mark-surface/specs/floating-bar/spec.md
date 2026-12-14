# Spec Delta: floating-bar

## MODIFIED Requirements

### Requirement: Listening fills from the bottom
While listening, the thick ribbon SHALL fill from the bottom. The filled fraction SHALL be 0 at -60 dBFS and below, 0.5 at -30 dBFS, and 1 at 0 dBFS and above. The unfilled ribbon SHALL remain visible at 25 percent. The mask SHALL update from the capture's already smoothed level and SHALL NOT add a second attack or release. The display link SHALL NOT run while the bar is hidden.

The fill's top edge SHALL be a liquid surface drawn by a shaped mask whose path is rebuilt in that display link's tick, with no other timer. Its height SHALL follow the rate of change of the fill, not the fill itself: measured over 30 ms so that neither the audio cycle's size nor the display rate changes it, no wave at 1.4 ribbon heights per second or less, the full height at 4.0 per second or more, rising with a 30 ms and falling with a 45 ms time constant, and drawn flat below one eighth of the maximum. The maximum SHALL be 1.25 pt on the 18 pt ribbon. The surface SHALL show one to two crests (1.5 sine cycles across the ribbon box) that drift sideways at 0.3 box widths per second only while the surface is not flat, SHALL never rise above the ribbon's top or below its bottom, and SHALL be clipped by the ribbon. The fill's upper edge SHALL be the only liquid edge. It SHALL use the same matte two-stop gold with a crisp edge and no foam, highlight line, glow, shimmer or extra gradient.

The edge SHALL be flat in every frame the display link does not drive: the first frame of a session, warming up, the 150 ms release hold, writing, ready, paused, a notice, after the bar hides, under Reduce Motion, and in snapshots.

#### Scenario: Silence is empty
- **WHEN** the smoothed level is -60 dBFS or lower, or is not a number
- **THEN** the fill fraction is 0

#### Scenario: Loud speech crosses the waist
- **WHEN** the smoothed level is -12 dBFS
- **THEN** the fill fraction is greater than one half, so the mask has risen through the waist

#### Scenario: A steady level is still
- **WHEN** the smoothed level stays at -20 dBFS for 2 s while listening
- **THEN** the edge is flat for the whole time and the crests do not move

#### Scenario: A changing level laps
- **WHEN** the fill jumps from 0.3 to 0.6 between two ticks
- **THEN** the next frame's edge is a wave whose height is above zero and at most 1.25 pt on the 18 pt ribbon

#### Scenario: Silence settles flat
- **WHEN** the voice stops and the smoothed level falls toward -50 dBFS or toward -70 dBFS with the capture's 120 ms release, at 120 Hz or at 60 Hz, with audio cycles of up to 1,024 frames at 48 kHz
- **THEN** the edge is flat within 300 ms

#### Scenario: Room noise does not wobble
- **WHEN** nobody speaks in a room at -50 dBFS whose level varies by 3 dB (one standard deviation) from one audio cycle to the next
- **THEN** the edge stays flat

#### Scenario: Frozen states are flat
- **WHEN** the bar enters the release hold, writing, ready or paused from a frame with a wave
- **THEN** that state's first frame draws the edge flat at the same fill and the display link is stopped

#### Scenario: Reduce Motion stays flat
- **WHEN** Reduce Motion is on while listening
- **THEN** the bar shows its listening glyph still as before and no wave is drawn
