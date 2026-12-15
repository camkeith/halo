# Spec Delta: notch-island

## ADDED Requirements

### Requirement: The notch senses an approaching pointer
On the notched built-in display where the island is allowed, Halo SHALL sense the pointer within the approach band, every point closer than 72 pt to the camera housing, through one approach window that covers the band's bounding box (the housing grown by 72 pt to the left, right and below, clipped to the screen) and carries one tracking area for motion, entry and exit. Its frame SHALL change only when the notch metrics change. No other display SHALL get an approach window.

#### Scenario: Window size on this Mac
- **GIVEN** a notch 185 pt wide and 32 pt tall centred at x 863.5 on a screen whose top edge is at y 1117
- **WHEN** the approach window is placed
- **THEN** its frame is x 699, y 1013, 329 pt wide and 104 pt tall

#### Scenario: Pointer on an external display
- **WHEN** the pointer moves on an external display
- **THEN** no approach window exists there and Halo receives no event for that motion

### Requirement: The approach window stays out of the way
The approach window SHALL be a borderless, nonactivating panel at level 27 that never becomes key or main, joins all Spaces beside full-screen apps and outside the window cycle, uses a non-zero alpha fill no higher than 0.01, sets `sharingType` to none, registers no dragged types and is not an accessibility element.

#### Scenario: Window properties
- **WHEN** a hosted test inspects the approach window after each gate change
- **THEN** it ignores mouse events, cannot become key or main, has an alpha above 0 and at most 0.01, and registers no dragged types

### Requirement: The housing sensor stays in front
While the housing sensor is ordered in, it SHALL be the frontmost of Halo's level-27 windows, in front of the hull panel, and the approach window SHALL be ordered behind both. Halo SHALL raise the sensor again when the hull panel goes from hidden to visible while the sensor is active, and when the sensor is ordered in. Halo SHALL NOT reorder these windows on a commit while the hull panel is already visible.

#### Scenario: Window order with the swell drawn
- **WHEN** the swell is drawn and a hosted test reads the window server's front-to-back order of Halo's windows, panels included
- **THEN** the sensor, the hull panel and the approach window are all present, the sensor is in front of the hull panel, and the hull panel is in front of the approach window

#### Scenario: Drifting through the band
- **WHEN** the pointer drifts through the band and the swell is retargeted 50 times with the hull panel visible
- **THEN** Halo makes no window reorder call

### Requirement: Hover underneath the approach band keeps working
Neither the approach window nor the hull panel while only the swell is drawn SHALL change what other apps show for a pointer under them outside the drawn shape: hover highlights, cursor shapes, tooltips and accessibility hit testing SHALL behave as without Halo. If the approach window cannot meet this on a macOS version, Halo SHALL NOT ship it there. If the hull panel cannot, Halo SHALL limit its frame to the membrane's extent while only the swell is drawn.

#### Scenario: Browser tab under the band
- **WHEN** a maximized browser's tab strip lies under the band below the housing and the pointer rests on a tab there, outside the drawn swell, once with no swell drawn and once with the hull panel ordered in for a small swell
- **THEN** in both cases the tab shows its hover highlight and close button, a text field there shows the I-beam, and an accessibility hit test at that point returns the browser's element

#### Scenario: Status item tooltip beside the notch
- **WHEN** the pointer rests on a status item within 72 pt of the housing, outside the drawn shape
- **THEN** the status item's tooltip appears as it does with Halo not running

### Requirement: The lower edge swells toward the pointer
While the pointer is in the approach band, the notch's lower edge SHALL swell toward it by a closeness c that is 0 at the band's outer edge, 1 at the housing, and follows a smoothstep of the remaining distance. The swell SHALL be a Gaussian bump of at most 7 pt with a 26 pt sigma, centred on the pointer's x clamped away from the bottom corners, tapering to flat at the corners, at 35 percent while the pointer is level with the housing and full once it is 1.2 housing heights down.

#### Scenario: Straight below the notch
- **WHEN** the pointer is 36 pt directly below the housing's centre on this Mac
- **THEN** the lower edge bulges 3.5 pt under the pointer, the right side leans out 2 pt and the left side 0.5 pt

#### Scenario: Beside the notch in the menu bar
- **WHEN** the pointer is in the menu bar 36 pt right of the housing, 15 pt below the screen's top edge
- **THEN** the bulge is about 1.3 pt, centred 67.9 pt right of the notch axis, and the right side leans more than the left

