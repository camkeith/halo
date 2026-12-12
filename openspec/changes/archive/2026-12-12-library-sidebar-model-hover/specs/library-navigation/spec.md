## MODIFIED Requirements

### Requirement: Sidebar footer

The sidebar SHALL end with a footer row showing the installed dictation model's display name in Martian Mono and the line "On this Mac". The installed-model row SHALL show a neutral fill while the pointer is over its clickable width. Activating the footer SHALL open Settings on the Models pane. With no speech model installed, the footer SHALL be a visible button reading "Get a speech model" that opens the same pane.

#### Scenario: Model installed

- **WHEN** Parakeet Ultra is installed
- **THEN** the footer shows "Parakeet Ultra" and "On this Mac", and activating it opens Settings on Models

#### Scenario: Hover and open the installed model

- **WHEN** the owner moves over the installed-model row, moves away, then clicks the row once
- **THEN** the hover fill appears and clears without changing the selected Library section, and the click opens Models settings once

#### Scenario: No model

- **WHEN** no speech model is installed
- **THEN** the footer is a button reading "Get a speech model" and activating it opens Settings on Models
