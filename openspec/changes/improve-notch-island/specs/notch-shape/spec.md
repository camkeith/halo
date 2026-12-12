# Spec Delta: notch-shape

## Purpose

Defines where the notch island is allowed, how its one black shape is measured and drawn so it wraps the hardware notch exactly, how its window behaves, what the pointer can hit, and when Halo falls back to the floating bar or draws nothing.

## ADDED Requirements

### Requirement: Runtime notch detection
Halo SHALL allow the notch island on a screen only when the screen is built in, both of its `auxiliaryTopLeftArea` and `auxiliaryTopRightArea` are non-nil, the computed notch width N is greater than 0, the top safe-area inset H is at least 20 pt, and H differs from the auxiliary height by at most 0.5 pt. Halo SHALL NOT use a list of allowed model identifiers.

#### Scenario: This Mac
- **WHEN** the built-in screen reports auxiliary areas 771 and 772 pt wide on a 1728 pt frame, H 32 and auxiliary height 32, and `hw.model` is Mac16,5
- **THEN** the island is allowed on that screen

#### Scenario: A notched model Halo has never seen
- **WHEN** a built-in screen passes the runtime test and `hw.model` is an identifier not named anywhere in Halo (for example Mac19,1)
- **THEN** the island is allowed

#### Scenario: No notch
- **WHEN** either auxiliary area is nil, or H is below 20 pt
- **THEN** Halo uses the floating bar

### Requirement: Macs with a system island
Halo SHALL refuse the island on any Mac whose `hw.model` is on the system-island deny list (Mac17,10, Mac17,11, Mac17,12, Mac17,13), even when "Show Halo in" is Notch.

#### Scenario: A Mac that draws its own island
- **WHEN** `hw.model` is Mac17,12 and "Show Halo in" is Notch
- **THEN** Halo uses the floating bar and draws nothing at the notch

### Requirement: Metrics from screen widths
Halo SHALL compute the notch width as N = frame width − left auxiliary width − right auxiliary width and the notch axis as cx = frame minX + left auxiliary width + N/2, with H from `safeAreaInsets.top`, the menu bar height M = frame maxY − visibleFrame maxY, and the content top T = max(H, M). Halo SHALL recompute these on screen parameter, wake and Space changes, and SHALL NOT read the window list or the accessibility tree to compute them.

#### Scenario: Measured values on this Mac
- **WHEN** the metrics are computed for a 1728 × 1117 pt screen with auxiliary widths 771 and 772, H 32 and visibleFrame top 1083
- **THEN** N is 185, cx is 863.5, M is 34 and T is 34

#### Scenario: A screen away from the global origin
- **WHEN** the built-in screen's frame starts at x −1728 because an external display is main and the built-in screen sits to its left
- **THEN** cx is −1728 + 771 + 92.5 and the shape is centred on the hardware notch within one device pixel

### Requirement: One silhouette family
Every visible shape SHALL be built by one function from four parameters (half-width w, depth d, ear e, corner r) as a nine-element closed path hanging from the screen edge, centred on the notch axis, with concave ears, vertical walls and convex bottom corners, after clamping w ≥ N/2 + 1, d ≥ H, e ≤ d/2, r ≤ min(w, d − e) and snapping w and d to the device pixel. The path SHALL contain the housing rectangle in every visible state and SHALL have no segment that runs backwards.

#### Scenario: Invariants for every state
- **WHEN** the path is built for Aware, compact capture, compact notice, an expanded notice of 320 and 400 pt, the dial, the short dial and the hub, and for degenerate radii
- **THEN** each path has exactly nine elements, its bounding box is centred on x = 0 within one device pixel, the housing is inside it, and no segment runs backwards

### Requirement: Sizes per state
On a screen with N 185, H 32 and M 34, the shape SHALL use the dimensions specified below. Ears SHALL be 5 pt and bottom corners 10 pt compact and 12 pt expanded.

#### Scenario: Shapes on the reference screen
- **GIVEN** N 185, H 32 and M 34, with all dimensions in points
- **WHEN** each shape is measured wall to wall and top to bottom
- **THEN** Aware is 207 by 34, compact capture is 299 by 32, and compact notice is 267 by 32
- **AND** an expanded notice is 320 by 90, with width increasing up to 400 to fit its measured text
- **AND** the dial is 320 wide and 172 deep with the last dictation or 106 deep without it
- **AND** the hub is 320 wide and T + 146 + 28n deep with the last dictation's words or T + 80 + 28n deep without them, where n is the number of shelf rows

#### Scenario: Compact capture width never changes while speaking
- **WHEN** a dictation moves from warming to listening, paused and writing
- **THEN** the shape stays 299 pt wide throughout

