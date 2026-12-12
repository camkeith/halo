## MODIFIED Requirements

### Requirement: One notice catalog for both surfaces

Halo SHALL use one notice catalog for its own inline and background toasts. Each notice keeps its coalescing key, tier, role, copy, optional action, lifetime and announcement. Teach Halo and dictionary updates MAY show the term in their live toast. Their private text and actions SHALL stay out of menu entries and the shared notice queue.

#### Scenario: Same words on both surfaces

- **WHEN** a dictation ends with nothing heard with Halo in front and again with another app in front
- **THEN** each toast says "Halo heard nothing." with "Check the microphone." and offers "Choose a microphone"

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

#### Scenario: Heard nothing stays reachable

- **WHEN** the "Halo heard nothing." toast closes unseen
- **THEN** microphone selection remains available in the Microphone menu and Settings, and the dial and status menu show no copy of the toast

#### Scenario: P1 after it closes

- **WHEN** the "Not inserted." toast closes and the last transcript is available
- **THEN** Paste Last Transcript remains available through its usual command, without a transient status row

#### Scenario: Returning to recovered dictations

- **WHEN** the recovery toast expires
- **THEN** Recovered Dictations still opens the newest recovered item

### Requirement: Notices Settings

Settings SHALL retain controls for attention notices, background notices and notice lifetime. The attention and background toggles SHALL apply to P2 and P3 respectively. P0 and P1 SHALL remain eligible subject to capture and privacy suppression rules.

#### Scenario: Background notices off

- **WHEN** background notices are off and a model becomes ready
- **THEN** the ready toast does not appear

### Requirement: Catalog contents

The catalog SHALL contain the P0 blockers B1, B2, B4 and B5; the P1 dictation outcomes D1 to D13, C1 and the one-time tip T1; the P2 notices H1 to H5, L1 and M3 to M5; and the P3 notices M2, M6 and the confirmation C2, with their catalog copy, roles, actions and lifetimes. A notice for a feature that is not built SHALL NOT exist.

#### Scenario: Couldn't type into an app

- **WHEN** a dictation ends with `copiedInstead(.appNotAllowed)` for Figma
- **THEN** the toast says "Halo can't type into Figma." and "Copied. Allow it in System Settings." and offers "Open Privacy & Security"

### Requirement: Lifetimes

Standard lifetimes SHALL be 8 s for P0, 6 s for P1 with an action, 4 s for other P1, 6 s for P2 and 4 s for P3, except C2 at 1.5 s. The dictation key interrupts P0. Longer SHALL double those times. Hover or keyboard focus on the toast SHALL pause expiry, which resumes with at least 1 s left when both leave.

#### Scenario: An action gets time to reach it

- **WHEN** D12 "Halo heard nothing." with "Choose a microphone" shows
- **THEN** it stays 6 s, as every P1 with an action does

#### Scenario: Until I close them

- **WHEN** the setting is Until I close them and D1 shows
- **THEN** D1 stays until the user closes it or presses the dictation key
- **AND** the same setting keeps P0 and P1 until dismissal or interruption, except the C1 hide confirmation. C1, P2 and P3 retain their Standard lifetimes.

### Requirement: Rate limits and the return re-post

Halo SHALL show at most one P3 per 60 s, except the C2 confirmation, and the same P2 key at most once per launch or wake unless its state changes. A show during which the user was idle for its whole life SHALL NOT count, and Halo SHALL show that P2 again once on the first input after the idle stretch or on unlock.

#### Scenario: Notice missed while away

- **WHEN** the H1 toast shows while the user has been idle longer than its life
- **THEN** the toast appears again on the user's first input, and only that show counts toward the limit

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
