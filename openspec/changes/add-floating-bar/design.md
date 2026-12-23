# Design: add-floating-bar

## Decisions

### D1. The panel does not take focus

`NSPanel` with `.nonactivatingPanel`, `becomesKeyOnlyIfNeeded`, `hidesOnDeactivate = false`, level `.statusBar`, `sharingType = .none`, and `[.canJoinAllSpaces, .fullScreenAuxiliary]`. Buttons use a hosting view that accepts the first mouse. The bar does not call `NSApp.activate()` and does not post an accessibility announcement. `DictationController.announce` remains the only speaker (add-dictation D11). Dismiss fades the panel and orders it out only when that dismiss is still the latest presentation. A session that starts while the fade is on screen calls present again, so the fade's completion does not remove the new bar.

### D2. HaloUI does not import HaloPlatform

`FloatingBarInput` mirrors the dictation cases the bar cares about. `FloatingBarStateMap` in the app is the only switch on `DictationState`. `nothingHeard` becomes idle, matching the status item, which shows no notice for it. The value model is what tests and snapshot fixtures build.

### D3. Listening fills from the bottom

Owner revision, 2026-12-04, replacing the two-band `strokeEnd` meter in the earlier DESIGN.md paragraph. The path is the thick MASTER ribbon from `Design/Brand/source/brand.py`, sampled into `HourglassSamples`. A mask rises from y = 0. Height is `fillFraction` of the 18 pt canvas: -60 dBFS and below is empty, 0 dBFS is full, and a loud level (above the waist at 0.5) enters the upper lobe. The ghost is the same ribbon at 25 percent. Capture already smooths with `HaloTokens.Motion.liveAttack` (15 ms) and `liveRelease` (120 ms); the bar does not smooth again. The view's `displayLink` updates the mask with implicit actions disabled, and does not fire while the view is hidden or off a display. The ghost and the filled ribbon use the matte vertical two-stop, mark-light at the top and mark-shadow at the bottom, the same stops as the listening glyph.

### D4. Writing is one streak, after 150 ms

Until 150 ms of `.finalizing`, the bar keeps the listening look and the frozen fill, so a fast result does not flash. The kind stays listening for that wait, and the view treats `finalizingSince` as a hold: it stops the display link and keeps the fill already drawn, or `model.fill` when it has not sampled. It does not read the level. Capture's stop writes -100, and a link that kept sampling would empty the ribbon. The controller records the live level into the model on the first finalizing sample when that level is still above the stopped floor. After the wait, the ribbon is ink-3 and three dashed strokes of the centerline (widths 2.4, 1.4 and 0.7 pt) share one linear `lineDashPhase` animation of `centerlineLength` over 1.4 s. The head is wider than the ribbon, so the ribbon mask shows a full segment; the tail is narrower. No shadow and no filter. Opacity and line width on those strokes are model updates with implicit actions disabled, so the streak is at full weight at 150 ms. Reduce Motion sets `showStreak` false. The streak is removed when the kind leaves writing or the view leaves the window.

### D5. Ready is one half turn

`.inserted` sets the fill to 0.5 (the lower lobe) and turns the ribbon layers by pi radians in 240 ms, ease-in-out `(0.4, 0, 0.2, 1)`, once. The fill mask is not under that transform, so it stays upright and the gold remains in the lower lobe for the rest of the inserted state. The model transform is assigned with implicit actions disabled and animated on `transform` only; `transform.rotation.z` is not animated beside it, or the default 0.25 s transform action runs as well. This is the owner's duration for the bar. The onboarding plate keeps `HaloTokens.Motion.turn` (280 ms) and is not redrawn here. The bar hides when state returns to idle, over `HaloTokens.Motion.land` (180 ms).

### D6. Paused freezes, then settles

Entering paused does not change `fill`. The gold fill and the ghost animate their color to ink-3 over 180 ms. A pause badge, ink-2 on surface, slides onto the well corner. It is not gold. The timer stays at the frozen elapsed. Resume continues that elapsed.

### D7. Reduce Motion is the glyph stills

`Resources/Glyphs` is a byte copy of the listening, processing and paused glyphs, including the on-light set. Processing stands for writing and for ready. Opacity changes use `HaloTokens.Motion.reduceMotionFade` (120 ms), including a crossfade when listening, writing, ready or paused changes. Panel show and hide are not the only place that duration runs. The live layers are not in the tree, so the streak and the turn do not run. The accessibility label remains.

### D8. Placement

Bottom center of the screen that contains the pointer, 12 pt above `visibleFrame.minY`, also kept below `safeAreaInsets.top`. If an avoid rect would cover that frame, the bar moves above it, or to the top of the usable rect. This change passes no avoid rect: `FocusedElement` has no frame, and reading one would be a new accessibility call. The pure function is tested. The panel is exactly the bar, so a click beside it reaches the app beneath. The shadow (0 6 20 at 18 percent, and 0 1 2 at 12 percent) is drawn by a child panel 28 pt larger on every side, which never takes the mouse: macOS sends clicks on the clear parts of a panel that takes any to that panel (2026-12-22). Show is a 2 pt rise plus a 140 ms fade, unless Reduce Motion, which is opacity only.

### D9. What this change does not build

Hide's three durations, drag, sounds, screen-share detection, the full-screen spike, the plate draw-on and the notch stay out. Synthesis row 8 names them as out of this change. The notch remains `add-notch-island`.

## Risks

- A non-key panel can miss the first click. The hosting view accepts the first mouse. If Pause still needs a second click on device, that is a follow-up, not a second focus model.
- The streak is a render-server animation, not a display link. The listening link is the only per-frame callback, and the view API does not call it while the bar is hidden. A CPU measurement in Instruments is still an owner check; it was not run in this session.
- `sharingType = .none` only asks capture apps to omit the panel. Copy does not say the bar never appears in a share.

## Dependency pins

No new dependency.
