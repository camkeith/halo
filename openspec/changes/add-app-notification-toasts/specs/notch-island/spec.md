## ADDED Requirements

### Requirement: Notch cue for a toast

Transient notices SHALL use Halo's toast presentation. When a new toast starts while the notch draws a shape, the notch SHALL play one quiet, neutral cue along its outline below the housing that clears itself in about one second. The cue SHALL carry no card, badge, words, action or announcement, SHALL never be gold, and SHALL leave the island's shape, content, focus and input region unchanged. At rest, hidden or presenting, no cue SHALL be drawn.

#### Scenario: Feedback with the notch enabled

- **WHEN** a dictation ends in "Not inserted." while the notch shows the Ready wings
- **THEN** the toast appears in its window or the background panel and the notch outline brightens once in a neutral tone and fades, without expanding into a notice dropdown

#### Scenario: Notch at rest

- **WHEN** a toast posts while the notch draws nothing beside the housing
- **THEN** no cue is drawn and the notch stays at rest

#### Scenario: The same toast moves

- **WHEN** a visible toast moves from the Library window to the background panel
- **THEN** the notch does not cue again, and a later replacement toast cues once

#### Scenario: Live capture controls

- **WHEN** the owner uses the notch controls during dictation and a toast posts
- **THEN** the toast and cue preserve the existing capture animation, controls, and active typing target

#### Scenario: Reduce Motion

- **WHEN** Reduce Motion is on and a toast posts while the dial is open
- **THEN** the cue changes only its opacity, with no movement or growth
