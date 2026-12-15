# Spec Delta: notch-presentation

## MODIFIED Requirements

### Requirement: Nothing at rest
At rest the island SHALL draw nothing and SHALL run no display link, timer, poll or mouse monitor. The only cost SHALL be one tracking area on the housing-sized sensor and, while the membrane may show, one more click-through approach window with one tracking area (notch-island "The notch senses an approaching pointer"); neither SHALL cause a wakeup while the pointer is still or outside the approach window (the band's bounding box).

#### Scenario: Idle Mac
- **WHEN** no dictation, notice or pointer interaction is in progress
- **THEN** nothing is drawn at the notch and Halo has no island timers, display links or event monitors installed

#### Scenario: Idle Mac with the membrane available
- **WHEN** the island is at rest with "Open the notch" On hover and Reduce Motion off, and the pointer is more than 72 pt from the housing
- **THEN** the sensor and the approach window are the only island windows, each with one tracking area, and no island timer, display link, event monitor or menu-tracking observer is installed
