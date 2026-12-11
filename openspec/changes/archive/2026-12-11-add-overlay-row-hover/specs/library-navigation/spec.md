## MODIFIED Requirements

### Requirement: Overlay behavior

In the overlay, Up and Down SHALL move, Return SHALL run, and Escape SHALL close and return focus, while the overlay's text field has focus. The overlay SHALL use an opaque surface fill, the popover radius and shadow, and no glass. Under Reduce Motion it SHALL appear and disappear as an opacity change only.

Palette and Quick Switcher SHALL highlight an unselected row under the pointer with the neutral selection fill at 60 percent opacity.

#### Scenario: Arrow keys in the field
- **WHEN** the overlay's field has focus and Down Arrow is pressed twice
- **THEN** the third row is selected

#### Scenario: Escape
- **WHEN** the overlay is open and Escape is pressed
- **THEN** it closes and focus returns to the view that had it

#### Scenario: Reduce Motion
- **WHEN** Reduce Motion is on and the palette opens
- **THEN** it fades in over 120 ms with no movement

#### Scenario: Hover and leave row padding
- **GIVEN** either overlay mode in light or dark appearance with the text field focused and a different row selected
- **WHEN** the pointer enters an unselected row's padding and then leaves the row
- **THEN** the neutral hover fill appears and clears, while the keyboard-selected row retains its full fill and VoiceOver selected trait, the field retains focus and the scroll position stays in place

#### Scenario: Return while hovering another result
- **WHEN** the pointer rests over one result and Return is pressed with another result selected
- **THEN** the overlay runs the keyboard-selected result once

#### Scenario: Click row padding
- **WHEN** the user clicks the padding of a result with another result selected
- **THEN** the overlay runs the clicked result once

## ADDED Requirements

### Requirement: Hover feedback in Trash and folder selection

Trash and Move to a Folder SHALL show the ledger's neutral hover fill on the unselected row under the pointer. The selected row SHALL retain its full selection fill. A click SHALL select the clicked row, and restoring or moving an item SHALL require its corresponding explicit command.

#### Scenario: Hover another choice
- **WHEN** the pointer enters an unselected Trash row, a folder, or Top level and then leaves
- **THEN** the hover fill appears and clears, the selected row retains its selection, and the current responder and scroll position are preserved

#### Scenario: Select a destination and move
- **WHEN** the user clicks a folder or Top level and then chooses Move
- **THEN** the first click selects the destination and Move applies the selected destination once