#### Scenario: Outside the band
- **WHEN** the pointer is 72 pt or more from the housing
- **THEN** nothing is drawn at the notch

### Requirement: The sides lean toward the pointer
With the same closeness, the side nearer the pointer SHALL lean out up to 4 pt and the far side up to 1 pt, and the ears and corners SHALL grow in with it, so the shape at closeness 0 is the housing alone. Nothing SHALL change above the housing's top edge.

#### Scenario: Approach from the left
- **WHEN** the pointer is 20 pt left of the housing and 10 pt below its lower edge
- **THEN** the left side leans out more than the right side, and the ears grow in on both sides

#### Scenario: First frame of an approach
- **WHEN** the pointer enters the band at its outer edge
- **THEN** the first drawn frame adds no ears and no visible black beyond the housing

### Requirement: The membrane moves on one critically damped spring
Every change of the swell, its centre, the lean, the ears and the corners SHALL move together on the `membrane` spring (0.24 s, no bounce), retargeted from the current position and velocity, without overshoot, wobble or flex. The bulge SHALL glide along with the pointer rather than jump. Keyframes SHALL be sampled at most once per display frame.

#### Scenario: Pointer stops near the notch
- **WHEN** the pointer moves into the band and stops
- **THEN** the swell reaches its target within half a device pixel in about 0.2 s and never passes it

#### Scenario: Pointer jumps across the axis
- **WHEN** the pointer moves from 40 pt left of the axis to 40 pt right of it within the band
- **THEN** the bulge's centre and the lean move across continuously, with no frame where the swell jumps

### Requirement: Passing and parked pointers do not swell the notch
A sample that the sweep filter classes as a pass (within the last 50 ms, horizontal speed over twice the vertical and over 150 pt/s) SHALL force closeness to 0. Only a motion sample that arrives after the latest shape or state change the pointer did not cause SHALL draw a swell; a pointer resting in the band when the island returns to rest SHALL draw nothing until it moves.

#### Scenario: Sweep along the menu bar
- **WHEN** the pointer crosses the band horizontally at 400 pt/s
- **THEN** nothing swells and Halo makes no pop-up check

#### Scenario: Parked through a dictation
- **WHEN** the pointer rests in the band without moving while a dictation runs and the island returns to rest
- **THEN** no swell appears until the pointer moves

### Requirement: The membrane hands off to Aware unchanged
The housing SHALL remain the sensor's: Aware, the dwell, the rest commit, a click and the dial SHALL be armed and decided exactly as without the membrane, and motion in the swell SHALL NOT arm them. When Aware commits, the shape SHALL move from the swell's current shape and velocity to Aware on Aware's `detent` spring.

#### Scenario: Reaching into the housing
- **WHEN** the pointer approaches from below, enters the housing and slows
- **THEN** the sensor receives its entry and motion events, and the swell flattens into Aware's lean without a jump, at the same moment Aware would appear without the membrane

### Requirement: The hover gate sees only what it sees without the membrane
While only the swell is drawn, motion seen by the hit tester's monitors SHALL update the hit test and the membrane only and SHALL NOT reach the hover gate; the hover gate SHALL receive the housing sensor's samples only, as without the membrane.

#### Scenario: Same samples with and without the swell
- **WHEN** the same pointer path into the housing is fed once with the swell drawn and once with the membrane off
- **THEN** the hover gate receives the same samples, and Aware and the dial commit at the same times

### Requirement: Leaving Aware or the dial by pointer returns to the swell
When Aware or the dial closes because of the pointer while the pointer is in the band, the shape SHALL return to the swell for the current pointer instead of to rest, and that exit SHALL keep the membrane armed. An exit with any other cause SHALL disarm it until the pointer moves.

#### Scenario: Leaving Aware downward
- **WHEN** Aware retracts because the pointer left the housing downward and stays 20 pt below it
- **THEN** the shape settles on the swell for that pointer, not on the bare housing, and the swell is still drawn and the hull panel still ordered in after the rest settle delay has passed

#### Scenario: Moving just after a dial closed by key
- **WHEN** the dial closes by Esc with the pointer in the band, and the pointer moves before the retract has settled
- **THEN** the swell grows, and the hull panel is not ordered out under it

### Requirement: Clicks pass through the approach band
The approach window SHALL never take a click. Every click in the band outside the shape Halo is drawing SHALL reach the menu bar, status item or window underneath.

