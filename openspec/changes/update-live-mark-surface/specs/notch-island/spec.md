# Spec Delta: notch-island

## MODIFIED Requirements

### Requirement: Meter timing and silence
The meter level SHALL rise with a 15 ms attack and fall with a 120 ms release, and voice-to-pixel latency SHALL be at most 45 ms. The fill's liquid edge SHALL settle flat within 300 ms of the voice stopping. After 300 ms of input below the noise gate the meter SHALL draw its last frame with a flat edge and then stop redrawing until input crosses the gate again, when it SHALL start from a flat edge.

#### Scenario: Silence
- **WHEN** the user stops speaking for more than 300 ms while listening
- **THEN** the meter settles with a flat edge and the island stops redrawing until the user speaks again
