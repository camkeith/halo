## MODIFIED Requirements

### Requirement: One notice catalog for both surfaces

Halo SHALL use one notice catalog for inline and background toasts. Each notice keeps its coalescing key, tier, role, copy, optional action, lifetime and announcement. Teach Halo and dictionary updates MAY show the term in their live toast. Their private text and actions SHALL stay out of menu entries and the shared notice queue.

#### Scenario: The same dictation outcome in both contexts

- **WHEN** a dictation ends with nothing heard with Halo in front and again with another app in front
- **THEN** each toast says "Halo heard nothing." and offers "Choose a microphone"

### Requirement: Retry in place

"Couldn't transcribe." (D10) SHALL offer Retry, which runs the history retry pass while the current app keeps focus. On success Halo SHALL update the last dictation and offer to paste the new words into the current app. On failure the toast SHALL offer Open in Dictations. The Paste action SHALL verify that its frontmost app and dictation are still current at dispatch.

#### Scenario: Retry from the notice

- **WHEN** the user retries from the toast while Mail is frontmost
- **THEN** Mail stays frontmost and the success toast can paste the new words there

### Requirement: One notice at a time, in order

Only one toast SHALL be visible at a time, in priority order P0, P1, P2, P3. A newer notice of the same key SHALL replace the older one. A queued notice whose condition no longer holds SHALL be dropped. Toast presentation SHALL preserve the dial and its controls.

#### Scenario: Stale notice

- **WHEN** a model failure waits during dictation and the download succeeds before rest
- **THEN** the obsolete failure toast is dropped

### Requirement: Dictation comes first

The dictation key SHALL retract a visible toast in the same frame and re-queue P2 and P3 notices whose conditions still hold. During capture only a P0 from the hotkey path SHALL show. After dictation the outcome is eligible immediately, and P2 and P3 notices wait for rest plus 1.5 seconds.

#### Scenario: Hotkey during a notice

- **WHEN** a dictation outcome toast is visible and the user presses the dictation key
- **THEN** the toast retracts as the capture indicator appears and the menu and dial show no duplicate notice

### Requirement: Durable homes

Dictations, Settings and Diagnostics SHALL remain available for the underlying records and conditions. A closed toast SHALL leave no transient notice row or action in the status menu or dial. The Recovered Dictations command SHALL remain available until the user sees the recovered list.

#### Scenario: Returning to recovered dictations

- **WHEN** the recovery toast expires
- **THEN** Recovered Dictations still opens the newest recovered item

### Requirement: Notices Settings

Settings SHALL retain controls for attention notices, background notices and notice lifetime. The attention and background toggles SHALL apply to P2 and P3 respectively. P0 and P1 SHALL remain eligible subject to capture and privacy suppression rules.

#### Scenario: Background notices off

- **WHEN** background notices are off and a model becomes ready
- **THEN** the ready toast does not appear

## REMOVED Requirements

### Requirement: The floating bar's notice card

**Reason**: Background toasts use the same card as Halo windows.
**Migration**: See app-notification-toasts, "Toast follows the focused app surface".

### Requirement: The role badge

**Reason**: Toasts communicate with message and action text.
**Migration**: See app-notification-toasts, "Notice lifetime and actions".

### Requirement: Only owed answers expand without intent

**Reason**: A toast never expands the island.
**Migration**: See app-notification-toasts, "Toast follows the focused app surface".

### Requirement: Homes while the status item is hidden

**Reason**: Transient notice rows are retired.
**Migration**: Use the durable Dictations and Settings commands in the status menu or the notch's More menu.
