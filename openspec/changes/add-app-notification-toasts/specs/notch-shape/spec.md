## MODIFIED Requirements

### Requirement: Fallbacks while the status item is hidden

When the status item is hidden and Halo is hidden or Hide While Presenting is on, an active push-to-talk dictation SHALL show only the floating bar's live mark. With the status item visible, its capture dot SHALL carry the state.

#### Scenario: Presenting with a hidden status item

- **WHEN** the status item is hidden, Hide While Presenting is on, and the user holds Fn
- **THEN** the floating bar shows only the live mark until the key is released, and nothing is drawn at the notch

### Requirement: Hide While Presenting draws nothing

Hide While Presenting SHALL hide the notch, transient toasts and floating bar, with only the existing live push-to-talk fallback when the status item is hidden. The notch sensor SHALL be off and Halo SHALL draw no farewell frame. Dictation and the status item's capture and attention indicators SHALL continue.

#### Scenario: A blocker while presenting

- **WHEN** Hide While Presenting is on and the user presses the dictation key without microphone permission
- **THEN** no transient notice appears on screen or in the status menu
