## Purpose

Halo presents transient feedback where the owner can read and act on it without losing their current task.

## ADDED Requirements

### Requirement: Toast follows the focused app surface

When a visible Halo content window is key, Halo SHALL show the notice as a dismissible toast inside that window. Outside Halo it SHALL show an equivalent nonactivating toast. Passive feedback SHALL preserve keyboard focus, scroll position, and the original typing target.

#### Scenario: Recovery with the Library open

- **WHEN** background recovery completes with the Library key
- **THEN** a toast announces the recovery once and its Open action selects the correct dictation.

#### Scenario: Dictating into another app

- **WHEN** Halo needs to show a dictation failure or recovery notice while another app is frontmost
- **THEN** the toast preserves that app and the existing Paste or Open action behavior.

### Requirement: Notice lifetime and actions

A toast SHALL expose its message, optional action, and dismissal to accessibility. Actions SHALL run at most once and retain the original recovery item or dictionary change. Halo SHALL announce each delivered toast once. Hover and keyboard focus SHALL give the owner time to act. Reduce Motion SHALL remove positional animation.

#### Scenario: An unusually long app or device name

- **WHEN** notice text would grow beyond the compact card
- **THEN** the card keeps its action and dismiss controls visible and exposes the full text to accessibility

#### Scenario: Teach Halo confirmation

- **WHEN** Halo offers to add text from the clipboard
- **THEN** only an explicit Add action stores it and dismissal makes no change.

#### Scenario: A later notice replaces one already shown

- **WHEN** the next toast appears while an earlier toast is being dismissed
- **THEN** the earlier timeout cannot dismiss the new toast or invoke its action.

### Requirement: Status menu

Halo SHALL present transient outcomes in toasts and remove their duplicate status rows from the menu. When presentation is suppressed, the existing durable commands SHALL remain available. The Recovered Dictations entry SHALL remain available until the owner sees the recovered list.

#### Scenario: Returning to recovery after the toast expires

- **WHEN** the recovery toast closes before the owner opens it
- **THEN** the menu still offers Recovered Dictations and routes to the correct item.
