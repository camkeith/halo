# Spec Delta: onboarding-live-mark

## MODIFIED Requirements

### Requirement: Any ribbon height with the same motion
The live mark SHALL scale its ribbon, layer box, fill mask, centerline and streak widths by the ribbon height divided by 18, and SHALL keep the bar's timings at every size: the 150 ms writing hold, the 1.4 s streak loop, the 240 ms ready half turn and the 180 ms paused settle. The fill fraction SHALL be the bar's mapping (0 at -60 dBFS and below, 1 at 0 dBFS and above). The listening surface's maximum height SHALL scale the same way (1.25 pt times the ribbon height divided by 18), and its rates, time constants, crest count and drift SHALL be the bar's at every size. The fill mask's bounds SHALL be the whole ribbon box, with the waterline carried by its path.

#### Scenario: The plate's ribbon fills like the bar's
- **WHEN** the plate's live mark is listening at -12 dBFS
- **THEN** the gold fill's waterline is the same fraction of the 75 pt ribbon as the bar's is of its 18 pt ribbon, and the mask is 75 pt wide

#### Scenario: The plate's surface scales with the ribbon
- **WHEN** the plate's 75 pt live mark and the bar's 18 pt live mark receive the same level sequence
- **THEN** the plate's surface height is 75 / 18 times the bar's on every tick, at most about 5.2 pt, and both are flat on the same ticks

#### Scenario: The live ribbon covers the glossy ribbon
- **WHEN** the glossy mark and the live mark are drawn in the plate's 96 pt frame
- **THEN** their ink bounding boxes, measured from the real view's layers and the glossy bitmap, agree within 1 pt on every edge

#### Scenario: The live ribbon has the glossy mark's weight
- **WHEN** the live mark's ribbon is taller than 32 pt, as on the plate
- **THEN** it is the thick master's silhouette (the ribbon with its inner faces, the glossy mark's base path), not the bar's 18 pt ribbon scaled up, and in the plate's 96 pt frame the pixels it covers overlap the glossy mark's by more than 95 percent (intersection over union)

#### Scenario: The bar keeps its ribbon
- **WHEN** the live mark's ribbon is 32 pt or shorter, as in the bar's 18 pt well
- **THEN** it draws the sampled ribbon exactly as before

### Requirement: Reduce Motion at the plate's size
With Reduce Motion on, at any ribbon height other than 18 pt the live mark SHALL NOT scale up the glyph stills. It SHALL show the live ribbon per state: listening with the level fill stepping without easing and a flat edge, the 150 ms hold keeping the last sampled fill, writing as the full matte gold ribbon, ready as the lower lobe gold without a turn, paused and failed as the ink-3 ribbon with no colour fade.

#### Scenario: Plate under Reduce Motion
- **WHEN** Reduce Motion is on and Try it records, writes and shows the result
- **THEN** the plate's fill steps with the level under a flat edge, then shows the full matte gold ribbon, then the lower lobe gold, each change by a 120 ms opacity change, with no streak, no turn, no wave and no eased fill

#### Scenario: Writing and failure differ
- **WHEN** Reduce Motion is on and the plate shows writing and then a failed attempt
- **THEN** writing is the gold ribbon and the failure is the ink-3 ribbon
