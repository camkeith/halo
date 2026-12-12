## MODIFIED Requirements

### Requirement: Fallbacks while the status item is hidden

When the status item is hidden and Halo is hidden or Hide While Presenting is on, an active push-to-talk dictation SHALL show only the floating bar's live mark. With the status item visible, its capture dot SHALL carry the state.

#### Scenario: Presenting with a hidden status item

- **WHEN** the status item is hidden, Hide While Presenting is on, and the user holds Fn
- **THEN** the floating bar shows only the live mark until the key is released, and nothing is drawn at the notch

### Requirement: Hide While Presenting draws nothing

Hide While Presenting SHALL hide the notch, transient toasts and floating bar, with only the existing live push-to-talk fallback when the status item is hidden. The notch sensor SHALL be off and Halo SHALL draw no farewell frame. Dictation and the status item's capture and attention indicators SHALL continue.

#### Scenario: Status item visible while presenting

- **WHEN** Hide While Presenting is on, the status item is visible, and the user holds Fn
- **THEN** the status item shows the capture dot while the notch and floating bar stay hidden

#### Scenario: P0 while presenting

- **WHEN** Hide While Presenting is on and the user presses the dictation key without microphone permission
- **THEN** the status item keeps its attention indicator and no transient notice appears on screen or in the status menu

### Requirement: Sizes per state

On a screen with N 185, H 32 and M 34, the capture, Aware, dial and hub shapes SHALL use the dimensions specified below. Ears SHALL be 5 pt and bottom corners 10 pt compact and 12 pt expanded.

#### Scenario: Shapes on the reference screen

- **GIVEN** N 185, H 32 and M 34, with all dimensions in points
- **WHEN** each shape is measured wall to wall and top to bottom
- **THEN** Aware is 207 by 34 and compact capture is 299 by 32
- **AND** the dial is 320 wide and 172 deep with the last dictation or 106 deep without it
- **AND** the hub is 320 wide and T + 146 + 28n deep with the last dictation's words or T + 80 + 28n deep without them, where n is the number of shelf rows

#### Scenario: Compact capture width never changes while speaking

- **WHEN** a dictation moves from warming to listening, paused and writing
- **THEN** the shape stays 299 pt wide throughout

### Requirement: What you see is what you hit

At rest only a housing-sized sensor SHALL take pointer events. While a shape is visible, the panel SHALL take a click only where the pointer is inside the shape and outside a covered band, and SHALL re-evaluate this both on pointer events and, without an event, whenever the shape changes under a still pointer, when the click gate opens and when the menu bar gaps change. A click outside an expanded shape SHALL close it and still reach its target.

#### Scenario: Shape grows under a still pointer

- **WHEN** the dial opens by keyboard with a stationary pointer over its Paste control and the click gate has opened
- **THEN** the click at that spot reaches Paste

#### Scenario: Shape leaves a still pointer

- **WHEN** the dial retracts away from a pointer that does not move
- **THEN** a click at that spot reaches the window underneath

#### Scenario: Click outside the dial

- **WHEN** the dial is open over Safari and the user clicks a tab 20 pt outside its bottom-right corner
- **THEN** the tab activates and the dial closes

### Requirement: Environments and fallback

Dictation SHALL use the floating bar in clamshell mode, on a Mac without a notch, when mirroring hides the auxiliary areas, or when the pointer is on an external display unless "Show Halo in" is Notch. The capture surface SHALL stay fixed until the next state boundary. Each live toast SHALL follow the key Halo content window or use the nonactivating background toast outside Halo, preserving the notice and its action. On the lock screen nothing SHALL be drawn.

#### Scenario: External display holds the pointer

- **WHEN** the pointer is on an external display and "Show Halo in" is Automatic
- **THEN** the dictation shows the floating bar on that display
