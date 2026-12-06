# Design: add-notch-island

## Context

See `proposal.md` (Why) for the motivation and `specs/notch-island/spec.md` for the behavior contract. This document records how to build it and carries the full motion specification (section "Full specification" below, sections 0 to 16).

Current state and constraints:

- **Code.** `add-app-scaffold` (on `feature/app-scaffold`, not yet merged) provides `Halo.app` (AppKit lifecycle), `HaloCore` (pure Swift; its lint guard forbids AppKit, SwiftUI, AV* and other UI or media frameworks), `HaloUI` (generated Touchstone tokens, colors, type styles, bundled Archivo and Martian Mono, tested with `swift test`), the menu bar status item, `make test`, `make lint`, `make design` (token generation and drift check) and CI. There is no dictation, audio, hotkey, insertion or floating bar yet; those arrive in the dictation change(s).
- **Design system.** `DESIGN.md` specifies the floating bar (36 pt, stone-tinted glass, 14 states) and clamps it below `safeAreaInsets.top` so it "never covers the menu bar or the notch". Its Motion section defines `settle`, `morph`, `snap`, `stamp`, `quick`, `land`, `drawOn`, `turn` and `reduceMotionFade`; `tokens.json` (`motion`) mirrors them. The island is a new presentation of the same state machine, not a relocation of the bar (owner decision 1).
- **Platform facts** (measured on macOS 26.1, `docs/research/13-notch-island.md` section 5): the notch is 185 x 32 pt at x 771 to 956 on this Mac, the menu bar strip is 34 pt; a non-activating panel at level 27 sits over the notch without moving or taking focus; SwiftUI animations freeze in main-thread stalls while Core Animation keeps running; any continuous animation costs WindowServer 15 to 25 % of a core at 120 Hz; status-item bounds are readable without Screen Recording on 26.1 but reportedly not on macOS 27 (one menu bar window).
- **Provenance.** The design came from a workflow on 2026-12-01: four research reports, three concepts, three judges, a synthesis, an offscreen prototype, a visual critic and a fix pass (`docs/research/13-notch-island.md` sections 1, 7 and 8). The synthesis, `final-spec.md` revision 2, is reproduced below in full with two writer changes marked "(writer, apply)": the unknown-gap rule in 4.4 and the scope note on the referenced prototype files. Two independent reviews (engineering and brand, 2026-12-01) were then applied; every change they caused in the reproduced specification is marked **(review)**, and the decisions they changed or added are D6, D8, D9 and D14 to D16 below. A third review (engineering, brand and scope, 2026-12-01) was applied after that; its changes are marked **(review 2)**. It added D17 (v1 core and follow-ups), changed D4, D6, D8, D13 and D14, and reopened four visual-critic problems (1, 4, 5, 6) that revision 2 had closed only in part.

## Goals / Non-Goals

**Goals:**

- A capture surface on notched Macs whose every movement encodes state, level, latency, destination or confidence, and that is visibly Halo (ribbon as meter, deadbeat motion, the Strike) rather than a generic notch HUD.
- Zero cost at rest; no focus changes ever; no lost menu bar clicks; robust hover at the top edge.
- One capture state machine with two renderers (island and floating bar), so the two never disagree.
- Every behavior that can be unit-tested without a display is in pure types with injected clocks and fixture screens.

**Non-Goals:**

- A presentation for Macs with a hardware Dynamic Island (spike 13 decides; the floating bar is used there, and on every Mac model not on the notched-model allowlist, D15).
- A launch "Turnover" animation, sound, shaders, Metal, glass, glow or any idle motion.
- The lock screen, login window, or any private API (SkyLight, CGS spaces, `_notchFrame`).
- Changing the floating bar's own behavior, states or layout. **(review)** In particular the bar does not play the Strike: when the bar is the surface it plays its own DESIGN.md "Inserted" collapse, and it is placed by its own DESIGN.md rule (the display that holds the pointer).
- Shipping drag-in drop actions unless the owner puts a drop action in scope (owner decision 14; default off).

## Decisions

### D1. Base concept: "Complication", with grafts

The island follows the horological concept (deadbeat springs, two orthogonal axes, crown detents, drawers, the Strike) with the judges' grafts from "Instrument" (destination readout, no-input reading, three endings, meeting settle, leading-only always-on, silence-paused meter, "needles do not move") and "Liquid Light" (flask silhouette, sensor clamped to the menu bar strip, AX full-screen detection, dot kept beside the ribbon, polish line). Alternatives: Instrument as the base (tied on one judge's total; rejected because its geometry was unmeasured and its retarget lost velocity), Liquid Light (rejected; its core motif contradicts "Cut, not poured"). Scores and reasoning: `docs/research/13-notch-island.md` section 7; every conflict and its resolution: section 2 below (R1 to R29).

### D2. One capture machine, two renderers; the island adds a reveal machine

The island never owns capture. It subscribes to the dictation change's capture state machine (the same one the floating bar renders) and maps it to the C states in 6.1. It adds its own reveal machine V (closed, peek, open, drop, notice) driven by the pointer, drags, notices and the "Show Halo controls" shortcut. The island's shape is a pure function of (C, V) (3.2). Alternative: a separate island state machine (rejected: two machines drift, and the floating bar fallback must show the identical state when the surface switches).

### D3. Inputs required from the dictation change

The island needs these from the capture layer. Task group 1 checks each; any that the dictation change does not yet expose is added there, behind its own unit test, before island work starts:

1. Capture state events with the hotkey mode (push-to-talk, toggle, hands-free, always-on), warming with a load fraction, pause and resume (of a dictation and, separately, of a meeting recording), processing start, cancel, and each failure kind (mic lost, model failed, transcription failed, not inserted, no field, Accessibility missing).
2. Low-band and high-band input levels per IO cycle from a realtime audio block (not a 100 to 400 ms tap), and a gate-open edge signal that can wake a paused display link (12.3).
3. A digital-silence flag (below about -60 dBFS for 2.5 s) and "nothing captured" on release.
4. At the hotkey: whether a text field had focus, the focused app's display name, and whether it is a secure field.
5. Insertion: the paste dispatch time, the key release time, the inserted text, and a hook for an AX read-back of the target's character count and caret neighbourhood taken just before the paste (D9).
6. A processing time estimate (measured real-time factor times audio length).
7. Meeting state with its start time; Hide and Hide-while-presenting state; the menu bar item's capture-dot API.