#### Scenario: Menu title beside the notch
- **WHEN** the pointer is in the band beside the housing, the notch is leaning toward it, and the user clicks a menu title there
- **THEN** the menu opens and Halo receives no click

#### Scenario: Click just outside the swell
- **WHEN** the user clicks 2 pt below the drawn bulge, inside the band
- **THEN** the click reaches the window underneath

### Requirement: Only the drawn swell takes a click
While the swell is drawn, the hull panel SHALL accept a click only inside the drawn shape, outside the housing (which stays the sensor's) and outside the menu bar on both sides of the housing (from the housing's sides out to the panel's edges, down to the menu bar's height, whatever gap was last measured and whatever the lean and ears), by the existing point-in-path test against the presented shape. A click on the swell SHALL open the dial as a click on the housing does.

#### Scenario: Click on the swell
- **WHEN** the user clicks the black bulge below the housing
- **THEN** the dial opens as it does for a click on the housing

#### Scenario: Lean over the menu bar
- **WHEN** the user clicks the black lean beside the housing in the menu bar, whatever menu bar gap Halo last measured
- **THEN** the click reaches the status item or menu underneath

#### Scenario: Ear tip at the top edge
- **WHEN** the notch leans fully toward the pointer on either side and the user clicks 0.5 pt below the screen's top edge on the near ear's tip
- **THEN** the click reaches the status item or menu underneath and the dial does not open

#### Scenario: Stale gap beside the notch
- **WHEN** Halo's cached right gap is 40 pt but a status item has since moved against the housing, and the user clicks it through the lean
- **THEN** the status item's menu opens and the dial does not

### Requirement: Band entry is decided by distance
Halo SHALL decide that the pointer has entered or left the approach band from its distance to the housing, never from window entry or exit events. Crossing onto the swell or into the housing and back, a window ordered in under the pointer, and a return from Aware or the dial caused by the pointer SHALL NOT count as a new entry. A point off the built-in display, including one above its top edge on a display arranged above it, SHALL be outside the band with closeness 0.

#### Scenario: Crossing onto the swell and back
- **WHEN** the pointer rises onto the drawn swell and drops back below it without leaving the band
- **THEN** Halo makes no second pop-up check and the swell does not retract

#### Scenario: Pointer moves onto a display above the Mac
- **GIVEN** an external display arranged above the built-in display and a swell drawn
- **WHEN** the pointer moves up past the screen's top edge beside the notch onto that display
- **THEN** the pointer has left the band: the swell relaxes, the hull panel orders out once it settles, no monitor or menu-tracking observer stays installed, and further moves there draw and read nothing

### Requirement: The membrane respects open menus and held buttons
On entering the band, Halo SHALL check once, off the main thread, whether a pop-up menu is on screen, at the first sample that would draw a swell and is judged not a pass, and SHALL draw no swell until that answer arrives. A pop-up menu on screen, a mouse button held, or another app beginning menu tracking SHALL relax the swell and keep it flat until the pointer leaves the band and enters it again with no menu open. Halo SHALL NOT read the window list on every pointer sample.

#### Scenario: The entry's first sample alone
- **WHEN** the pointer's first sample in the band arrives, with no earlier sample of that entry
- **THEN** Halo makes no pop-up check until a later sample of the same entry, at least 5 ms after the first, is judged not a pass

#### Scenario: A pass that pauses in the band
- **WHEN** a fast pass along the menu bar stops in the band and then goes on fast
- **THEN** the first sample after the pause starts no pop-up check, and the pass draws nothing and installs no menu-tracking observer

#### Scenario: A button pressed while the check runs
- **WHEN** the user presses a mouse button after the pop-up check has started and before it answers
- **THEN** no swell is drawn, and it stays flat until the pointer leaves the band and enters it again

#### Scenario: Menu open while approaching
- **WHEN** a menu bar menu is open and the pointer moves into the band
- **THEN** nothing swells

#### Scenario: Menu opened through the band
- **WHEN** the notch is leaning toward the pointer, another app is frontmost, and the user clicks a menu title or status item beside the notch
- **THEN** the swell relaxes and stays flat while the menu is open

#### Scenario: Menu opened while Aware or the dial shows
- **WHEN** a swell was drawn, the pointer reached the housing and opened Aware or the dial, the user opens a menu beside the notch, and Aware or the dial then closes because of the pointer with the pointer still in the band
- **THEN** no swell is drawn toward the open menu, and it stays flat until the pointer leaves the band and enters it again

