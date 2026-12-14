# Spec Delta: website

## ADDED Requirements

### Requirement: The Listening level has the app's liquid edge
The top edge of the Listening level in the bar, notch and dictation demos SHALL be the app's liquid surface, built from the generated `--live-surface-*` properties: a wave while the scripted level changes and flat while it holds. It SHALL be flat in every still, under Reduce Motion and without JavaScript.

#### Scenario: The level laps and settles
- **WHEN** the bar demo's Listening is sampled while its scripted level jumps and again 300 ms after the level stops changing
- **THEN** the first sample's top edge is a wave and the second's is a straight line

#### Scenario: Stills are flat
- **WHEN** the page loads with `prefers-reduced-motion: reduce` or without JavaScript
- **THEN** every Listening level has a straight top edge