### Requirement: Size limits
No shape SHALL be deeper than min(280 pt, a quarter of the screen height), and no shape's ear SHALL come within 8 pt of the end of the narrower auxiliary area beside the notch. The shelf SHALL drop rows to fit the depth limit rather than grow past it.

#### Scenario: Depth cap trims the shelf
- **WHEN** the screen is 956 pt tall
- **THEN** the hub shows at most two shelf rows and stays within the depth cap

### Requirement: Opaque black that continues the bezel
The shape SHALL be filled with opaque `island-hull` black in both appearances, with no stroke or shadow above the menu bar's lower edge, no content inside the housing grown by 2 pt, and no extended dynamic range content. Expanded shapes SHALL carry one static popover shadow below the content top after they settle.

#### Scenario: Light appearance
- **WHEN** the system appearance is light and the notch shows the dial
- **THEN** the shape is black with dark-appearance content, and no shadow is drawn beside the housing

### Requirement: One panel and one transform
Halo SHALL draw the island in one borderless, non-activating panel per allowed screen that never becomes key or main, at window level 27, on all Spaces, beside full-screen apps, outside the window cycle, with its frame set only when the metrics change. The hull, the content mask, the hit test, the Debug overlay and the snapshots SHALL use the same path function and the same single transform from shape coordinates to the panel.

#### Scenario: The live path is centred
- **WHEN** a hosted test builds the production panel at this Mac's metrics through the app's layout call and renders it offscreen
- **THEN** in the row at y = H/2 the black run spans the expected walls within one device pixel and is symmetric about the panel centre, for compact capture, compact notice, Aware, an expanded notice, the dial, the short dial, the hub, and frames sampled at 50, 120 and 250 ms of each spring

#### Scenario: Content never leaves the black
- **WHEN** the same render is inspected at y = T + 10
- **THEN** no content pixel lies outside the black run, and the test fails if the renderer ignores the mask

#### Scenario: Never takes focus
- **WHEN** the user clicks Start in the dial while TextEdit is frontmost
- **THEN** TextEdit stays the frontmost app and keeps its caret

### Requirement: Screen sharing is not claimed hidden
The panel SHALL set `sharingType` to none as a best effort only, and Halo SHALL NOT state anywhere that the notch is hidden from screen sharing, because screen capture can include such windows; Hide While Presenting SHALL be named as the protection.

#### Scenario: Screen-sharing copy
- **WHEN** DESIGN.md, README.md and the Hide While Presenting footer describe screen sharing
- **THEN** they say that screen sharing can capture the notch and that Hide While Presenting hides it

### Requirement: What you see is what you hit
At rest only a housing-sized sensor SHALL take pointer events. While a shape is visible, the panel SHALL take a click only where the pointer is inside the shape and outside a covered band, and SHALL re-evaluate this both on pointer events and, without an event, whenever the shape changes under a still pointer, when the click gate opens and when the menu bar gaps change. A click outside an expanded shape SHALL close it and still reach its target.

#### Scenario: Shape grows under a still pointer
- **WHEN** a P1 notice unfolds under a pointer that does not move
- **THEN** a click on the notice's action at that spot reaches Halo

#### Scenario: Shape leaves a still pointer
- **WHEN** the dial retracts away from a pointer that does not move
- **THEN** a click at that spot reaches the window underneath

#### Scenario: Click outside the dial
- **WHEN** the dial is open over Safari and the user clicks a tab 20 pt outside its bottom-right corner
- **THEN** the tab activates and the dial closes

### Requirement: Covered bands are click-through
In compact states and Aware, the part of a wing that lies over the menu bar beyond the measured free gap on that side SHALL let clicks through to the status item or menu underneath and SHALL NOT count for hover. A side whose gap is unknown SHALL count as having no free gap. Halo SHALL still draw black there.

#### Scenario: Both sides unknown
- **WHEN** neither gap read is valid and compact capture wings are showing
- **THEN** only the housing opens the capturing dial, and a click on a wing beyond the housing reaches the status item or menu bar underneath

#### Scenario: A known free gap
- **WHEN** the right gap is validly read as 49 pt and compact capture wings are showing
- **THEN** a click within 49 pt right of the housing opens the capturing dial and a click farther right reaches the status item underneath

### Requirement: Menu bar gaps are read off the hotkey path
Halo SHALL read the free menu bar gaps off the main thread only on app activation, screen parameter, wake and Space changes, a change to its own status item window's frame, and every 5 s while a compact wing or Aware shows, and SHALL cache the result. The hotkey path and the notice path SHALL use only the cached value.