#### Scenario: A button held through the exit from Aware or the dial
- **WHEN** Aware or the dial closes because of the pointer, with the pointer in the band and a mouse button held (including the click beside the notch that closes the dial)
- **THEN** no swell is drawn, and it stays flat until the pointer leaves the band and enters it again

### Requirement: Menu tracking is observed only in the band
Halo SHALL observe other apps' menu tracking only while the pointer is in the approach band (from the first sample judged not a pass, or a return by the pointer from the open notch) or while Aware or the dial that the pointer opened from the band is shown, SHALL receive those notifications while Halo is inactive, and SHALL stop when the pointer leaves the band and the swell settles, or when the membrane's gate closes.

#### Scenario: Observer outside the band
- **WHEN** the island is at rest and the pointer is outside the band
- **THEN** Halo has no menu-tracking observer installed

#### Scenario: Observer after Aware or the dial closes
- **WHEN** Aware or the dial that the pointer opened closes with the pointer outside the band, or is replaced or closed by something other than the pointer (the shortcut, the hotkey, a notice)
- **THEN** Halo has no menu-tracking observer installed

### Requirement: Where the membrane does not show
The membrane SHALL NOT show, and the approach window SHALL be ordered out, when the notch opens only on click (a full-screen app, full-screen state unknown after its check has answered, an auto-hiding menu bar, or "Open the notch: On click"), with Reduce Motion on, while Hide While Presenting is on, while Halo is hidden, on the lock screen, or when the island is not the surface.

#### Scenario: Open the notch on click
- **WHEN** "Open the notch" is On click and the pointer approaches the notch
- **THEN** nothing swells, and a click on the housing still opens the dial

#### Scenario: Reduce Motion
- **WHEN** Reduce Motion is on and the pointer approaches the notch
- **THEN** nothing swells and no approach window exists, and Aware still cross-fades when the pointer reaches the housing

### Requirement: The membrane yields to every other notch shape
The membrane SHALL NOT show, and the approach window SHALL be ordered out, while any other notch shape is drawn: capture wings from warming through Ready, Aware, the dial, the hub, a notch notice, or the Ask ring.

#### Scenario: Dictating
- **WHEN** a dictation is capturing and the pointer moves into the band
- **THEN** the capture wings keep their own hover behaviour and nothing swells

### Requirement: A pending full-screen check holds the membrane
While Halo is still checking the full-screen state of an app that became active on the same desktop, the membrane's gate SHALL keep its previous state, and Halo SHALL NOT order its windows out or in for that check.

#### Scenario: Switching apps on the same desktop
- **WHEN** the swell is drawn under a still pointer over a maximized window and the user switches to another app on the same desktop, which is not full screen
- **THEN** the swell stays as it was while Halo checks the new app's full-screen state, and Halo does not order its windows out and in

### Requirement: Closing the gate removes a drawn swell
When the membrane's gate closes while a swell is drawn and no other shape is committed, Halo SHALL remove the hit tester's monitors, set the hull panel to ignore mouse events, stop observing menu tracking, order the approach window out, remove the swell and order the hull panel out.

#### Scenario: Reduce Motion turns on with the swell drawn
- **WHEN** the swell is drawn and Reduce Motion turns on
- **THEN** the swell disappears at once without animation, and no event monitor or approach window remains

### Requirement: How a closing gate removes the swell
The swell SHALL retract on the `membrane` spring when the gate closes because "Open the notch" turned to On click, the menu bar started to auto-hide, or a full-screen check after an app switch on the same desktop could not answer. It SHALL disappear at once for every other cause, including a confirmed full-screen app and a change of Space.

#### Scenario: Switching to a full-screen Space with the swell drawn
- **WHEN** the swell is drawn under a still pointer and the user switches to a full-screen app's Space
- **THEN** no swell is drawn there, the hull panel and the approach window are ordered out, and a click at the top of the full-screen app reaches the app

#### Scenario: Open the notch turns to On click with the swell drawn
- **WHEN** the swell is drawn and the user sets "Open the notch" to On click
- **THEN** the swell retracts on the `membrane` spring, the hull panel orders out when it settles, and the hull panel ignores mouse events from the moment the setting changes

### Requirement: The hotkey wins over the membrane
The dictation hotkey SHALL preempt a drawn swell in the same frame, the capture wings growing from the swell's current shape, and the approach window SHALL be ordered out only after the first wing frame is on screen. Once any shape is committed, a membrane target computed before it, and any pointer sample that arrives after it, SHALL NOT change the drawn shape. A toast posted while only the swell is drawn SHALL play no outline cue.

