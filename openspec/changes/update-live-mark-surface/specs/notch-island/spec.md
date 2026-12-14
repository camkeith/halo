# Spec Delta: notch-island

## MODIFIED Requirements

### Requirement: Live ribbon meter
While listening, the leading wing SHALL show the Halo mark as the meter: the upper lobe SHALL follow low-band energy and the lower lobe high-band energy, each lobe drawing from the waist outward on both strands, over the undrawn ribbon shown at 45 % on black. The meter SHALL never use waveform bars, rings or sweeps. Each lobe's leading edge (the upper lobe's top, the lower lobe's bottom) SHALL be a liquid surface with the floating bar's rule: its height follows the rate of change of that lobe's level, at most 1.25 pt in the 18 pt meter box, flat on a steady level, one to two crests drifting sideways only while it is not flat, never past the lobe's end or back past the waist, clipped by the ribbon, in the same gold with a crisp edge and no highlight, glow or shimmer. With Reduce Motion on, both edges SHALL be flat.

#### Scenario: Speaking
- **WHEN** the user speaks while listening
- **THEN** gold draws outward from the mark's waist in step with the voice, with leading edges that lap while the voice changes, over an undrawn ribbon that measures at least 3:1 at its light stop and at least 1.75:1 at its shadow stop on the black hull

#### Scenario: Steady lobes are flat
- **WHEN** both band levels hold steady while listening
- **THEN** both leading edges are flat

### Requirement: Meter timing and silence
The meter level SHALL rise with a 15 ms attack and fall with a 120 ms release, and voice-to-pixel latency SHALL be at most 45 ms. Each leading edge SHALL settle flat within 300 ms of its level settling. After 300 ms of input below the noise gate the meter SHALL draw one frame with both edges flat and then stop redrawing until input crosses the gate again.

#### Scenario: Silence
- **WHEN** the user stops speaking for more than 300 ms while listening
- **THEN** the meter settles with flat edges and the island stops redrawing until the user speaks again