#### Scenario: Hotkey makes no gap read
- **WHEN** a dictation starts from rest
- **THEN** no window-list or accessibility read happens between the hotkey and the first wing frame

### Requirement: Gap reads are validated
A gap read SHALL be valid only when at least one layer-25 window lies in the menu bar strip right of the housing, no layer-25 window spans the housing, and two reads 100 ms apart agree; otherwise that side SHALL be unknown and count as a zero gap. The left gap SHALL be unknown.

#### Scenario: An empty or disagreeing read
- **WHEN** a read returns no layer-25 windows, or a window spanning the housing, or two reads 100 ms apart disagree
- **THEN** that side is unknown and counts as a zero gap

### Requirement: Halo's status item hidden behind the housing
Halo SHALL treat its status item as hidden when the item's window frame intersects the housing grown by 1 pt or lies outside the menu bar strip, without reading `occlusionState`. While hidden, More and a Control-click on the notch SHALL carry the full status menu including Settings… and Quit Halo, and Settings › General and Diagnostics SHALL show "Halo's menu bar icon is hidden behind the camera" with a link to System Settings › Menu Bar.

#### Scenario: Crowded menu bar
- **WHEN** the status item's frame is at x 905 to 943 and the housing spans 771 to 956
- **THEN** More lists Settings… and Quit Halo, and Settings › General shows the hidden-icon line

### Requirement: Fallbacks while the status item is hidden
While Halo's status item is hidden, notices whose home was the status item's notice line or Halo Needs Attention SHALL use Dictations (dictation outcomes) or the main window (everything else) as their home. Only while the status item is hidden and Halo is hidden or Hide While Presenting is on, a capturing dictation SHALL show the floating bar's push-to-talk state with no label, words or names; with the status item visible, its capture dot carries the state and the bar stays hidden.

#### Scenario: Presenting with a hidden status item
- **WHEN** the status item is hidden, Hide While Presenting is on, and the user holds Fn
- **THEN** the floating bar shows only the live mark until the key is released, and nothing is drawn at the notch

### Requirement: Environments and fallback
Halo SHALL use the floating bar on an external display that holds the pointer unless "Show Halo in" is Notch, in clamshell mode, when mirroring hides the auxiliary areas, and on Macs without a notch. It SHALL choose the surface when a dictation or notice starts and keep it until the next state boundary, so a notice stays on the surface it was posted on until it closes. On the lock screen nothing SHALL be drawn.

#### Scenario: External display holds the pointer
- **WHEN** the pointer is on an external display and "Show Halo in" is Automatic
- **THEN** the dictation shows the floating bar on that display

### Requirement: Black bands open on click
Over a full-screen app, with an auto-hiding menu bar, or when full-screen state is unknown, the island SHALL open only on a click or the shortcut, and Aware SHALL draw a static 1 pt `border-dark` lower edge so it is visible on black.

#### Scenario: Full-screen video
- **WHEN** a full-screen app is frontmost on the notched screen and the pointer reaches the notch
- **THEN** Aware shows with its lower edge, and the dial opens only on a click

### Requirement: Hide While Presenting draws nothing
While Hide While Presenting is on, Halo SHALL draw nothing at the notch or in the floating bar, P0 notices included (except, when Halo's status item is hidden behind the housing, the floating bar's push-to-talk state while capturing), SHALL turn the sensor off, and SHALL NOT draw a farewell frame when the mode turns on. Dictation SHALL keep working, the status item SHALL keep its capture dot and attention state, and notice text SHALL stay in the status item's notice line.

#### Scenario: Status item visible while presenting
- **WHEN** Hide While Presenting is on, the status item is visible, and the user holds Fn
- **THEN** nothing is drawn at the notch or in the floating bar, and the status item shows the capture dot

#### Scenario: P0 while presenting
- **WHEN** Hide While Presenting is on and the user presses the dictation key with the microphone not granted
- **THEN** nothing is drawn on screen, the status item shows the attention state, and its notice line holds "Halo can't hear you yet."

### Requirement: Debug overlay for the hardware fit
Debug builds launched with `-HaloNotchOverlay YES` SHALL draw a 1 pt magenta stroke on the predicted housing rectangle and a 1 pt cyan stroke 1 pt outside the current silhouette, SHALL set the panel's `sharingType` to read-only so screenshots include it, and SHALL offer a fixture feed that holds each state. Release builds SHALL NOT contain the overlay.

#### Scenario: Overlay in a Release build
- **WHEN** the Release app is launched with `-HaloNotchOverlay YES`
- **THEN** no overlay is drawn and the panel's sharing type stays none
