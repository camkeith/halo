# Spec Delta: notch-tools

## MODIFIED Requirements

### Requirement: Fixed slots

The controls row SHALL have eight fixed slots at the same x positions and the same y (T + 8) in every layout. While a meeting is open and no dictation captures, they SHALL hold the controls of notch-meetings "The meeting dial". Toast actions and dismissal SHALL stay on the toast. A control that does not apply SHALL leave its slot empty and reserved.

#### Scenario: Slots at rest

- **WHEN** the dial opens at rest with every control available
- **THEN** the slots are 1 Start (the primary), 2 Paste, 3 Copy, 4 Record Meeting, 5 Dictations or Recent, 6 Microphone, 7 Quick Ask and 8 More

#### Scenario: Slots while capturing

- **WHEN** the dial is open during a toggle dictation
- **THEN** slot 1 is Insert (the primary), slot 2 is Pause or Resume, slot 6 is Microphone, slot 7 is Cancel or Don't insert, slot 8 is More, and the others are empty

#### Scenario: Push-to-talk shows no Pause

- **WHEN** the dial is open during a push-to-talk hold
- **THEN** slot 1 is empty, there is no Pause, Microphone is disabled with "Change the microphone after this dictation", and Cancel and More are present

#### Scenario: Swap keeps positions

- **WHEN** the dial swaps from rest to the capturing layout under a still pointer
- **THEN** every remaining control keeps its x and y, and clicks are ignored for 300 ms

### Requirement: Paste as Spoken
When cleanup changed the last dictation's words and those words may be pasted, Option-click on Paste SHALL insert the words as spoken into the frontmost app and Option-click on Copy SHALL copy them, in both history modes. More SHALL list both commands.

#### Scenario: Paste as spoken
- **WHEN** cleanup changed a dictation's words and the user Option-clicks Paste with TextEdit frontmost
- **THEN** the words as spoken are inserted into TextEdit and TextEdit stays frontmost

#### Scenario: Cleanup changed nothing
- **WHEN** cleanup did not change the last dictation and the user Option-clicks Paste
- **THEN** the words are pasted as a plain click pastes them

### Requirement: No dead controls
A control that would do nothing SHALL be absent, a control that is temporarily blocked SHALL be disabled with its reason, and the dial, the More menu, the status menu and Settings › Dictation › Shortcuts SHALL contain no control or shortcut row without a working action.

#### Scenario: No dead controls
- **WHEN** every layout's slot table is enumerated
- **THEN** every filled slot has a symbol, a label and an action that is not a no-op, and Record Meeting is absent until the library is open

#### Scenario: Every new shortcut acts
- **WHEN** the user records a chord for Undo AI Edit or Open Dictations and presses it
- **THEN** the same action as the status menu item runs

### Requirement: The tools act without stealing focus
Start, Insert, Pause, Cancel, Paste, Copy, Paste as Spoken, Microphone, and the meeting controls Record, Pause, Resume, Stop, Mark Moment and Live captions SHALL act without activating Halo, so the frontmost app keeps focus. Only Dictations, Open meeting, a shelf row, Open Halo, the first recording's consent window, Settings… and actions that open System Settings SHALL activate another app or Halo, and their glyph or help tag SHALL say so.

#### Scenario: Paste from the dial
- **WHEN** TextEdit is frontmost and the user clicks Paste in the dial
- **THEN** the last dictation is inserted into TextEdit and TextEdit stays frontmost

#### Scenario: Pause a meeting from the dial
- **WHEN** Zoom is frontmost and the user clicks Pause recording in the dial
- **THEN** the meeting pauses and Zoom stays frontmost