**(apply, task 1.1 / 1.2)** Dependency check (2026-12-05): `origin/develop` contains the merges for `add-dictation` (PR #10) and `add-floating-bar` (PR #13). `make bootstrap`, `make build`, `make smoke` and `TEST_RUNNER_HALO_SKIP_CAPTURE_TESTS=1 make test` pass on `feature/add-notch-island` before island code. Main `openspec/specs/` is still empty (earlier changes are not archived); the capabilities live under `openspec/changes/*/specs` (`app-shell`, `dictation-session`, `dictation-hotkeys`, `floating-bar`).

**D3 input symbols (task 1.2 inventory):**

| # | Input | Symbol today | v1 gap |
|---|---|---|---|
| 1 | Capture state + mode + failures | `DictationController.state` (`DictationState`), `DictationMode`, `DictationFailure`; `DictationController.warming` (`WarmingFraction`) | No `always-on` mode; meeting-pause is F1 |
| 2 | Low/high band levels + gate-open edge | `DictationController.meterReading` / `MicrophoneCapturing.meterReading` (`CaptureMeter` / `CaptureMeterReading`) | Realtime `AVAudioSinkNode` wake path still task 4.3; tap-fed dual-band + gate edge ship now |
| 3 | Digital silence + nothing captured | `CaptureMeterReading.digitalSilence`; `DictationFailure.nothingHeard` on release | none for v1 |
| 4 | Focused field / app / secure at hotkey | `DictationController.hotkeyFocus` (`HotkeyFocusSnapshot`) | none for v1 |
| 5 | Paste dispatch, key release, text, AX read-back hook | `DictationController.insertionTiming` (`InsertionTiming`); `DictationSignal.settled` | AX read-back is F2 |
| 6 | Processing estimate | `DictationController.processingEstimate` (`ProcessingEstimate`) | none for v1 |
| 7 | Meeting / Hide / capture-dot | `DictationController.hideState` (`CaptureHideState`), `DictationController.captureDot` (`CaptureDotKind`); `FloatingBarHide` remains for the bar | Meeting start / meeting-pause is F1 |

### D4. Rendering: Core Animation for the hull and wings, SwiftUI only inside the dial

The hull path, content mask, wing layers, meter masks, chamber, dot, timer and figure are `CALayer`s animated in the render server, so they keep moving through main-thread stalls at the hotkey and at paste (measured, T4). The dial, notice and drop content are SwiftUI in an `NSHostingView` hosted by the body panel (D6), where a stall only delays a fade. Alternatives: all SwiftUI (rejected: freezes for the full stall, measured); Metal or shaders (rejected: brand and energy, 13.3).

**(review 2) Commit before the capture layer works.** Animations added on the main thread reach the render server only when their transaction commits. The implicit transaction commits at the end of the current run-loop turn, so if the capture layer does heavy synchronous work in the same turn as the hotkey handler, the wings would start only after that work, however long it takes. The hotkey path therefore adds the pre-built animations inside an explicit `CATransaction` and calls `CATransaction.flush()` before it returns to the capture layer. The budget is "first wing pixel within two display frames of the hotkey" (one frame is too tight once render-server latency is counted), measured by spike 3.

### D5. Analytic spring sampler into keyframes

Each axis runs an analytic spring (13.2 `IslandMovement`) sampled into a `CAKeyframeAnimation` at the display's maximum frame rate up to the 99.5 % point; a retarget starts from the exact analytic position and velocity. The same keyframes drive the hull and every rider, so content stays locked to its wall. Building 70 keyframe paths measured 0.095 ms. Alternative: `CASpringAnimation` on `path` from `presentation()` (kept as the fallback; it has only a scalar `initialVelocity`, so compound moves lose velocity and become diagonal).

### D6. Three panels: a mouse-transparent canvas, a neck sensor and a body panel that hosts the dial

**(review)** A fixed canvas draws the hull and the wing content (Core Animation only) and never takes mouse events. A neck sensor (alpha 0.01; the housing rect at rest; clamped to the menu bar strip; shrunk to the housing on any side whose wings cover menu items or whose items are unknown) takes hover and clicks. The **body panel** hosts the dial, notice and drop `NSHostingView` itself (`acceptsFirstMouse`, `.darkAqua`, `allowsToolTipsWhenApplicationIsInactive = true`), so its SwiftUI buttons receive their own clicks; its content is clipped by a mask layer driven by the same keyframes as the hull's body, so rule 6 still holds. Its frame is set once per reveal to the final body rect below y = M (the union of the old and new rects during a retarget), and it takes mouse events only from the open spring's perceptual duration until frame 0 of a close. **(review 2)** `ignoresMouseEvents` is a window-server routing property, so it decides where a click goes (through to the window below), but it cannot cancel a click already routed to the panel, and a test that calls `sendEvent(_:)` directly never meets it. The hosting view therefore also checks an `acceptsClicks` flag in `hitTest(_:)` and `mouseDown(with:)`: false outside that interval (before the open's perceptual duration, and from frame 0 of a close) and for 300 ms after any layout swap (V6, V11). Both are set together; the flag is what hosted tests exercise, and real `CGEvent`s on device exercise the routing. An earlier draft put the hosting view in the mouse-transparent canvas and left the body panel empty, which meant no click could ever reach a dial button: AppKit has no route from a click on one window into SwiftUI controls in another. All three panels are non-activating, never key, level 27, joined to all Spaces (9.1, 9.6). Alternatives: resize one panel to the island's bounding box (rejected: the flask's bounding box covers menu items beside the neck); toggle the canvas's `ignoresMouseEvents` from a point-in-path test on every mouse move (option B, kept as the fallback; it costs a monitor event per move).

### D7. Hover gate as a pure, clock-injected value type

All hover rules (sweep filter, peek, open, click-only, graces, top-edge retention, cooldown, button guard, menu guard; 9.2) live in a `HoverGate` value type that takes timestamped samples and returns decisions. It is replay-tested against recorded pointer traces (spike 5). Alternative: SwiftUI `onHover` (rejected: unreliable in inactive non-activating panels, forum 736594). **(review)** For the same reason, dial button hover highlights are not driven by `onHover`: an `.activeAlways` tracking area on the body panel's hosting view reports the hovered control to `DialView`.

### D8. Menu bar placement, including the macOS 27 unknown-gap rule

Free gaps come from the frontmost app's `kAXMenuBarAttribute` frames (left, and app menus that flow to the right of the housing) and layer-25 window bounds from `CGWindowListCopyWindowInfo` (right), read on frontmost-app changes, capture start, screen changes and every 5 s while a long-running wing shows (4.4). **(writer, apply)** Third-party reports say macOS 27 draws the whole menu bar as one window, so per-item bounds may be missing there (`docs/research/13-notch-island.md` section 5 item 10). When a side's gap cannot be determined, it is treated as 0 (not fitting). Brief states are unaffected. Spike 16 confirms the behavior on 27.

**(review)** "Cannot be determined" needs a positive test, because a missing read looks like an empty bar: if macOS 27 returns one menu-bar-wide window or no layer-25 windows at all, the right edge search finds nothing right of the housing and the gap would come out as the whole screen edge, the opposite of 0. So the right-side read is **valid only when** Halo's own status item frame (`NSStatusItem.button.window.frame`) appears among the layer-25 bounds **and** no layer-25 window spans the housing; the left-side read is valid only when the AX call returns the menu bar children before its timeout (D14). Anything else is **unknown**, which means: gap 0 for placement, "covered" for the click-through rule (the sensor shrinks to the housing on that side, 4.4c), and no reliance on Halo's own status item for consent. Long-running states therefore use a wing only on a side that is known to fit, else the floating bar with its "Recording" or "Listening" label; the menu bar dot alone never carries a long-running capture, so Halo never needs `occlusionState` (reported broken on macOS 27: Apple Developer Forums thread 836113, FB23349447). Alternative: fixed narrow wings without measuring (research-macos's suggestion; rejected because a 40 pt wing covering a status item for hours is not acceptable).

**(review 2) The match is defined, and unmeasured.** `NSWindow.frame` is in Cocoa global coordinates (bottom-left origin of the primary display), while `kCGWindowBounds` is global top-left. Halo's status item frame is converted (`y_topLeft = primary.frame.maxY − frame.maxY`) and matches a layer-25 bound when x and width agree within 1 pt; height is ignored (the 26.1 bounds are 33 pt tall, the status item window may not be). Whether it ever matches on 26.x is **unverified [L]**: on 26.1 all 15 layer-25 windows were owned by Control Center, so the in-process frame may not equal any of them. If it never matches, every right-side read is unknown. That is safe (no long-running wing on the right, covered on the right during dictation), but it means the trailing side is never used, so task 6.2 requires one valid right-side read on this Mac with Halo's item visible, records the matched bound, and records the outcome under the macOS 27 risk.

### D9. Strike trigger with verification and a fallback

The Strike fires when an AX read-back confirms the text within 150 ms of paste dispatch; if the target is not readable (no `AXValue`, a secure field, many Electron, terminal and canvas apps) or the budget expires, it fires at dispatch and logs "unverified" (R3). Alternative: strike on dispatch only (rejected: the close would claim success when the text is absent); verification with no fallback (rejected: stalls in unreadable apps).

**(review)** The read-back never reads the whole `AXValue` (a large document cannot be read in 150 ms). Just before the paste it records `kAXNumberOfCharactersAttribute` and, through `kAXSelectedTextRangeAttribute` and `kAXStringForRangeParameterizedAttribute`, the string around the caret; after the paste it reads the same two. Three outcomes:

- **verified**: the text before the caret now ends with the inserted text (compared after normalising whitespace, quotes and case);
- **failed**: the character count is unchanged **and** the string around the caret is unchanged at the budget;
- **unverified**: everything else, including a changed but different value. Targets rewrite pasted text (autocorrect, smart quotes, Slack and Notion markdown conversion, rich-text normalisation, input-method composition), so a mismatch is not evidence of failure; an "unverified" result plays the Strike and is logged.

Only "failed" ends in the failure ending. Treating every negative read-back as failure would show "Couldn't type" and put a "copied instead" clipboard in front of the user while the text was in fact inserted, so pasting would duplicate it. Spike 8 measures the false-failure rate per app (AX values that lag past 150 ms are the expected cause) and tunes the budget, or classes an app as unverifiable, instead of assuming zero.

**(review 2)** The read-back is a follow-up (D17, F2). In v1 core every insertion is "unverified": the Strike plays at paste dispatch, and only a paste error the insertion layer reports ends in failure. That is the existing unverified path, so the spec needs no v1 exception.

### D10. Module placement

- `Packages/HaloUI/Sources/HaloUI/Island/`: pure and render-layer types (`NotchGeometry`, `IslandPath`, `IslandMovement`, `HoverGate`, `IslandPlacement`, `IslandShapeModel`, `IslandLayerTree`, `DialView`). They need CoreGraphics, QuartzCore and SwiftUI, which `HaloCore`'s guard forbids, and `HaloUI` already owns tokens and fonts. Unit tests run with `swift test --package-path Packages/HaloUI`.
- `App/Island/` (or the platform package the dictation change introduces, if it does): `IslandController`, `HoverGovernor`, the panels, the AX reader (D14) and window-list reader, the model allowlist (D15), and the bridge from the capture machine.

Alternative: a new `HaloIsland` package (rejected for now: one more package for one feature; revisit if `HaloUI` grows heavy).

### D11. Tokens first, then DESIGN.md at apply time

The new motion tokens (`detent`, `retract`, `wingsLead`, `wind`, `hold`, `lead`, `contentOut`) and the island's component values (wing widths, ghost and processing ribbon opacities, badge size, radii, timings) are added to `Design/System/tokens.json` and generated into `Tokens.swift` before any island code uses them, so `make lint`'s literal checks and `make design`'s drift check stay meaningful. **(review)** The hull fill is a colour token too (`island-hull`, `#000000` in both modes), because `Scripts/lint-guards.sh` (`literalColors`) rejects a `0x000000` literal and DESIGN.md says "a fill with no pair is a bug": `contrastTests` gains text pairs (ink, ink-2, ink-3, gold-ink, warning, error, info) and non-text pairs (mark-light, mark-shadow, border-hc-dark, graphite-dark) on `island-hull`, plus the ghost and processing renditions with their accepted sub-3:1 stops documented. DESIGN.md is updated in the same task group (Notch island component, Motion section, Decisions Log rows for the twenty-one owner decisions), because `tokens.json` defers to DESIGN.md on conflict.

### D12. Third-party code and licenses

No code is copied from GPL projects (boring.notch, Atoll, VoiceInk, jackson-storm DynamicNotch); their techniques and numeric values are re-implemented from descriptions. Where the implementation follows the shape of MIT code (DynamicNotchKit's ear curve, NotchDrop's monitor pair and alpha hit view, NotchKit's hover gate), the MIT notice is kept in a source comment and listed for the third-party notices that `add-release-pipeline` assembles. No new package dependencies.

### D13. Owner decisions adopted as overridable defaults

Section 14 lists twenty-one decisions that change or extend DESIGN.md (nineteen from the synthesis, two added by review). Per the project's unattended working policy, this change adopts each as written as a default and records it in DESIGN.md's Decisions Log as "unattended; the owner can override any line", rather than blocking on them. The most consequential defaults: the island exception to the bar's notch clamp (1), the Strike hold of 240 ms (5, with a setting and spike 12), **(review 2)** the struck latency figure in ink-2, which leaves DESIGN.md's one-line rule unchanged (6; an earlier draft made it gold and amended the rule, which an unattended default should not do), the meeting settling to a dot (7, with a setting), the dimmed processing ribbon (15), drop actions off (14), and the island meter drawing order that differs from the bar's (20). **(review 2)** Task 1.4 records only the decisions the v1 core needs (including 14, drop actions off); each follow-up (D17) records its own (7 and 17 with F1, 10 with F3).

### D14. Accessibility reads never block the main actor (review)

Every AX read (the menu bar frames on each app activation, `"AXFullScreen"` on sensor entry, the focused element, the Strike read-back) is IPC to another app, possibly a hung one, and the default AX messaging timeout is long (Apple does not document it; commonly reported as about 6 s [M]). A synchronous read on the main actor would stall the controller, the hover gate and the Strike for that long, even though the render server keeps animating. So all AX reads go through one `AXReader` that runs off the main actor and returns a value or **unknown**. Unknown is never an error path: gap 0 and "covered" for placement (D8), "full screen unknown" so open is click-only, "unverified" for the read-back (D9), "destination pending" for the focused element (6.1). The hotkey frame never waits for an AX result. Alternative: read on the main actor with the default timeout (rejected: a beachballing frontmost app would freeze Halo's island logic).

**(review 2) How the timeout is bounded.** `AXUIElement.h` says of `AXUIElementSetMessagingTimeout`: "Setting the timeout on another accessibility object sets it only for that object, not for other accessibility objects that are equal to it"; only the system-wide object sets it for the whole process [H, re-read in the macOS 26 SDK]. An earlier draft set 0.1 s on each application element, which would leave the reads that matter (menu bar children, the focused window, the focused text element of the read-back) on the default timeout of about 6 s. The `AXReader` therefore:

1. sets 0.1 s on **every element before reading from it**, including each element an earlier read returned (children, focused window, focused text element). It does not set the system-wide timeout, because that would also shorten the dictation change's own AX calls (insertion), which this change does not own;
2. gives every request its own **wall-clock deadline** of 0.1 s, after which the caller gets unknown whatever the AX call is still doing;
3. runs the calls on **one dedicated serial thread**, never the Swift cooperative pool, so a stuck IPC call cannot starve other tasks. While a call to an app is past its deadline, new requests for that app return unknown at once instead of queueing behind it.

The test is a hosted one against a real stalled AX server: a small helper app that sleeps in its accessibility handler; reading one of its child elements must return unknown within about 0.1 s (task 5.2).

### D15. Surface selection: the pointer's display, a model allowlist and the "Notch" setting (review)

- **Which display.** DESIGN.md places the floating bar on "the display that holds the pointer", and this change does not alter the bar, so surface selection uses the same display. An earlier draft used the focused window's display (an AX read on the hotkey path, D14) and could disagree with where the bar would appear.
- **Which Macs get the island.** OLED MacBook Pros with a hardware Dynamic Island were announced 2026-10-28 (MacRumors; Macworld). Their cutout very likely still reports `safeAreaInsets.top > 0` and auxiliary areas [unverified], so the geometry test (H ≥ 20) alone would draw the black hull around the system island. The island is therefore allowed only when **both** the geometry test passes **and** `sysctl hw.model` is on an allowlist of known notched MacBook model identifiers (built from Apple's model identification pages, each entry cited; this Mac's `Mac16,5` is [H]). Every unknown or new model gets the floating bar. Spike 13 can extend the list; it can never make an unknown model draw the island.
- **"Show Halo in".** *Automatic*: the island when the pointer's display is an allowed notched built-in, else the bar on the pointer's display. *Notch*: the island on the allowed notched built-in display whenever it is present, even while the pointer is on an external display; the bar only when there is none. *Floating bar*: the bar everywhere.

### D16. Esc closes only a pinned dial (review)

Halo is never key, so it cannot receive `keyDown`. A global key monitor needs Accessibility and cannot swallow the event, so an Esc that closed the dial would also reach the frontmost app (leaving full-screen video, cancelling a dialog, blurring a field). So a pointer-opened dial does not use Esc at all (click outside and pointer exit already close it). The dial pinned by "Show Halo controls" closes on Esc through an active (consuming) `CGEventTap` for `keyDown` installed only while pinned and removed when it closes; an event tap that modifies or drops events needs Accessibility, which Halo already holds for insertion [M, spike]. Esc that cancels a dictation belongs to the dictation change's hotkey handling and is unchanged.

### D17. v1 core and follow-ups in one change (review 2)

The change is large (54 requirements, 51 tasks before this review) and depends on a dictation change that has not been proposed yet. The owner's request covers the in-use animation and the pointer reaching the notch; it does not ask for meeting placement, menu bar readers, pinned-dial event taps, shortcut slots or drag-in. So the change stays one OpenSpec change (one spec, one design), but every task in `tasks.md` is either **v1 core** or tagged with one of four follow-ups:

- **v1 core**: surface selection with the allowlist; geometry, path and motion engine; the dictation C states (warming, listening, no input, paused, processing, Strike, fault, cancel); peek, the hover gate, the dial at rest and while capturing, notices; Reduce Motion, Increase Contrast, VoiceOver and energy; the dial's menu bar menu items.
- **F1 meeting presence**: `meeting`, `meetingSettled`, `meetingPaused`, `meetingDictation` and `alwaysOn` in the island, the free-gap readers and placement (D8, 4.4, tasks 6.1 to 6.3, spike 16), and owner decisions 7 and 17.
- **F2 Strike verification**: the AX read-back (D9, task 5.4's read-back part, spike 8).
- **F3 controls**: "Show Halo controls" with the pinned dial, the Esc event tap, the assignable shortcut slots (D16, task 8.5), the haptic (task 7.5) and owner decision 10.
- **F4 drag-in**: tasks 9.2 and 9.3, only if a drop action is ever put in scope (owner decision 14, recorded in v1 as "off"; task 9.1, which proves no drag wakes the notch, is v1 core).

**Interim v1 behaviour, all already allowed by the spec:** both sides of the notch are treated as unknown (the spec's rule for an unknown side), so during dictation the neck sensor is the housing on both sides and no menu bar AX or window-list reads are made. While a meeting or always-on listening is active, the floating bar is the surface for all capture, with its "Recording" or "Listening" label (the spec's consent-safe fallback; surface switches still wait for a state boundary). Every insertion is unverified (D9). Without F3, the dial opens only with the pointer and every dial action is in the menu bar menu.

The bar unification of owner decision 20 (one meter drawing order, ghost and processing rendition for both renderers) belongs to the bar's own change, not to this one. The change is archived only when every task is done or a follow-up has been moved into its own change; in that case its requirements are removed from this delta before archiving, so the archived spec never claims behaviour that did not ship.

## Risks / Trade-offs

- [Level 27 may be hidden over some full-screen apps] → spike 1 on 26.x and 27.x; raise to `.screenSaver` only while the focused window is full screen, relying on click-outside collapse so a menu is never covered for long.
- [The island might not merge with the real housing (a seam, a glow on LCD Airs)] → the predicted-housing debug overlay and macro photos (spike 14), the LCD dark-room check (spike 15); the ear (5 pt) and wing radius (10 pt) stay tunable values.
- [Hover thresholds open by accident or feel sluggish] → all values live in `HoverGate`, replay-tested against 30 minutes of recorded traces with a target of zero false opens (spike 5); click always works.
- [macOS 27 removes per-item status bounds, or reports one menu-bar-wide window] → D8's validity test (Halo's own item must appear among the bounds, nothing may span the housing) turns that into "unknown", which degrades long-running states to a known-free wing or the floating bar, never to covering items and never to the menu bar dot alone (spike 16).
- [`occlusionState` no longer reports a hidden status item on macOS 27 (forum 836113)] → nothing depends on it (D8).
- [AX read-back is slow or wrong in some apps] → 150 ms budget, only an unchanged value counts as failure, ambiguous results are "unverified", secure fields skipped, a 20-app matrix that measures the false-failure rate (spike 8).
- [A hung frontmost app makes AX calls block] → a 0.1 s messaging timeout set on every element read (a per-element timeout does not cover other elements, `AXUIElement.h`), a 0.1 s wall-clock deadline per request, a dedicated serial thread, timeout means unknown; tested against a stalled helper app (D14, review 2).
- [Halo's status item frame may never match a layer-25 bound on 26.x (all were owned by Control Center on 26.1)] → then the right side is always unknown, which is safe but unused; task 6.2 needs one valid right-side read on device and records the result (D8, review 2).
- [The hotkey's animations commit late when the capture layer works in the same run-loop turn] → explicit `CATransaction` plus `CATransaction.flush()` on the hotkey path; spike 3 measures hotkey to first wing pixel (D4, review 2).
- [A new Mac with a hardware Dynamic Island still reports a notch-like inset] → the model allowlist (D15) gives every unknown model the floating bar.
- [The Strike's onset after every dictation distracts in peripheral vision] → 240 ms default instead of 420, an off setting, an A/B against 90 ms (spike 12); **(review 2)** the struck figure is ink-2, not gold, so the only gold at the Strike is the ribbon and chamber that were already gold.
- [Real-size legibility of the meter and chamber] → the prototype's numeric check passed state identity but listening-low vs processing-20 % is the weakest pair; spike 17 with ten people and 300 ms glances.
- [Rider fade leaves a faint glyph fragment for one frame] → **(review 2)** the squared ramp measured from the rider's outer edge still left about 16 % for a frame; the ramp now reaches 0 while the rider's farthest glyph is still whole outside the housing (section 5), checked on computed frames (task 3.3) and at 120 Hz on device (spike 18, with a fallback if it still fails).
- [Energy over long sessions] → display link paused in silence, 60 Hz in Low Power Mode, 1 Hz meeting timer, no screen updates when settled; spike 6 with `powermetrics`.
- [`NSMenu` pop-ups (Mode, Hide) from a non-activating panel, drop without activation] → spike 10; fallback to dial rows instead of menus.
- [Undocumented `"AXFullScreen"` attribute] → documented fallback through position and size (R10).
- [Two surfaces double the state rendering to test] → one capture machine (D2); the bar plays its own DESIGN.md Inserted collapse (no Strike in the bar, review).
- [The island meter and the bar meter draw the ribbon in different orders] → recorded as owner decision 20 and in `Design/Brand/README.md` (task 1.4), so the divergence is explicit until the owner unifies them.
- [Hardware Dynamic Island Macs and macOS 27.3 Live Activities] → floating bar there (allowlist, D15); spike 13 decides whether a Live Activity can carry a static gold mark and timer.

## Migration Plan

Greenfield feature, implemented on its own `feature/notch-island` branch after `add-app-scaffold` and the dictation change are merged, then a PR to `develop`. The default "Show Halo in: Automatic" makes the island the surface on notched Macs; rollback without a code change is setting it to Floating bar, and the code-level rollback is reverting the merge. No user data, migrations or new permissions. After the change is applied: archive it so `openspec/specs/notch-island/spec.md` exists, and keep `DESIGN.md` and `tokens.json` in step (task group 1).

## Open Questions

Each can be answered later without changing the spec, the approach or the task breakdown; all have a working default:

1. `releaseMs` semantics (12.3): the 1/e constant (default, as the bar) or time to silence.
2. Strike hold default after the A/B (spike 12): 240 ms or 90 ms. The setting exists either way.
3. Haptic pattern after the hardware A/B: `.generic` (default) or `.alignment`.
4. Whether a drop action ships in v1 (owner decision 14; default off, in which case group 9 is skipped).
5. The hardware Dynamic Island path after spike 13.
6. **(review 2)** A dictation paused for a long time (`paused`, 56/56) stays a brief state by default: it is an open utterance the user returns to, its wings are the only place that says so, covered items stay clickable (4.4c), and a 56 pt wing is the narrowest that holds the frozen timer. If the dictation change allows pauses of many minutes, the owner may give `paused` the same treatment as `meetingPaused` (4.4b) after 10 s.

## References (prototype, reference only)

These live in the session scratchpad and may be deleted at any time. No task reads, runs or depends on them; they record how the design was checked. Root: `/private/tmp/claude-501/-Users-cameronkeith--paradev-projects-notwsprflow/a7855bd6-8353-4468-90d0-3370ca59e796/scratchpad/notch/`.

- Synthesis: `final-spec.md` (revision 2; reproduced below), `fix2/final-spec-v1.md` (revision 1).
- Prototype sources: `proto/*.swift`; render log with measured values: `proto/render-log.txt`.
- Media (dark and light, 21 scenes, 1269 frames per desktop): `proto/media/` (for example `strike.mp4`, `strike-slow-0.25x.mp4`, `strike-dark.gif`, `strike-with-dial-open.mp4`, `c1-hotkey-listening.mp4`, `c8-interrupted-close.mp4`, `c9-fault-freeze.mp4`, `c10-c12-fault-compound.mp4`, `c13-cancel.mp4`, `c16-meeting-settle.mp4`, `v1-v3-v5-hover-open-close.mp4`, `v7-v8-drop.mp4`, `rm-c1-hotkey.mp4`, `rm-v3-open.mp4`).
- Per-state sheets: `proto/sheets/` (`rest`, `peek`, `warming`, `listening`, `listening-no-input`, `paused`, `processing`, `strike`, `fault`, `notice`, `meeting`, `meetingSettled`, `meetingDictation`, `alwaysOn`, `dial-rest`, `dial-capturing`, `dial-meeting`, `drop`, `menubar-crowded`, `menubar-placement`, `legibility-1x`, `hardware-merge`).
- Review strips: `proto/review/` (`strike-strip`, `strike-detail`, `strike-land-strip`, `dialstrike-strip`, `compound-strip`, `hover-strip`, `c13-cancel-land-strip`, `c16-meeting-settle-land-strip`, and others).
- Visual critic crops: `critic/` (`stackA.png`, `stackS.png`, `c1-40L.png`, `cmp0076.png`, `cmpo0048.png`).
- Concepts and research: `concept-horological.md`, `concept-instrument.md`, `concept-liquid.md`, `research-apps.md`, `research-macos.md`, `research-craft.md`, `research-brand.md`.

In the reproduced specification, paths written as `scratchpad/notch/...`, `proto/...`, `sheets/...`, `review/...`, `media/...`, `final/...` or `fix2/...` are relative to that root. **(writer, apply)**

---

## Full specification (final-spec revision 2, reproduced)

### Preamble
Lead motion designer synthesis, 2026-12-01. Status: a design spec for owner review. It does not edit DESIGN.md; section 14 lists the DESIGN.md changes it needs. **Revision 2 (visual-fix pass, same day):** thirteen fixes from the prototype review are folded in. Section 0 lists each one, where it landed, and how it was checked.

**What this answers.** The user asked for "a cool notch animation when I am using it or if I want to interact with it if I drag my mouse into it", using the best animation ideas found online that fit the brand. This spec takes the winning concept, **Complication** (`concept-horological.md`), as the base and adds the judges' recommended ideas from **Instrument** (`concept-instrument.md`) and **Liquid Light** (`concept-liquid.md`). Section 2 resolves every conflict between them explicitly.

**Confidence tags.** These follow the research reports. **[H]** means verified: a primary source, an SDK header, or a measurement on this Mac in this session. **[M]** means one good source or a reasoned inference. **[L]** means unverified: it needs a spike or an owner decision.

**New checks made for this synthesis** (programs in `scratchpad/notch/final/`):

| What | Result | Tag |
|---|---|---|
| Spring settle times, from the analytic model with stiffness = (2π/d)² and damping ratio = 1 − bounce (`springs.py`) | `detent` 0.16/0: 95 % at 121 ms, 99.5 % at 189 ms. `retract` 0.22/0: 166 / 260 ms. `settle` 0.24/0.1: 153 / 209 ms, overshoot 0.152 % (0.23 pt on a 152 pt drop). `morph` 0.28/0: 211 / 331 ms. Note: Complication gave `settle` as "about 170 / 300 ms"; the computed values above replace that. | [H] |
| Content stagger against the drop | At +60 ms the `settle` drop has travelled 49 %; at +100 ms, 78 %; at +140 ms, 92.5 % | [H] |
| Martian Mono and SF Pro widths (`measure.swift`, bundled `MartianMono[wdth,wght].ttf`, wdth 87.5) | MM 12/500: "00:00" 39.0, "0:00:00" 54.6. MM 11/400: "0.38 s" 42.9 (also "12.4 s", tabular), "0:42:10" 50.1, "62%" 21.5, hallmark line 221.7. SF 13 Medium: "Dictate" 44.7, "Couldn't type into Figma." 156.2, "Microphone unavailable" 146.7, "Halo can't type into apps yet" 177.6. SF 12: "No input from MacBook Pro Microphone" 226.3. SF 11 Medium: "Writing" 38.7 | [H] |
| SDK headers (Command Line Tools, macOS 26 SDK) | `AVAudioSinkNode` receiver block "will be called on the realtime thread". `installTap` bufferSize "Supported range is [100, 400] ms". `CADisplayLink.paused` exists. `NSHapticFeedbackPerformanceTimeDrawCompleted` exists. `CIFalseColor` exists. **There is no `AXFullScreen` constant**; only `kAXFullScreenButtonAttribute`. `kAXSecureTextFieldSubrole` exists. | [H] |

Inputs read in full: the three concepts, the three judge verdicts, `research-apps.md`, `research-macos.md`, `research-craft.md`, `research-brand.md` (sections 3 to 10), `DESIGN.md`, `Design/System/tokens.json` (`motion`, `floatingBar`), `Design/Brand/README.md` ("Floating bar glyphs and motion"), and `docs/research/07-macos-integration.md` (always-on VAD policy). No tracked file was edited.

---

### 0. Revision 2: visual-fix log

Prototype: `scratchpad/notch/proto/` (sources, `frames/`, `media/`, `sheets/`, `review/`, `render-log.txt`). Probes and backups for this pass: `scratchpad/notch/fix2/` (`probe.swift`, `probe2.swift`, `icons.swift`, `main.swift` badge solver, `proto-v1-backup/`, `final-spec-v1.md`).

| Fix | What was wrong | What changed | Spec | Evidence | Status |
|---|---|---|---|---|---|
| 1 | Wings covered menu titles and status items ('Help' cut to 'Hel', Halo's own item hidden); always-on and meetingSettled would block them for hours | Free gaps read on every frontmost-app change; long-running wings only where they fit, else the side with room, else the menu bar extra's capture dot; covered items are click-through and the neck sensor shrinks to the housing | 4.4, 4.3, 9.1, R29 | `sheets/menubar-crowded.png` (every C state), `sheets/menubar-placement.png`, render log "Menu bar stress" | Done in the prototype. Bounds without Screen Recording verified on 26.1 [H]; macOS 27 [L, spike 16] |
| 2 | The meter and chamber could not be read at 18 pt | Each lobe draws from the waist outward on both strands; ghost 30 % to 45 %; solid chamber with a pixel-snapped level; ribbon at 60 % while processing | 6, 6.1, 8, 14 | `sheets/legibility-1x.png` (1:1, 2 px blur, pairwise matrix) | State identity passes. Weakest cross-state pair: listening low vs processing 20 % (mark-box delta 10.8 of 255). Processing levels differ from each other only foveally (1.9 to 4.3). Owner must confirm the 60 % ribbon against DESIGN.md "Mark static in gold" |
| 3 | The monochrome Messages icon read as a grey tile or a stop button | `character.cursor.ibeam` in ink-2 is the default; the tray stays for "saving"; the app name stays in the dial and VoiceOver | 6.1, T25, spike 9 | `sheets/listening.png` | Done |
| 4 | Notice and dial content re-laid out while the body animated ('Microphone unavai...', 'Open Settings' sliding 12 pt); per-line head truncation | Content is laid out once at the final B, centred on the notch axis, and revealed by the hull mask; the transcript is head-truncated as one block at a word boundary | rule 6, 6.3, 6.4, spike 2 | `review/compound-strip.png` (frames 10 to 18: title whole, button x constant); `sheets/dial-capturing.png` | Done |
| 5 | Strike with the dial open double-exposed two layouts; controls jumped under the pointer | `contentOut`, then the entrance, never a cross-fade; controls at y_b + 84 in every dial layout (hallmark under the controls); body clicks ignored for 300 ms after a swap | 3.3, 6.3, V6, 7.3 | `review/dialstrike-strip.png`, `media/strike-with-dial-open*.mp4` | Done |
| 6 | A lone 's' (and a lone '0') stayed on the housing edge for 2 to 3 frames | Each rider's opacity follows its visible part, a squared ramp over the last 50 % of its travel; the figure keeps U+2009 but its run is set in SF Pro | 5, 6.1, 7.1 | `review/strike-land-strip.png`, `review/c16-meeting-settle-land-strip.png` | Reduced to a faint ghost (about 16 %) for one frame. A linear ramp, as first specified, still left a 40 % 's'. U+2009 alone does **not** work: Martian Mono has no U+2009 glyph and CoreText falls back to Menlo at full width [H] |
| 7 | The rest peek (36 pt tall) overhung the 34 pt menu bar by 2 pt | The lip drops only to M* (2 pt here) and still grows 4 pt sideways | 3.2, 4.3, V1 | `sheets/peek.png` | Done |
| 8 | 10.5 pt shoulders looked like misregistered boxes | B = W (straight drop) when the content fits the neck; otherwise B ≥ max(floor, W + 24), and each shoulder is 0 or at least 12 pt | 4.3, 6.4, 9.5, R25 | `sheets/fault.png`, `sheets/notice.png` | Done: "Couldn't type" 267 pt is a straight drop at 299; "Microphone unavailable" 311 pt is a 323 flask |
| 9 | The renders cannot prove the hardware merge | Debug overlay of the predicted housing outline, with 1 pt test strokes inside and outside it; a macro-photo test on device; an LCD MacBook Air glow spike | 15 (spikes 14, 15) | `sheets/hardware-merge.png` | Overlay done; the proof needs hardware |
| 10 | Re-paste read as Undo, Start meeting as Share, Stop as Discard | Re-paste `text.insert`; Record meeting `record.circle`; Stop is a labelled "Insert" button; help tags on every icon button | 6.3 | `sheets/dial-rest.png`, `sheets/dial-capturing.png` | Done; the symbols exist on 26.1 [H] |
| 11 | The running timer in ink was the loudest thing in the island | Running timers in ink-2; frozen timers in ink-3; gold-ink only for the struck figure | 6.1, C3 | `sheets/listening.png`, `sheets/paused.png`, `sheets/meeting.png` | Done (matches the bar's ink-2 timer in DESIGN.md) |
| 12 | 7.5 pt badges blurred into a dot | 9 pt badges in the notch only, placed by a solver for 1.5 pt ribbon clearance | 6.1, 14 | `sheets/paused.png`, `sheets/fault.png`, `review/strike-detail.png` row 4 | Done; owner decision |
| 13 | Polish | (a) retracts snap and hide within 1 pt of home; (b) entrance blur 2 pt on group 1, none on group 2; (c) the drop well uses the ink template mark, not `waveform`; (d) the mock menu bar extra shows the capture dot while capturing | 5, 6.2, 7 | `media/c13-cancel.mp4`, `review/hover-strip.png`, `sheets/drop.png`, every capturing sheet | Done |

**(review)** The engineering and brand reviews later changed fixes 1 (when no wing fits, long-running states use the floating bar, not the menu bar extra's dot), 2 (the processing rendition is 60 / 72 %, not a flat 60 %), 3 (the tray glyph is ink-2, not info) and 13b (no entrance blur). The table above is the revision 2 history; the sections it points to carry the current rule. **(review 2)** The third review reopened fixes 1 (a paused meeting now settles off the menu bar, C29), 4 (notice content is laid out at its own width, not B), 5 (a notice replacing the dial keeps the body under the pointer, V11) and 6 (the rider fade reaches 0 before only the last glyph remains, section 5).

**Measurements made for revision 2** (all on this Mac, macOS 26.1 build 25B78, 2026-12-01):

| What | Result | Tag |
|---|---|---|
| Status-item bounds without Screen Recording | `CGPreflightScreenCaptureAccess()` = false. `CGWindowListCopyWindowInfo(.optionOnScreenOnly)` still returned 15 layer-25 windows with `kCGWindowBounds` (x 1016 to 1730, 31 to 164 pt wide, 33 pt tall). `kCGWindowName` was nil for all 15; every owner was "Control Center". Cost: first call 26 ms, then a median of 0.48 ms and a maximum of 15 ms over 20 calls | [H on 26.1]; macOS 27 [L] |
| Frontmost app's menu frames | `AXIsProcessTrusted()` = true. Finder's `kAXMenuBarAttribute` children: 8 menus, x 10 to 397 (Help: x 349, w 48) | [H] |
| Free gaps right now | Left 374 pt (Finder). Right 60 pt: the first status item starts at x 1016 and the housing ends at 956. So even dictation's 56 pt right wing, plus 1 pt overdraw and the 5 pt ear (62 pt), overlaps the first item by 2 pt on this Mac today | [H] |
| U+2009 in Martian Mono 11 | No glyph. CoreText falls back to Menlo-Regular at 6.62 pt (the normal space is 7.15). SF Pro 11 U+2009 is 1.61 pt. "0.38" + SF thin space + "s" = 37.36 pt (was 42.90) | [H] |
| Symbol availability (`CoreGlyphs.bundle/.../name_availability.plist`) | `text.insert` and `tray.and.arrow.down`: macOS 10.15. `record.circle`: 11.0. `character.cursor.ibeam`: 11.3. So `text.insert` is not new in SF Symbols 7, and all four are safe on macOS 26 | [H] |
| 9 pt badge placement | Centre (25.25, 24.00) in the 28 pt mark box: 1.52 pt from the ribbon outline (the 7.5 pt badge had 1.55), with its bottom 1.5 pt above the hull edge | [H, solver] |
| Contrast on black | Ghost at 45 %: 3.11 (mark-light end) / 1.79 (mark-shadow end), was 1.93 / 1.37 at 30 %. Ribbon at 60 %: 4.93 / 2.41. Solid chamber against the 60 % ribbon: 2.65 / 5.40, versus 1.24 / 2.05 for the old 90 % fill under a full ribbon | [H, computed] |
| Notice widths (SF measured) | Need = 12 + 16 + 8 + text + 8 + (label + 20) + 12. "Couldn't type into Figma." + Paste 266.8; "Microphone unavailable" + Open Settings 311.1; "No text field." + Open 222.7; "Couldn't transcribe." + Retry 232.9; "Halo can't type into apps yet" + Fix 271.5; "Halo heard nothing." + Settings 258.9 | [H] |

---

### 1. The idea and the rules

A watch complication never decorates. It sits still until it has something exact to say, and its parts move one axis at a time, landing dead on their mark (a *deadbeat*). Halo's island works the same way:

- **At rest it does not exist.** The hardware notch is the closed case.
- **Capture moves it sideways.** Wings slide out of the housing like drawers, carrying the gold ribbon meter (left) and the destination, then the timer (right).
- **Reaching for it moves it down.** The crown clicks out one detent (a 4 pt peek), then a dial hangs below the menu bar like a flask from the notch's neck.
- **Every dictation ends with the Strike.** Gold settles into the lower chamber at the true rate. When the words are in the field, the latency is struck beside it (**(review 2)** in ink-2, the timer's own ink; the gold is the full chamber and ribbon): the struck figure (**(review)** not called a hallmark, which DESIGN.md reserves for the cartouche with the mark and the place first; owner decision 6). Then the case closes back into the hardware.

Seven rules apply throughout:

1. **Motion carries a reading, or it does not happen** (from Instrument). Every movement encodes state, level, latency, destination or confidence. This is DESIGN.md's "Motion explains state and never decorates" applied strictly.
2. **Deadbeat.** Every spring has bounce 0, except the dial seat, which uses the existing `settle` token (0.152 % overshoot, 0.23 pt on a 152 pt drop: felt, never seen). [H]
3. **Two machines, two axes.** Capture (C) owns the neck: the wings and their content. Reveal (V) owns the body: everything below the menu bar strip. One input never animates both, except the fixed-order compound moves in 7.3.
4. **Crown detents.** The pointer never stretches the island. There are three positions: in, out one detent (peek), out two detents (open).
5. **Drawers, not fades.** Wing content rides out from under the camera housing, locked to the wall. The hardware is the shutter.
6. **Needles do not move when you open the case** (from Instrument). Wing content x positions depend only on C. Dial content y positions depend only on V. Opening the dial never moves the meter or the timer by a pixel. **Content x never depends on the animating width** (revision 2): dial, notice and drop content is laid out once, at its own fixed width (**(review 2)** 299 for the dial and the drop, the measured need for a notice; never B, which changes with C), centred on the notch axis, and the hull mask reveals it. Text never re-truncates and buttons never slide while the body opens or closes. Both halves are tested invariants (section 15, spike 2).
7. **Never takes focus.** The panel is non-activating, never key, and has no text fields.

---

### 2. Conflict resolution log

Every place where the base concept, the grafts and the judges disagree, and what this spec does.

| # | Conflict | Positions | Resolution | Why |
|---|---|---|---|---|
| R1 | Strike hold length | Complication 420 ms; judge 1 about 240; judge 2 250 to 300; judge 3 90 | **240 ms default.** The setting "Show the latency after each dictation" (on) can turn it off, which gives 0 ms (close at T + 90). A/B 90 against 240 on hardware | Two of three judges put it at 240 to 300. 240 ms covers about one reading fixation (mean silent-reading fixation is about 225 to 250 ms; Rayner 1998 [M]), so the figure can be read in one glance. The visible time after insertion drops from 690 ms to 510 ms. |
| R2 | Where the latency figure lives | Wing (Complication, judges 1 and 2); dial only or opt-in (judge 3: "latency is not provenance") | **In the right wing**, **(review 2)** in ink-2 (it was gold-ink), replacing what is already there (the destination glyph or the timer). It is never a new element in an empty slot. It is also shown in the dial hallmark | DESIGN.md's hallmark carries latency ("on this Mac · Parakeet · 0.38 s"), so latency is part of provenance there. **(review)** A bare `0.38 s` has neither the place nor the mark, so it is called "the struck figure", not a hallmark. **(review 2)** Judge 3 was right that latency is not provenance, so the figure is not gold and DESIGN.md's one-line rule is not amended (owner decision 6); the full hallmark with its gold stays in the dial. Judge 3's peripheral-onset concern is met by R1's shorter hold, the in-place swap, and the off setting. |
| R3 | What triggers the Strike | On insertion (Complication); only on AX-verified insertion (Instrument); all judges: verify, with a fallback | **Strike when AX read-back confirms the text, within a 150 ms budget.** If the target cannot be read back (no `AXValue`, a secure field, terminals, many Electron and canvas apps), the result is ambiguous, or the budget expires, strike on paste dispatch ("unverified" is logged; it looks the same). **(review)** Only an unchanged target (character count and caret neighbourhood both unchanged) is a failure ending (D9) | The close only means "your words are in the field" when that is true, it never stalls, and targets that rewrite pasted text never produce a false "Couldn't type". |
| R4 | Meeting width for hours | 72/72 wings for hours (Complication); settle to a 24 pt leading dot at 10 s, default on (judges 2 and 3); optional, default off (judge 1) | **Settle to the dot by default**, under judge 1's condition: it happens only at a state boundary. That means the 10 s mark if the pointer is outside K and no dictation is running, otherwise the next hover-exit or dictation end. The setting "Keep the meeting timer in the notch" (off) keeps 72/72 | Two of three judges. A shrink is an offset, not an abrupt onset. Onsets are what capture attention involuntarily (Yantis and Jonides 1984), so it is the gentler change [M]. Consent stays visible: the gold dot never leaves, the dial says "Recording" with the timer, the menu bar item says "Recording", and VoiceOver says it too. **Owner decision** (section 14), because DESIGN.md's bar has an explicit "Recording" label. |
| R5 | Meeting plus dictation | The ribbon replaces the dot (Complication); the dot stays beside the ribbon (Liquid, judge 1) | **The dot stays.** The left 72 pt wing holds [ribbon next to the housing][dot outside it] | Meeting consent never disappears. Shape (ribbon versus dot) separates the two activities, not color alone. |
| R6 | Always-on (VAD) | Symmetric 56 pt wings; leading only (Instrument, judge 1) | **Leading wing only, 40 pt** (meter), no right wing, no Strike | HIG: "adopt a leading view only" when both views do not make sense. Always-on writes to Halo notes and never inserts by default (`07-macos-integration.md` 4.5) [M]. |
| R7 | Right wing for the first 5 s | Empty during push-to-talk (Complication); the destination (Instrument, all judges) | **The destination, for the first 5 s of every dictation mode** (push-to-talk and latched), then a `quick` cross-fade to the timer | It predicts "typed into Slack" or "saved to Dictations" before the user finishes speaking. A 00:00 to 00:04 timer says little. One rule for all modes is simpler. |
| R8 | Dial shape at rest | Forced 56 pt wings plus a pure drop (Complication); flask (Liquid, all judges) | **A flask for every reveal.** The neck stays at the current capture width (the bare housing at rest) through the menu bar strip, and the body widens only below y = M + 6 | Menu titles and status items beside the notch stay visible and clickable while the dial is open. |
| R9 | Sensor height | H + 4 = 36 pt (Complication); N × M = 34 pt (Liquid, all judges) | **Bottom = min(H + 4, M\*)**, which is 34 pt here, from the peek on and while wings are out. **(review)** At rest the sensor is exactly the housing rect (height H), so it changes no pixel | H + 4 overlaps window title bars by 2 pt on this Mac. An alpha-0.01 strip below the housing at rest would change Tahoe's transparent menu bar by about 2/255. |
| R10 | Full-screen detection | `CGWindowList` heuristic [L] (Complication); the focused window's `AXFullScreen` (Liquid, judges) | **`AXFullScreen`, with a documented fallback.** New finding: the SDK has no `AXFullScreen` constant (only `kAXFullScreenButtonAttribute`), so the string attribute is undocumented [M, widely used by window tools]. Fallback: the focused window's `kAXPositionAttribute` and `kAXSizeAttribute` span the screen width and start at the bottom of the black band | Halo already holds Accessibility. The fallback uses documented attributes only. |
| R11 | When dwell-to-open is off | Full screen only (Complication); also when the menu bar auto-hides (Instrument) | **Both.** Peek still shows; open needs a click | Avoids fighting the system's top-edge reveal (boring.notch #1359). |
| R12 | Peek gate | Speed only, 40/120/300 (Complication); fires after 8 to 17 ms (Liquid); 80 ms plus a direction test (Instrument) | **Complication's 40/120/300 plus a horizontal-sweep filter**: suppress while \|vx\| > 2\|vy\| and speed > 150 pt/s over the last 50 ms. Tuned on recorded traces | Slow sweeps from the menus to the status items cross the notch horizontally. |
| R13 | Retarget method | `presentation().path` (Instrument); analytic sampler (Complication) | **Analytic sampler** | A `CASpringAnimation` on `path` has only a scalar `initialVelocity`, so it loses multi-axis velocity. |
| R14 | Wing widths | 44/56 estimated (Instrument); 52/72 (Liquid); 56/72 measured (Complication) | **56 dictation, 72 meeting, 40 always-on, 24 settled meeting** | Built from measured glyphs with symmetric margins: 39.0 + 2 × 8.5 = 56; 54.6 + 2 × 8.7 = 72. |
| R15 | Retract spring | 0.22 (Complication); 0.24 (Instrument, Liquid, research-craft) | **0.22, bounce 0** | Exits stay faster than both entrances (`settle` 0.24 and `morph` 0.28). No judge objected to the base value. |
| R16 | Peek under Reduce Motion | Skipped (Instrument); 120 ms cross-fade (Complication) | **120 ms cross-fade** | WCAG 2.3.3 counts opacity as not motion, and the acknowledgement is information. |
| R17 | Launch Turnover | Optional (Complication); not in v1 (Instrument, all judges) | **Not in v1** | The Strike is the single signature. |
| R18 | Polish line | Absent (Complication); static 1 pt rule-dark (Liquid, judges 2 and 3) | **Adopted**: static, never animated, never gold | Separates a black dial from black full-screen video, where the offset shadow is invisible. |
| R19 | Dial shadow | A `shadowPath` that follows the keyframes (Complication); static after settle (Liquid) | **Static after settle**: fades in over `quick`, removed at frame 0 of a close | No per-frame shadow work while the body moves. |
| R20 | Round meter line cap | Optional A/B (judge 3); rejected (judges 1 and 2) | **Rejected**: butt caps, as `brand.py` | Round caps would change the brand stills. |
| R21 | Meter display link in silence | Skip writes (Complication); pause the link and wake it from the audio thread (Instrument, all judges) | **Pause after 300 ms of silence; wake on the gate-open edge.** New engineering findings: an atomic flag cannot wake a paused link by itself, and `installTap` buffers are 100 to 400 ms (SDK). So levels come from an `AVAudioSinkNode` (realtime) block, and the wake goes through a Mach semaphore (section 12.3) | This gives true stillness in silence and keeps mic-to-pixel latency within 45 ms. |
| R22 | Meter frame-rate cap | Low Power Mode only (Complication); also on battery (Instrument) | **120 Hz default, 60 Hz in Low Power Mode.** A battery-only cap waits for the energy spike | DESIGN.md says 120 Hz; Low Power Mode is explicit user intent. |
| R23 | Dial hit-testing | Toggle `ignoresMouseEvents` on every move (Complication option B); resize the panel (option A) | **Two rectangle panels that take mouse events** (neck sensor and body panel), resized at discrete moments. **(review)** The body panel hosts the dial's `NSHostingView` itself, clipped by a keyframed mask, so its buttons receive their clicks (D6). Option B is the fallback | The flask's bounding box covers menu bar items beside the neck, so option A cannot work. Option B costs a monitor event per move. A hit panel separate from the hosting view could never deliver a click to a SwiftUI button in another window. |
| R24 | Drag-in scope and collar | In v1, collar ±24 pt and down to H + 28 (Complication); deferred (Liquid) | **Fully specified; ships only if a drop action is in scope** (owner decision). The collar stays inside the menu bar strip | An H + 28 collar would sit over browser tab bars, which accept drops (the boring.notch #1758 class of bug). |
| R25 | Notice width | 299 (Complication); 320 (DESIGN.md bar notice) | **Revision 2: B = W (a straight drop) when the copy fits the neck; otherwise a flask of at least max(320, W + 24)** (4.3) | 320 still matches the DESIGN.md card at rest. Under a 56/56 neck a 320 body left 10.5 pt shoulders that read as misregistered boxes; most notices fit 299 anyway (9.5). |
| R29 | Wings over menu bar items (revision 2) | Not addressed | **Free-gap placement** (4.4): brief states keep their widths but are click-through over covered items, and the neck sensor shrinks to the housing; long-running states use a wing only where it fits, else the side with room, else **(review)** the floating bar with its label (never the menu bar extra's dot alone) | Menus and status items fill right up to the notch on real Macs; a 40 or 24 pt wing that covers them for hours is not acceptable. A monochrome dot looks the same as a dictation capture dot, and DESIGN.md requires an explicit "Recording" label for consent. |
| R26 | Dial content stagger | +100 / +140 ms (Complication); +50 / +90 (Instrument); 40 to 60 ms (research-craft) | **+60 ms (`lead`) and +100 ms** | The drop is 49 % and 78 % down at those times (computed), and the hull mask clips content anyway. |
| R27 | "Rec" label (Liquid) | | **Rejected** | DESIGN.md asks for the explicit word; it appears in the dial, the menu and VoiceOver (R4). |
| R28 | Liquid secondary motion (belly, meniscus, flow fronts, pointer-following bead) | | **Rejected** (all three judges) | It carries no state, contradicts "Cut, not poured", and the bead needs a display link while hovering. |

---

### 3. State machine

#### 3.1 Diagram

The island is the product of two concurrent machines: capture (top region) and reveal (bottom region). Its shape is a pure function of the pair.

```mermaid
stateDiagram-v2
    direction LR
    state Island {
        [*] --> rest
        rest --> warming : hotkey, model cold
        rest --> listening : hotkey
        warming --> listening : model ready
        listening --> paused : pause
        paused --> listening : resume
        listening --> processing : release, work over 150 ms
        paused --> processing : stop
        listening --> strike : release, done within 150 ms
        processing --> strike : text landed, verified or unverifiable
        processing --> listening : hotkey, next utterance
        strike --> rest : hold 240 ms then land 180 ms
        strike --> alwaysOn : land, always-on still enabled
        strike --> listening : hotkey during hold or land
        listening --> rest : cancel, or nothing heard
        warming --> fault : model failed
        listening --> fault : microphone lost
        processing --> fault : not inserted, failed, or no field
        rest --> fault : hotkey without mic or Accessibility
        fault --> rest : notice ends
        fault --> listening : hotkey or Retry
        rest --> alwaysOn : always-on enabled
        alwaysOn --> rest : always-on disabled
        alwaysOn --> listening : hotkey
        rest --> meeting : meeting starts
        meeting --> meetingSettled : 10 s at a state boundary
        meeting --> meetingDictation : hotkey
        meetingSettled --> meetingDictation : hotkey
        meetingDictation --> meetingSettled : inserted, hold, land
        meeting --> meetingPaused : pause recording
        meetingSettled --> meetingPaused : pause recording
        meetingDictation --> meetingPaused : pause
        meetingPaused --> meeting : resume (timer shown)
        meetingPaused --> meetingSettled : resume (settled)
        meetingPaused --> meetingPaused : 10 s at a state boundary, settles (C29)
        meetingPaused --> rest : stop
        meeting --> rest : stop
        meetingSettled --> rest : stop
        rest --> hidden : Hide
        hidden --> rest : unhide or timeout
        --
        [*] --> closed
        closed --> peek : peek gate passes
        peek --> closed : 100 ms outside sensor
        peek --> open : dwell 300 ms, rest, or click
        closed --> open : click or Show Halo controls
        open --> closed : outside K for 240 ms, click outside, Esc if pinned
        closed --> drop : content drag reaches collar
        peek --> drop : content drag reaches collar
        drop --> closed : dropped or drag left
        closed --> notice : fault or background event
        peek --> notice : fault or background event
        open --> notice : fault, content swaps in place
        notice --> closed : 4 s unhovered, or outside K for 240 ms
    }
```

Notes on the diagram:

- `listening` has two substates, `hold` (push-to-talk) and `latched` (toggle, hands-free). They differ only in the dial's controls and copy.
- **No input** (digital silence) is a reading inside `listening`, not a state (6.1).
- `hidden` can be entered from any capture state. Capture keeps running while hidden, and the menu bar dot carries the signal.
- `strike` lands into the **standing state**: `rest`, `alwaysOn`, or (for `meetingDictation`) `meetingSettled` or `meeting`.
- **(review)** `meetingPaused` is the meeting recording paused (the meeting dial's Pause, or Pause during `meetingDictation`, which pauses the dictation with the recording). Nothing is listening, so nothing is gold (6.1). Resume returns to the meeting state it came from; a dictation paused with it resumes as `meetingDictation`. Whether a dictation inside a meeting can be paused on its own is the dictation change's call (D3 input 1); this machine only needs the pause events. **(review 2)** A pause can last as long as the meeting, so `meetingPaused` is a long-running state (4.4b): reached from `meeting` or `meetingDictation` it keeps 72/72 only until the first state boundary 10 s after the pause (the same rule as R4's settle), then settles to the `meetingSettled` placement (C29), unless "Keep the meeting timer in the notch" is on and both sides fit. Resume from a settled paused meeting returns to `meetingSettled`, or to `meetingDictation` (C18's shape) if a dictation was paused with it.

#### 3.2 Composition: shape = f(C, V)

- **Neck** (owned by C): left and right wing widths `wL`, `wR` from the C table (6.1). Neck width `W = N + 2 + wL + wR`. Height H.
- **Body** (owned by V): present only for `open`, `drop` and `notice`. Body width B follows the rule in 4.3: B = W when the content fits the neck, otherwise a flask whose shoulders are each 0 or at least 12 pt. The body's top edge is at `y_b = M + s` (s = 6 pt shoulder) in **every** state, even when `B = W` and the shoulders collapse to zero length. That fixed origin is what keeps dial content still when C changes (rule 6).
- **Peek** (V): adds min(4, M\* − H) below the whole neck, which is 2 pt on this Mac, so the lip never passes the bottom of the menu bar strip (the rule R9 already applies to the sensor). When C = `rest` it also adds 4 pt beside the housing (lip 195 × 34 on this Mac). Where M\* − H < 4, the lip grows sideways only by the full 4 pt.

#### 3.3 Precedence and invariants

1. **Capture never waits for reveal.** A hotkey reaches the neck in the same frame, whatever V is doing.
2. **Reveal never changes capture.** Hover, open and drag never start, stop or pause dictation. Only explicit dial buttons and shortcuts do.
3. **V precedence:** `drop` > `notice` (when it arrives) > pointer `open` > `peek` > `closed`. A notice that arrives while the dial is open replaces the dial content in place: the old rows leave over `contentOut`, then the new rows enter. Two layouts are never cross-faded (V6). **(review 2)** The body keeps the dial's height while the pointer is in the part of the body below the notice's 56 pt (where the dial's controls were), so a pointer resting on Insert is still over the island, not over the window below; it shrinks to 56 on `retract` once the pointer leaves that part (V11). Body clicks are ignored for 300 ms after the swap.
4. **Width never changes while the user speaks** (DESIGN.md). The only exception is the timer passing 59:59 (56 to 72, once).
5. **Never key, never activates Halo, never moves focus** (9.6).

---

### 4. Geometry

#### 4.1 Inputs (never hard-coded)

Recompute all of these on `NSApplication.didChangeScreenParametersNotification`, on wake and on an active-Space change.

| Symbol | Definition | This Mac |
|---|---|---|
| N | `auxiliaryTopRightArea.minX − auxiliaryTopLeftArea.maxX` (not `frame.midX`, which is 0.5 pt off) | 185 pt (x 771 to 956) [H] |
| H | `safeAreaInsets.top` | 32 [H] |
| M | `frame.maxY − visibleFrame.maxY` (the menu bar strip) | 34 [H] |
| M\* | `M` if the menu bar is visible; `H + 2` if it auto-hides (detected as `M < H`) | 34 [M] |
| | **(review)** `M < H` also covers a built-in display that is not the main display while "Displays have separate Spaces" is off (no menu bar there, M = 0). macOS 26 has four auto-hide modes (Always, On Desktop Only, In Full Screen Only, Never); whether `visibleFrame` changes for each, and whether `didChangeScreenParametersNotification` fires when the desktop/app condition toggles, is unverified [L, spike 1]. For any configuration the spike shows cannot be detected, Halo treats the menu bar as auto-hiding there: open is click-only and the peek is clamped at H + 2 | |
| Ear e | concave top fillet, constant in every state | 5 pt [L to M, fitted to bezel art] |
| Wing radius b | bottom corner of the neck | 10 pt [L to M] |
| Shoulder s | concave fillet where the neck meets the body, lying entirely in y ∈ [M, M + 6] | 6 pt |
| Body radii | top outer corner 8 (lg), bottom 12 (xl, the largest radius in Halo) | |
| Mark m | `clamp(H − 12, 14, 18)`; use the island only if H ≥ 20 (and the model is allowed, D15). **(review)** Geometry: the optical small master (`halo-mark-small.svg`, `brand.py` `SMALL`), which DESIGN.md requires from 14 to 32 pt; the meter masks, the chamber and the badge solver all use its centerline | 18 pt |

#### 4.2 One path family, fixed element count

There is one generator, `IslandPath.make(wL:wR:peek:bodyWidth:bodyHeight:)`. It returns a closed path that is mirrored about the notch centre. Each side is: ear, neck wall, wing bottom corner, neck bottom edge, shoulder fillet, body top edge, body top corner, body wall, body bottom corner, then the bottom edge. When a part is absent, it is still emitted as a zero-length curve, so Core Animation can interpolate any two islands. `CAShapeLayer.h` says paths with different element counts give "undefined" results [H].

- Fill `#000000` (the `island-hull` colour token, **(review)**), opaque. No glass, no Lydite. The panel uses `appearance = .darkAqua`, so the dark tokens apply in both system appearances.
- The hull overdraws the housing by 1 pt per side.
- **Content mask:** the island path minus the housing rect (even-odd). Pixels under the housing are invisible to the eye but appear in captures, so nothing is drawn there [H].
- **Shadow:** none on the neck (hardware casts none). The body gets DESIGN.md's bar shadow (0 6 20 at 18 %, plus 0 1 2 at 12 %) as a static `shadowPath`, set once the body has settled and faded in over `quick`.
- **Polish line:** a static 1 pt inside stroke, rule-dark `#2c322f`, along the body's bottom edge and bottom corners only. It appears with the shadow and never animates. Under Increase Contrast it becomes a full keyline in border-hc-dark `#8c928f` around the body below y = M (never along the housing or the screen edge). **(review)** At 1.60:1 on black the polish line is accepted as subtle: it is a hint against black video, not a control boundary (owner decision 21); the Increase Contrast keyline (6.62:1) is the boundary for anyone who needs one.

#### 4.3 Sizes (this Mac: N 185, H 32, M 34)

| Island | wL / wR | Body | Bounds (W × total height) |
|---|---|---|---|
| rest | none drawn | | nothing visible |
| peek (C = rest) | 4 / 4 | lip 2 pt down (clamped to M\*) | 195 × 34 |
| listening, warming, paused, processing, strike, fault | 56 / 56 | | 299 × 32 (309 at the top edge with ears) |
| alwaysOn | 40 / 0, or 0 / 40, else the floating bar (4.4) | | 227 × 32, one wing, only where it fits a known free gap |
| meeting, meetingDictation, meetingPaused from `meeting` or `meetingDictation` until it settles (**(review 2)** C29) | 72 / 72 | | 331 × 32 |
| meetingSettled, meetingPaused from `meetingSettled` or once settled (C29) | 24 / 0, or 0 / 24, else the floating bar (4.4) | | 211 × 32, one wing, only where it fits a known free gap |
| dial open, C = rest, with last dictation | 0 / 0 (neck 187) | 299 × 152 below y_b = 40 | 299 × 192, flask |
| dial open, C = rest, no last dictation | 0 / 0 | 299 × 124 | 299 × 164, flask |
| dial open while capturing | 56 / 56 | 299 × 124 | 299 × 164, shoulders collapsed (a straight drop) |
| dial open, meeting (72) | 72 / 72 | 331 × 124 (content 299, centred) | 331 × 164, straight drop |
| dial open, meetingSettled | 24 / 0 | 299 × 124 | 299 × 164, asymmetric shoulders (32 / 56) |
| notice | current neck | B × 56, B by the rule below (**(review 2)** kept at the dial's height while the pointer is below the notice rows after a V11 swap) | 320 × 96 at rest; 299 × 96 (straight drop) under 56/56 when the copy fits; 323 × 96 for "Microphone unavailable" under 56/56 |
| drop | current neck | 299 × 76 | 299 × 116, flask |

**Body width B (revision 2, fix 8).** Let *need* be the width the content needs: 299 for the dial and the drop (content 275 plus the 12 pt insets), and the measured width for a notice (9.5). If *need* fits the neck centred on the notch axis, that is `need ≤ 2 × min(N/2 + 1 + wL, N/2 + 1 + wR)`, then **B = W**: a straight drop with no shoulders. Otherwise `B = max(need, floor, W + 24)`, where *floor* is 320 for a notice and 299 for the dial and the drop. If centring then leaves either shoulder between 0 and 12 pt (an asymmetric neck), B grows until that shoulder is 12. A shoulder is therefore 0 or at least 12 pt. It is never the 10.5 pt ledge where a convex r8 corner and a concave r6 fillet inside 10 pt looked lumpy. On a 15 inch Air at default scale (N = 156 [M]) the dial while capturing (W 270) gets B = 299 (14.5 pt shoulders) instead of the old 280 (5 pt). Content is always laid out at its own width, centred on the notch axis (rule 6), and the body may be wider than the content (the 331 meeting neck holds 299 of content). **(review 2)** For a notice, "its own width" is its measured *need*, not B: B changes with C while a notice is open (320 at rest, 299 under 56/56, 331 under 72/72, 320 under 24/0), and the body retargets with the neck, but the notice's content, including its trailing button, never moves.

**Wing content placement** (measured glyphs):

- **Right wing 56.** The timer `00:00` is 39.0 pt plus 8.5 pt margins. The latency figure `0.38 s` (MM 11, with an SF Pro thin space, 6.1) is 37.4 pt plus 9.3 pt margins. The destination glyph is 16 pt, centred.
- **Right wing 72.** `0:00:00` is 54.6 pt plus 8.7 pt margins.
- **Left wing 56.** The 18 pt mark (12.8 pt wide) is centred.
- **Left wing 72, meeting dictation.** The group [mark 12.8][gap 10][dot 8] is centred, with the mark next to the housing.
- **Left wing 24.** The 8 pt dot is centred.
- **Left wing 40, always-on.** The mark is centred.
- Content is centred in its wing and rides with the wall (5.3).

#### 4.4 Menu bar coverage (revision 2, fix 1)

App menus and status items fill right up to the notch on a real Mac. In the prototype the 72 pt meeting wings cut "Help" to "Hel" and covered Halo's own status item, and the neck sensor (9.1) blocked clicks on whatever the wings covered. On this Mac today the right free gap is 60 pt, so even the 56 pt dictation wing overlaps the first status item by 2 pt (section 0) [H].

**(a) Reading the free gap on each side.**

- **When:** on `NSWorkspace.didActivateApplicationNotification` (the frontmost app changes), on entering any capture state, on screen-parameter changes, and every 5 s only while a long-running wing is shown (status items can appear at any time). The cost is about 0.5 ms per read (section 0) [H].
- **Left:** `AXUIElementCreateApplication(frontmost pid)`, then `kAXMenuBarAttribute`, then its `kAXChildrenAttribute`, then each child's `kAXPositionAttribute` and `kAXSizeAttribute` (global, top-left origin). `leftMaxX` is the largest right edge left of the housing. Halo already holds Accessibility [H on 26.1]. **(review)** The read goes through the `AXReader` (D14: off the main actor, 0.1 s messaging timeout); an error or timeout makes the left side unknown.
- **Right:** `CGWindowListCopyWindowInfo(.optionOnScreenOnly, kCGNullWindowID)`, windows at layer 25 (`kCGStatusWindowLevel`) whose bounds sit in the menu bar strip of the island's screen. Only `kCGWindowBounds` is read. It comes back **without Screen Recording permission** on 26.1 (names do not, and Halo never reads them) [H on 26.1]; macOS 27 is unverified [L, spike 16]. **(writer, apply)** If these bounds are unavailable (macOS 27 is reported to draw the whole menu bar as one window), the side's gap is treated as 0, so long-running wings never cover items they cannot see (design.md D8).
- **(review) Validity.** The right-side read counts only if Halo's own status item frame (`NSStatusItem.button.window.frame`) appears among the layer-25 bounds **and** no layer-25 window spans the housing. One menu-bar-wide window, zero layer-25 windows, or Halo's own item missing all make the right side **unknown**. **(review 2)** "Appears" means: Halo's frame converted from Cocoa bottom-left to global top-left coordinates, matching a bound within 1 pt on x and on width, height ignored (D8; unmeasured on 26.x, task 6.2). Without this test a missing read would find nothing right of the housing and report the whole screen edge as free. Third-party reports say per-item windows are already not attributable to their owning app (SaneBar `docs/NOTCH_MOVE_LIMITATION.md`; Peekaboo debug notes showing 0 windows for a third-party item's PID on 26.1) [M].
- **(review) Menus right of the notch.** On notched Macs, app menus that do not fit left of the housing continue on its right [M, widely reported, not re-verified this session]. So `rightMinX` = the minimum of the valid status bounds and the left edges of AX menu children whose minX ≥ housing.maxX.
- **(review) Coordinates.** AX frames and `kCGWindowBounds` are global, top-left origin, relative to the primary display. Both are converted to the island screen's coordinates and filtered to that screen's menu bar rect before use.
- `gapL = housing.minX − leftMaxX`; `gapR = rightMinX − housing.maxX`. An unknown side has gap 0.
- A wing of width w **fits** a gap if `1 + w + e ≤ gap` (the overdraw plus the 5 pt ear).

**(b) Placement.**

- **Brief states** (`warming`, `listening`, `paused`, `processing`, `strike`, `fault`, `meetingDictation`, and the first 10 s of `meeting`) keep their widths, even over items. They last seconds, and the user is looking at them. But see (c).
- **Long-running states** (`alwaysOn`, `meetingSettled`, `meeting` held at 72/72 by "Keep the meeting timer in the notch", and **(review 2)** `meetingPaused`, which can last as long as the meeting: from its first state boundary 10 s after the pause it takes the `meetingSettled` placement, C29) may only use a wing that fits:
  1. the leading wing (left), if it fits a known `gapL`;
  2. otherwise the same wing on the trailing side, content centred in it, if it fits a known `gapR`;
  3. otherwise **(review)** the hull stays hidden and the DESIGN.md floating bar shows the state with its label ("Recording" for a meeting, "Listening" for always-on). The menu bar extra still shows its capture dot, but the dot alone never carries a long-running capture: it looks the same as a dictation capture dot, and DESIGN.md requires an explicit "Recording" label so consent is never ambiguous.
  A kept 72/72 meeting (or paused meeting) needs both sides to fit, otherwise it takes the `meetingSettled` placement. **(review 2)** A paused dictation (`paused`) stays brief (Open Question 6).
- **Re-placement** happens only at a state boundary or when the frontmost app changes, never mid-utterance, and at most once per 2 s (hysteresis) [L, tune]. The old wing retracts on `retract` and the new one opens on `morph`. Under Reduce Motion it is a 120 ms cross-fade.
- **Consent safety (review).** Because step 3 is the floating bar, consent never depends on Halo's own status item being visible, so Halo does not test that visibility at all. An earlier draft detected a hidden item from its window frame intersecting the housing or from `occlusionState` lacking `.visible`; Apple Developer Forums thread 836113 (opened June 2026, Apple engineer reply July 2026, still open August 2026, FB23349447) reports that `statusItem.button?.window?.occlusionState.contains(.visible)` no longer reflects a hidden status item on macOS 27, and the frame test was never verified. A wing on a known-free side is enough even when the item is hidden (the gold dot or meter is in the island).

**(c) Click-through over menu items.** The canvas panel never takes mouse events (9.1), so the wings are already click-through. What blocked covered items was the neck sensor, which spans the full neck while wings are out. **While any wing (with its ear) overlaps a menu or status-item frame, the neck sensor shrinks to the housing on that side.** **(review)** A side whose frames are unknown (macOS 27, no Accessibility, an AX timeout, an invalid window-list read) counts as overlapped, so during every dictation the sensor is the housing on that side and clicks reach any item a wing might cover. The housing still peeks and opens the dial; clicks on covered items reach them. The sensor resizes in the same frame as the capture change or gap re-read that causes it.

**(d) Prototype.** `sheets/menubar-crowded.png` renders every C state on a menu bar whose menus reach the notch, with 9 status items (Halo's extra nearest the notch), and draws the sensor (cyan) and the covered items (red). `sheets/menubar-placement.png` shows the long-running placements on a normal, a left-crowded and a fully crowded bar, plus the brief states that cover "Help" on the normal bar.

---

### 5. Motion tokens

Canonical values are given as SwiftUI `.spring(duration:bounce:)`. The island hull and the wing content run on Core Animation with **identical** parameters: `CASpringAnimation(perceptualDuration:bounce:)`, sampled analytically into keyframes (13.2). The mapping is stiffness = (2π/duration)², damping ratio = 1 − bounce, mass 1. It is verified against Apple's `Spring` example (research-craft 3.1) and against `CASpringAnimation` on this Mac (Complication `spring.swift`) [H].

| Token | SwiftUI | Core Animation | 95 % / 99.5 % | Use | Status |
|---|---|---|---|---|---|
| `morph` | `.spring(duration: 0.28, bounce: 0)` | perceptual 0.28, bounce 0 | 211 / 331 ms | wings out (hotkey), neck width changes | existing |
| `settle` | `.spring(duration: 0.24, bounce: 0.1)` (= response 0.24, dampingFraction 0.9) | perceptual 0.24, bounce 0.1 | 153 / 209 ms; overshoot 0.152 % | body drops (dial, notice, drop) | existing |
| `detent` | `.spring(duration: 0.16, bounce: 0)` | 0.16, 0 | 121 / 189 ms | peek lip in and out | NEW |
| `retract` | `.spring(duration: 0.22, bounce: 0)` | 0.22, 0 | 166 / 260 ms | body up, wings in on cancel or stop, meeting settle, height retargets. Snaps and hides once within 1 pt of home, so no edge crawls along the housing (revision 2) | NEW |
| `wingsLead` | `.spring(duration: 0.24, bounce: 0)` | 0.24, 0 | 181 / 284 ms | wings leading a compound open from rest (7.3) | NEW (alias of `retract`'s shape at `settle`'s duration) |
| `land` | `.timingCurve(0.2, 0, 0, 1, duration: 0.18)` | `CAMediaTimingFunction(controlPoints: 0.2, 0, 0, 1)`, 0.18 s | | wings into the housing after the Strike | existing |
| `stamp` | `.timingCurve(0.2, 0, 0, 1, duration: 0.09)`, scale 1.04 to 1.0 | same | | Strike figure, badges, drop acceptance, dial hallmark | existing |
| `quick` | `.timingCurve(0.2, 0, 0, 1, duration: 0.14)` | same | | colour and label cross-fades, shadow fade-in, dial content 2 pt rise | existing |
| `drawOn` | 220 ms ease-out on `strokeEnd` | same | | mark draws on at the hotkey | existing |
| `wind` | 120 ms ease-out on `strokeEnd` to 1 | same | | at key release the ribbon draws to full gold | NEW |
| `hold` | 240 ms, nothing moves | | | the Strike hold (setting) | NEW |
| `lead` | 60 ms | | | stagger in compound moves; content group 1 | NEW |
| `contentOut` | `.timingCurve(0.2, 0, 0, 1, duration: 0.10)`, opacity only | | | dial content leaving | NEW |
| `reduceMotionFade` | `.timingCurve(0.2, 0, 0, 1, duration: 0.12)`, opacity only | `CATransition` fade 0.12 | | every Reduce Motion variant | existing |

**Dial content entrance**, as a SwiftUI custom `Transition`:

- opacity 0 to 1 over `quick`;
- y +2 pt to 0 over `quick` (**(review)** the bar's own 2 pt rise in DESIGN.md Motion; it was 6 pt on `settle`);
- **(review) no blur.** Revision 2 had a 2 pt blur on group 1 (after 3 pt read as smear on 11 to 14 pt text). Rule 1 says motion carries a reading or does not happen, and the blur carried none while being the only offscreen effect in the system, so it is removed. The hull drop already says "opening"; the content only needs to arrive.

There is no scale and never `scale(0)`. There are two groups: +60 ms (`lead`) and +100 ms.

**Exit:** `contentOut` from frame 0, with no rise, scale or blur.

**Riders on the way in** (revision 2, fix 6; **(review 2)** zero point moved). During `land` and `retract`, each piece of wing content (mark, dot, timer, figure, destination glyph) fades as it goes under the housing: `opacity = clamp((d − g) / (0.5 × (d₀ − g)), 0, 1)²`, where d is the distance from the housing edge to the rider's outer edge (the edge farthest from the housing), d₀ that distance when the move began, and g the width of the rider's farthest glyph (for a single-glyph rider such as the mark, the dot or the destination glyph, its whole width). A rider is fully opaque for the first half of its travel to the zero point and **reaches 0 while its farthest glyph is still whole outside the housing**, so no frame can show a lone or partial final glyph. Revision 2's ramp, `clamp(d / (0.5 × d₀), 0, 1)²`, measured d to the outer edge with no glyph term, so a trailing 's' was still partly drawn when the rest of the rider was under the housing (about 16 % for a frame in `review/strike-land-strip.png`; a linear ramp left 40 %). Multi-glyph riders (timer, figure) still visibly slide under the housing; single glyphs are gone as they reach it. Task 3.3 checks every computed frame; spike 18 checks the device at 120 Hz, and if a fragment is still visible there the zero point moves outward by one more glyph and is re-checked.

---

### 6. Per-state specification

Colours are dark tokens on `#000000`. Contrast on black is from research-brand 3.5 [H]:

| Token | Value | Contrast on black |
|---|---|---|
| ink | `#e6ebe8` | 17.41 |
| ink-2 | `#acb3af` | 9.82 |
| ink-3 | `#8c928f` | 6.62 |
| gold-ink | `#cfb077` | 10.13 |
| mark matte | `#e4c98c` to `#9e763e` | 13.03 / 5.11 |
| warning | `#f7803f` | 8.11 |
| error | `#ee7181` | 7.31 |
| info | `#7cb0e5` | 9.20 |
| inlay sunken | `#202522` | 1.35 (review) |
| sidebar-selection-dark (dial button hover, **(review 2)**; was control-pressed-dark `#262b28`, 1.08:1 against the inlay) | `#323734` | 1.73; 1.28 against the inlay |
| rule | `#2c322f` | 1.60 (review) |
| border-hc-dark | `#8c928f` | 6.62 |
| graphite-dark | `#6a706d` | 4.15 (review) |
| ghost (undrawn ribbon) at 45 % | `#675a3f` to `#47351c` | 3.11 / 1.79 |
| lit ribbon while processing, **(review)** mark-light at 60 %, mark-shadow at 72 % | `#897954` to `#72552d` | 4.93 / 3.05 |

**Revision 2 (fix 2b, 2c).** The undrawn ribbon is **45 %** on black (it was 30 %: 1.93 / 1.37). At 30 % the undrawn part vanished at 18 pt, so a partial meter read as a broken fragment or a gold slash. At 45 % the whole figure 8 always reads, and gold only carries the level. While processing, the lit ribbon steps back (still gold) and the chamber is solid mark-light.

**(review) Processing ribbon clamp.** A uniform 60 % put the mark-shadow stop at `#5f4725`, 2.41:1 on black, below DESIGN.md's "every stop is 3:1 or better on its ground". The shadow stop needs at least 72 % (3.05:1), so the processing rendition is mark-light at 60 % and mark-shadow at 72 %. Re-checked: the solid chamber's level edge contrasts 2.65:1 with the ribbon's light end (unchanged) and 4.27:1 with its shadow end (5.40:1 at 60 %), against 1.24 / 2.05 for the old 90 % fill under a full ribbon [H, computed with `contrast.py`'s formulas, rechecked in review].

**(review) The ghost is context, with measurable floors.** The 45 % ghost's mark-shadow stop (1.79:1) is below 3:1. It is accepted as a sub-3:1 context stop (owner decision 3), with floors that tests check: at least 3:1 at the mark-light stop and at least 1.75:1 at the mark-shadow stop on `island-hull`, and at least 90 % correct state identity in spike 17. "The whole figure 8 reads" means those floors, not more.

#### 6.1 Capture states (neck)

| C state | wL / wR | Left wing | Right wing | Gold? | Display link |
|---|---|---|---|---|---|
| `rest` | 0 / 0, hull hidden | | | no | none |
| `warming` | 56 / 56 | mark draws on to the model-load fraction (determinate) | destination (below) | yes: audio is pre-armed | yes |
| `listening` (`hold`, `latched`) | 56 / 56 | live ribbon meter: `strokeEnd` masks, upper lobe low band, lower lobe high band, 15 ms attack, 120 ms release. **Each lobe draws from the waist outward on both of its strands at once** (two masks per lobe, both at the lobe's level), so every frame keeps the hourglass silhouette over the 45 % ghost (revision 2, fix 2a). **(review)** This differs from `brand.py` `meter()`, which the bar uses (each lobe traversed in sequence: one strand to the apex, then the other back to the waist); owner decision 20 | 0 to 5 s: **destination**. **(review 2)** The focused-element read is asynchronous (D14), so the destination starts **pending**: the right wing rides out empty and the glyph cross-fades in over `quick` when the read returns (usually within the wing's `morph`). If the read times out or is unknown, the wing stays empty until the timer at 5 s, because neither glyph can be claimed, and VoiceOver says "Listening". The glyphs: `character.cursor.ibeam`, 16 pt, ink-2, when a text field was focused at the hotkey (the app name is in the dial and VoiceOver), or `tray.and.arrow.down` in **ink-2** if none was (**(review)** DESIGN.md tints a state glyph only with a label beside it; in the wing the shape carries the meaning, and the info colour stays on the notice and the dial). After 5 s: timer `00:05` in MM 12 Medium, **ink-2** (fix 11). Digits swap with no animation | yes | yes, paused after 300 ms of silence |
| `listening` + **no input** (level below −60 dBFS for 2.5 s) | 56 / 56 | meter (resting) | `mic.slash` in **ink-2** (**(review)** not warning: no label sits beside it in the wing; the dial's status row keeps warning with its ink label), swapped over `quick`. It clears on the first sample above the gate | yes (left only) | paused |
| `alwaysOn` | 40 / 0 where it fits a known gap, else 0 / 40, else the floating bar (4.4) | live meter | none | yes | yes, paused in silence |
| `paused` | 56 / 56 | gold cross-fades to the static ink-3 mark; a **9 pt** ink-2 pause badge stamps in at the mark's lower right | timer frozen, ink-2 to ink-3 (`quick`) | no | stopped |
| `processing` (shown only after 150 ms) | 56 / 56 | `wind` to full gold; when processing shows (+150 ms) the ribbon steps to the **processing rendition** (mark-light 60 %, mark-shadow 72 %, review) over `quick` (still gold), and the lower chamber fills with **solid** mark-light. Its flat level line is snapped to the device pixel, so the edge stays crisp. The level rises linearly from 0 to 0.95 over the model's estimate (measured real-time factor × audio length) and holds at 0.95 if the estimate is exceeded. It never creeps and never loops | frozen timer, or the destination glyph if under 5 s, in ink-2 | yes | none: one `CABasicAnimation` |
| `strike` | 56 / 56 | chamber completes to 1.0 and the ribbon returns to 100 % (90 ms) | **latency figure** (the struck figure) `0.38 s`, MM 11 Regular, **(review 2)** ink-2 (the ink of the timer it replaces; it was gold-ink), stamped. **(review)** Not in `meetingDictation` endings (C19: the right wing belongs to the meeting timer). The space is U+2009 in an SF Pro 11 run (1.61 pt): Martian Mono has no U+2009 glyph, and CoreText's fallback is Menlo at 6.62 pt, which still reads as two tokens [H]. 37.4 pt wide. Format: `0.38 s` under 10 s, `12.4 s` under 100 s, `m:ss` above | yes (the full chamber and ribbon only) | none |
| `fault` | 56 / 56 | gold to ink-3 (`quick`) after the 90 ms freeze beat; a **9 pt** semantic badge stamps in: warning `exclamationmark.triangle.fill`, or error `xmark.octagon.fill` with the glyph in on-error-dark `#101412` | empty (fades out over `quick`) | no | none |
| `meeting` | 72 / 72 | solid 8 pt gold-ink dot, no pulse | `0:00:00`, MM 12 Medium, ink-2, 1 Hz | dot only | none (1 Hz text) |
| `meetingSettled` | 24 / 0 where it fits a known gap, else 0 / 24, else the floating bar with "Recording" (4.4) | the same dot | none | dot only | none, fully static |
| `meetingDictation` | 72 / 72 | [live ribbon][dot] | meeting timer continues | yes | yes |
| `meetingPaused` **(review)** | 72 / 72 from `meeting` or `meetingDictation` until its first state boundary 10 s after the pause, then (**(review 2)**, C29) the `meetingSettled` placement; the `meetingSettled` placement from `meetingSettled` | the dot turns gold → ink-3 over `quick` and a **9 pt** ink-2 pause badge stamps in at its lower right (placed by the badge solver, task 4.4); after a paused dictation, [static ink-3 mark][ink-3 dot], badge on the mark | timer frozen in ink-3 (72/72 only) | no | none |
| `hidden` | hull hidden; the panel stays ordered in | | | menu bar dot (monochrome) | none |

**Destination glyph (revision 2, fix 3).** The default is the SF Symbol `character.cursor.ibeam` in ink-2 (available since macOS 11.3 [H]) for every app, with the app name in the dial ("Into Slack") and in VoiceOver. "Saving to Dictations" keeps `tray.and.arrow.down`, in ink-2 (**(review)**; it was info). The earlier plan, a monochrome app icon (`CIColorControls` saturation 0, then `CIFalseColor`), failed in the prototype: at 16 pt the Messages icon became a grey rounded square that read as a stop button or a blank tile in every listening, peek and dial frame, because the squircle background swamps the glyph. App icons come back only if a version with the squircle masked off passes the 16-of-20 test (spike 9).

**Badges (revision 2, fix 12).** In the notch the pause and fault badges are 9 pt (owner decision; the bar's 28 pt well keeps 7.5 pt). H = 32 has the room. The centre is (25.25, 24.00) in the 28 pt mark box, found by a solver: 1.52 pt clear of the ribbon outline and 1.5 pt above the hull's bottom edge [H].

**Gold audit.** Gold appears only in `warming`, `listening`, `alwaysOn`, `processing`, `strike` (the completed chamber and full ribbon; **(review 2)** not the struck figure, owner decision 6), the meeting dot while recording, and the dial hallmark. The processing ribbon (60 / 72 %) is still gold. It never appears in `paused` or **(review)** `meetingPaused`, on the struck figure, on peek, on hover, on dial controls (including Dictate, Insert), on the polish line or keylines, on faults, on notices, on the drop well, or on the destination glyph. [H against DESIGN.md's one-line rule]

#### 6.2 Reveal states (body)

| V state | Body (this Mac) | Content | Motion in / out |
|---|---|---|---|
| `closed` | none | | |
| `peek` | 4 pt lip under the neck (and beside the housing at rest) | none: a pure shape (the crown's first detent) | `detent` / `detent` |
| `open` | 6.3 | the dial | `settle`; content +60 / +100 ms / `contentOut` from frame 0, with `retract` from frame 0 |
| `drop` | 299 × 76 | one 56 pt drop well: `#202522` inlay, radius 8, the 16 pt ink template mark (never `waveform`, the competitor trope 13.3 rejects) and a verb in SF 13 Medium ink ("Transcribe", "Ask Halo"); or "Halo can't open this" in ink-2 with no well | `settle` / `retract`; on accept the well stamps, then `retract` |
| `notice` | 320 × 56 | 9.5 | `settle` / `retract` |

#### 6.3 The dial (crown position 2)

The inset is 12, and content is always laid out at 299 (content width 275), centred on the notch axis, whatever the neck (rule 6). Because the inset is 12 or more, the concentric rule lets children use their role radii: buttons md 6, inlays lg 8, hallmark xs 2. Rows start at y_b + 8.

**Revision 2 (fix 5): the controls row is at y_b + 84 in every dial layout**, so a layout swap never moves a button out from under the pointer. The hallmark moved under the controls, and the meeting layout keeps its text row.

| Row | Height | At rest (C = rest) | While capturing (`listening`, `paused`, `processing`) | Meeting (any meeting state) |
|---|---|---|---|---|
| status | 16 | left "Last dictation" SF 11 ink-2; right `14:02` MM 11 ink-3 | left state label SF 13 Medium ink ("Listening", "Paused", "Writing"); right destination "Into Slack" SF 11 ink-2, or `62%` MM 11 ink-2 while Writing (the same number the lobe shows). With no input, the whole row is `mic.slash` (warning) plus "No input from MacBook Pro Microphone" SF 12 ink (226.3 pt; fits) | left "Recording" SF 13 Medium ink; right `0:42:10` MM 11 ink-2 |
| gap | 8 | | | |
| text | 40 | the last dictation, SF 14/20 ink, two lines, tail-truncated (human words: SF Pro, never New York). With no last dictation, or with "Show last dictation in the notch" off: the user's chord, "Hold Option-Space to dictate", SF 14 ink-2 | live partial transcript if the engine streams one. Provisional words in ink-3, settled words in ink (confidence shown as ink weight, never colour). **Head-truncated as one block**: whole words are dropped from the start until the transcript fits two lines, with one leading ellipsis. Never truncate line by line (that produced "...n? I want everyone"). Empty if not streaming | the meeting note's title SF 14 ink, then "Notes are saving on this Mac" SF 12 ink-2 [owner review: copy] |
| gap | 12 | | | |
| controls | 28 (top at y_b + 84) | `Dictate` (graphite-dark `#6a706d`, on-graphite label, md 6), then 28 pt icon buttons on `#202522`, 4 pt apart: Re-paste (`text.insert`), Copy (`doc.on.doc`), Record meeting (`record.circle`), Mode ▾ (Push-to-talk, Toggle, Hands-free, Always-on), Hide ▾ (1 hour, until next launch, while presenting). Measured: 73 + 8 + 156 = 237 ≤ 275 | Pause or Resume, **Insert** (a labelled graphite button, 56 pt; it was a bare `stop.fill`, which read as Discard), Cancel, Hide | Pause or Resume recording, Stop recording (`stop.fill`: here it means stop), Open note, Hide |
| gap | 8 | | (absent) | (absent) |
| hallmark | 20 | chamfered xs 2 cartouche on `#202522`, 1 pt deboss at 10 %, 14 pt matte mark, 8 pt gap, "on this Mac · Parakeet · 0.38 s" MM 11 gold-ink (thin space as 6.1; fits 275). Only with a last dictation | (absent) | (absent) |
| bottom | 12 | | | |
| **body height** | | **152** (124 with no last dictation) | **124** | **124** |

Icon meanings (fix 10). The old Re-paste glyph (`arrow.uturn.backward`) read as Undo, Start meeting (`person.2`) as Share, and Stop (`stop.fill`) as Discard. The replacements were rendered at real size against alternatives (`doc.on.clipboard`, `list.clipboard`, `calendar.badge.plus`, `person.wave.2`, `arrow.down.to.line`, `return`, `checkmark`) in `fix2/icons.png`. `doc.on.clipboard` was not chosen because it sits next to Copy's `doc.on.doc`. All chosen symbols exist on macOS 26 (`text.insert` since 10.15, `record.circle` since 11.0) [H, system symbol availability list]. Glyph recognisability is still [M]: no user test yet.

Rules:

- Buttons are never gold.
- **(review 2)** Hover must be visible without gold: the hovered icon button's glyph goes from ink-2 (7.28:1 on the inlay) to ink, and its fill from the `#202522` inlay to sidebar-selection-dark `#323734` (1.28:1 against the inlay; ink on it 10.06:1); a labelled graphite button uses graphite-hover. The swap is instant (no scale, no animation beyond `quick`). Revision 2 used control-pressed-dark `#262b28`, which is 1.08:1 against the inlay with the glyph unchanged, so no hovered button could be told apart (`review/hover-strip.png` frames 12 to 15). rule-dark `#2c322f` was not chosen because its token role forbids it as a fill. The hover fill gets a contrast pair in task 1.3 and is part of owner decision 21. **(review)** The hovered control comes from an `.activeAlways` tracking area on the body panel's hosting view, not SwiftUI `onHover` (D7).
- **(review) Boundaries.** The `#202522` inlay is 1.35:1 on black, so it is not a control boundary; each icon button is identified by its glyph (ink-2, 9.82:1), and the inlay and its hover fill are an affordance only (owner decision 21). Under Increase Contrast each icon button gains a 1 pt border-hc-dark stroke (6.62:1). Labelled buttons (Dictate, Insert) are graphite-dark, 4.15:1.
- Every button has a verb label for VoiceOver and a help tag (tooltip) with the same words: "Paste last dictation again", "Copy last dictation", "Record a meeting", "Insert now", "Stop recording". **(review)** Halo is never the active app, and AppKit shows tooltips for an inactive app only when the window sets `allowsToolTipsWhenApplicationIsInactive = true` (`NSWindow.h`, macOS 26 SDK [H]); the body panel sets it.
- **After any layout swap, clicks in the body are ignored for 300 ms** (the pointer may now rest on a different button).
- Every action also exists in the menu bar menu, because the dial cannot take keyboard focus. **(review)** Each action also has an assignable global shortcut slot; the slots this change adds are **unbound by default** (default global chords for about ten actions would collide with other apps), and chords the dictation change already defines (the dictation hotkey, Pause on Option-Space) are unchanged. The exception is "Show Halo controls", which opens the dial without the pointer and ships bound to a default chord chosen with the dictation change's hotkeys so it does not collide with them.
- The Dictate button's help tag and VoiceOver hint carry the user's chord ("Start dictation, Option-Space").
- Nothing in the dial scrolls.
- "Show last dictation in the notch" is a setting, on by default. The top centre of the screen is visible to people nearby (Liquid's privacy point).

#### 6.4 Notice (9.5 has the copy fit)

Layout:

- Body B × 56 (B by the rule in 4.3: a straight drop when the copy fits the neck, otherwise a flask with shoulders of at least 12 pt; 320 at rest). Inset 12.
- The content is laid out **once**, **(review 2)** at its measured need (9.5), centred on the notch axis, independent of B, and revealed by the hull mask. It does not re-lay out while the body animates or when B changes with C (a hotkey, a meeting settle, the 59:59 step while the notice is open), so the title never re-truncates and the button never slides. Revision 2 laid it out "at the final B", which moved the trailing button whenever C changed B.
- **(review 2)** When the notice replaces an open dial (V11), the body keeps the dial's height while the pointer is below the notice rows, then shrinks to 56 (3.3 rule 3).
- 16 pt semantic glyph (DESIGN.md's canonical glyph for its role: warning `exclamationmark.triangle.fill`, error `xmark.octagon.fill`, info `info.circle.fill`, in the role's tint, beside the ink title), then an 8 pt gap.
- Text column: title SF 13 Medium ink, detail SF 12 ink-2. One line each, tail-truncated.
- One trailing action button (28 pt, md 6). It is graphite if it is the primary action, otherwise an ink label on an inlay.

Lifetime:

- 4 s; the countdown pauses while the pointer is in K.
- Once hovered, the notice closes 240 ms after the pointer leaves K.
- Never gold.

---

### 7. Transitions

Every row gives the shape motion, the content motion and the Reduce Motion (RM) variant. "Rides" means the content's `transform.translation.x` uses the same sampled keyframes as its wall.

#### 7.1 Capture edges (horizontal; neck only)

| # | From → to | Trigger | Shape | Content | RM variant | Interruptible by |
|---|---|---|---|---|---|---|
| C1 | `rest` → `listening` / `warming` | hotkey | wings 0 → 56, `morph`. Pre-built keyframes, committed and flushed in the hotkey handler (**(review 2)**, D4), so the first wing pixel is within two frames | the mark rides out; `drawOn` from frame 0 (`warming`: draw follows the load fraction). **(review 2)** The destination is pending: the right wing rides out empty and the glyph cross-fades in over `quick` when the focus read returns, or stays empty on timeout (6.1) | the final shape fades in over `reduceMotionFade`; the mark fades in over 120 ms; no travel | release (continues on to processing or strike); cancel (retargets in with velocity) |
| C2 | `warming` → `listening` | model ready | none | the determinate draw completes; the meter takes over `strokeEnd` with its 15 ms attack, with no seam | same | |
| C3 | `listening` ↔ `paused` | Pause / Resume (button, Option-Space) | none | gold ↔ ink-3 over `quick`; badge `stamp` in, or out over `quick`; timer ink-2 ↔ ink-3. On resume the meter restarts from 0 | badge over a 120 ms fade, no scale | either way, any time |
| C4 | `listening` → `processing` | release or Stop; work over 150 ms | none | `wind` 120 ms; from +150 ms the ribbon steps to the processing rendition (60 / 72 %) over `quick` and the solid chamber fills (linear, real estimate) | `wind` is instant; no fill; the right wing shows "Writing" SF 11 Medium ink (38.7 pt) | text lands (C6); fault (C9); hotkey (C7) |
| C5 | `listening` → `strike` | release, done within 150 ms | none | `wind` (120), then chamber completion (90), back to back | instant full chamber | hotkey |
| C6 | `processing` → `strike` | verified or unverifiable insertion (R3) | none | chamber completes and the ribbon returns to 100 % in 90 ms ease-out; the figure replaces the frozen timer or destination **instantly**, scaled 1.04 → 1.0 over `stamp` | instant swap, no scale | hotkey |
| C7 | `processing` → `listening` | hotkey (next utterance; the earlier job still inserts, in order) | none | the chamber clears over `quick`; the meter goes live; the right wing resets to the new destination | same, opacity only | |
| C8 | `strike` → standing state | after `hold` 240 ms (0 if the setting is off) | wings 56 → 0, `land` 180 ms. The hull is hidden on the next frame. To `alwaysOn`: 56/56 → 40/0, `land` | mark and figure ride into the housing (the hardware swallows the gold); each fades with its visible part (5), so no lone glyph is left on the housing edge | `hold`, then the island fades out over 120 ms | hotkey: the close is cancelled and retargeted outward **with its current velocity**; state becomes `listening` |
| C9 | `listening` / `warming` / `processing` → `fault` | mic lost, model failed, not inserted, transcription failed, no field | none | **freeze**: the fill animation is removed at its presentation value (no completion). After +90 ms (one `stamp` beat): gold → ink-3 over `quick`, badge `stamp`; V is forced to `notice` | the freeze is unchanged; the badge fades over 120 ms | hotkey (C11) |
| C9b | `processing` → `fault(info)` | no text field: words saved to Dictations | none | the chamber **completes** (the transcription did succeed), then gold → ink-3 and the info notice drops. There is no latency figure (nothing landed in a field) | as C9 | |
| C10 | `rest` → `fault` | hotkey with mic unavailable or Accessibility missing | wings 0 → 56, `wingsLead`; the notice body follows at +`lead` (7.3) | the ink-3 mark and badge ride out; no gold is ever drawn | one 120 ms fade to the final shape | |
| C11 | `fault` → `listening` | hotkey or Retry | none | badge out over `quick`; ribbon `drawOn`; the notice retracts (V) | fades | |
| C12 | `fault` → `rest` | the notice ends | compound close (7.3): body `retract`, then wings `land` at +60 ms | ride in, fading with the visible part | one 120 ms fade out | hotkey |
| C13 | `listening` / `paused` / `warming` → `rest` | cancel (Esc), or VAD found no speech | wings 56 → 0, `retract`, snapped home within 1 pt | the ribbon fades over `quick` while riding in; **no fill**. If no input was detected during the utterance, a "Halo heard nothing." notice follows | fade out over 120 ms | hotkey |
| C14 | `paused` → `processing` | Stop | none | ink-3 → static gold over `quick`, then C4's fill | **(review)** ink-3 → static full gold over a 120 ms opacity fade; no fill; the right wing shows "Writing" (as C4 RM) | text lands (C6); fault (C9); hotkey (C7) |
| C15 | `rest` → `meeting` | meeting starts (consent given) | wings 0 → 72, `morph` | dot and `0:00:00` ride out | fade | |
| C16 | `meeting` → `meetingSettled` | 10 s at a state boundary (R4) | 72/72 → 24/0, `retract` (or the placement in 4.4) | the timer rides into the housing, fading with its visible part; the dot rides to the centre of its 24 pt wing | 120 ms cross-fade | hotkey, hover |
| C17 | `meeting` → `meetingDictation` | hotkey | none (already 72) | the dot slides outward within the wing (`morph`, 13 pt); the ribbon draws on next to the housing | the ribbon fades in; **(review)** the dot cross-fades between its two positions over 120 ms (no travel) | |
| C18 | `meetingSettled` → `meetingDictation` | hotkey | 24/0 → 72/72, `morph` | as C17, and the timer rides out | fade | |
| C19 | `meetingDictation` → `meetingSettled` (or `meeting` if the setting keeps the timer, or if under 10 s) | inserted | after the chamber completes and `hold`: 72/72 → 24/0 with `land`. There is no latency figure, because the right wing belongs to the meeting (the timer is unchanged; spec requirement "Meeting presentation") | the ribbon cross-fades out over `quick`; the dot slides back | fade | hotkey |
| C20 | any meeting state → `rest` | Stop meeting | → 0, `retract` | ride in; no Strike (saving a meeting is not an insertion) | fade | |
| C21 | `rest` ↔ `alwaysOn` | setting toggled | 0 ↔ 40/0, `morph` in, `retract` out | ride | fade | |
| C22 | `alwaysOn` → `listening` | hotkey | 40/0 → 56/56, `morph` | the destination rides out on the right | fade | |
| C23 | `listening` 0 to 5 s → 5 s | time | none | destination → timer, `quick` cross-fade, no travel | same | |
| C24 | timer passes 59:59 | time | 56 → 72, `morph` (**(review)**: a neck width change, not an exit) | the timer re-centres with the wall | fade | |
| C25 | any → `hidden` / back | Hide, or presenting detected | none | the whole island fades over `quick` (hiding is a preference, not an event) | same | |
| C26 **(review)** | `meeting` / `meetingSettled` → `meetingPaused` | Pause recording (dial, menu, shortcut) | none (placement kept) | the dot gold → ink-3 over `quick`; the 9 pt pause badge `stamp`s in; the timer (if shown) freezes and dims ink-2 → ink-3 over `quick` | dot colour and badge over a 120 ms fade, no scale | resume (C27), stop (C20) |
| C27 **(review)** | `meetingPaused` → `meeting` / `meetingSettled` / `meetingDictation` | Resume | none | badge out over `quick`; ink-3 → gold over `quick`; the timer resumes in ink-2; a paused dictation's meter restarts from 0 | 120 ms fade | pause (C26), stop (C20) |
| C28 **(review)** | `meetingDictation` → `meetingPaused` | Pause | none (72/72 until C29) | the ribbon and dot go gold → ink-3 over `quick`; the badge `stamp`s on the mark; the timer freezes ink-3 | 120 ms fade | resume (C27), stop (C20) |
| C29 **(review 2)** | `meetingPaused` at 72/72 → `meetingPaused` in the `meetingSettled` placement | the first state boundary 10 s after the pause (as R4), unless "Keep the meeting timer in the notch" is on and both sides fit | 72/72 → 24/0, `retract` (or the placement in 4.4, including the floating bar) | the frozen timer and any paused mark ride into the housing, fading with their visible part; the ink-3 dot with its badge rides to the centre of its 24 pt wing | 120 ms cross-fade | hotkey (pause stays; the dictation change decides what a hotkey does while the recording is paused), resume (C27), stop (C20) |

#### 7.2 Reveal edges (vertical; body only)

| # | From → to | Shape | Content | Haptic | RM variant |
|---|---|---|---|---|---|
| V1 | `closed` → `peek` | 4 pt sideways and min(4, M\* − H) down (2 pt here), `detent`, from the frame the gate fires. The lip never passes y = M\*. **(review 2)** While open is click-only (full screen, full screen unknown, or an auto-hiding menu bar, 9.2), the surface behind the notch may be the black band, where a black lip is invisible, so the lip carries the static 1 pt rule-dark polish line (4.2) along its lower edge and corners; it moves with the lip and never animates by itself, and it is removed at once if the full-screen read returns false | none | none | 120 ms cross-fade between the two shapes (with the polish line when click-only) |
| V2 | `peek` → `closed` | 4 → 0, `detent` | | | fade |
| V3 | `peek` → `open` (hover) | body height 0 → full **and** body width W → B together on `settle`, a single drop that widens below the shoulder | groups at +60 / +100 ms | one `.generic` at commit, only when C is not capturing | 120 ms cross-fade; content opacity only |
| V4 | `closed` → `open` (click, shortcut) | as V3 | as V3 | none (a click is already felt) | as V3 |
| V5 | `open` → `closed` | full → 0, `retract` from frame 0, snapped home within 1 pt | `contentOut` from frame 0, so content is gone before the edge passes it; shadow and polish line removed at frame 0 | | fade out over 120 ms |
| V6 | `open` → `open` (content change: Dictate pressed 152 → 124; the Strike 124 → 152; Record meeting 152 → 124) | height retargets on `retract` from frame 0 | the old rows leave over `contentOut` (100 ms); **only then** do the new rows enter (groups at +0 and +40 ms). Two different layouts are never cross-faded. The controls row stays at y_b + 84, so the pointer stays on the row. Body clicks are ignored for 300 ms after the swap | | **(review)** the two hull heights cross-fade over 120 ms; the old rows cut out, the new rows fade in over 120 ms |
| V7 | `closed` / `peek` → `drop` | → 76, `settle` | well | none | fade |
| V8 | `drop` → `closed` | `retract`. If accepted, the well stamps first | | | fade |
| V9 | any → `notice` | → 56, `settle`. From `processing`, it starts after C9's +90 ms freeze beat | notice rows | none | fade |
| V10 | `notice` → `closed` | `retract` after 4 s (paused while in K), or 240 ms after leaving K once seen | | | fade |
| V11 | `open` ↔ `notice` / `drop` | width and height retarget on `retract`. **(review 2)** From `open` to `notice`, the height stays at the dial's while the pointer is in the body below the notice's 56 pt rows (where the controls were), and retargets to 56 on `retract` once it leaves that part; the content is top-anchored at y_b + 8, so it does not move when the body shrinks | `contentOut`, then the new content's entrance, as V6. Body clicks are ignored for 300 ms after the swap (`acceptsClicks`, D6) | | fade |

#### 7.3 Compound moves (both axes): last in, first out

Only these move both axes. They always run in a fixed order: the lid, then the drawer; close in reverse.

- **Opening when C = `rest` and the opener also starts capture** (C10: `rest` → `fault` with a notice): wings lead on `wingsLead`, the body follows at +`lead` (60 ms) on `settle`.
- **Closing to C = `rest`** (C12, and C8 while V = `notice`): the body leads on `retract`, the wings follow at +60 ms on `land`.
- **Hover open at rest is not compound.** The flask keeps the neck at the housing width, so it is a pure drop (V3).
- **Strike while the dial is open** (the pointer is in the dial at T; revision 2, fix 5): the dial stays open. At T the capturing rows leave over `contentOut` while the body grows 124 → 152 on `retract` (it grows below the controls only). At T + 100 the rest rows enter (status and last dictation at +0, controls and hallmark at +40, the hallmark `stamp`s). The controls row never moves, so a pointer resting on Insert is still on the controls row (now over Dictate), and body clicks are ignored for 300 ms. After `hold` the wings land into the housing above the body; the shoulders form as the neck narrows.
- A hotkey during any compound move retargets only the neck.

#### 7.4 Interruption rules

1. Every edge can be interrupted at any frame. The next animation starts from the analytic position **and velocity** at `CACurrentMediaTime()` (13.2). Nothing jumps or restarts from zero.
2. Capture edges own the neck; reveal edges own the body. A hover change queues its body change to the next frame instead of fighting a hotkey animation.
3. A pointer-driven close is cancelled by re-entry during its grace period, or during the close animation itself (retarget back open; no restart).
4. Not interruptible: the 90 ms chamber top-off (it reports a fact) and C9's 90 ms freeze beat.

---

### 8. The signature moment: the Strike

DESIGN.md's one authored moment is "Your voice draws the mark ... gold settles into the lower chamber ... a hallmark stamps in". It asks that "every later dictation repeats the moment in miniature". The Strike is that miniature, played on the hardware.

| t (ms from key release) | What happens | Token |
|---|---|---|
| 0 | The meter stops; both lobes **wind** to full gold from their current draw | `wind` 120 ms |
| 150 | If the text has not landed, the ribbon steps to the processing rendition (60 / 72 %) and the solid lower chamber starts filling from the bottom: a crisp flat level line at the true rate | `quick`; linear, real estimate |
| P | Paste dispatched. AX read-back starts (budget 150 ms; skipped for targets that cannot be read back) | |
| T = verified, unverifiable, or P + 150 | **The Strike**, all in one frame: the chamber tops off, the ribbon returns to full gold, and the right-wing glyph is replaced by the measured latency (release → P, e.g. `0.38 s`) in ink-2 (**(review 2)**; it was gold-ink), stamped 1.04 → 1.0 | `stamp` 90 ms |
| T + 90 to T + 330 | Hold: gold ribbon, full chamber, ink-2 figure. Nothing moves | `hold` 240 ms |
| T + 330 | **The case closes.** The wings slide into the housing carrying the mark and the figure, which fade with their visible part, and land dead on the hardware outline with no recoil | `land` 180 ms |
| T + 510 | Rest. The notch is just a notch again | |

**Three endings, readable from the corner of the eye** (from Instrument):

| Ending | When | What you see | VoiceOver |
|---|---|---|---|
| **Strike** (success) | insertion verified, or verification unavailable | the chamber completes, the figure stamps, the case closes into the hardware | "Text inserted into Slack, 0.38 seconds" |
| **Freeze** (failure) | read-back shows the target unchanged (D9, review), paste failed, transcription failed, mic lost | the fill **freezes** at its last true level; after 90 ms the gold leaves and a notice drops below. It never closes into the hardware | "Couldn't type into Figma, copied instead" (high priority) |
| **Retract** (cancel or empty) | Esc, or nothing heard | no fill; the ribbon fades while the wings retract | "Dictation cancelled" |

The "no text field" case (C9b) is a completed transcription that went to Dictations. The chamber completes, but there is no figure and no close into the hardware: an info notice drops instead. The destination glyph predicted this from the first frames (as soon as the focus read returned, **(review 2)**).

**Why it is unmistakably Halo.** The hourglass really does fill below the waist at the true rate. The proof is a real number, the struck figure (**(review 2)** in ink-2; the gold is the full chamber, and the provenance hallmark stays in the dial). The island disappears **into the hardware** instead of fading. Every competitor uses waveform bars and bouncy springs (research-apps 1, 2.5).

**Rules:**

- No checkmark, no toast, no sound.
- `hold` is a setting ("Show the latency after each dictation", on). Off closes at T + 90.
- A hotkey during the hold or the close retargets outward with velocity.
- **(review)** The Strike is the island's ending only. When the floating bar is the surface it plays its own DESIGN.md Inserted collapse (the bar's behaviour is a non-goal here). A Strike in the bar would be a new owner decision and a task in the dictation/bar change.
- **(review)** Inside a meeting (`meetingDictation`) the chamber completes but no figure appears (C19).

---

### 9. Hover and drag-in mechanics

#### 9.1 Windows and hit zones

There are three non-activating panels. All are `[.borderless, .nonactivatingPanel]`, level 27, ordered in once with `orderFrontRegardless()`.

| Panel | Rect | Takes mouse events | Purpose |
|---|---|---|---|
| **Canvas** | fixed: the largest dial plus a 24 pt shadow margin | never (`ignoresMouseEvents = true`) | draws the hull, its shadow and the wing content (CA layers only; **(review)** the dial's `NSHostingView` is in the body panel). It never resizes per frame |
| **Neck sensor** | x: the housing at rest; the full neck while wings are out, **except on a side where a wing covers a menu bar item or the items are unknown (4.4c), where it shrinks to the housing** so covered items stay clickable. y: **(review)** 0 to H at rest (exactly the housing rect, so it changes no pixel); 0 to `min(H + 4, M*)` (34 here) from the peek on and while wings are out. Fill black at alpha 0.01 (imperceptible), so the window server routes events to it (NotchDrop uses 0.001, MIT) [M; spike on macOS 27] | yes | hover entry, click-to-open, click-to-close, drop collar |
| **Body panel** **(review)** | the final body rect below y = M, set once per reveal (the union of the old and new rects during a V6 or V11 retarget; **(review 2)** reduced to the new rect when a shrinking retarget reaches its perceptual duration, so an area the hull has left stops swallowing clicks over the window below) | only from the open spring's perceptual duration until frame 0 of a close, while V ∈ {`open`, `drop`, `notice`} | hosts the dial, notice and drop `NSHostingView` subclass (`acceptsFirstMouse = true`, `.darkAqua`, `allowsToolTipsWhenApplicationIsInactive = true`), ordered above the canvas. Its content is clipped by a mask layer driven by the hull body's keyframes, so content is revealed exactly as the hull is (rule 6) and its buttons receive their own clicks |

Hit-switch timing:

- The neck sensor resizes in the same frame as a capture change or a free-gap re-read (4.4).
- The body panel is ordered in at frame 0 of an open (its content must be visible from the first content group) but takes mouse events only from the open spring's perceptual duration (0.24 s), not its settling time (WWDC23 10158).
- At frame 0 of a close the body panel stops taking mouse events (`ignoresMouseEvents = true`), so clicks pass through at once; it is ordered out once `contentOut` has finished. **(review 2)** In the same frame the hosting view's `acceptsClicks` flag goes false (D6), so a click the window server had already routed to the panel does nothing.
- Corner slop (the area between a 12 pt corner and its bounding box) is at most 31 pt² per corner, and it lies over window content below the menu bar [M].
- Fallback, if the body panel's ordering or masking misbehaves: Complication's option B, which moves the hosting view back into the canvas and toggles the canvas's `ignoresMouseEvents` on every `mouseMoved` from the point-in-path test (R23).

Tracking and zones:

- **Tracking:** an `NSTrackingArea` on the neck sensor with `[.mouseEnteredAndExited, .mouseMoved, .activeAlways, .inVisibleRect]`. `.activeAlways` fires "regardless of first-responder status, window status, or application status" [H].
- **Keep zone K:** the island's current bounds inflated by 10 pt left, right and below (spatial hysteresis).
- **Monitors:** global plus local `mouseMoved`, `leftMouseDown` and `rightMouseDown` monitors, installed at peek and removed at close. They need no Accessibility permission for mouse events (Apple doc) [H]. At rest only the tracking area exists. **(review)** No key monitor is used; Esc is handled only for a pinned dial (D16).
- **(review) Open menu check:** when the peek gate fires, Halo reads `CGWindowListCopyWindowInfo` bounds once and looks for an on-screen window at layer 101 (`kCGPopUpMenuWindowLevel`, `CGWindowLevel.h` [H]); bounds only, which need no Screen Recording on 26.1 [M, spike 5 and 16 on 27]. It also checks `NSEvent.pressedMouseButtons`.

#### 9.2 Gates (times from the first enter event; all values tunable)

| Gate | Rule | Source |
|---|---|---|
| **Sweep filter** (blocks peek) | over the last 50 ms of `mouseMoved` samples: \|vx\| > 2\|vy\| **and** speed > 150 pt/s. It is re-tested on every move | Instrument, Liquid [L, tune] |
| **Peek** | not a sweep, and either (a) in the sensor for **40 ms** with a speed EMA (last 3 samples) under **300 pt/s**, or (b) continuously in the sensor for **120 ms** | Complication. A 1,500 pt/s pass crosses 185 pt in 123 ms (computed) |
| **Open** | (a) **300 ms** continuous presence in sensor ∪ island; or (b) the pointer comes to rest (under 30 pt/s for 100 ms) after the peek has shown for at least 80 ms; or (c) a **click** in the sensor or on the wings | boring.notch and Atoll 300 ms dwell (GPL, values only); rest-commit from research-craft 6.2; click-to-open from boring.notch #1408 |
| **Click only** | dwell (a) and rest (b) are disabled when the focused window is full screen (R10), when full screen is **unknown** because the AX read has not returned or timed out (**(review)**, D14), or when the menu bar auto-hides (`M < H`, or an auto-hide mode spike 1 shows cannot be detected). Peek still shows | R11 |
| **Peek exit grace** | 100 ms | NotchKit (MIT), boring.notch |
| **Open exit grace** | 240 ms after leaving K | longer than `retract`'s 95 % time (166 ms) |
| **Top-edge retention** | an exit while the pointer is within 1.5 pt of the screen top and within K's x range is held. Poll `NSEvent.mouseLocation` every 80 ms; close only after **two consecutive** outside samples | Atoll #444, #457, #943 (GPL, technique re-implemented from the description) |
| **Re-open cooldown** | 400 ms after a pointer-driven close, during which hover cannot open (a click still can) | temporal hysteresis |
| **Click toggle** | a click on the neck strip of an open island closes it | NotchDrop (MIT) |
| **Click outside** | closes at once (the global monitor; the click still reaches its target) | NotchDrop, research-macos 4.4 |
| **Button guard** | no peek or open while `NSEvent.pressedMouseButtons != 0` (except a content drag); no close while a button is held inside the island | NotchDrop |
| **Menu guard** | **(review)** if the open menu check (9.1) finds a pop-up menu window on screen when the peek gate fires, or a button is pressed, there is no peek and no hover-open until the pointer has once dropped below y = H + 24. An earlier draft watched for a mouse-down in the menu bar strip, which needs a monitor at rest, which the spec forbids. No undocumented menu-tracking notification is used | Complication [M]; spike 5 |

All gates live in a pure `HoverGate` value type with an injected clock. It is unit-tested against recorded pointer traces. **Acceptance target:** zero false opens and at most one false peek per 10 minutes, over 30 minutes of logged normal menu bar use (spike 5).

#### 9.3 Drag-in (ships only if a drop action is in scope, R24)

1. A global `leftMouseDown` records `NSPasteboard(name: .drag).changeCount`. During `leftMouseDragged`, a **changed** drag pasteboard holding file URL, URL or string types marks a content drag. Window drags and selections are ignored. (boring.notch `DragDetector.swift` technique, GPL-3.0: described, not copied.) **(review)** macOS has been adding paste-access prompts for programmatic pasteboard reads [M, not re-verified this session]; spike 10 confirms on 26.x and 27.x that reading the drag pasteboard's `changeCount` and types raises no alert. Group 9 is off by default, so this does not block.
2. While a content drag is live, the neck sensor grows into a **drop collar**: housing ± 24 pt, inside the menu bar strip only (y 0 to M\*). It is registered for `.fileURL`, `.URL` and `.string`, and shrinks on mouse up.
3. When the drag pointer is within 96 pt of the collar, V shows `peek`.
4. `draggingEntered` on the collar opens `drop` with the verb for the dragged type. Unsupported types show "Halo can't open this" and the drop is refused.
5. Accepting a drop never activates Halo [M; spike with Finder, Safari text, Photos].
6. If no drop action is in scope, no dragged types are registered, and drags never wake the notch.

#### 9.4 Haptic

`NSHapticFeedbackManager.defaultPerformer.perform(.generic, performanceTime: .drawCompleted)` fires once, when a **hover** commits to `open` (the crown's detent under the finger).

- Never on peek or click-open.
- **Never while C is capturing**: the actuator is audible, the mics share the chassis, and the HIG warns about haptics and microphones.
- Throttled to one per 0.5 s, and only with no buttons pressed.
- Setting "Trackpad feedback", on by default.
- A/B `.generic` against `.alignment` on hardware.

#### 9.5 Notice copy fit (measured)

A notice needs 12 + 16 + 8 + max(title, detail) + 8 + (action label + 20) + 12. Each line is one line, SF 13 Medium title and SF 12 detail. B follows 4.3 (revision 2); all widths measured [H]:

| Notice | Title (pt) | Detail | Action | Needs | B at rest | B under 56/56 |
|---|---|---|---|---|---|---|
| Couldn't type | "Couldn't type into Figma." (156.2) | "Copied instead." | "Paste" | 266.8 | 320 | 299 (straight) |
| No field | "No text field." (79.5) | "Saved to Dictations." | "Open" | 222.7 | 320 | 299 (straight) |
| Transcribe failed | "Couldn't transcribe." (123.7) | "Audio kept." | "Retry" | 232.9 | 320 | 299 (straight) |
| Mic | "Microphone unavailable" (146.7) | | "Open Settings" | 311.1 | 320 | 323 (12 pt shoulders) |
| Accessibility | "Halo can't type into apps yet" (177.6) | | "Fix" | 271.5 | 320 | 299 (straight) |
| Heard nothing | "Halo heard nothing." (121.9) | "Check the microphone." | "Settings" | 258.9 | 320 | 299 (straight) |

Under 72/72 every notice is a straight drop at 331; under 24/0 every one is a 320 flask.

App names longer than the column are tail-truncated inside the title (e.g. "Couldn't type into Visual Studio C…").

#### 9.6 Never stealing focus

- `canBecomeKey = false`, `canBecomeMain = false`, `hidesOnDeactivate = false`, `isFloatingPanel = true`, `animationBehavior = .none`, `hasShadow = false`, `isMovable = false`.
- `collectionBehavior = [.canJoinAllSpaces, .canJoinAllApplications, .fullScreenAuxiliary, .stationary, .ignoresCycle]`.
- Level `.statusBar + 2` (27). Measured on 26.1: the frame is not constrained, the panel never becomes key, and the frontmost app never changes [H].
- Never `NSApp.activate`, never `makeKeyAndOrderFront`.
- The dial lives in an `NSHostingView` subclass with `acceptsFirstMouse = true`, hosted by the body panel (**(review)**, D6).
- No text fields. Re-paste, Stop and Dictate act on the app that still holds focus.
- Panels are re-asserted on wake, on screen-parameter changes and on active-Space changes (VoiceInk #898).
- The Mode and Hide menus use `NSMenu.popUp(positioning:at:in:)` [L, spike].

---

### 10. Non-notch displays, full screen, special hardware

| Situation | Surface |
|---|---|
| **(review)** The display that holds the pointer (the floating bar's own DESIGN.md rule, D15) is a built-in display with a notch, H ≥ 20, and the Mac's `hw.model` is on the notched-model allowlist | the island |
| That screen has no notch (an external display, an older Mac) | the DESIGN.md floating bar, placed by its own rule, with the same capture machine and its own endings (**(review)** no Strike in the bar). Never a fake notch: MacStories found NotchNook's "jarring", and boring.notch #940 shows it covering items |
| Notched built-in, but the pointer is on an external display | the floating bar on the external display (VoiceInk #1060), unless "Show Halo in" is Notch, which keeps the island on the built-in display (D15) |
| Clamshell (built-in absent from `NSScreen.screens`) | the floating bar |
| Notch under 20 pt tall at the chosen scale | the floating bar (the mark would fall under 14 pt) |
| A full-screen app on the notched screen | the island, sitting on the black band (content measured 1728 × 1084 on 1728 × 1117 [H]). Click to open (R11); the polish line separates the dial from black video, and **(review 2)** marks the peek's lip on the black band (V1), so reaching for the notch is still acknowledged. If spike 1 shows level 27 hidden there, raise to `.screenSaver` **only while** the focused window is full screen, and rely on click-outside collapse so a menu is never covered for long |
| Presenting or screen sharing | hidden, exactly like the bar ("ask, then hide; never promise") |
| Lock screen, login window | never shown (only private SkyLight API could; not used) |
| OLED MacBook Pro with a hardware Dynamic Island (announced 2026-10-28), **(review)** and any Mac model not on the allowlist | never draw beside or over the system island. Detection does not rely on geometry, which may look like a notch there [unverified]: only allowlisted notched models get the island (D15). Use the floating bar now; later, a macOS 27.3 Live Activity with a static gold mark and timer, if the API fits per-utterance updates [L]. The live meter stays in the bar |
| A surface switch mid-utterance | deferred to the next state boundary, so the meter never jumps between displays |
| User preference | Settings › Dictation: "Show Halo in: Automatic / Notch / Floating bar" (meanings in D15) |

**Full-screen detection (R10):**

- When the pointer enters the sensor (lazily, so nothing is observed at rest), read the focused window's `"AXFullScreen"` attribute through `AXUIElementCopyAttributeValue`. **(review)** The read is asynchronous through the `AXReader` (D14); until it returns, or if it times out, full screen is unknown and open is click-only. The peek path never waits for it.
- If that errors or is unsupported, test `kAXPositionAttribute` and `kAXSizeAttribute`: the width equals the screen width, and the top sits at the bottom of the black band.
- The attribute string is undocumented (there is no SDK constant) but is read through public API [M]. It is not a private API symbol.

---

### 11. Accessibility

#### 11.1 Reduce Motion

WCAG 2.3.3 counts size, shape and position changes as motion, but not opacity. DESIGN.md: transforms become 120 ms opacity changes, and the level still steps. Detect with `NSWorkspace.shared.accessibilityDisplayShouldReduceMotion` and observe `accessibilityDisplayOptionsDidChangeNotification`. Every row in section 7 lists its RM variant. In summary:

| Animation | RM |
|---|---|
| wings out and in, meeting settle, peek, dial drop and up, notice, drop, compound moves | the final shape cross-fades in or out over 120 ms; content does not travel; no rise, no blur, no stagger |
| `drawOn` | 120 ms fade |
| live meter | still live; steps without easing (it is information) |
| `wind` | instant |
| chamber fill | none; a static mark in **full** gold (not the processing rendition) with no chamber (**(review)**), and the right wing shows "Writing" (SF 11 Medium, 38.7 pt) |
| Strike `stamp` | instant swap, no scale; `hold` unchanged; then a 120 ms fade instead of `land` |
| badges | 120 ms fade |
| destination → timer, no-input swap | already a cross-fade; unchanged |
| haptic | unchanged (not motion) |

#### 11.2 Other settings

- **Increase Contrast:** High Contrast gold (`#e4c98c` to `#cfb077`), gold-ink `#e4c98c`, the border-hc-dark `#8c928f` keyline around the body below y = M (never at the screen edge or the housing, never gold), and **(review)** a 1 pt border-hc-dark stroke on each dial icon button (6.3).
- **Reduce Transparency:** no change; the island is already opaque.
- **Differentiate Without Color:** every state has its own shape. Ribbon (dictation), dot (meeting), ribbon plus dot (both), pause badge, dot plus pause badge (meeting paused, **(review)**), semantic badges, `mic.slash`, the tray glyph for "saved", and the latency figure (a number).
- **VoiceOver:** `NSAccessibility.post(element:notification: .announcementRequested, userInfo:)` on every **capture** change. Errors are posted at high priority. The strings are:
  - "Listening, into Slack"
  - "Listening, no text field, saving to Dictations"
  - "Listening" (**(review 2)**: the focus read timed out or was unknown, 6.1)
  - "No microphone input from MacBook Pro Microphone"
  - "Dictation paused" (**(review)**: the bar's DESIGN.md string; "Paused" alone is ambiguous during a meeting)
  - "Writing"
  - "Text inserted into Slack, 0.38 seconds"
  - "Couldn't type into Figma, copied instead"
  - "Dictation cancelled"
  - "Recording meeting"
  - "Recording paused" (**(review)**, `meetingPaused`)

  Pointer-driven reveal changes are not announced. The island exposes one `AXGroup` "Halo" whose value is the state; dial buttons carry verb labels.
- **No hover-only paths.** Every dial action also exists in the menu bar menu and has an assignable global shortcut slot (unbound by default, **(review)**). A "Show Halo controls" shortcut (bound by default) and menu item open the dial, pinned until a click outside or Esc; Esc is consumed by an event tap that exists only while the dial is pinned (D16).

---

### 12. Performance and energy budget

#### 12.1 Budget (targets; measured baselines cited)

| State | Halo CPU | WindowServer | Running |
|---|---|---|---|
| rest, hidden | ≈ 0 % (idle panel measured 0.0 to 0.7 % [M]) | no updates | one tracking area. No display link, timer, poll or monitors |
| a transition | under 0.3 ms main-thread work to build keyframes (0.095 ms measured for 70 paths [H]) | at most the spring's 99.5 % time (≤ 0.33 s) | render-server animations |
| peek, open and static | ≈ 0 % | none after the body lands | event-driven mouse monitors; static `shadowPath`; one window-list read at peek (9.1); a pinned dial's key event tap (D16); a notice's 4 s one-shot countdown timer |
| listening, voice present | ≤ 2 % of a core (DESIGN.md CALayer baseline 1 to 2 %) | about 15 to 25 % of a core at 120 Hz for any continuous animation (measured, noisy [M]) | meter display link |
| listening, silence over 300 ms | ≈ 0 % | ≈ idle | display link **paused**; woken by the audio gate (12.3) |
| processing | ≈ 0 % | one `CABasicAnimation` | render server |
| meeting (72 wings) | ≈ 0 % | one text change per second on 72 × 32 pt | 1 Hz timer; the 5 s free-gap poll (4.4a) |
| meetingSettled, alwaysOn in silence, meetingPaused | ≈ 0 % | none | **(review)** the 5 s free-gap poll only while a long-running wing shows (bounds reads, no screen update, no per-frame work) |

Latency budgets:

- Hotkey to the first island frame: **(review 2)** within two display frames (16.7 ms at 120 Hz; one frame was too tight once render-server latency is counted). The keyframes are pre-built, and the hotkey path commits them in an explicit `CATransaction` and calls `CATransaction.flush()` before the capture layer runs (D4). Spike 3 measures it.
- Mic to pixel: ≤ 45 ms. That is a 10 ms IO buffer, a 10 ms RMS window, the 15 ms attack and one 8 ms frame. ITU-R BT.1359: +45 ms is the detectability threshold.
- Gate commit to the first dial frame: under 16 ms.

#### 12.2 Energy rules

1. Nothing idles: no breathing, glow, shimmer, pulse or proximity effect. WindowServer cost depends on whether pixels change, not on which API drives them (research-macos finding 7).
2. The meter display link exists only in `warming`, `listening`, `alwaysOn` and `meetingDictation`. It stops by itself when its view is hidden (`NSView.displayLink` doc).
3. **Silence:** writes are skipped when `strokeEnd` changes by less than 0.5 %. After 300 ms below the gate, `displayLink.isPaused = true`.
4. **Low Power Mode** (`ProcessInfo.isLowPowerModeEnabled` and its notification): cap the meter at 60 Hz with `preferredFrameRateRange`. At 120 Hz versus 60 Hz, WindowServer measured about 1.1 s versus 0.85 s per 4.9 s run [M].
5. No EDR (`wantsExtendedDynamicRangeContent` off): EDR gold on black reads as a glow.
6. No offscreen passes: no `layerEffect`, `Canvas` blur and threshold, blur of any kind (**(review)** the dial entrance blur was removed, section 5), or per-frame shadows.
7. Screens asleep or locked, or the island's screen not in use: the hull is hidden and all links and monitors are stopped.
8. Timer digits swap with no animation, never `numericText`.

#### 12.3 Meter audio path (new detail, R21)

- **Level source.** Compute the levels in an `AVAudioSinkNode` receiver block: realtime, one call per IO cycle (SDK: "called on the realtime thread") [H]. Do **not** use `installTap`, whose buffers are 100 to 400 ms (SDK) [H]. Per cycle, compute RMS over about 10 ms with a one-pole crossover near 1 to 2 kHz [L, tune by ear] for the two lobes. Write `(low, high)` to atomics with no allocation and no locks.
- **Noise gate.** It opens at floor + 6 dB and closes at floor + 3 dB.
- **Waking the link.** On the closed → open **edge only**, the realtime block calls `semaphore_signal` on a Mach semaphore [M: Mach semaphore signalling is the common realtime-safe wake]. A utility thread waiting on it hops to the main actor and sets `displayLink.isPaused = false`. An atomic flag alone cannot wake a paused link.
- **Display-link callback.** Read the atomics. Smooth with `a = exp(−dt/τ)` (τ 15 ms attack, 120 ms release), using `dt = targetTimestamp − timestamp`. Write `strokeEnd` inside `CATransaction.setDisableActions(true)`.
- **Swift 6 isolation.** Create the receiver block in a `nonisolated` context, so Swift 6 does not insert a MainActor isolation check that traps on the audio thread (`07-macos-integration.md`, forum 793455) [H].
- **Open question (research-craft 7.2):** does `releaseMs` = 120 mean the 1/e constant, or the time to silence (τ ≈ 26 ms)? It needs an owner decision. This spec assumes the 1/e constant, as DESIGN.md's bar does today.

---

### 13. Techniques used (SwiftUI, AppKit, Core Animation, Metal), with sources

#### 13.1 Table

| # | Technique | Framework | Where used | Source |
|---|---|---|---|---|
| T1 | Notch geometry from `safeAreaInsets.top` plus `auxiliaryTopLeftArea` / `auxiliaryTopRightArea`; never `frame.midX` | AppKit | 4.1 | Apple `NSScreen.safeAreaInsets` https://developer.apple.com/documentation/appkit/nsscreen/safeareainsets ; measured on 26.1 (research-macos 1.2) [H] |
| T2 | One fixed-element-count `CGPath` (ears, neck, shoulders, body) so any two islands interpolate | Core Animation | 4.2 | SDK `CAShapeLayer.h` [H]; shape idea from DynamicNotchKit `NotchShape.swift` (MIT, adapt with notice) https://github.com/MrKai77/DynamicNotchKit |
| T3 | **Analytic per-axis spring sampler → `CAKeyframeAnimation`** (linear, sampled at `maximumFramesPerSecond` to the 99.5 % point). Applied to the hull path, content mask and each wing layer's `transform.translation.x`; retargets with exact position and velocity | Core Animation | 5, 7.4 | WWDC23 10158 "Animate with springs" https://developer.apple.com/videos/play/wwdc2023/10158/ ; `CAKeyframeAnimation` https://developer.apple.com/documentation/quartzcore/cakeyframeanimation ; mapping verified (Complication `spring.swift`, this spec's `springs.py`) [H] |
| T4 | Render-server animation instead of SwiftUI for the hull (a SwiftUI animation froze for a 500 ms main-thread stall; CA did not) | Core Animation | 13.2 | research-macos 6.1 (measured); Mihaela's Lab, 2026-11-25 https://aleahim.com/blog/how-swiftui-animates/ [H on 26.1] |
| T5 | Pre-built hotkey keyframes per geometry ("pre-cut gears"), **(review 2)** added in an explicit `CATransaction` and pushed with `CATransaction.flush()` before the capture layer runs | Core Animation | C1, D4 | Complication 8.2 [H build cost]; `CATransaction` `flush` (commits any extant implicit transaction) [M, spike 3 measures] |
| T6 | Drawers: content locked to the wall via shared keyframes; mask = island minus housing (even-odd) | Core Animation | 5.3, 4.2 | Complication 2.5; research-macos finding 8 (captures include housing pixels) [H] |
| T7 | Live ribbon meter: `CAShapeLayer` `strokeEnd` masks; `CATransaction.setDisableActions(true)`; `dt`-based one-pole follower | Core Animation | 6.1, 12.3 | DESIGN.md "Live mark"; Core Animation Programming Guide (0.25 s implicit) https://developer.apple.com/library/content/documentation/Cocoa/Conceptual/CoreAnimation_guide/AnimatableProperties/AnimatableProperties.html ; musicdsp envelope follower https://musicdsp.readthedocs.io/en/latest/Analysis/136-envelope-follower-with-different-attack-and-release.html [H] |
| T8 | `NSView.displayLink(target:selector:)`, `isPaused`, `preferredFrameRateRange` | AppKit / CA | 12 | https://developer.apple.com/documentation/appkit/nsview/displaylink(target:selector:) ; SDK `CADisplayLink.h` [H] |
| T9 | `AVAudioSinkNode` realtime levels plus a Mach semaphore wake | AVFAudio / Mach | 12.3 | SDK `AVAudioSinkNode.h`, `AVAudioNode.h` (tap 100 to 400 ms), `mach/semaphore.h` [H for the headers; M for the realtime-safety of `semaphore_signal`] |
| T10 | Chamber fill as one linear `CABasicAnimation` on a mask from the real estimate; freeze = remove at the presentation value | Core Animation | C4, C9 | DESIGN.md Processing; `brand.py` `settle` |
| T11 | `CATextLayer` timer in Martian Mono via `CTFontDescriptor` variation (wdth 87.5), tabular digits, no animation | Core Text / CA | 6.1 | DESIGN.md Typography (`kCTFontVariationAttribute`); research-craft 5.3 |
| T12 | Non-activating `NSPanel` recipe (level 27, collection behaviour, never key) | AppKit | 9.6 | research-macos 3.1 and 3.2 (measured) [H]; Apple `canJoinAllApplications` doc |
| T13 | `NSTrackingArea` `.activeAlways` on a near-transparent sensor (alpha 0.01) | AppKit | 9.1 | https://developer.apple.com/documentation/appkit/nstrackingarea/options-swift.struct/activealways ; NotchDrop alpha technique (MIT) https://github.com/Lakr233/NotchDrop [M for the end-to-end behaviour] |
| T14 | Global plus local `NSEvent` monitor pairs, installed only from peek to close; click-outside collapse | AppKit | 9.1, 9.2 | https://developer.apple.com/documentation/appkit/nsevent/addglobalmonitorforevents(matching:handler:) ; NotchDrop `EventMonitors` (MIT) |
| T15 | Hover-intent gate (open delay plus cancel grace) as a pure clock-injected type | Swift | 9.2 | NotchKit `NotchHoverGate` (MIT, re-implement) https://github.com/duongductrong/NotchKit ; Rauno Freiberg, "Invisible Details of Interaction Design" (2023-07) https://rauno.me/craft/interaction-design |
| T16 | Top-edge exit retention, two-sample close | AppKit | 9.2 | Atoll issues #444, #457, #943 (GPL-3.0, technique only) https://github.com/Ebullioscopic/Atoll |
| T17 | Drag detection via `NSPasteboard(name: .drag).changeCount` plus `registerForDraggedTypes` | AppKit | 9.3 | boring.notch `DragDetector.swift` (GPL-3.0, technique only) https://github.com/TheBoredTeam/boring.notch ; issue #1758 |
| T18 | Two rect panels that take mouse events (neck sensor, body panel hosting the dial, **(review)**) switched at the perceptual duration | AppKit | 9.1 | research-macos 4.3 (options A and B); WWDC23 10158 ("don't wait for the settling duration") |
| T19 | `NSHostingView` subclass with `acceptsFirstMouse`; forced `.darkAqua`; hosted by the body panel with `allowsToolTipsWhenApplicationIsInactive` (**(review)**) | AppKit / SwiftUI | 6.3, 9.1 | research-macos 3.1; `07-macos-integration.md` 10.1 |
| T20 | SwiftUI `.spring(duration:bounce:)` for dial content; a custom `Transition` (opacity + 2 pt rise, no blur, **(review)**); `.contentTransition(.opacity)` for label swaps | SwiftUI | 5, 6.3 | https://developer.apple.com/documentation/swiftui/animation/spring(duration:bounce:blendduration:) ; DynamicNotchKit blur and scale transition (MIT) for the idea; Kowalski standards (never `scale(0)`) https://raw.githubusercontent.com/emilkowalski/skills/main/skills/review-animations/STANDARDS.md |
| T21 | `KeyframeAnimator` for the dial hallmark `stamp` (scale 1.04 → 1.0 plus deboss) | SwiftUI | 8, C6 | https://developer.apple.com/documentation/swiftui/keyframeanimator (research-macos 6.2) |
| T22 | `NSHapticFeedbackManager` `.generic` at `.drawCompleted` | AppKit | 9.4 | https://developer.apple.com/documentation/appkit/nshapticfeedbackmanager ; HIG Playing haptics https://developer.apple.com/design/human-interface-guidelines/playing-haptics [H] |
| T23 | `NSAccessibility.post(.announcementRequested)`; `NSWorkspace` display options | AppKit | 11 | https://developer.apple.com/documentation/appkit/nsaccessibility-swift.struct/notification/announcementrequested [H] |
| T24 | AX reads: `kAXFocusedUIElementAttribute` (destination), **(review)** `kAXNumberOfCharactersAttribute`, `kAXSelectedTextRangeAttribute` and `kAXStringForRangeParameterizedAttribute` read-back (Strike verification; never the whole `kAXValueAttribute`), `kAXSecureTextFieldSubrole` (skip verification), `"AXFullScreen"` plus position and size; every read off the main actor on a dedicated thread, with `AXUIElementSetMessagingTimeout` 0.1 s set on every element read (**(review 2)**: the per-element timeout covers only that element) and a 0.1 s wall-clock deadline (D14) | ApplicationServices | 6.1, 8, 10 | SDK `AXAttributeConstants.h`, `AXRoleConstants.h`, `AXUIElement.h` [H for the constants and the timeout function; M for the `"AXFullScreen"` string] |
| T25 | Destination glyph: SF Symbol `character.cursor.ibeam` (ink-2) by default; `tray.and.arrow.down` (ink-2 after review) for saving. The monochrome app icon (`CIColorControls` → `CIFalseColor`) is shelved: at 16 pt the squircle swamps the glyph | SF Symbols | 6.1 | system `CoreGlyphs.bundle` `name_availability.plist` (ibeam since macOS 11.3) [H]; prototype review (rendered) [H] |
| T27 | Free gap, left: the frontmost app's `kAXMenuBarAttribute` children, `kAXPositionAttribute` and `kAXSizeAttribute` | ApplicationServices | 4.4 | SDK `AXAttributeConstants.h` (`kAXMenuBarAttribute` = "AXMenuBar") [H]; measured on 26.1 [H] |
| T28 | Free gap, right: `CGWindowListCopyWindowInfo`, layer 25, `kCGWindowBounds` only (no Screen Recording needed for bounds; names need it) | Core Graphics | 4.4 | SDK `CGWindow.h` (`kCGWindowBounds`, `kCGWindowName`, `CGPreflightScreenCaptureAccess`) [H]; measured on 26.1 with Screen Recording off: 15 bounds, 0 names [H]; macOS 27 [L] |
| T29 | Latency figure with a real thin space: an attributed run of U+2009 in SF Pro inside the Martian Mono string | Core Text | 6.1 | measured: Martian Mono has no U+2009; the fallback is Menlo at 6.62 pt [H] |
| T26 | Static `shadowPath` plus polish line after settle | Core Animation | 4.2 | DESIGN.md Elevation; Liquid 2.4 |
| **Metal** | **None.** No `layerEffect`, `colorEffect`, `distortionEffect`, Metal metaballs or `Canvas` blur and threshold | | | WWDC24 10151 ("pleasant to use well after the novelty has worn off") https://developer.apple.com/videos/play/wwdc2024/10151/ ; brand bans shimmer and glow; offscreen pass per frame (research-craft 4.4, 8) |

#### 13.2 Implementation components

| Component | Responsibility |
|---|---|
| `NotchGeometry` | N, H, M, M\*, the housing rect. Pure and unit-tested with fixture screens |
| `IslandPath.make(...)` | the fixed-count path; a SwiftUI `Shape` twin for previews and snapshot tests |
| `IslandMovement` | per-axis analytic springs: x(t) = x₁ + (x₀ − x₁ + (v₀ + ω(x₀ − x₁))t)e^(−ωt) for bounce 0, and the standard underdamped form for `settle`. Samples keyframes and gives position and velocity at any time. Pure and unit-tested |
| `IslandLayerTree` | hull `CAShapeLayer` (`isGeometryFlipped`), content mask, wing layers (ribbon masks, chamber, dot, timer and figure `CATextLayer`s, destination `CALayer`) |
| `DialView` | SwiftUI dial, notice and drop content, hosted by the body panel; hover state injected from the panel's tracking area (**(review)**) |
| `AXReader` **(review)** | every AX read, off the main actor on one dedicated serial thread, 0.1 s messaging timeout on every element read, 0.1 s wall-clock deadline per request, value or unknown (D14, **(review 2)**) |
| `SurfaceSelector` **(review)** | pointer display, model allowlist, geometry test and the "Show Halo in" setting (D15). Pure, fixture-tested |
| `HoverGate` | 9.2, pure |
| `HoverGovernor` | the tracking area, monitors, panels, cooldowns, the drag collar |
| `IslandController` | `@MainActor`; owns C and V, composes the shape, picks springs. It shares the capture machine with the floating bar's renderer |
| Fallback | if keyframes misbehave, use `CASpringAnimation(perceptualDuration:bounce:)` on `path` from `presentation()?.path`. Same feel, but compound moves become diagonal |

#### 13.3 What was researched and adopted, and what was rejected

**Adopted from the field:**

- Concave-eared shape morph out of the hardware (DynamicNotchKit, boring.notch).
- Compact wings: leading meter, trailing readout (iPhone Dynamic Island grammar, WWDC23 10194; HIG Live Activities, updated 2026-10-13).
- Peek-then-commit hover intent (Rauno; boring.notch 300 ms; NotchKit 150 ms with 100 ms grace).
- Top-edge exit retention (Atoll).
- Shape leads, content follows (VoiceInk, DynamicNotchKit, Family's "fly instead of teleport", https://benji.org/family-values, 2024-07-08).
- Velocity-preserving retargets (WWDC23 10158).
- One haptic tick (NotchDrop, boring.notch).
- Drag-pasteboard detection (boring.notch).

**Adapted to the brand:**

- Every spring has bounce 0. DynamicNotchKit's `.bouncy` overshoots 4.6 %, boring.notch 1.5 % (research-craft 3.2).
- Radii max out at 12.
- The ribbon is the meter (no waveform bars).

**Rejected:**

- Metaball or gooey morphs (robb's gist; "Cut, not poured").
- Shimmer and glow shaders (WWDC24 10151; DESIGN.md).
- Rolling `numericText` digits on the timer.
- The attention pulse and squeeze (jackson-storm DynamicNotch, GPL).
- Cursor-proximity glow (Notchmeister).
- Liquid's belly, meniscus and bead.
- Private SkyLight and CGS spaces (boring.notch).
- Fake notches on external displays.

---

### 14. Owner decisions (DESIGN.md changes this spec needs)

1. **Notch island exception.** The bar is "kept below `safeAreaInsets.top`". Add a "Notch island" component (a new presentation of the same state machine; the bar keeps its clamp) and a Decisions Log row.
2. **Black hull, dark tokens in both appearances, no glass, no well under the mark.**
3. **Undrawn ribbon 45 % on black** (revision 2; it was 30 %; 25 % stays on the bar's well). **(review)** Its mark-shadow stop (1.79:1) is an accepted sub-3:1 context stop, with test floors of 3:1 (mark-light) and 1.75:1 (mark-shadow) on `island-hull` and spike 17's 90 % state identity (section 6).
4. **New motion tokens:** `detent`, `retract`, `wingsLead`, `wind`, `hold`, `lead`, `contentOut`.
5. **Inserted gains the Strike:** `stamp` 90, `hold` 240 (setting), then `land` 180. DESIGN.md currently collapses in 180 ms.
6. **The latency figure in the right wing**, called **the struck figure**, not a hallmark (R2, **(review)**), **(review 2)** in ink-2, the same ink as the timer it replaces. A bare `0.38 s` carries neither the place nor the mark, so it proves speed rather than origin, and gold for it would need DESIGN.md's one-line rule rewritten ("Nothing else is gold"); an unattended default should not rewrite the brand rule. The Strike's gold is then only the chamber completing and the ribbon returning to full, both listening or processing gold, and the full provenance hallmark stays in the dial. DESIGN.md's one-line rule is unchanged. The alternative the owner may choose later, as an explicit brand decision: the figure in gold-ink with the one-line rule amended to "or proof of where and how words came from". The earlier default was gold.
7. **Meeting settles to a leading dot** at a state boundary after 10 s (R4); "Recording" appears in the dial, the menu and VoiceOver, not in the compact island.
8. **Timer formats:** `mm:ss` with two minute digits; `h:mm:ss` for meetings; latency format per 6.1.
9. **Destination readout**: `character.cursor.ibeam` in ink-2 (revision 2; app icons only if a squircle-masked version passes spike 9).
10. **Haptic at hover-commit**, with a setting.
11. **The meter at 60 Hz in Low Power Mode.**
12. **No launch Turnover in v1.**
13. **`releaseMs` semantics** (12.3).
14. **Drop actions in v1 or not** (R24).
15. **The dimmed ribbon while processing** (revision 2). DESIGN.md's Processing row says "Mark static in gold". This keeps the mark gold and static but dimmer, so the solid chamber carries the reading. **(review)** A uniform 60 % put the mark-shadow stop at 2.41:1, below DESIGN.md's 3:1 floor for every stop; the rendition is therefore mark-light at 60 % and mark-shadow at 72 % (3.05:1), and the chamber edge stays at 2.65 / 4.27:1. Confirm or reject.
16. **9 pt badges in the notch only** (the bar's well keeps 7.5 pt).
17. **Menu bar coverage policy** (4.4): a long-running wing may move to the trailing side; **(review)** when no wing fits a known free side, meetings and always-on fall back to the floating bar with its "Recording" or "Listening" label, never to the menu bar extra's dot alone (DESIGN.md: "Explicit label so consent is never ambiguous"). This no longer depends on detecting whether Halo's own status item is hidden. **(review 2)** A paused meeting is long-running too: after 10 s it takes the `meetingSettled` placement (C29).
18. **Dial layout**: the hallmark under the controls; the meeting dial keeps a two-line note row (124 pt); "Insert" replaces the Stop square; the chord hint fills the empty last-dictation row.
19. **Running timers in ink-2** in the island (this matches the bar's timer in DESIGN.md).
20. **(review) The island meter's drawing order.** In the island each lobe draws from the waist outward on both strands at once (6.1, for legibility at 18 pt). `Design/Brand/source/brand.py` `meter()`, which the shipped `halo-listening*.svg` glyphs and the bar use, traverses each lobe in sequence (one strand to the apex, then the other back to the waist), and Brand README says to "use the same centerline parameters". Default: record the divergence (the bar's behaviour is a non-goal here), listing it in Brand README "Floating bar glyphs and motion" together with the other island differences (ghost 45 % vs 25 %, processing ribbon 60 / 72 % vs full, solid chamber vs 90 %). The owner may instead adopt waist-outward in `meter()` and regenerate the listening glyphs so the bar matches, which belongs to the bar's change.
21. **(review) Dial icon buttons and the polish line below DESIGN.md's 3:1 boundary floor.** The `#202522` inlay (1.35:1 on black) and the rule-dark polish line (1.60:1) are not control boundaries; the ink-2 glyph (9.82:1) identifies each icon button and the inlay is a hover affordance only. Under Increase Contrast icon buttons gain a border-hc-dark stroke and the body a border-hc-dark keyline (6.62:1). **(review 2)** Hover is shown by the glyph going to ink and the fill to sidebar-selection-dark `#323734` (1.28:1 against the inlay), because control-pressed-dark was a 1.08:1 step that no one could see; the polish line also marks the peek's lip while open is click-only (V1).

---

### 15. Spikes and acceptance tests

| # | What | Pass criterion |
|---|---|---|
| 1 | Level 27 versus 1000 over full-screen Safari video, QuickTime, Keynote and a game, on 26.x and 27.x; tracking-area events there. **(review)** Also: each auto-hide mode (Always, On Desktop Only, In Full Screen Only, Never) and a built-in that is not the main display with "Displays have separate Spaces" off: does `visibleFrame` change, and does `didChangeScreenParametersNotification` fire when the desktop/app condition toggles | island visible; hover events arrive; every auto-hide configuration either detected (M < H) or listed as undetectable and handled as auto-hiding (4.1) |
| 2 | Layout invariants (**(review)**: asserted on computed layout frames from `IslandMovement` and SwiftUI geometry, not on mid-animation pixels, because `render(in:)` may not apply mask layers): (a) "needles do not move": for every (C, V) pair compare wing-content x and dial-content y; (b) "content is laid out once": compare the dial, notice and drop content x and its text runs across every sampled frame of V3, V5, V6, V9, V11, C10 and C12, and **(review 2)** of C1, C15, C16, C18, C22 and C24 with V = `notice` (B changes with C while the notice stays) | (a) 0 pt drift across V changes for fixed C, and across C changes for fixed V; (b) 0 pt drift in content x and identical truncation in every frame |
| 3 | Main-thread stall: block main for 500 ms at the hotkey. **(review 2)** The block is injected synchronously right after the hotkey handler returns, in the same run-loop turn (the worst case for the commit, D4); hotkey to first wing pixel is measured in a 120 fps recording against the key-down timestamp | wings and wing content stay in sync, frame by frame; the first wing pixel appears within 2 display frames of the hotkey |
| 4 | Keyframe retarget: random interruptions every 30 to 120 ms | no position or velocity discontinuity above 0.5 pt per frame |
| 5 | Hover traces: 30 minutes of logged menu bar use plus deliberate reaches, replayed through `HoverGate`. **(review)** Include opening an app menu (Help) and sliding right into the notch, with the layer-101 menu check (9.1) logged | 0 false opens; ≤ 1 false peek per 10 minutes; deliberate reaches peek within 120 ms; no peek or open while a menu is open |
| 6 | Energy: 1 hour of listening and 1 hour of meeting, `powermetrics` CPU and GPU, 120 versus 60 Hz | within the 12.1 targets; silence shows the link paused |
| 7 | Mic-to-pixel latency (LED and mic, or a recorded clap with a high-speed camera) | ≤ 45 ms |
| 8 | AX read-back in 20 apps (native, Electron, terminal, browser, secure fields, **(review)** plus apps that rewrite pasted text: Slack, Notion, a rich-text editor, autocorrect on, an input method) | verified, unverified or failed within 150 ms per D9; **(review)** the false-failure rate is measured, not assumed zero: at most 1 false failure in 200 dictations per app, otherwise the budget is raised or the app is classed unverifiable |
| 9 | Only if app icons are wanted back: monochrome icons **with the squircle masked off**, 16 pt, 20 apps | ≥ 16 of 20 recognisable; otherwise keep the I-beam (the default) |
| 10 | Haptic tick against the built-in mic; drop without activation (Finder, Safari, Photos); `NSMenu` pop-up from the panel; **(review)** reading the drag pasteboard's `changeCount` and types on 26.x and 27.x | tick never fires while capturing; frontmost app unchanged; no paste-access alert |
| 11 | Ear, wing and bottom radii against bezel photos (14 and 16 in Pro, 13 and 15 in Air) | no visible seam at night on mini-LED |
| 12 | Strike hold A/B, 90 versus 240 ms, with daily dictation users | pick the default; keep the setting |
| 13 | OLED Dynamic Island Macs: `hw.model`, `safeAreaInsets`, the auxiliary areas, the 27.3 Live Activity update rate | the allowlist (D15) still gives them the floating bar; a decision on a future presentation. The spike may add notched models to the allowlist, never Dynamic Island ones |
| 14 | Hardware merge: turn on the predicted-housing debug overlay (`sheets/hardware-merge.png` shows the pattern) with 1 pt test strokes just inside and just outside the outline; macro-photograph the notch on 14 and 16 inch Pro and 13 and 15 inch Air | the inside stroke is fully hidden by the hardware; the outside stroke sits flush with no dark gap and no overlap; this fixes the ear (5) and wing radius (10), both [L to M] |
| 15 | LCD MacBook Air in a dark room: `#000000` wings beside the physical housing | no visible grey glow at the seam; if there is one, document it and consider dimming the hull edge [M, unverified] |
| 16 | Free-gap reading on 26.x and 27.x without Screen Recording: third-party status items, many items (some hidden by the notch), apps whose menus reach and pass the notch, and Halo's own item hidden | **(review)** each read is classified valid or unknown by the 4.4a test (Halo's own item among the bounds, nothing spanning the housing); **(review 2)** on 26.x with Halo's item visible, at least one read is valid and the matched bound is recorded (a spike where every read is unknown does not pass); placement matches 4.4 with unknown as gap 0; the sensor shrinks on covered or unknown sides; long-running states never fall back to the dot alone |
| 17 | Real-size legibility on device: 10 people, 300 ms glances at 20° eccentricity, at listening low and high, processing 20 / 45 / 80 %, strike and paused | ≥ 90 % correct state identity; watch listening low against processing 20 % (the closest pair in `sheets/legibility-1x.png`) |
| 18 | Rider fade at 120 Hz on device | no lone glyph fragment visible on the housing edge at any frame during `land` or `retract`; **(review 2)** if one is, the zero point moves outward by one glyph (section 5) and the spike is repeated |
| 19 **(review)** | Esc and help tags on device: a pinned dial over full-screen Safari video, then Esc; a pointer-opened dial, then Esc; hover an icon button with TextEdit frontmost | pinned: Esc closes the dial and the video stays full screen; pointer-opened: Halo ignores Esc and the frontmost app gets it; the help tag appears |

---

### 16. Sources

Repo (read 2026-12-01):

- `/Users/cameronkeith/.paradev/projects/notwsprflow/DESIGN.md`
- `Design/System/tokens.json` (`motion`, `floatingBar`)
- `Design/Brand/README.md`
- `docs/research/07-macos-integration.md` (4.5 always-on policy; 10.1; Swift 6 isolation note)
- `Packages/HaloUI/Sources/HaloUI/Resources/Fonts/MartianMono[wdth,wght].ttf` (measured)

Workflow inputs, in `/private/tmp/claude-501/-Users-cameronkeith--paradev-projects-notwsprflow/a7855bd6-8353-4468-90d0-3370ca59e796/scratchpad/notch/`:

- concepts: `concept-horological.md` (base), `concept-instrument.md`, `concept-liquid.md`
- research: `research-apps.md`, `research-macos.md`, `research-craft.md`, `research-brand.md`
- measurements: `final/measure.swift`, `final/springs.py`

These reports carry the primary citations with access dates (2026-12-01).

SDK headers read in this session (macOS 26 SDK, Command Line Tools):

- `AVFAudio/AVAudioSinkNode.h`
- `AVFAudio/AVAudioNode.h`
- `QuartzCore/CADisplayLink.h`
- `AppKit/NSHapticFeedback.h`
- `CoreImage/CIFilterBuiltins.h`
- `HIServices/AXAttributeConstants.h`
- `HIServices/AXRoleConstants.h`
- `mach/semaphore.h`
- `CoreGraphics/CGWindow.h` (revision 2)
- `HIServices/AXAttributeConstants.h` (`kAXMenuBarAttribute`, revision 2)
- System symbol availability: `/System/Library/CoreServices/CoreGlyphs.bundle/Contents/Resources/name_availability.plist` on macOS 26.1 (revision 2)
- (review, read 2026-12-01) `HIServices/AXUIElement.h` (`AXUIElementSetMessagingTimeout`), `HIServices/AXAttributeConstants.h` (`kAXNumberOfCharactersAttribute`, `kAXSelectedTextRangeAttribute`, `kAXStringForRangeParameterizedAttribute`), `AppKit/NSWindow.h` lines 499 to 501 (`allowsToolTipsWhenApplicationIsInactive`), `CoreGraphics/CGWindowLevel.h` (`kCGPopUpMenuWindowLevel` = 101), `SwiftUICore.swiftinterface` (`Spring.value(fromValue:toValue:initialVelocity:time:)`, `velocity(...)`, `settlingDuration(...)`)
- (review) `Design/Brand/source/brand.py` `meter()` (sequential lobe traversal) and `SMALL`; `Design/Brand/README.md` "Floating bar glyphs and motion"

Apple (accessed 2026-12-01 via the research reports):

- WWDC23 10158 "Animate with springs": https://developer.apple.com/videos/play/wwdc2023/10158/
- WWDC23 10194 "Design dynamic Live Activities": https://developer.apple.com/videos/play/wwdc2023/10194/
- WWDC24 10151 "Create custom visual effects with SwiftUI": https://developer.apple.com/videos/play/wwdc2024/10151/
- HIG Live Activities (changed 2026-10-13): https://developer.apple.com/design/human-interface-guidelines/live-activities
- HIG Motion: https://developer.apple.com/design/human-interface-guidelines/motion
- HIG Playing haptics: https://developer.apple.com/design/human-interface-guidelines/playing-haptics
- `CASpringAnimation(perceptualDuration:bounce:)`: https://developer.apple.com/documentation/quartzcore/caspringanimation/init(perceptualduration:bounce:)
- SwiftUI `Spring`: https://developer.apple.com/documentation/swiftui/spring
- `NSTrackingArea.Options.activeAlways`: https://developer.apple.com/documentation/appkit/nstrackingarea/options-swift.struct/activealways
- `NSEvent.addGlobalMonitorForEvents`: https://developer.apple.com/documentation/appkit/nsevent/addglobalmonitorforevents(matching:handler:)
- `NSView.displayLink(target:selector:)`: https://developer.apple.com/documentation/appkit/nsview/displaylink(target:selector:)
- `NSHapticFeedbackManager`: https://developer.apple.com/documentation/appkit/nshapticfeedbackmanager
- `NSAccessibility` announcementRequested: https://developer.apple.com/documentation/appkit/nsaccessibility-swift.struct/notification/announcementrequested
- DTS on overlays above full screen (May 2026): https://developer.apple.com/forums/thread/826308
- Tech Talk 111467 "Bring Live Activities to Mac": https://developer.apple.com/videos/play/tech-talks/111467/

Third party (accessed 2026-12-01 via the research reports; licences per the GitHub API that day):

- DynamicNotchKit (MIT): https://github.com/MrKai77/DynamicNotchKit
- NotchDrop (MIT): https://github.com/Lakr233/NotchDrop
- NotchKit (MIT): https://github.com/duongductrong/NotchKit
- boring.notch (GPL-3.0, techniques only): https://github.com/TheBoredTeam/boring.notch (issues #940, #1359, #1408, #1758)
- Atoll (GPL-3.0, techniques only): https://github.com/Ebullioscopic/Atoll (#386, #444, #457, #943)
- VoiceInk (treated as GPL, techniques only): https://github.com/Beingpax/VoiceInk (#898, #1060)
- Agent Screen PR #128 (MIT, fitted radii, 2026-11-04): https://github.com/Fanzzzd/agent-screen/pull/128
- Warble PR #97 (GPL-3.0, facts only, 2026-10-20): https://github.com/LorcanChinnock/warble/pull/97
- Mihaela's Lab, "How SwiftUI Animates" (2026-11-09, corrected 2026-11-25): https://aleahim.com/blog/how-swiftui-animates/
- Emil Kowalski, animation standards: https://raw.githubusercontent.com/emilkowalski/skills/main/skills/review-animations/STANDARDS.md
- Rauno Freiberg, "Invisible Details of Interaction Design" (2023-07): https://rauno.me/craft/interaction-design
- Benji Taylor, "Family Values" (2024-07-08): https://benji.org/family-values
- MacRumors, Dynamic Island on Mac (2026-10-28): https://www.macrumors.com/2026/10/28/apple-brings-dynamic-island-to-mac/
- MacStories on NotchNook (about 2024-08): https://www.macstories.net/reviews/notchnook-and-mediamate-two-apps-to-add-a-dynamic-island-to-the-mac/
- (review) Apple Developer Forums thread 836113, `occlusionState` of a status item on macOS 27 (opened June 2026, Apple engineer reply July 2026, still open August 2026; FB23349447), accessed 2026-12-01 by the reviewer: https://developer.apple.com/forums/thread/836113
- (review) SaneBar, `docs/NOTCH_MOVE_LIMITATION.md` (third party; single-window menu bar on macOS 27) [M], accessed 2026-12-01 by the reviewer: https://raw.githubusercontent.com/sane-apps/SaneBar/main/docs/NOTCH_MOVE_LIMITATION.md
- (review) Peekaboo debug notes (0 windows for a third-party status item's PID on 26.1), reported by the reviewer without a URL [M, not re-verified]
- (review) Macworld, new MacBook Pro with a Dynamic Island, accessed 2026-12-01 by the reviewer: https://macworld.com/article/3271736/top-features-new-apple-macbook-pro-with-proled-xdr-display.html
- (review) Apple, "Identify your MacBook Pro model" https://support.apple.com/en-us/108052 and "Identify your MacBook Air model" https://support.apple.com/en-us/102869, the sources for the model allowlist (D15) [M: URLs not fetched this session; task 5.5 cites each entry]

Standards and research:

- WCAG 2.2 Understanding 2.3.3: https://www.w3.org/WAI/WCAG22/Understanding/animation-from-interactions.html
- Nielsen, "Response Times: The 3 Important Limits" (1993): https://www.nngroup.com/articles/response-times-3-important-limits/
- ITU-R BT.1359-1 (1998): https://www.itu.int/dms_pubrec/itu-r/rec/bt/R-REC-BT.1359-1-199811-I!!PDF-E.pdf
- Yantis and Jonides (1984), abrupt onsets: https://link.springer.com/content/pdf/10.3758/BF03208805.pdf
- Rayner (1998), "Eye movements in reading and information processing: 20 years of research", Psychological Bulletin 124(3), doi:10.1037/0033-2909.124.3.372. **[M]** Cited from memory for the 225 to 250 ms mean fixation; not re-fetched this session.

**Unverified items** (tagged [L] inline):

- the hardware ear and corner radii;
- every hover threshold, until tuned on traces;
- the alpha-0.01 sensor on macOS 27;
- the `"AXFullScreen"` string (an undocumented attribute; a documented fallback is given);
- monochrome icon legibility;
- AX read-back reliability per app;
- `NSMenu` pop-ups from a non-activating panel;
- drop without activation;
- the OLED Dynamic Island path;
- the realtime-safety of `semaphore_signal` (widely relied on, not Apple-documented);
- the Tahoe squircle claim behind 6.1's icon rendering;
- the energy cost of long meetings;
- (revision 2) status-item bounds without Screen Recording on macOS 27, and detecting status items hidden by the notch;
- (revision 2) the hardware merge and the LCD glow (spikes 14, 15);
- (revision 2) whether the dimmed processing ribbon (60 / 72 % after review) and the 9 pt badges are acceptable to the owner;
- (revision 2) real-size legibility with people (spike 17); the prototype's numeric check is a proxy.
- (review) whether a hardware Dynamic Island Mac reports a notch-like `safeAreaInsets.top` and auxiliary areas (handled by the allowlist either way);
- (review) the default AX messaging timeout (commonly reported as about 6 s; Apple does not document it) and the thread safety of AX client calls off the main thread [M];
- (review) a consuming `CGEventTap` for Esc needing only Accessibility (spike 19);
- (review) layer-101 pop-up menu bounds without Screen Recording on 27, and whether app menus flow right of the notch (spikes 5 and 16);
- (review) whether `CALayer.render(in:)` draws mask layers (task 4.1 proves the snapshot path first);
- (review) the auto-hide modes and secondary built-in display cases (spike 1).
- (review 2) whether Halo's in-process status item frame matches any layer-25 bound on 26.x (all 15 were owned by Control Center on 26.1; task 6.2, spike 16);
- (review 2) that `CATransaction.flush()` on the hotkey path gets the first wing pixel within two frames when the capture layer blocks the same run-loop turn (spike 3).
