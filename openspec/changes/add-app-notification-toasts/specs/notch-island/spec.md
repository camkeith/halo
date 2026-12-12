## ADDED Requirements

### Requirement: Notch cue for a toast

Transient notices SHALL use Halo's toast presentation. The supported notch MAY show a small neutral cue while the toast is active. The cue SHALL carry no notice card, role badge or action. It SHALL preserve the live capture indicator and SHALL leave the island's shape, focus, and input region unchanged.

#### Scenario: Feedback with the notch enabled

- **WHEN** Halo shows a transient toast on a supported notch device
- **THEN** any notch cue is quiet and self-clearing, and the notch does not expand into a notice dropdown.

#### Scenario: Live capture controls

- **WHEN** the owner uses the notch controls during dictation
- **THEN** the toast and cue preserve the existing capture animation, controls, and active typing target.