#### Scenario: Hotkey while the notch swells
- **WHEN** the user presses the dictation key while the notch is swelling toward the pointer
- **THEN** the capture wings grow from the current shape within two display frames and the swell does not return while capturing

#### Scenario: Hotkey just after a pointer sample
- **WHEN** a pointer sample in the band arrives less than one display frame before the dictation key is pressed
- **THEN** no frame after the wings' first frame draws the swell

#### Scenario: Toast while the notch swells
- **WHEN** a toast posts while only the swell is drawn
- **THEN** the toast shows and the notch plays no cue on its outline

### Requirement: The membrane costs nothing at rest
At rest, and while the pointer is still or moves anywhere outside the approach window (the band's bounding box) on any display, the island SHALL run no display link, timer, poll, mouse monitor or menu-tracking observer and SHALL cause no wakeups beyond today's rest; the membrane SHALL add only the approach window and its one tracking area.

#### Scenario: Pointer moving elsewhere
- **WHEN** the pointer moves continuously for 60 s outside the approach window
- **THEN** Halo's CPU time and wakeups equal those with the membrane gate closed, within measurement noise

#### Scenario: Pointer in the approach window's corners
- **WHEN** the pointer moves inside the approach window but outside the band (its two bottom corners)
- **THEN** Halo wakes once per pointer event, draws nothing, makes no pop-up read and installs no monitor or menu-tracking observer

#### Scenario: Menus opened elsewhere
- **WHEN** the pointer is outside the band and another app opens and closes menus 30 times a minute for 60 s
- **THEN** Halo observes no menu-tracking notification and its wakeups equal those with the membrane gate closed, within measurement noise

### Requirement: The membrane's cost inside the band is bounded
Inside the approach band Halo SHALL wake once per pointer event plus hull frames until the swell settles, SHALL install the hit tester's monitors only while the swell is drawn, and SHALL return to the rest cost within 0.5 s of the pointer leaving the band. Halo SHALL emit one `membraneStep` signpost in the `latency` category per retarget.

#### Scenario: After leaving the band
- **WHEN** the pointer leaves the band and 0.5 s pass
- **THEN** no event monitor, menu-tracking observer, display link or timer of the island is installed and the hull panel is ordered out

### Requirement: Membrane accessibility and contrast
The membrane SHALL post no announcement and change no accessibility value. While only the swell is drawn, the hull panel's content SHALL NOT be an accessibility element and SHALL have no accessibility children or tooltips. Under Increase Contrast the swell SHALL carry Aware's 1 pt `border-hc-dark` lower edge along its drawn lower edge, its opacity following the drawn swell's depth and full whenever the bulge is 1 pt deep or more.

#### Scenario: VoiceOver user approaches the notch
- **WHEN** VoiceOver is running and the pointer moves into the band so that the swell is drawn
- **THEN** no announcement is posted, and the hull panel's content is not an accessibility element and has no accessibility children

#### Scenario: Increase Contrast edge during a pass
- **WHEN** Increase Contrast is on, a swell is drawn, and a sweep forces the swell to relax
- **THEN** the lower edge fades with the drawn bulge as it relaxes and never leaves a bulge of 1 pt or more without its edge

### Requirement: The Open the notch row describes the membrane
"Open the notch: On hover" SHALL include the membrane and "On click" SHALL turn it off; Halo SHALL NOT add a separate membrane toggle while the membrane's cost outside the approach window is zero. The On-hover footnote SHALL say that the notch leans toward the pointer as it approaches only while Reduce Motion is off.

#### Scenario: Reading the footnote
- **WHEN** the user opens Settings › Dictation › Notch with Open the notch set to On hover, Show Halo Controls on its default ⌃⇧⌘N and Reduce Motion off
- **THEN** the footnote reads "Point at the notch, or press ⌃⇧⌘N, for Paste, Copy and more. As you approach, the notch leans toward the pointer. Full-screen apps and an auto-hiding menu bar always open on click."

#### Scenario: Reading the footnote with Reduce Motion on
- **WHEN** the same settings are shown with Reduce Motion on
- **THEN** the footnote reads "Point at the notch, or press ⌃⇧⌘N, for Paste, Copy and more. Full-screen apps and an auto-hiding menu bar always open on click."
