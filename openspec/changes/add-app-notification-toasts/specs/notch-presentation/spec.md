## MODIFIED Requirements

### Requirement: Aware on a deliberate reach

When a pointer slows over the housing, the notch SHALL lean out 10 pt on each side and down to the menu bar's lower edge on the `detent` spring, with no content, sound or haptic; it SHALL retract 100 ms after the pointer leaves. A pointer sweeping along the menu bar SHALL NOT trigger it. An unresolved P2 notice SHALL leave this interaction unchanged.

#### Scenario: Sweep along the menu bar

- **WHEN** the pointer crosses the notch horizontally faster than 150 pt/s
- **THEN** nothing is drawn

#### Scenario: A missed problem is still there

- **WHEN** H2 "Halo can't hear the Fn key." was delivered as a toast while the user was away and the user then reaches for the notch
- **THEN** Aware shows the same empty lean and the notice adds no controls to the notch

### Requirement: Compact states acknowledge hover

When an armed pointer enters the housing or the free part of a compact wing, the notch SHALL acknowledge hover without glow, scaling or overshoot. Compact capture wings SHALL deepen to T + 6 on entry into their base silhouette, and the added area SHALL pass clicks through. When T equals H, the capture wings SHALL draw a 1 pt `border-dark` lower edge.

#### Scenario: Hover over a compact notice

- **WHEN** the pointer enters the compact "Recovered 1 dictation." toast
- **THEN** the toast pauses its countdown and the notch retains its shape and hit area

#### Scenario: Hover over compact capture wings

- **WHEN** an armed pointer enters the base silhouette of the compact capture wings
- **THEN** the wings deepen once, hold while the pointer stays within the grown silhouette, and contract once on exit without following the pointer
- **AND** the trailing reading lifts from ink-2 to ink except the paused timer, which remains dimmed and readable

### Requirement: Content arrives after the hull

When a shape expands, its content SHALL be laid out once at its final position and fade in with a 2 pt rise over 140 ms in two groups, at 60 ms (the controls row) and 100 ms (the rest); the body SHALL take clicks from 242 ms and never sooner than 300 ms after a layout swap. Closing SHALL fade content over 100 ms and retract the hull from 40 ms.

#### Scenario: Early click is ignored

- **WHEN** the user clicks where Paste will be 150 ms after the dial starts to open
- **THEN** nothing is pasted

#### Scenario: Click after the gate opens

- **WHEN** the user clicks Paste 242 ms after the dial starts to open, with no layout swap in the last 300 ms
- **THEN** the click reaches Paste
