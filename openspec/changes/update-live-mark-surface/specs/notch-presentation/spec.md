# Spec Delta: notch-presentation

## MODIFIED Requirements

### Requirement: The live mark in the leading wing
During a dictation the leading wing SHALL show the same live thick-hourglass mark the floating bar draws, over a 45 percent ghost on black: Warming draws the ribbon on from the waist; Listening fills the hourglass from the bottom with the smoothed loudness under the floating bar's liquid edge; Paused freezes, fades to ink-3 over 180 ms and adds the pause badge; Writing shows an ink-3 hourglass with one gold streak looping the figure-eight after 150 ms, holding the fill until then. The fill's upper edge SHALL be its only liquid edge: the mark SHALL draw no downward-facing wave, and every state other than live listening SHALL have a flat edge.

#### Scenario: A sub-second result does not flicker
- **WHEN** processing finishes 120 ms after the key is released
- **THEN** no gold streak is drawn and the mark goes from the held fill to Ready

#### Scenario: The notch laps like the bar
- **WHEN** the same level sequence drives the wing mark and the floating bar's mark
- **THEN** both draw the same edge on every frame, over their own ghosts
