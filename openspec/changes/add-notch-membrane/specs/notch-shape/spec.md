# Spec Delta: notch-shape

## MODIFIED Requirements

### Requirement: One silhouette family
Every visible shape SHALL be built by one function from four parameters (half-width w, depth d, ear e, corner r) as a nine-element closed path hanging from the screen edge, centred on the notch axis (except the tilted membrane form below), with concave ears, vertical walls and convex bottom corners, after clamping w ≥ N/2 + 1, d ≥ H, e ≤ d/2, r ≤ min(w, d − e) and snapping w and d to the device pixel. The path SHALL contain the housing rectangle in every visible state and SHALL have no segment that runs backwards. The membrane SHALL use the same family with three more parameters (a tilt that widens one side and narrows the other, a swell and the swell's centre) and its lower edge drawn as 40 line segments, 48 elements in all; with no swell and no tilt it SHALL draw exactly the nine-element outline. The membrane form SHALL be centred on the notch axis only when its tilt is 0; with a tilt its bounding box SHALL be offset from the axis by the tilt toward the pointer's side, at most 1.5 pt. One transition SHALL use one form for all of its keyframes.

#### Scenario: Invariants for every state
- **WHEN** the path is built for Aware, compact capture, compact notice, an expanded notice of 320 and 400 pt, the dial, the short dial and the hub, and for degenerate radii
- **THEN** each path has exactly nine elements, its bounding box is centred on x = 0 within one device pixel, the housing is inside it, and no segment runs backwards

#### Scenario: Invariants for the membrane
- **WHEN** the membrane path is built for closeness 0, 0.5 and 1 with the pointer left of, on and right of the axis
- **THEN** each path has 48 elements, its bounding box is centred on x = 0 within one device pixel when the tilt is 0 and offset by the tilt within one device pixel otherwise, the housing is inside it, no point lies above the screen's top edge, every lower-edge point is at or below the depth, the deepest point is under the swell's centre, and no segment runs backwards

#### Scenario: Flat membrane equals the silhouette
- **WHEN** the membrane path is built with no swell and no tilt
- **THEN** it contains exactly the same points as the nine-element path for the same w, d, e and r

### Requirement: What you see is what you hit
At rest only a housing-sized sensor SHALL take pointer events; the approach window that senses the membrane's band SHALL receive motion but never a click. While a shape is visible, the panel SHALL take a click only where the pointer is inside the shape and outside a covered band, and, while only the membrane's swell is drawn, also outside the housing, which stays the sensor's, and outside the menu bar on both sides of the housing out to the panel's edges, whatever gap was last measured and whatever the lean and ears. The panel SHALL re-evaluate this both on pointer events and, without an event, whenever the shape changes under a still pointer, when the click gate opens and when the menu bar gaps change. A click outside an expanded shape SHALL close it and still reach its target.

#### Scenario: Shape grows under a still pointer
- **WHEN** a P1 notice unfolds under a pointer that does not move
- **THEN** a click on the notice's action at that spot reaches Halo

#### Scenario: Shape leaves a still pointer
- **WHEN** the dial retracts away from a pointer that does not move
- **THEN** a click at that spot reaches the window underneath

#### Scenario: Click outside the dial
- **WHEN** the dial is open over Safari and the user clicks a tab 20 pt outside its bottom-right corner
- **THEN** the tab activates and the dial closes

#### Scenario: Click in the approach band
- **WHEN** the pointer is 30 pt below the housing, the notch swells toward it, and the user clicks there, below the drawn bulge
- **THEN** the click reaches the window underneath and Halo receives no click
