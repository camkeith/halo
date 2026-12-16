# 13. The notch island: animation research, brand translation and the concept bake-off

Research date: 2026-12-01. Dev machine: Mac16,5 (16 inch MacBook Pro, M4 Max), built-in display at 1728 x 1117 pt, 2x, 120 Hz ProMotion, macOS 26.1 (25B78), Xcode 26.0.1, Swift 6.2. No macOS 27 SDK is installed, so every macOS 27 statement below comes from documents, not tests.

The request (verbatim): "the halo should have a cool notch animation when i am using it or if i want to interact with it if i drag my mouse into it. research some cool animation features online and use the best ones that fit my brand".

Confidence tags: **[H]** verified in a primary source (Apple docs, SDK headers, source code) or measured on this Mac; **[M]** one credible source or a reasoned inference from verified facts; **[L]** unverified, needs a spike or an owner decision.

This report condenses a multi-stage workflow (section 1). The build plan lives in the OpenSpec change `openspec/changes/add-notch-island/` (proposal, design with the full motion spec, the `notch-island` spec, tasks). Working files (concepts, prototype, renders) are in the session scratchpad and are referenced by path only; they may be deleted at any time and nothing depends on them.

---

## 0. TL;DR

| Question | Answer | Confidence |
|---|---|---|
| Is a notch surface worth building? | Yes. Notch recorders are table stakes in the category (VoiceInk ships one, Spokenly has a Notch style, Seam is a notch app with local dictation). The differentiator is not the notch, it is **the gold ribbon meter on a black touchstone that lands dead on its mark**. | H for the competitors, M for the positioning |
| What do the best notch apps do? | One converged recipe: a borderless non-activating `NSPanel` at about menu bar level, a pure black shape with concave "ears" that grows out of the hardware notch, content that follows the shape (blur, scale, opacity), peek on hover, dwell or click to open, a short exit grace. | H (source code read) |
| What do users hate? | Accidental opens at the top edge, open/close loops and shaking, focus stealing, covering menu bar items, fake notches on external displays, panels that vanish after sleep. | H (issue trackers) |
| Which animation ideas fit Halo? | Shape morph out of the hardware, compact leading/trailing wings, peek then commit, velocity-preserving retargets, shape leads and content follows, one haptic tick. With **bounce 0** (every open-source notch app overshoots 1.5 to 4.6 %; Halo's brand forbids it). | H for the facts, M for the fit |
| Which ideas were rejected? | Glow, shimmer, metaball "gooey" merges, Liquid Glass hulls, pulses, rolling digits, cursor-proximity effects, private SkyLight/CGS APIs, fake notches. | H (brand rules) |
| Winning concept | **"Complication"** (horological): deadbeat motion, capture moves the island sideways, reaching for it moves it down, and every dictation ends with **the Strike** (gold settles into the lower chamber at the true rate, the measured latency is struck beside it in ink-2 (gold-ink before the second review), the case closes into the hardware). | Judges: 126.5 / 150 total vs Instrument 125, Liquid Light 103.5 |
| Biggest platform constraints | SwiftUI animations run on the main thread and freeze in stalls; Core Animation does not (measured). Energy is set by whether pixels change, not the API. Anything drawn under the camera housing appears in screen captures. macOS 27 is reported to draw the whole menu bar as one window. | H / H / H / M |
| What still needs hardware | The seam against the physical housing, the level over full-screen apps, hover thresholds on real pointer traces, legibility at real size, AX read-back reliability per app, macOS 27 menu bar geometry. | L until the spikes run |

---

## 1. Method

Stages, all run on 2026-12-01 (inputs and outputs in the session scratchpad `notch/` folder; paths in section 10):

1. **Four researchers**: notch and Dynamic Island apps (source code of the open-source ones cloned read only), macOS implementation (small `swiftc` probes on this Mac), motion craft (springs, content sequencing, hover intent, meters, haptics, sound), and brand translation against `DESIGN.md`, `Design/Brand/` and `Design/System/tokens.json`.
2. **Three concept designers**, each with a deliberately different angle: horological precision ("Complication"), liquid light ("Liquid Light"), and an instrument-first reading ("Instrument").
3. **Three independent judges** scored each concept on brand fit, delight, clarity, low distraction and feasibility/performance (0 to 10 each), picked a winner and listed grafts.
4. **A synthesis** merged the winner with the judges' grafts and logged every conflict and its resolution (28 numbered resolutions, R1 to R29).
5. **An offscreen prototype** (Swift, 21 scenes, 1269 frames per desktop in dark and light, 21 MP4s, 5 slow-motion MP4s, 4 GIFs, per-state contact sheets).
6. **A visual critic** reviewed the frames and found six problems; a fix pass applied thirteen fixes to the spec and the prototype and re-rendered (section 8).

---

## 2. What the best notch apps do

### 2.1 Landscape

| App | License | How it opens | Motion | Window | Notes |
|---|---|---|---|---|---|
| boring.notch | GPL-3.0 | hover then 0.3 s dwell; click; two-finger scroll; drag-in | open `spring(response 0.42, damping 0.8)`, close `0.45 / 1.0`; radii grow from (6, 14) to (19, 24) | NSPanel, `.mainMenu + 3`, never key | about 11.5k stars; uses private CGS/SkyLight for the lock screen [H] |
| Atoll (boring.notch fork) | GPL-3.0 | 0.3 s dwell; click; gestures | open and close critically damped (0.42 and 0.45, damping 1.0); Reduce Motion becomes ease-out 0.15 s | NSPanel, `.mainMenu + 3`, key only for typing tabs | solved top-edge hover loops [H] |
| DynamicNotchKit | **MIT** | programmatic; hover keeps it visible | open `.bouncy(0.4)`, close `.smooth(0.4)`; content blur 10 + `scale(y: 0.6, anchor: .top)` + opacity; wings `scale(x: 0)` from the notch side | NSPanel, `.screenSaver`, `canBecomeKey = true` | cleanest reusable shape code [H] |
| NotchDrop | **MIT** | hover "pops" 4 pt at once; click opens; drag-in | `interactiveSpring(0.5, extraBounce 0.25)`; haptic `.levelChange` throttled to one per 0.5 s | NSWindow `.statusBar + 8`; **calls `NSApp.activate`** (steals focus) | near-transparent drop target (alpha 0.001) [H] |
| VoiceInk notch recorder | GPL (repo reports NOASSERTION) | hotkey (recording state) | expand `0.42 / 0.80`, collapse `0.45 / 1.0`; side controls follow 0.09 s after the shape | NSPanel `.statusBar + 3`, `canBecomeKey = true` | direct competitor; wings +90 pt per side; 15 waveform bars on `TimelineView` [H] |
| DynamicNotch (jackson-storm) | GPL-3.0 | events, hover | springs 0.46 to 0.52 at damping 0.76; attention pulse (+30 w, +10 h); squeeze-and-stretch dismiss | not fully read | its "SpringBoard curves" claim is unverified [L] |
| NotchNook (lo.cafe) | proprietary | hover "lightly pulses outward, with a drop shadow"; click or two-finger swipe; drag files | reviews praise polish; "return from nook to notch is not smooth" (2024) | unknown | Classic $15 / Pro $19 lifetime (read 2026-12-01) [M] |
| Alcove, MediaMate | proprietary | events, swipes | "beautiful animations", "smooth animations all around" (MacStories) | unknown | [M] |
| Notchmeister (Iconfactory) | proprietary, free | cursor proximity | glow and particles that follow the pointer | unknown | proximity is delightful; glow is banned by Halo's brand [M] |

Sources: research-apps sections 1 and 2; code HEADs as of 2026-12-01 (DynamicNotchKit cd0b3e5 2026-02-18, NotchDrop e70b3d7 2026-05-19, boring.notch b7611bb 2026-10-31, Atoll 8e125be 2026-12-01).

### 2.2 The converged recipe [H]

- A borderless panel at roughly menu bar level, with `[.canJoinAllSpaces, .stationary, .fullScreenAuxiliary, .ignoresCycle]`.
- Pure black fill, masked by an animatable shape whose top corners flare **outward** into concave "ears", so the island reads as the hardware growing. DynamicNotchKit pads the black fill by 50 pt because its bouncy open would otherwise expose a gap.
- Geometry from `NSScreen.auxiliaryTopLeftArea`, `auxiliaryTopRightArea` and `safeAreaInsets.top`.
- Shape leads; content follows about 90 ms later (VoiceInk) with blur, scale anchored at the notch, and opacity; content leaves at once on close.
- Asymmetric springs: open slightly underdamped (about 0.42 / 0.8), close critically damped (0.45 / 1.0).

### 2.3 Three hover models [H]

1. **Peek** on enter: grow a few points, add a shadow, one haptic tick (NotchDrop, DynamicNotchKit, NotchNook).
2. **Dwell to open** after 300 ms (boring.notch and Atoll default, user-adjustable 0 to 1 s).
3. **Click or two-finger swipe down** to open (NotchNook, boring.notch). Users ask for click-to-toggle too (boring.notch #1408).

All collapse after a short exit grace (about 100 ms). Atoll's fix for top-edge loops: if AppKit reports an exit while the pointer is within 1.5 pt of the screen top and over the hit area, **retain** it, poll every 80 ms, and close only after two consecutive outside samples; the hit area must include the wings (Atoll #444, #457, #943).

### 2.4 Apple's own guidance [H]

- WWDC23 10194: the Dynamic Island is "a living organism, with a deliberate elasticity that serves as a playful contrast to the fixed nature of the hardware". Content should be "concentric with its shape"; compact views "snug against the sensor region"; expanded views "hug the sensor as tightly as possible".
- HIG Live Activities (change log entry 2026-10-13): animations last at most two seconds; "preserve as much of the existing layout as possible by animating existing elements to their new positions"; compact is one leading and one trailing element; limited-width layouts fit "inside a 28pt-diameter circle"; the island background is black and opaque and cannot be customized; "If you include a logo mark, display it without a container"; adopt a leading view only when both views do not make sense.
- WWDC23 10158: springs take duration and bounce; bounce 0 is the general default, about 0.15 is "brisk", about 0.3 is noticeably bouncy, be cautious above 0.4. Velocity is preserved when a spring is retargeted, and user-facing changes should not wait for the settling duration.

### 2.5 New hardware in 2026 [M]

Apple announced a 14 and 16 inch MacBook Pro with an OLED display and a **hardware Dynamic Island instead of a notch** on 2026-10-28 (on sale 2026-11-06; MacRumors). macOS 27.3 (beta; release expected December 2026 to January 2027) brings native Mac Live Activities to the menu bar, with a `DynamicIsland` builder for Mac apps (Tech Talk 111467). No source describes pointer behavior on the hardware island [L]. A custom overlay there would collide with system UI, so Halo uses the floating bar on those Macs for now. Their cutout very likely still reports a notch-like `safeAreaInsets.top` and auxiliary areas [unverified], so the geometry test cannot tell them apart; the change allows the island only on an allowlist of known notched model identifiers (`sysctl hw.model`) and gives every unknown model the floating bar (review, section 11). Macworld's feature list (accessed 2026-12-01 by a reviewer): https://macworld.com/article/3271736/top-features-new-apple-macbook-pro-with-proled-xdr-display.html

### 2.6 What users love and hate [H for issues, M for reviews]

| Love | Hate (with evidence) |
|---|---|
| A notch that reacts before it opens (NotchNook pulse and shadow) | Accidental opens at the top edge (NotchBox review; boring.notch #1408) |
| Smooth morphs (Alcove, MediaMate) | Open/close loops and shaking (Atoll #457, #444, #943); hover never exits (#487) |
| Drag-and-drop into the notch | Full-screen menu bar reveal stuck after hovering (boring.notch #1359) |
| Ambient live activity in the closed notch | Covers menu bar items (boring.notch #940); big transparent panel eats clicks (DynamicNotchKit #48) |
| | Focus and title bar side effects in full-screen Spaces (Atoll #386) |
| | Panel stops appearing after sleep (VoiceInk #898); wrong display (VoiceInk #1060) |
| | Fake notch on external displays "jarring"; covers full-screen video (MacStories on NotchNook) |

---

## 3. Technique catalogue and licenses

License status from each repository's LICENSE file and the GitHub license API on 2026-12-01. **GPL code is used for techniques and numbers only; no code is copied.** MIT code may be adapted with its notice.

| Technique | Source | License | Halo decision |
|---|---|---|---|
| Animatable notch shape with concave ears | DynamicNotchKit `NotchShape.swift` (boring.notch credits it) | MIT | **Adopt the idea**, re-drawn as one fixed-element-count `CGPath` so Core Animation can interpolate any two islands |
| Geometry from the auxiliary areas | DynamicNotchKit `NSScreen+Extensions.swift` | MIT | **Adopt**; but derive the centre from the two auxiliary rects, not `frame.midX` (0.5 pt off on this Mac, measured) |
| Peek on hover (4 pt swell) | NotchDrop, DynamicNotchKit | MIT | **Adopt** as the crown's first detent; no glow, no zero-offset shadow |
| Dwell 300 ms + 100 ms grace | boring.notch, Atoll | GPL (values are facts) | **Adopt values**, plus a speed gate and a horizontal-sweep filter |
| Top-edge exit retention | Atoll | GPL | **Re-implement from the description** |
| Click toggle, click-outside collapse, global + local monitor pairs | NotchDrop | MIT | **Adopt** |
| Near-transparent hit view (alpha 0.001) | NotchDrop | MIT | **Adopt** at alpha 0.01; spike on macOS 27 |
| Hover-intent gate (open delay + cancel grace) | NotchKit `NotchHoverGate` | MIT | **Re-implement** as a pure, clock-injected type |
| Drag detection via `NSPasteboard(name: .drag).changeCount` | boring.notch `DragDetector.swift` | GPL | **Technique only**; ships only if a drop action is in scope |
| Shape leads, content follows | VoiceInk, DynamicNotchKit | GPL / MIT | **Adopt** (+60 ms and +100 ms groups) |
| Compact wings out of the notch | DynamicNotchKit, VoiceInk, iPhone compact | MIT / GPL / Apple | **Adopt** as "drawers": content rides the wall out from under the housing |
| Velocity-preserving retarget | WWDC23 10158 | Apple | **Adopt** via an analytic spring sampler (3 below) |
| Fitted notch and fillet radii | Agent Screen PR #128 (2026-11-04) | MIT | **Reference** for the ear and corner radii spike |
| Per-scale notch table | Warble PR #97 (2026-10-20) | GPL | **Facts only** |
| Attention pulse, squeeze-and-stretch | jackson-storm DynamicNotch | GPL | **Reject**: decorative overshoot |
| Metaball blur + alpha threshold | robb's gist (no license), community | unlicensed | **Reject**: "Cut, not poured", and an offscreen pass per frame |
| Cursor-proximity glow | Notchmeister | closed | **Reject**: brand bans glow |
| Private SkyLight / CGS spaces | boring.notch, SkyLightWindow (MIT, private API) | private API | **Reject** |
| Shaders (`layerEffect`, Metal) | WWDC24 10151 | Apple | **Reject** in the notch: "pleasant to use well after the novelty has worn off", plus energy |

---

## 4. Motion craft

### 4.1 Springs and overshoot [H, computed]

Apple's model: `stiffness = (2π / duration)²`, `dampingRatio = 1 - bounce`, mass 1 (verified against Apple's `Spring` example and against `CASpringAnimation` on this Mac). Peak overshoot is `exp(-π ζ / sqrt(1 - ζ²))`.

| Spring | ζ | Overshoot | On a 200 pt move |
|---|---|---|---|
| bounce 0 (Halo `morph`) | 1.0 | 0 | 0 pt |
| Halo `settle` (0.24, damping 0.9) | 0.9 | 0.15 % | 0.3 pt (invisible) |
| `.snappy` (bounce 0.15) | 0.85 | 0.63 % | 1.3 pt |
| boring.notch open (0.42, 0.8) | 0.8 | 1.5 % | 3.0 pt |
| `.bouncy` (bounce 0.3; DynamicNotchKit open) | 0.7 | 4.6 % | 9.2 pt |

Settle times computed for the island's springs (analytic, bounce 0 unless noted): `detent` 0.16 s reaches 95 % at 121 ms; `retract` 0.22 s at 166 ms; `settle` 0.24 / 0.1 at 153 ms; `morph` 0.28 s at 211 ms. Building 70 keyframe paths took 0.095 ms on this Mac.

### 4.2 Content sequencing [H for code values, M for Halo values]

Shape leads, content follows 40 to 60 ms later in at most two groups; entrances use opacity, a small rise and a small blur; exits are shorter and opacity only; never `scale(0)` (Emil Kowalski's standards). The prototype showed a 3 pt blur smearing 11 to 14 pt text, so revision 2 used 2 pt on the first group only; the brand review then removed the blur entirely (it carried no reading and was the only offscreen effect), leaving opacity and the bar's own 2 pt rise.

### 4.3 Hover intent [M]

The top edge is an infinite Fitts target crossed constantly on the way to menus. Respond in under 100 ms with a small acknowledgement (the peek), commit after about 300 ms of dwell or when the pointer comes to rest (Rauno Freiberg, "Invisible Details of Interaction Design", July 2023). Add a horizontal-sweep filter (suppress the peek while |vx| > 2|vy| above about 150 pt/s) so menu-to-status-item traversals never trigger it.

### 4.4 Audio meter craft [H for formulas, M for thresholds]

Compute the one-pole coefficient from the real frame `dt` (ProMotion varies the rate: release 0.933 at 120 Hz, 0.707 at 24 Hz); disable implicit layer actions (Core Animation's default 0.25 s would smear the meter); gate the noise floor with 3 dB of hysteresis; keep mic-to-pixel latency under about 45 ms (ITU-R BT.1359). Take levels from an `AVAudioSinkNode` realtime block, not `installTap`, whose buffers are 100 to 400 ms (SDK header).

### 4.5 Haptics and sound [H for API and HIG, M for the recommendation]

One `NSHapticFeedbackManager` tick when a hover commits to opening, at `.drawCompleted`, never while capturing (the HIG warns about haptics and microphones; the actuator click is audible), throttled, behind a setting. Sound off by default.

### 4.6 Anti-patterns [H for sources]

Motion onsets in peripheral vision while typing (Yantis and Jonides 1984); idle "breathing" near 0.2 Hz (Apple Motion HIG); animating actions used hundreds of times a day without restraint (Apple Motion HIG, Kowalski, Rauno); non-interruptible animations; canned "thinking" loops; wings over menu titles and status items; anything over about 300 ms on the hotkey path (Nielsen 1993); implicit layer animations on per-frame meter writes; haptics or earcons during capture; glow, shimmer, sheen and waveform bars (DESIGN.md). WCAG 2.3.3 counts size, shape and position as motion but not opacity, so Reduce Motion turns every transform into a 120 ms fade.

---

## 5. macOS implementation constraints (measured on 26.1 unless noted)

1. **Geometry.** `safeAreaInsets.top` = 32; the notch spans x 771 to 956 (185 x 32 pt), identical to AppKit's private `_notchFrame`. The menu bar strip is 34 pt (`frame.maxY - visibleFrame.maxY`). Notch size changes with display scale (on a 15 inch Air from about 111 to 208 pt wide, 20 to 37.5 pt tall [M]); recompute on `didChangeScreenParametersNotification`. [H]
2. **Panel and level.** A borderless `.nonactivatingPanel` sits exactly over the notch at any level from 25 to 1000 without being moved and without taking focus (frame unchanged, never key, frontmost app unchanged). Level 27 (`.statusBar + 2`) is deterministically above the menu bar (24) and status items (25) and below pop-up menus (101). Apple DTS (forum 826308, May 2026) says only `.screenSaver` (1000) is above full-screen content, but 1000 also covers menus; on a notched display full-screen content stops below a black band (measured 1728 x 1084 on 1728 x 1117), so the island always sits on black. Ship 27; raise to 1000 only while the focused window is full screen, and only if the visual spike fails. [H for stacking, M for full screen]
3. **Animation engine.** A SwiftUI spring added no `CAAnimation` and froze completely during a 500 ms main-thread block; a `CABasicAnimation` kept running in the render server at 0.0 to 0.2 % app CPU. Halo's main thread is busiest at hotkey and paste, exactly when the island moves, so the hull and wing content run on Core Animation and SwiftUI is used only for the dial content. A third-party probe on macOS 27.0.1 agrees (Mihaela's Lab, corrected 2026-11-25). [H on 26.1, M on 27]
4. **Energy.** Any continuous animation keeps WindowServer compositing at display rate: about 15 to 25 % of a core at 120 Hz on an M4 Max, whatever drives it; capping at 60 Hz helped (about 1.1 s vs 0.85 s of WindowServer CPU per 4.9 s run). So nothing idles, the meter link pauses in silence, and Low Power Mode caps the meter at 60 Hz. [M, noisy]
5. **Hover and drag without new permissions.** An `NSTrackingArea` with `.activeAlways` works "regardless of first-responder status, window status, or application status" (Apple doc). Global monitors need Accessibility only for key events; mouse monitors need nothing (Apple doc). Halo already holds Accessibility for insertion. [H for docs, M end to end]
6. **Click-through.** A big transparent canvas over the menu bar must never take events. Halo uses a canvas that ignores the mouse plus two small rectangular panels that take events (the neck sensor, and a body panel that hosts the dial's `NSHostingView` itself), resized at discrete moments; toggling `ignoresMouseEvents` per mouse move is the fallback. `hitTest` returning nil does not help (the window server routes first). A click on one window cannot be forwarded into SwiftUI controls in another, which is why the dial's hosting view must live in the panel that takes the clicks (review). [M]
7. **Captures include the housing.** Pixels under the camera housing are hidden from the eye but present in screenshots and shares, so nothing is drawn there; Apple now calls `NSWindow.SharingType.none` "a legacy constant that macOS no longer uses". [H]
8. **Black, not Lydite.** Lydite `#101412` beside the true-black cutout risks a lit band on mini-LED (zones turn off only at `#000000`). [M, must be checked on device]
9. **Menu bar free space.** On 26.1, status items are separate level-25 windows owned by Control Center; their bounds come back from `CGWindowListCopyWindowInfo` **without** Screen Recording (names do not), at about 0.5 ms per read. The frontmost app's menu frames come from `kAXMenuBarAttribute`. On this Mac today the right free gap beside the notch is only 60 pt. [H on 26.1]
10. **macOS 27.** Third-party reports (badgeify.app 2026-06-11; diple PR #79, 2026-09-30) say macOS 27 draws the whole menu bar in one `MenuBarAgent` window and adds an overflow arrow for status items hidden by the notch. If true, per-item bounds disappear on 27, and the island must treat the right gap as unknown. Apple's release notes do not mention it. [M, two independent third parties] Review additions: SaneBar's `docs/NOTCH_MOVE_LIMITATION.md` describes the same single-window menu bar [M], and Apple Developer Forums thread 836113 (June to August 2026, FB23349447) reports that a status item's `occlusionState` no longer reflects whether it is hidden on 27. So the change detects "unknown" positively (a read counts only if Halo's own item frame is among the layer-25 bounds and nothing spans the housing) and never relies on `occlusionState`.
11. **Full-screen detection.** The SDK has no `AXFullScreen` constant (only `kAXFullScreenButtonAttribute`); the `"AXFullScreen"` string is undocumented but read through public API. Fallback: the focused window's position and size span the screen below the black band. [H for the header, M for the string]
12. **Robustness.** Re-assert panels on wake, screen-parameter changes and Space changes (VoiceInk #898). Never show on the lock screen (only private API can). [M]

---

## 6. Brand translation

### 6.1 The idea: the notch is the touchstone [M, grounded in DESIGN.md]

DESIGN.md names dark mode Lydite, "the touchstone itself": gold was proven by rubbing it on a matte dark stone. A black island is therefore the brand's own metaphor made physical. The hull is the stone; your voice is the gold rubbed on it; processing is the assay, gold settling into the lower lobe at the true rate; the result carries a hallmark. One rule follows directly from DESIGN.md's one-line rule: **the island is black stone; gold appears on it only while Halo is listening or when it shows proof of where words came from.**

### 6.2 Palette resolution: black hull, stone inlay, gold signal

| Layer | Value |
|---|---|
| Hull | `#000000`, opaque, no glass, no tint; dark tokens in both system appearances (Apple's island is black in both) |
| Inlays (button wells, hallmark cartouche) | sunken-dark `#202522` |
| Polish line / keyline | rule-dark `#2c322f` (static); border-hc-dark `#8c928f` under Increase Contrast; never gold |
| Inks | ink `#e6ebe8` (17.41:1 on black), ink-2 `#acb3af` (9.82), ink-3 `#8c928f` (6.62) |
| Gold | matte `#e4c98c` to `#9e763e` (13.03 / 5.11), gold-ink `#cfb077` (10.13); never the light matte on black (`#5f390d` is 2.08:1) |

### 6.3 Never in the island (each breaks a named DESIGN.md rule)

Rainbow or "Siri glow" gradients; waveform bars or rings; gold on anything that is not listening or provenance (including the Dictate button, hover, faults, the keyline); glow, bloom, halo rings or EDR gold; pulsing or breathing; overshoot, jelly or gooey morphs; width that breathes with the voice; the mark on its side, below 14 pt or turned on a hotkey; glossy renditions; glass in the hull; success toasts or checkmarks; shimmering "thinking" text; fake notches; taking focus; Archivo, all caps or text under 11 pt.

### 6.4 DESIGN.md tensions (owner decisions; defaults adopted in the change)

The bar is explicitly "kept below `safeAreaInsets.top`"; the island is a **new presentation of the same state machine**, not a relocation of the bar. Other tensions: black hull vs stone-tinted glass; no well under the mark; undrawn ribbon at 45 % on black (the bar keeps 25 %); dark tokens in both appearances; new motion tokens; the Strike extends DESIGN.md's 180 ms "Inserted" collapse; the meeting island settles to a dot rather than showing "Recording" for hours; a 60 % ribbon while processing vs "Mark static in gold". The change lists all twenty-one (nineteen from the synthesis, two from review: the island meter's drawing order differs from `brand.py` `meter()`, and the dial's icon buttons and polish line sit below DESIGN.md's 3:1 boundary floor) and the task that records them in DESIGN.md.

---

## 7. The concept bake-off

### 7.1 The three concepts

- **Complication (horological).** A watch complication never decorates; its parts move one axis at a time and land dead on their mark (a deadbeat). At rest the island does not exist; capture moves it sideways (wings slide out like drawers, carrying the ribbon and the timer); reaching for it moves it down (crown detents: rest, a 4 pt peek, an open dial). Every dictation ends with the Strike. Strongest engineering: measured font widths, an analytic spring checked against `CASpringAnimation`, velocity-correct keyframe retargets.
- **Liquid Light.** "Poured in motion, cut at rest": a velocity-coupled belly, meniscus ears and flow fronts that exist only while the hull moves; a bead that trails the pointer; a "flask" silhouette that hangs from a notch-width neck and widens only below the menu bar strip. Honest about rejecting glow, EDR and glass, but its core motif inverts the brand mantra "Cut, not poured".
- **Instrument.** "Motion carries a reading, or it does not happen": the right wing first shows the destination (where the text will land), digital-silence "No input" detection, three endings readable from the corner of the eye (seal on verified insertion, freeze then notice on failure, plain retract on cancel), meeting settles to a leading dot, always-on is leading-only. Best information design; geometry estimated, not measured (some wings too narrow for the measured glyphs).

### 7.2 Scores (0 to 10 per criterion; three independent judges)

| Concept | Judge 1 | Judge 2 | Judge 3 | Total / 150 |
|---|---|---|---|---|
| Complication | 43.5 (brand 9.5, delight 8.5, clarity 8.5, low distraction 8, feasibility 9) | 41 (9, 8, 8, 7, 9) | 42 (9, 8, 9, 7, 9) | **126.5** |
| Instrument | 42 (9, 7.5, 9.5, 8.5, 7.5) | 41 (9, 7, 9, 9, 7) | 42 (9, 7, 10, 9, 7) | 125 |
| Liquid Light | 35.5 (6.5, 8.5, 7, 6.5, 7) | 35 (6, 9, 7, 6, 7) | 33 (6, 8, 7, 6, 6) | 103.5 |

All three judges chose Complication as the base. Two tie-breaks were explicit: delight (the user's literal ask is a "cool" animation) and engineering rigor (Instrument's weaknesses, wrong wing widths, a velocity-loss retarget and dependence on AX verification, were deeper in its spec than Complication's parameter-level ones).

### 7.3 Grafts adopted (from the judges, all three or a majority)

- From Instrument: the destination readout for the first 5 s; no-input detection; three distinct endings; the meeting settles to a leading-only dot after 10 s (at a state boundary only); always-on is a leading wing only; pause the meter display link in silence and wake it from the audio thread; "needles do not move when you open the case" as a tested invariant.
- From Liquid Light: the flask silhouette for every reveal wider than the neck, so menu titles and status items beside the notch stay visible and clickable; a hover sensor that never extends below the menu bar strip; AX-based full-screen detection; the dot stays beside the ribbon in meeting plus dictation, so consent never disappears; a static 1 pt polish line that separates the dial from black full-screen video.
- Tuning of the winner: Strike hold 240 ms by default (was 420; judges said 90 to 300), behind a setting; a horizontal-sweep filter on the peek gate; no launch "Turnover" animation in v1 (the Strike is the single signature).

### 7.4 Rejected

Liquid's pointer-following bead, belly, meniscus and flow-front swell (motion that carries no state and contradicts "Cut, not poured"); "Rec" in place of "Recording"; round meter line caps (they would change the brand stills); Instrument's `presentation().path` retarget (loses multi-axis velocity) and its unmeasured 44 / 56 pt wings.

---

## 8. The final design in brief, and how the prototype checked it

### 8.1 Key numbers (this Mac: notch 185 x 32, menu bar strip 34)

| Island | Size |
|---|---|
| Rest | nothing drawn |
| Peek | 4 pt sideways, 2 pt down (never past the menu bar strip): 195 x 34 |
| Dictation (listening, warming, paused, processing, Strike, fault) | 56 pt wings each side: 299 x 32 |
| Meeting / meeting plus dictation | 72 pt wings: 331 x 32 |
| Always-on | one 40 pt wing, only where it fits the free gap |
| Meeting settled | one 24 pt dot wing, only where it fits |
| Dial open at rest | flask 299 x 192 (152 with a last dictation, 124 without, below a 40 pt neck strip) |
| Notice | 320 x 56 body at rest; a straight 299 drop under dictation wings when the copy fits |

Measured glyph widths (bundled Martian Mono, wdth 87.5): `00:00` 39.0 pt and `0:00:00` 54.6 pt at 12 Medium, so the wings are 56 and 72 pt with symmetric margins.

Motion tokens (bounce 0 everywhere except the dial seat on the existing `settle`): `morph` 0.28 (wings out), `settle` 0.24 / 0.1 (body drops), `detent` 0.16 (peek), `retract` 0.22 (exits), `wingsLead` 0.24, `land` 180 ms ease-out (into the housing after the Strike), `stamp` 90 ms, `quick` 140 ms, `wind` 120 ms, `hold` 240 ms, `lead` 60 ms, `contentOut` 100 ms.

The Strike, from key release: 0 ms the ribbon winds to full gold; at 150 ms (if the text has not landed) the ribbon dims (60 % at mark-light, 72 % at mark-shadow) and the lower chamber fills with a crisp level at the true estimated rate; at T (insertion verified by an AX read-back of the character count and caret neighbourhood within 150 ms, or unverified, or the budget expires; only an unchanged target is a failure) the chamber tops off in gold and the measured latency (`0.38 s`) stamps in ink-2 in the right wing (it was gold-ink until the second review); 240 ms hold; then the wings land into the housing in 180 ms. Failure freezes the fill and drops a notice; cancel retracts with no fill.

### 8.2 The visual critic's six problems and the fixes [H for the renders]

| Problem | Fix (revision 2) |
|---|---|
| Wings covered menu titles and status items; long-running states would block clicks for hours | Free gaps read on each frontmost-app change; long-running wings only where they fit, else the other side, else (after review) the floating bar with its label, never the menu bar dot alone; covered or unknown items stay clickable because the hover sensor shrinks to the housing |
| "The ribbon is the meter; processing fills the lower lobe" could not be read at 18 pt | Each lobe draws from the waist outward on both strands; ghost raised from 30 % to 45 % on black (3.11 / 1.79:1); solid, pixel-snapped chamber; ribbon dims while processing, to 60 % at mark-light and (after review, to keep every stop at 3:1) 72 % at mark-shadow (chamber edge 2.65 / 4.27:1) |
| Monochrome app icons read as a grey blob or a stop button | `character.cursor.ibeam` in ink-2 by default; the app name lives in the dial and VoiceOver |
| Content re-laid out while the body animated (truncation flicker, sliding button) | Content is laid out once at the final width, centred on the notch axis, revealed by the hull mask |
| Double-exposed cross-fade at the Strike with the dial open; buttons moved under the pointer | Old rows leave, then new rows enter; the controls row is at a fixed y in every dial layout; clicks ignored for 300 ms after a swap |
| Lone glyph fragments ("s", "0") left on the housing edge | Riders fade with their visible part (squared ramp); the thin space in "0.38 s" is set in SF Pro (Martian Mono has no U+2009 glyph; CoreText falls back to Menlo at nearly a full space) |

Residual caveats: the rider fade still left about 16 % for one frame (`review/strike-land-strip.png` frame 16), because its ramp ignored the last glyph; the second review moved the zero point so a rider is transparent before only its farthest glyph remains outside the housing (section 12), still to be filmed on device at 120 Hz; listening-low vs processing-20 % is the weakest cross-state pair at 1:1 with a 2 px blur (mean |dL| 10.8 of 255); processing levels differ only foveally; and the renders **cannot** prove the hardware merge because the mock housing is drawn in the same black, so a macro-photo test on device is required.

---

## 9. Open questions and spikes

From the change's spike list (each has a pass criterion there): the level over full-screen video, Keynote and games on 26.x and 27.x; pixel-snapshot invariants; a 500 ms main-thread stall; random retargets; 30 minutes of recorded pointer traces through the hover gate (target: zero false opens); energy over an hour of listening and of a meeting at 120 vs 60 Hz; mic-to-pixel latency; AX read-back in 20 apps; haptic and microphone; the ear and corner radii against bezel photos; the Strike hold A/B (90 vs 240 ms); OLED Dynamic Island Macs; the hardware merge macro photo; LCD MacBook Air glow; free-gap reading on 26 and 27 without Screen Recording; real-size legibility with ten people; rider fade at 120 Hz.

Unverified claims to keep in view: the hardware ear (5 pt) and wing (10 pt) radii; every hover threshold until tuned; the alpha-0.01 sensor on macOS 27; the `"AXFullScreen"` string; AX read-back reliability; `NSMenu` pop-ups from a non-activating panel; drop without activation; the OLED Dynamic Island path; the realtime safety of `semaphore_signal` (widely relied on, not Apple-documented); status-item bounds on macOS 27; that macOS hides status items that do not fit beside the notch; the 225 to 250 ms mean reading fixation (Rayner 1998, cited from memory).

---

## 10. Sources

All web sources accessed 2026-12-01 unless another date is given; publication dates are given where the page shows one. Licenses from the GitHub license API and LICENSE files on 2026-12-01.

**Apple**
- WWDC23 10158 "Animate with springs": https://developer.apple.com/videos/play/wwdc2023/10158/ (transcript https://nonstrict.eu/wwdcindex/wwdc2023/10158)
- WWDC23 10194 "Design dynamic Live Activities": https://developer.apple.com/videos/play/wwdc2023/10194/
- WWDC24 10151 "Create custom visual effects with SwiftUI": https://developer.apple.com/videos/play/wwdc2024/10151/
- WWDC18 803 "Designing Fluid Interfaces": https://developer.apple.com/videos/play/wwdc2018/803/ (summaries only)
- Tech Talk 111467 "Bring Live Activities to Mac": https://developer.apple.com/videos/play/tech-talks/111467/
- HIG Live Activities (change log to 2026-10-13): https://developer.apple.com/design/human-interface-guidelines/live-activities
- HIG Motion (change log to 2025-09-09): https://developer.apple.com/design/human-interface-guidelines/motion
- HIG Playing haptics: https://developer.apple.com/design/human-interface-guidelines/playing-haptics ; Playing audio: https://developer.apple.com/design/human-interface-guidelines/playing-audio
- `NSScreen.safeAreaInsets`: https://developer.apple.com/documentation/appkit/nsscreen/safeareainsets ; `auxiliaryTopLeftArea`: https://developer.apple.com/documentation/appkit/nsscreen/auxiliarytopleftarea-uglc
- `NSEvent.addGlobalMonitorForEvents(matching:handler:)`: https://developer.apple.com/documentation/appkit/nsevent/addglobalmonitorforevents(matching:handler:)
- `NSTrackingArea.Options.activeAlways`: https://developer.apple.com/documentation/appkit/nstrackingarea/options-swift.struct/activealways
- `NSWindow.SharingType.none`: https://developer.apple.com/documentation/appkit/nswindow/sharingtype-swift.enum/none
- `NSView.displayLink(target:selector:)`: https://developer.apple.com/documentation/appkit/nsview/displaylink(target:selector:)
- `CASpringAnimation(perceptualDuration:bounce:)`: https://developer.apple.com/documentation/quartzcore/caspringanimation/init(perceptualduration:bounce:)
- SwiftUI `Spring`: https://developer.apple.com/documentation/swiftui/spring ; `.snappy`: https://developer.apple.com/documentation/swiftui/animation/snappy(duration:extrabounce:) ; `.bouncy`: https://developer.apple.com/documentation/swiftui/animation/bouncy(duration:extrabounce:)
- `NSHapticFeedbackManager`: https://developer.apple.com/documentation/appkit/nshapticfeedbackmanager
- `NSAccessibility` announcementRequested: https://developer.apple.com/documentation/appkit/nsaccessibility-swift.struct/notification/announcementrequested
- `GlassEffectContainer`: https://developer.apple.com/documentation/swiftui/glasseffectcontainer
- Core Animation Programming Guide, Animatable Properties: https://developer.apple.com/library/content/documentation/Cocoa/Conceptual/CoreAnimation_guide/AnimatableProperties/AnimatableProperties.html
- macOS 27 release notes: https://developer.apple.com/documentation/macos-release-notes/macos-27-release-notes
- DTS on overlays above full screen (May 2026): https://developer.apple.com/forums/thread/826308 ; DTS on capture prevention: https://developer.apple.com/forums/thread/792152 ; `onHover` in inactive panels: https://developer.apple.com/forums/thread/736594
- Apple Support 102125 "Scale to fit below built-in camera": https://support.apple.com/en-us/102125
- SDK headers read on this Mac (macOS 26 SDK): `NSScreen.h`, `CAShapeLayer.h`, `CADisplayLink.h`, `AVAudioSinkNode.h`, `AVAudioNode.h`, `NSHapticFeedback.h`, `AXAttributeConstants.h`, `AXRoleConstants.h`, `CGWindow.h`, `mach/semaphore.h`; symbol availability from `/System/Library/CoreServices/CoreGlyphs.bundle/Contents/Resources/name_availability.plist` (macOS 26.1)

**Open source (code read 2026-12-01)**
- DynamicNotchKit (MIT): https://github.com/MrKai77/DynamicNotchKit (HEAD cd0b3e5, 2026-02-18; issues #30, #48)
- NotchDrop (MIT): https://github.com/Lakr233/NotchDrop (HEAD e70b3d7, 2026-05-19)
- NotchKit (MIT): https://github.com/duongductrong/NotchKit (pushed 2026-07-28)
- NotchNotification (MIT): https://github.com/Lakr233/NotchNotification ; SkyLightWindow (MIT, private API): https://github.com/Lakr233/SkyLightWindow
- boring.notch (GPL-3.0, techniques only): https://github.com/TheBoredTeam/boring.notch (HEAD b7611bb, 2026-10-31; issues #940, #1359, #1408, #1758)
- Atoll (GPL-3.0, techniques only): https://github.com/Ebullioscopic/Atoll (HEAD 8e125be, 2026-12-01; issues #386, #444, #457, #487, #943)
- VoiceInk (GPL per repo research, API NOASSERTION; techniques only): https://github.com/Beingpax/VoiceInk (issues #898 2026-08-23, #1060 2026-11-05)
- DynamicNotch by jackson-storm (GPL-3.0): https://github.com/jackson-storm/DynamicNotch
- MewNotch (GPL-3.0): https://github.com/monuk7735/mew-notch ; Pow (MIT): https://github.com/EmergeTools/Pow
- Agent Screen PR #128 (MIT, 2026-11-04): https://github.com/Fanzzzd/agent-screen/pull/128 ; Warble PR #97 (GPL-3.0, 2026-10-20): https://github.com/LorcanChinnock/warble/pull/97
- diple PR #79 (2026-09-30): https://github.com/chagas42/diple/pull/79 ; TuckBar issue #3 (2026-11-03): https://github.com/lelanddutcher/TuckBar/issues/3
- Metaball gist (robb, no license): https://gist.github.com/robb/094f4f946d7f02c69b65bed19b0f25d9

**Press, reviews, practitioners**
- MacRumors, "Apple Brings Dynamic Island to Mac for the First Time" (2026-10-28): https://www.macrumors.com/2026/10/28/apple-brings-dynamic-island-to-mac/
- MacRumors, "macOS 27.3 Brings Live Activities to Macs Without Dynamic Island" (2026-11-04): https://www.macrumors.com/2026/11/04/macos-27-3-live-activities-in-menu-bar/
- MacRumors, OLED MacBook Pro hands-on (2026-11-06): https://www.macrumors.com/2026/11/06/oled-macbook-pro-hands-on/
- MacRumors, Federighi and Dye on the Dynamic Island (2022-10-02): https://www.macrumors.com/2022/10/02/iphone-14-pro-dynamic-island-interview/
- MacRumors, Tahoe beta 2 menu bar background (2025-06-23): https://www.macrumors.com/2025/06/23/macos-tahoe-beta-2-menu-bar-background/
- badgeify.app, macOS 27 menu bar changes (2026-06-11): https://badgeify.app/macos-27-golden-gate-menu-bar-changes/
- Digital Trends on NotchNook (2024-07-22): https://digitaltrends.com/computing/app-turns-macbook-notch-into-dynamic-island
- MacStories on NotchNook and MediaMate (about 2024-08): https://www.macstories.net/reviews/notchnook-and-mediamate-two-apps-to-add-a-dynamic-island-to-the-mac/ ; on Alcove (2024-12-07, paywalled): https://www.macstories.net/reviews/alcove-an-excellent-notch-utility-with-beautiful-animations/
- lo.cafe NotchNook: https://lo.cafe/notchnook ; Alcove: https://tryalcove.com ; Notchmeister: https://apps.apple.com/us/app/notchmeister/id1599169747?mt=12
- Notchy ranking (vendor, 2026-11-14) [L]: https://notchy.dev/best-mac-notch-apps/ ; Meowdoro guide (vendor, 2026-11-24) [L]: https://meowdoro.com/guides/dynamic-island-mac.html
- Mihaela's Lab, "How SwiftUI Animates" (2026-11-09, corrected 2026-11-25): https://aleahim.com/blog/how-swiftui-animates/
- Emil Kowalski, animation review standards: https://raw.githubusercontent.com/emilkowalski/skills/main/skills/review-animations/STANDARDS.md ; "Great animations" (undated): https://emilkowal.ski/ui/great-animations
- Rauno Freiberg, "Invisible Details of Interaction Design" (2023-07): https://rauno.me/craft/interaction-design
- Benji Taylor, "Family Values" (2024-07-08): https://benji.org/family-values
- Jakub Krehel, "Details that make interfaces feel better" (undated): https://jakub.kr/writing/details-that-make-interfaces-feel-better
- Josh Comeau, "A Friendly Introduction to Spring Physics" (2020-09, updated 2025-11): https://joshwcomeau.com/animation/a-friendly-introduction-to-spring-physics/

**Standards and research**
- WCAG 2.2 Understanding 2.3.3: https://www.w3.org/WAI/WCAG22/Understanding/animation-from-interactions.html
- Nielsen, "Response Times: The 3 Important Limits" (1993): https://www.nngroup.com/articles/response-times-3-important-limits/
- ITU-R BT.1359-1 (1998): https://www.itu.int/dms_pubrec/itu-r/rec/bt/R-REC-BT.1359-1-199811-I!!PDF-E.pdf
- Yantis and Jonides (1984), abrupt onsets: https://link.springer.com/content/pdf/10.3758/BF03208805.pdf ; (1990): https://pubmed.ncbi.nlm.nih.gov/2137514/
- Envelope follower (musicdsp): https://musicdsp.readthedocs.io/en/latest/Analysis/136-envelope-follower-with-different-attack-and-release.html
- Google conversation design, earcons: https://developers.google.com/assistant/conversation-design/earcons
- Rayner (1998), Psychological Bulletin 124(3), doi:10.1037/0033-2909.124.3.372 **[M, cited from memory, not re-fetched]**

**Repo inputs (read 2026-12-01)**
- `DESIGN.md` (Overview, Colors, Typography, Layout, Elevation, Shapes, Floating dictation bar, Menu bar item, Motion, Decisions Log); `Design/Brand/README.md`; `Design/Brand/Glyphs/`; `Design/Brand/source/brand.py` (`meter`, `settle`); `Design/System/tokens.json` (`motion`, `floatingBar`)
- `docs/research/02-dictation-competitors.md`, `07-macos-integration.md`, `gap-runtime-process-topology.md`, `gap-macos-27-3-permission-model.md`
- `Packages/HaloUI/Sources/HaloUI/Resources/Fonts/MartianMono[wdth,wght].ttf` (measured)

**Session working files (reference only; scratchpad, not durable)** under `/private/tmp/claude-501/-Users-cameronkeith--paradev-projects-notwsprflow/a7855bd6-8353-4468-90d0-3370ca59e796/scratchpad/notch/`:
- research: `research-apps.md`, `research-macos.md`, `research-craft.md`, `research-brand.md`; probes in `macos/`, cloned sources in `src/`
- concepts: `concept-horological.md`, `concept-liquid.md`, `concept-instrument.md`
- synthesis: `final-spec.md` (revision 2), measurements in `final/` and `fix2/`
- prototype: `proto/` (sources, `media/`, `sheets/`, `review/`, `render-log.txt`); critic crops in `critic/`

---

## 11. Review revisions (2026-12-01)

Two independent reviews (engineering, brand) of the OpenSpec change were applied the same day. Each change is marked "(review)" in `openspec/changes/add-notch-island/design.md`; the main ones:

- **Clicks reach the dial.** The dial's `NSHostingView` moved from the mouse-transparent canvas into the body panel, clipped by a mask fed the hull's keyframes; a hosted test clicks a dial button through the real window.
- **Unknown is detected, and fails safe.** A free-gap read counts only if Halo's own status item frame is among the layer-25 bounds and nothing spans the housing; unknown sides are full for placement and covered for click-through. Long-running states fall back to the floating bar with its label, never the menu bar dot alone, so consent never depends on `occlusionState` (forum 836113).
- **Hardware Dynamic Island.** A model allowlist (`hw.model`) plus the geometry test; unknown models get the floating bar.
- **AX never blocks.** Every AX read is off the main actor with `AXUIElementSetMessagingTimeout` 0.1 s (`AXUIElement.h` [H]); a timeout is unknown.
- **Read-back.** Only an unchanged target (character count and caret neighbourhood) is a failure; rewritten text is "unverified", so apps that convert pasted text never produce a false "Couldn't type".
- **Input details.** Esc closes only a pinned dial (a consuming event tap while pinned); the menu guard checks for an open pop-up menu window (layer 101, `CGWindowLevel.h` [H]) at peek; tooltips need `allowsToolTipsWhenApplicationIsInactive` (`NSWindow.h` [H]); hover highlights come from a tracking area, not `onHover`; global shortcuts are assignable and unbound by default except "Show Halo controls".
- **Brand.** The latency figure is "the struck figure" (not a hallmark) with an amended one-line rule (reversed by the second review: the figure is ink-2 and the rule is unchanged, section 12); the processing ribbon is 60 / 72 % so every stop is at least 3:1 on black; the ghost has measurable floors; the tray and `mic.slash` wing glyphs are ink-2; the dial entrance has no blur; the bar does not play the Strike; a `meetingPaused` state turns the dot ink-3; the island meter's drawing order differs from `brand.py` `meter()` and is recorded as owner decision 20.
- **Tests.** Motion invariants are asserted on computed layout frames, not mid-animation pixels, and the snapshot path must first prove it honours mask layers; the spring oracle is SwiftUI `Spring.value(fromValue:toValue:initialVelocity:time:)` (`SwiftUICore.swiftinterface` [H]), not `CASpringAnimation`.

Sources added by the reviews (accessed 2026-12-01 by the reviewers; not re-fetched in this session unless marked [H]):
- Apple Developer Forums thread 836113, status item `occlusionState` on macOS 27: https://developer.apple.com/forums/thread/836113
- SaneBar, `docs/NOTCH_MOVE_LIMITATION.md` (third party) [M]: https://raw.githubusercontent.com/sane-apps/SaneBar/main/docs/NOTCH_MOVE_LIMITATION.md
- Macworld, new MacBook Pro with a Dynamic Island: https://macworld.com/article/3271736/top-features-new-apple-macbook-pro-with-proled-xdr-display.html
- Peekaboo debug notes (0 windows for a third-party status item's PID on 26.1), no URL given [M, not re-verified]
- SDK headers re-read in this session [H]: `AXUIElement.h`, `AXAttributeConstants.h`, `NSWindow.h` (lines 499 to 501), `CGWindowLevel.h`, `SwiftUICore.swiftinterface`; repo `Design/Brand/source/brand.py` (`meter`, `SMALL`)

---

## 12. Second review revisions (2026-12-01)

A third review (engineering, brand and scope) of the change found that four of the critic's six problems (section 8.2) were only partly closed, and some platform assumptions did not hold. Each change is marked "(review 2)" in `openspec/changes/add-notch-island/design.md`:

- **Problem 1 (menu bar for hours), paused meetings.** A meeting paused from full width kept 72 pt wings over menu titles for as long as the pause lasted. A paused meeting is now long-running: 10 s after the pause, at a state boundary, it takes the settled-meeting placement (one 24 pt wing on a known-free side, else the floating bar). A paused dictation stays brief by default (an open question for the owner).
- **Problem 4 (re-layout while the width animates), notices.** Notice content was laid out "at the final B", but B changes with the capture state while a notice stays open, so a hotkey or a meeting settle could move its button. Notices are now laid out at their measured width, independent of B.
- **Problem 5 (controls moving under the pointer), dial to notice.** When a fault notice replaced the open dial, the body shrank from 124 to 56 pt and left the pointer over the window below. The body now keeps the dial's height while the pointer is below the notice rows, and clicks are ignored for 300 ms through a software gate in the hosting view.
- **Problem 6 (glyph fragments).** The squared ramp measured to the rider's outer edge left about 16 % of a trailing "s". The ramp now reaches 0 while the rider's farthest glyph is still whole outside the housing, and the requirement says "at no frame during the close" instead of "once the wing has closed" (which could not fail).
- **AX timeouts.** `AXUIElement.h` says a timeout set on one element "sets it only for that object" [H, re-read in the macOS 26 SDK]; setting it on the application element did not bound reads of menu bar children or the focused field. The reader now sets it on every element it reads, adds a 0.1 s wall-clock deadline, and runs on a dedicated thread; a test reads from a deliberately stalled helper app.
- **Destination.** The focus read is asynchronous, so the trailing wing rides out empty and the glyph cross-fades in when the read returns; on timeout it stays empty and VoiceOver says "Listening".
- **Hotkey commit.** Animations reach the render server only when their transaction commits; the hotkey path now commits and calls `CATransaction.flush()` before the capture layer works, and the budget is two display frames, measured in a 120 fps recording.
- **Status item match.** The validity test now has a coordinate conversion and a 1 pt tolerance; whether Halo's frame matches any Control Center-owned bound on 26.x is unmeasured [L], and a device task must record one valid read.
- **Brand.** The struck latency figure is ink-2, not gold: latency is not provenance, and DESIGN.md's one-line rule stays as written. Dial button hover is now visible (glyph to ink, fill sidebar-selection-dark `#323734`, 1.28:1 against the `#202522` inlay; the old 1.08:1 step was invisible). On the black band over full screen the peek carries the static rule-dark polish line, since a black lip on black cannot be seen.
- **Scope.** The change stays one OpenSpec change, but its tasks are split into a v1 core (the dictation island, hover, dial, notices, accessibility, energy) and four follow-ups: meeting presence with menu bar placement, Strike verification by AX read-back, keyboard controls (pinned dial, Esc, shortcut slots, haptic) and drag-in. Until a follow-up ships, the v1 core uses rules the spec already has (unknown sides, the floating bar for meetings and always-on, unverified insertion).
