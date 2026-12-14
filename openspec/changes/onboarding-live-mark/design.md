# Design: onboarding-live-mark

## Context

- **Owner request (2026-12-07), verbatim:** "also during onboarding is there a halo logo animation that is the same as in the popver/ notch where if the user is speaking it has the animation, and does theother animations accordingly?"
- **Synthesis.** Section 10 row 6 (`add-permissions-onboarding`: the microphone proof and the local Try it test) and row 8 (`add-floating-bar`: the thick-ribbon hourglass; "the onboarding plate draw-on ... stay out of this change"). Section 4.10 lists the mic test as a must ("hold Fn and say hello" live test). Research 01 section 3.21 step 5: the competitor's onboarding has a mic test with a level meter; section 3.17 (Settings › General › Microphone) a live level meter. Halo's answer is the brand mark itself answering the voice, plus a plain verdict a first-time user can act on, which the competitor's meter does not give.
- **DESIGN.md.** "Live mark: the state is the animation (owner, 2026-12-04; add-website D42). No waveform bars anywhere, and no state is carried by its word alone." Motion: "The one authored moment: Your voice draws the mark ... As you speak the ribbon draws itself in gold with your voice; when you let go, gold settles into the lower chamber, your name appears typed in the field beside it, and a hallmark stamps in." and "Onboarding plate: its ribbon draw-on stays deferred. The plate turns, the meter is gold while capturing, and the hallmark stamps." Renditions: glossy on the onboarding plate at 64 px and larger; matte everywhere in the UI. Reduce Motion: "every transform becomes a 120 ms opacity change ... the floating bar uses the still glyphs, with no turn and no streak". Budget: the live meter on Core Animation (about 1 to 2 percent CPU at 120 Hz), never `TimelineView` plus `Canvas` (Decisions Log 2026-11-30, research 10 section 2.5).
- **Owner directives (memory, quality bar):** thick hourglass at large sizes; state shown by motion, not words; no placeholder screens or dead controls; production ready; first-time-user lens (2026-12-07).

### What exists today (read from the code on `develop` at f5c4f01)

- `Packages/HaloUI/Sources/HaloUI/FloatingBar/HourglassMarkView.swift`: an `NSView` of `CALayer`s. It draws the thick MASTER ribbon sampled into `HourglassSamples` (an 18 pt canvas). Listening: ghost at 25 percent plus a gold two-stop masked by a rectangle whose height is `FloatingBarReducer.fillFraction(level)` (-60 dBFS empty, 0 dBFS full), updated from a `level` closure on the view's `CADisplayLink`, started only in listening. Finalizing under 150 ms holds the sampled fill. Writing: ink-3 ribbon plus three dashed `CAShapeLayer`s on the figure-eight centerline animating `lineDashPhase` (1.4 s, linear). Ready: lower-lobe fill and a 240 ms half turn of the ribbon layers with the fill mask upright. Paused: 180 ms fade to ink-3. Every size in it is fixed to `HourglassSamples.canvas` (18): `layoutLayers`, `setFill` and the streak widths (2.4, 1.4, 0.7 pt).
- `FloatingBarView.swift`: the bar's 28 pt well holds `HourglassMark` (the `NSViewRepresentable`) or, when Reduce Motion is on (`@Environment(\.accessibilityReduceMotion)` or `model.reduceMotion`), `ReducedMotionMark` (the `Design/Brand/Glyphs` stills, 120 ms opacity crossfade keyed by state).
- `FloatingBarReducer.step(_:_:)` turns `FloatingBarInput` (`idle`, `listening`, `paused`, `finalizing`, `inserted`, `failed(notice)`) into `FloatingBarModel`; the controller re-steps 150 ms after finalizing starts (`scheduleWritingCheck`).
- `DictationDetailView.TranscribingMark` already reuses `HourglassMark` for its writing streak.
- The notch island does not use `HourglassMarkView`: `IslandLayerTree.placeMark` and `MeterRibbon.image(low:high:)` draw the 14 by 16 wing mark into its own layer tree on the black hull, waist outward (owner decision 20).
- Onboarding: `PlateView` (forced dark, Lydite) draws `HaloBrand.glossyMark` (`halo-mark-thick.svg`) in a 96 by 96 frame, turned once from -180 degrees on first appearance (`animateTurn`). Measured on this Mac (CoreSVG at 4x): the glossy ink spans 23.75 to 72.25 pt across and 10.5 to 85.5 pt down the 96 pt frame, so the ribbon is 75.0 pt tall, centred. `MicrophoneStepBody` and `TryItStepBody` show `LevelMeterView(level:listening: true)` (40 ticks, gold-ink when listening). `OnboardingModel.sampleLevel` reads the step capture every 33 ms, stores `level` when it moves by 0.1 dB and feeds `MicrophoneCheck` (`heard` above -40 dBFS for 300 ms, then advance after 600 ms). `TryItSession` samples its recording capture every 33 ms into `TryPhase.listening(level:...)`. `OnboardingActions` is a struct of closures; fixtures pass `OnboardingActions()`.

## Goals / Non-Goals

**Goals:** one live-mark implementation for the bar and onboarding; the plate's mark answers the voice on Microphone and Try it with the bar's states and timings; one plain status row with a level verdict on Microphone; Reduce Motion, VoiceOver and energy as the bar; whole-window snapshots that let a reviewer compare the families.

**Non-Goals:** the notch wing mark (D2); the warming-up draw-on; Settings' meter (D7); the Any app step; flow or Ledger changes.

## Decisions

### D1. One shared view: `LiveMarkView` over the existing `HourglassMarkView`

A new public SwiftUI view in `Packages/HaloUI/Sources/HaloUI/FloatingBar/LiveMarkView.swift`:

```swift
public struct LiveMarkView: View {
    public init(model: FloatingBarModel, level: @escaping @MainActor () -> Double, ribbonHeight: CGFloat = 18)
}
```

It owns the choice between the live `HourglassMarkView` and the Reduce Motion stills, so the bar and the plate cannot drift. `HourglassMark` (the representable) and `ReducedMotionMark` move into this file unchanged in behaviour (kept `internal`, so `TranscribingMark` keeps compiling). `FloatingBarView.mark` becomes `LiveMarkView(model: model, level: level)` with the bar's existing `.frame(width: 28, height: 28)` around it (D3), which is the same view tree as today; the bar's existing tests (`FloatingBarTests`) and snapshots are the regression check. The value state stays `FloatingBarModel` and the transitions stay `FloatingBarReducer.step`, so onboarding drives the mark through the same reducer the bar uses; nothing is renamed, which keeps the diff and the merge surface small. Alternative rejected: a second, SwiftUI `Canvas` hourglass for onboarding (a second implementation, and DESIGN.md rules `Canvas` out for this path on cost).

### D2. The notch keeps its own wing renderer in this change

The lead's note asks for one view used by the bar, the notch and onboarding. The island's mark is not an `NSView`: it is a `CALayer` in `IslandLayerTree` on the black hull, and it deliberately draws differently (each lobe waist outward on both strands, 45 percent ghost, dimmed processing ribbon with a solid chamber), recorded as owner decisions 15 and 20 ("the bar and `brand.py` `meter()` keep their sequential lobe order until the owner unifies them", DESIGN.md Decisions Log 2026-12-05; add-notch-island design.md section 14). Moving the island onto `LiveMarkView` would change shipped notch behaviour without the owner's decision 20 call and while its hosted display-link and on-device checks are still open (CLAUDE.md status, notch island v1). The owner's question is about onboarding matching what they see; onboarding's plate is a matte-on-stone surface like the bar's well, not the black hull, so the bar's rendition is the right match. This change adds no third renderer; it leaves two (bar plus onboarding through one view, and the island's), the same count as today. Open question 1 asks the owner to settle decision 20, after which a follow-up moves the island onto `LiveMarkView`.

This is a deviation from the lead's build item 1, and it is named in proposal.md (What Changes and Out of scope) so the owner sees it: on a notched Mac, where Show Halo in Automatic picks the island, onboarding's mark fills bottom-up, turns on ready and uses a 25 percent ghost, while the notch fills waist outward, uses a 45 percent ghost and strikes. The lead confirms the deviation before implementation (task 1.1). To make the gap visible, the Debug `live-mark-family` window (D13) adds one notch row: listening at three fixed (low, high) pairs drawn through the island's public `MeterRibbon.image(low:high:)` on `islandHull`, labelled as the island's renderer. It reuses the island's code and adds no renderer.

### D3. Any ribbon height, scaled from the 18 pt samples

`HourglassMarkView` gains `var ribbonHeight: CGFloat` (default `HourglassSamples.canvas`, 18, so every current caller and test is unchanged). With `k = ribbonHeight / HourglassSamples.canvas`:

- the ribbon, mask and centerline paths are built once per `k` with `CGAffineTransform(scaleX: k, y: k)` applied to `HourglassPath.ribbon()` and `centerline()` (vector paths, crisp at any size; no layer `transform` scaling, which would rasterize the masks);
- `layoutLayers` centres a `ribbonHeight` square in the view's bounds (today `let side = HourglassSamples.canvas`), and `setFill` sizes `levelMask` at `ribbonHeight` wide and `fill * ribbonHeight` tall (today both use `HourglassSamples.canvas`);
- the streak line widths are `FloatingBarMotion.streakWidths` times `k`, and the dash lengths come from the scaled centerline length;
- timings do not scale: 150 ms, 1.4 s, 240 ms and 180 ms are the same at every size, which is what makes the two marks one family.

`LiveMarkView` has no frame of its own: it fills the size its caller proposes. The bar keeps its `.frame(width: 28, height: 28)` well around an 18 pt ribbon, and the plate keeps its 96 by 96 frame around a 75 pt ribbon, so the NSView, its hit area and its VoiceOver element are exactly the frame the caller sets and nothing spills into the plate's padding. The plate's ribbon height is one public constant, `HaloBrand.plateMarkRibbonHeight = 75`, defined beside `HaloBrand.glossyMark` because it is derived from that image, and used by `PlateView` and the family fixture. The live ribbon then covers the glossy ribbon's measured 75 pt ink box (Context), so the swap between them does not shift the silhouette. Computed from `HourglassSamples` (x 3.16 to 14.84, y 0 to 18 on the 18 pt canvas), the 75 pt live ribbon centred in the 96 pt frame spans x 23.67 to 72.33 and y 10.5 to 85.5, against the glossy 23.75 to 72.25 and 10.5 to 85.5: within 0.1 pt. A HaloUI test measures the real view's layer frames at that framing against the glossy bitmap and keeps both boxes within 1 pt (task 2.4).

**Weight above 32 pt (review fix, 2026-12-07).** A matching box is not a matching mark: `HourglassSamples` is the bar's ribbon band, and scaled to 75 pt it is a strand about half as wide as the glossy mark's lobes, so the press of Fn crossfaded a sculpted hourglass into a line drawing that read close to a numeral. Above 32 pt (DESIGN.md Renditions: the master silhouette from 33 pt), `HourglassMarkView` therefore draws `HourglassPath.silhouette()`, the thick master's silhouette (ribbon plus inner faces), read from the `halo-mark-thick.svg` base path already bundled for the glossy mark (absolute `M`, `L`, `C`, `Z`, the generator's only syntax) and scaled into the samples' 18 pt box; the ghost, ink, gold and streak masks all use it, and the centerline and streak widths are unchanged. At 32 pt and below (the bar's 18 pt well) the sampled ribbon is drawn exactly as before. `LiveMarkTests.liveRibbonHasTheGlossyWeight` renders the plate's ink path and the glossy bitmap at 4x and requires an intersection over union above 0.95 (the scaled band scores well below it), and `barHeightKeepsTheSampledRibbon` pins the bar.

**Appearance.** `HourglassMarkView` resolves ink-3, mark-light and mark-shadow through its own `effectiveAppearance`. `PlateView` forces dark with `.environment(\.colorScheme, .dark)`, and a SwiftUI colour-scheme override is not guaranteed to reach a hosted `NSView`'s `NSAppearance`. So the `HourglassMark` representable sets `view.appearance = NSAppearance(named: context.environment.colorScheme == .dark ? .darkAqua : .aqua)` in `makeNSView` and `updateNSView`; the view's existing `viewDidChangeEffectiveAppearance` then re-resolves its colours. In the bar the colour scheme already equals the window's appearance, so nothing changes there; on the plate the mark draws Lydite colours in a light window, and the stills (keyed by `colorScheme`) and the live view agree. A LiveMarkTests case hosts the view under a forced dark scheme in an `.aqua` window and checks the resolved colours (task 2.5).

### D4. The plate's states, and when it is glossy

The plate shows the live mark only when a microphone session is visible; otherwise it is the still glossy mark exactly as today (the first-run turn included). A pure mapping in `HaloUI` (`OnboardingLiveMark.input(for: OnboardingViewState) -> FloatingBarInput.Kind?`, nil means glossy):

| Step and phase | Input | What the plate shows |
|---|---|---|
| Microphone, `showsMicrophoneMeter` (granted, a device, the check running, heard or no sound) | `.listening(labeled: false)` | ghost 25 percent plus the level fill, live |
| Try it `.listening` | `.listening(labeled: false)` | the same, from the step capture's level, which Try it records from (D9) |
| Try it `.writing` | `.finalizing` | holds the fill for 150 ms, then the ink-3 ribbon with the gold streak |
| Try it `.result` | `.inserted` | lower lobe gold and one 240 ms half turn, then still, for as long as the result shows |
| Try it `.message` (too short, silence, failure) | `.failed(.transcriptionFailed)` | the still ink-3 ribbon, no gold (D5) |
| Try it `.ready`, `.waitingForModel`, `.microphoneNeeded`, `.noInputDevice`; Welcome, typing, hotkey, Any app, Complete; Microphone before the grant or with no device | nil | the glossy still |

Stepping is a pure helper, `OnboardingLiveMark.step(_ model: FloatingBarModel, input: FloatingBarInput.Kind, reduceMotion: Bool, at: Date) -> (model: FloatingBarModel, recheckAfter: Duration?)`: it calls `FloatingBarReducer.step` and returns `recheckAfter == .milliseconds(150)` for a `.finalizing` input, which is exactly what `FloatingBarController.sync` and `scheduleWritingCheck` do for the bar. `PlateView` keeps `@State` `mark` (a `FloatingBarModel`) and `markInput` (the input it was last stepped with). It derives the model it draws in the same body pass: `let shown = input == markInput ? mark : OnboardingLiveMark.step(mark, input: input, ...).model`, passes `shown` to `LiveMarkView`, and `.onChange` only stores it; a `.task(id:)` keyed by the input waits `recheckAfter` and re-steps once. So the live view's first frame is already the mapped state, never a stale `.hidden` or the previous attempt's ready. The swap between glossy and live is a `quick` (140 ms) opacity crossfade (`reduceMotionFade`, 120 ms, under Reduce Motion). The result keeps the ready state ("gold settles into the lower chamber", DESIGN.md authored moment) instead of returning to glossy, so the turn plays once per attempt and never again on a re-render (`HourglassMarkView.apply` ignores a model whose kind did not change; tested by `readyTwiceTurnsOnce`).

The bar's ready turn (240 ms) is used, not the plate's first-run turn (280 ms, `HaloTokens.Motion.turn`): the plate's live states must read as the bar's states, and the 280 ms turn stays the glossy mark's first-appearance moment.

### D5. A failed attempt is the ink-3 still

DESIGN.md keeps gold to listening and provenance, and a failed attempt is neither. The bar never draws its mark during a notice (it shows the notice card), so `HourglassMarkView` has had no defined rendition for `.notice`; it stops the link and the streak and leaves the last layers, which can be gold. This change defines it: `.notice` shows the ink-3 ribbon with no ghost, no gold and no streak (the existing `showWriting(streak: false)` configuration). The bar is unaffected because `FloatingBarView` replaces the mark with the notice row. The plate shows it until the next attempt or until the step changes. The message itself stays where it is today (the step's headline or paragraph), with no new copy.

### D6. Microphone: the live mark replaces the ruler, plus one status row

DESIGN.md says "No waveform bars anywhere" and the owner wants state shown by the mark. On the Microphone step the plate's live mark is the meter, and the column's `LevelMeterView` is removed. A first-time user still needs to know whether the level is right, which the ruler only implied, so the column shows one status row where the ruler and the proof line were.

**The verdict** comes from `MicrophoneLevelTracker` in `HaloPlatform`, beside `MicrophoneCheck`, so the two share one set of thresholds and the row can never say Too quiet while the step says Heard you:

- **Speech gate -50 dBFS.** Samples at or below it do not change a verdict once one exists.
- **Window.** The verdict follows the highest sample above the gate within the last 1.0 s, so gaps between words and the 120 ms capture release do not flicker it, and silence after speaking keeps the last verdict.
- **Bands on that peak.** Below `MicrophoneCheck.heardLevel` (-40 dBFS, the level "Heard you" needs): too quiet; -40 to -12 dBFS: good; above -12 dBFS: too loud. -12 dBFS, not -6: speech has a crest factor of about 12 to 15 dB, so a smoothed RMS of about -12 dBFS already means the peaks clip; at -6 the line would almost never fire.
- **A quiet microphone.** Before any sample above the gate, once a sample above `MicrophoneCheck.soundLevel` (-60 dBFS) has been present for 3 s (the first such sample is at least 3 s old and one is inside the 1 s window), the verdict is too quiet. This catches a distant built-in microphone or a low-gain USB input that `MicrophoneCheck` would neither call heard nor no sound, which is the user the line exists for (research 01 section 3.17, the competitor's "We couldn't hear you"). Room noise alone gets the same nudge only after 3 s without "Heard you", which is the right advice then too.
- Non-finite levels are silence. The tracker is reset when the capture starts or stops and on every device change (before `captureEvent`'s `.heard` guard, so a device change after "Heard you" also starts fresh).

`HaloUI` carries the verdict as `LevelVerdict` (`tooQuiet`, `good`, `tooLoud`, with the lines); the app maps `MicrophoneLevelVerdict` to it one to one.

**The status row** is one computed value, `OnboardingViewState.microphoneStatus` (in `OnboardingLiveMark.swift`, not in `OnboardingViewState.swift`), so the column can never show two lines that disagree. In order:

1. no sound (`microphonePhase == .noSound`): the existing no-sound line with the attention glyph; the verdict is not shown, so "Too quiet" never sits beside "No sound from ...";
2. too loud: "Too loud. Move back a little." with the attention glyph, also after "Heard you", because the step is holding (below);
3. heard: "Heard you" with the ready glyph, unless a loud hold is waiting for a verdict from a new device; in that case the row stays empty and the announcement stays the headline;
4. too quiet or good: "Too quiet. Move closer or speak up." or "Sounds good.", plain, in callout ink-2, no glyph;
5. otherwise no text.

Glyph rows keep today's ink text. Nothing in the row is gold. The row reserves one callout line of height from the moment the meter shows (two when it wraps at the column width), and its text fades in over `quick` (`reduceMotionFade` under Reduce Motion), so the first sound does not push the column down.

**Advance.** "Heard you" still advances the step after 600 ms, except while the verdict is too loud: then the step waits, the row says why, and Continue stays available. When the verdict leaves too loud with the check heard, the advance is scheduled once. The hold is a flag (`advanceHeld`), not the previous verdict, so a device change during the hold, which clears the verdict, does not count as leaving too loud: the step waits for a verdict from the new device. Kept rather than cut (review finding 5): without the hold the Too loud line would show for under a second before the step leaves, so it would be a hint nobody can read. The cost is a new gate in `OnboardingModel.sampleLevel`, listed under "Integration with in-flight changes".

**VoiceOver** hears the verdict (D11): the row posts its own announcement for the verdict lines (too quiet, good, too loud) once the line has stood for 1 s, so a blind user whose input is too loud is told why the step waits. "Heard you" and the no-sound line are already announced by `OnboardingViewState.announcement` and are not posted twice. While Too loud holds the step after "Heard you", `announcement` stays the headline, so VoiceOver never hears "Heard you" while the row says Too loud; it hears it when the verdict leaves too loud.

The lead's three words are kept as each line's first words; the short second clause tells a first-time user what to do (first-time-user lens, 2026-12-07). Open question 3 asks whether the owner wants the thresholds tuned after real use. The tracker is stepped by `OnboardingModel.sampleLevel` every 33 ms (the same tick `MicrophoneCheck` uses), so silence advances its window even though `level` does not change.

The paragraph sentences that name the meter change: "Say something. The meter moves when Halo hears you." becomes "Say something. The mark fills when Halo hears you.", and "The meter hasn't moved. Check the input in Sound Settings, then say something." becomes "The mark hasn't moved. Check the input in Sound Settings, then say something."

### D7. Settings keeps its ruler

Settings › Dictation's meter sits beside the microphone picker in a dense form, at the size of a control row; a 75 pt mark does not fit there and an 18 pt one would be too small to read a level from. DESIGN.md's "No waveform bars" is about the live mark (no bars inside or beside it standing in for it); the Settings ruler is a level instrument, not a waveform. It stays unchanged, including its gold-when-listening rule. `LevelMeterView` therefore keeps its one caller. Open question 2 asks the owner to confirm.

### D8. Try it's column

The ruler is removed from Try it's listening body; the timer and the hands-free line stay. The "Listening" word moves from gold-ink to ink-2, as the bar's label is (DESIGN.md floating bar anatomy: the word is secondary, the mark carries the state), so the only gold on the screen while recording is the mark itself. "Writing" is already ink-2. Copy is otherwise unchanged.

### D9. The live level reaches the mark directly

The bar's display link reads `dictation.level` each frame. Onboarding's view state carries a level that changes at most every 33 ms and only by 0.1 dB, so reading it would make the plate step at 30 Hz while the bar moves at the display's rate. `OnboardingActions` gains one optional closure, `level: (@MainActor @Sendable () -> Double)?`; `OnboardingModel` supplies `{ [weak self] in self?.capture?.level ?? MicrophoneCapture.floor }`. One closure serves both steps because Try it records from the step's own capture (`TryItSession(capture: { [weak self] in self?.capture }, ...)` in `OnboardingModel.swift`, and `startRecording` sets `recordingCapture = capture()` in `TryItSession.swift`), so `TryItSession` is not touched. The capture's level is already the hub's smoothed level (15 ms attack, 120 ms release; no second smoother). The fallback `MicrophoneCapture.floor` (-100) equals `FloatingBarMotion.stoppedLevelDBFS`, which `HourglassMarkView` treats as "keep the last fill", as the bar does. When the closure is nil (fixtures, tests), `PlateView` reads the state's level. No new capture client, no change to the hub.

### D10. Reduce Motion

As the bar: no streak, no turn, no eased motion, each state change a 120 ms opacity change. `LiveMarkView` treats Reduce Motion as on when the environment says so or `model.reduceMotion` is set (the bar's rule), and chooses its rendition with a pure helper, `LiveMarkView.rendition(ribbonHeight:reduceMotion:) -> .glyphStills | .reduced | .live`:

- **`.glyphStills`** only with Reduce Motion at the bar's height (`ribbonHeight == HourglassSamples.canvas`): the bar's `FloatingBarGlyph` stills in `ReducedMotionMark`, unchanged. The 28 pt glyph files fit only that well, and DESIGN.md allows the small optical master only from 14 to 32 pt, so no other height uses them.
- **`.reduced`** with Reduce Motion at any other height: the same `HourglassMarkView`, given a model with `reduceMotion` set, shows per-state stills that match the bar's still family:
  - listening keeps the level fill live but unanimated: `setFill` already runs with actions disabled, so the mask steps without easing, which Design/Brand/README.md's Reduce Motion line allows ("the live level still steps without easing"). A fully gold mark during silence would tell a first-time user Halo hears them loudly when it hears nothing, on the one step whose job is to prove the microphone. The display link runs, as in live listening (D12). The 150 ms finalizing hold keeps the last sampled fill, so the mark does not jump on release;
  - writing is the matte gold ribbon, full (ghost hidden, gold at fill 1, no streak): the ribbon of the bar's processing still (`halo-processing.svg`, "the mark, static, in matte gold"). It is distinct from the failed still, so writing and a failure never look alike (DESIGN.md, Differentiate Without Color);
  - ready is the lower lobe gold over the 25 percent ghost, with no turn: the live ready's end frame. The bar's processing still also serves ready, but the bar collapses within 180 ms of ready, while the plate holds the result, and "gold settles into the lower chamber" is the authored end frame for it. The processing glyph's separate chamber shape is a small-master still-frame detail that the live mark does not draw; adding a chamber layer for Reduce Motion only would be a second shape the live states never use. Design/Brand/README.md's Reduce Motion line is amended to say this (task 6.1);
  - paused and failed are the ink-3 ribbon; paused is set with actions disabled (no 180 ms colour fade).
  Each state is its own view keyed by state, crossfaded over 120 ms like `ReducedMotionMark`.
- **`.live`** without Reduce Motion: the live `HourglassMarkView`.

`HourglassMarkView` reads `model.reduceMotion` for `.reduced`; the bar never hands it a reduced-motion model at 18 pt (it shows the glyph stills), so the bar does not change. On Try it under Reduce Motion the stepping fill keeps the level feedback the ruler used to give.

### D11. VoiceOver

The bar's mark is hidden from VoiceOver because the bar carries the label. On the plate, the glossy still stays hidden, as today. The live mark is one element (`.accessibilityElement(children: .ignore)`) labelled "Halo" whose value comes from `OnboardingLiveMark.accessibilityValue(_:verdict:)`: "Listening" (listening, including the 150 ms hold), on the Microphone step "Listening, too quiet", "Listening, sounds good" or "Listening, too loud" once a verdict exists (this replaces the old ruler's "Input level" value, so the level stays readable), "Writing" (writing), "Done" (ready) and no value for the failed still. The step's existing announcements ("Listening", "Writing", the result text, the message, "Heard you", the no-sound line) are unchanged, and the mark posts none of its own; the Microphone status row posts the verdict lines (D6). A HaloUI test hosts `PlateView` and walks its accessibility tree (task 3.4), because `HourglassMark` and `ReducedMotionMark` are hidden inside and a label applied the wrong way would be silently dropped.

### D12. Energy

No display link while idle: the glossy still has no live view, and `HourglassMarkView` starts its link only in listening (live or `.reduced`) and stops it in every other state (existing behaviour, now tested at the plate's size through an internal `isSampling` accessor). Writing's streak is a Core Animation dash animation that runs in the render server and is removed when writing ends. The plate's view is inside the onboarding window, so it stops when the window is closed; `OnboardingModel` already stops the capture on minimize.

### D13. Snapshots and the family check

New whole-window registry entries in `App/WindowSnapshot.swift`: `onboarding-microphone-quiet`, `onboarding-microphone-good`, `onboarding-microphone-loud` (the row and a matching fill), `onboarding-microphone-heard-loud` (heard while too loud: the Too loud row with the attention glyph, no "Heard you"), `onboarding-microphone-no-sound-quiet` (no sound after a quiet verdict: only the no-sound line), `onboarding-try-writing`, and `live-mark-family`. The writing fixture is `tryIt(.writing)`; `mark` is `PlateView`'s private state, so the fixture cannot inject a stepped model: the plate's own 150 ms recheck runs well inside the snapshot's 1.5 s settle and the PNG shows the streak, while the recheck itself is unit-tested through `OnboardingLiveMark.step` (task 3.3). `live-mark-family` is a Debug-only window from `App/LiveMarkFixtures.swift` that sets the bar's 28 pt well and the plate's 96 pt mark on a Lydite plate side by side for listening at -40, -24 and -8 dBFS, writing, ready, paused, failed, and the Reduce Motion rendition of each at both sizes, plus the notch row (D2), so a reviewer can see the bar and the plate read as one family and how far the notch differs. The existing onboarding entries (`onboarding-microphone-granted`, `-no-sound`, `onboarding-try-listening`, `-hands-free`, `-result`, `-it-cleaned`, `-fallback-engine`, `-too-short`, `-silence`, `-error`) re-render with the live mark. The registry grows by 7 entries (14 PNGs); the docs take the total from `App/WindowSnapshot.swift` at the time of the change.

## Integration with in-flight changes

- `add-model-self-test` edits the Ledger rows (`LedgerRow`, `LedgerView` in `PlateView.swift`, ledger fields in `OnboardingViewState`). This change edits only `PlateView`'s mark block (the `if let mark = Self.glossyMark` block at the top of `body`) and leaves `LedgerView` and `LedgerRowView` untouched. Conflict surface: the top of `PlateView.body`.
- `add-onboarding-shortcuts` adds a step (`OnboardingStep`, `OnboardingFlow`, headline and primary switches) and changes step progression. This change does not touch `OnboardingFlow.swift` or any `switch currentStep` in `OnboardingViewState`. `OnboardingLiveMark.input(for:)` switches on `currentStep` with a `default: nil`, so a new step shows the glossy still without an edit here.
- **Conflict surface: `OnboardingModel.sampleLevel` and `scheduleAdvance` gating.** The Too loud hold (D6) adds a gate before `scheduleAdvance()` in `sampleLevel` and one deferred call when the verdict leaves too loud. If `add-onboarding-shortcuts` changes how the Microphone step advances, the lead keeps the gate on whatever call replaces `scheduleAdvance()` for the Microphone step.
- `OnboardingViewState.swift` edits are limited to: one stored property `levelVerdict: LevelVerdict?` with its `init` parameter (defaulted, so every existing caller compiles), the two meter sentences (D6), one optional closure `level` in `OnboardingActions` with its defaulted `init` parameter, and one line in `announcement`'s Microphone case (the headline while Too loud holds after "Heard you", D6; review fix 2026-12-07). The mapping, the status row and the verdict lines live in two new HaloUI files; the tracker lives in a new HaloPlatform file.
- `MicrophoneStepBody.swift`: the ruler and the proof-line block become the one status row. `add-model-self-test` and `add-onboarding-shortcuts` do not edit this file as far as their proposals say; if one does, the lead keeps the single row.
- `OnboardingInputs` gains `levelVerdict` (defaulted); `OnboardingModel` changes `startCapture`, `stopCapture`, `captureEvent`, `sampleLevel` and `actions` only.
- `App/WindowSnapshot.swift` and `App/OnboardingFixtures.swift` gain lines; the lead renumbers nothing.
- `AppTests/LibraryAccessibilityTests.swift` (add-library-views) is not changed by this change. Task 8.5 found that its AX read lists only the windows on the active Space, so it fails with "0 elements" while another app is in full screen. An interim off-Space known-issue guard (784cea31) was reverted to develop's assertions (7a395597) because `fix-test-stability` (4ac99883) makes the same change; that change owns the fix, and `git diff develop...HEAD -- AppTests/LibraryAccessibilityTests.swift` is empty here.

## Dependencies

None added. Checked 2026-12-06 against the repository: the change uses AppKit, QuartzCore and SwiftUI from the macOS 26 SDK in Xcode 26.0.1, and the existing `HaloUI` sources; `Package.resolved` is unchanged.

## Risks / Trade-offs

- [A 75 pt matte ribbon looks flatter than the glossy one beside the swap] It has no glossy faces or highlight, but it is the glossy mark's own silhouette and weight (D3, "Weight above 32 pt"; pixel overlap above 95 percent), the boxes match within 1 pt (task 2.4), and the swap is a 140 ms crossfade; the glossy rendition stays for the plate's still moments, and DESIGN.md's Renditions rule is amended to allow the matte live ribbon on the plate while a microphone session is live (task 6.1). Reviewed in `live-mark-family` and the onboarding PNGs.
- [CAShapeLayer masks scaled by path transform could cost more at 75 pt] The cost is per changed frame, the same layer count as the bar; the display link runs only while listening. The plate's Microphone step runs it for as long as the step shows, which is what the 40-tick SwiftUI ruler did at 30 Hz.
- [The verdict thresholds come from smoothed RMS, not true peak] -12 dBFS RMS approximates clipping peaks for speech (crest factor 12 to 15 dB); an input that clips only on plosives can still read "Sounds good". Accepted: the line's job is to catch a muted, distant or overdriven input, and the thresholds are constants beside `MicrophoneCheck` that can be tuned (open question 3).
- [Room noise above -60 dBFS gets "Too quiet" after 3 s with nobody speaking] The advice ("Move closer or speak up") is still right when Halo has not heard the user for 3 s; the gate keeps the first, immediate line from firing on noise.
- [Holding the advance on Too loud surprises a loud talker] Continue stays enabled, the row says what to do with the attention glyph, VoiceOver hears it, and the step advances by itself as soon as "Heard you" stands and the verdict is not too loud.
- [The island still differs from the bar] Recorded (D2), named in the proposal, shown in the family window; unchanged from today.
- [Merge conflicts with the two in-flight onboarding changes] Seams above; the lead merges.

## Open Questions

1. Owner decision 20: unify the island's waist-outward meter with the bar's bottom fill (or the reverse)? When settled, a follow-up moves the notch wing onto `LiveMarkView`.
2. Should Settings › Dictation's tick meter also become the live mark (or a line)? This change keeps it (D7).
3. Are -50, -40 and -12 dBFS (and the 3 s quiet-microphone rule above -60 dBFS) the right gate, bands and wait after real use on the built-in microphone, AirPods and a USB microphone? They are constants in `MicrophoneLevelTracker`, the band edge and floor shared with `MicrophoneCheck`.

Defaults adopted until the owner decides (2026-12-13, lead rule: no owner question blocks the merge):

- Question 1: keep the island's own renderer and the bar's bottom fill as shipped. Rationale: the lead already confirmed D2, and the notch redesign change is the one that moves the notch onto `LiveMarkView`, so nothing shipped changes twice.
- Question 2: keep Settings › Dictation's tick meter (D7). Rationale: a 75 pt or 18 pt mark does not fit or read in a form row.
- Question 3: keep -50, -40 and -12 dBFS and the 3 s quiet rule. Rationale: they are shared with `MicrophoneCheck` and pinned by tests; the owner's real-microphone walkthrough (tasks.md section 11) is where they get tuned.

## Review decisions

- Lead confirmed D2: (2026-12-07, the lead) the notch island keeps its own layer-tree renderer in this change. The notch is being redesigned end to end in a separate owner-requested change (halo-notes/notch/design.md: geometry, icon controls, hover and expand motion); that change adopts the shared LiveMarkView this change introduces, so rewiring the v1 notch renderer here would touch code about to be replaced. No third renderer is added.

Plan review findings (2026-12-07), applied unless noted.

- Reduce Motion stills at plate size did not match the bar's, and a full-gold listening still misled on the Microphone step: applied (D10). Listening steps the live fill without easing; writing is the matte gold ribbon like the bar's processing still; the difference for ready is recorded in D10 and Design/Brand/README.md is amended (task 6.1). Both sizes' Reduce Motion rows are in the family window.
- The notch is dropped from build item 1: applied. The deviation is named in proposal.md, the lead confirms it before implementation (task 1.1), and the family window gains a notch listening row through the public `MeterRibbon` (D2, D13).
- Live mark colours may resolve from the window's appearance, not the plate's forced-dark environment (two findings): applied (D3 "Appearance", task 2.5 test, task 5.3 review line).
- DESIGN.md Renditions not amended for a matte mark at 75 pt (three findings): applied (task 6.1 amends the Renditions bullet and the Glossy colour line, with a grep in its verify).
- Holding the automatic advance on Too loud widens the merge surface (nit): kept, with the reason in D6, and `OnboardingModel.sampleLevel` / `scheduleAdvance` gating is listed as a conflict surface.
- `LevelVerdictTracker` duplicated `MicrophoneCheck`'s -40 dBFS threshold (nit): applied by moving the tracker into `HaloPlatform` beside `MicrophoneCheck` (`MicrophoneLevelTracker`, sharing `heardLevel` and `soundLevel`); `LevelVerdict` and its lines stay in `HaloUI` and the app maps between them.
- `LiveMarkView`'s own frame contradicted the plate's 96 pt frame, and the 32 pt glyph threshold was speculative: applied. `LiveMarkView` fills its caller's frame; the glyph stills are gated on `ribbonHeight == HourglassSamples.canvas` (D3, D10, task 2.5, spec).
- `TryItSession.liveLevel` duplicated the step capture's level (nit): applied; verified in `OnboardingModel.swift` (`TryItSession(capture: { [weak self] in self?.capture }, ...)`) and `TryItSession.swift` (`recordingCapture = capture()`). The field and its test are dropped (D9, task 4.1).
- The live view's first frame used the stale `@State` model (nit): applied; `PlateView` derives the drawn model in the same body pass (D4).
- Scaling tests could not catch a wrong `layoutLayers` or `levelMask` width: applied. Task 2.1 checks the host box and the mask width on a 96 pt view; task 2.4 measures the real view's layer frames; the constant `HaloBrand.plateMarkRibbonHeight` is defined in task 2.1 and used by the tests, so the "task 3.4" reference is gone.
- Reduce Motion finalizing hold and paused broke the stills, untested: applied, adapted. Because listening under Reduce Motion now samples (first finding), the hold keeps the last sampled fill rather than a full ribbon, and the test is `reducedFinalizingHoldsTheSampledFill`; `reducedPausedHasNoFade` and a tested rendition helper are added (task 2.3, 2.5).
- Nothing verified the plate's VoiceOver element: applied (task 3.4 hosts `PlateView` and walks the accessibility tree).
- The 150 ms writing re-step and the no-second-turn rule were untested: applied (`OnboardingLiveMark.step` tested in task 3.3, `readyTwiceTurnsOnce` in task 2.3; D13 wording corrected).
- Smaller Microphone spec-to-test gaps (nit): applied (Continue pressed while Too loud in `tooLoudHoldsTheAdvance`, a gold-token grep on `MicrophoneStepBody.swift`, the device-change reset placed before the `.heard` guard and tested after "Heard you").
- The new line could contradict the lines already on the step: applied by folding "Heard you" and the no-sound line into one status row with a fixed order (D6), with `microphoneStatusIsCoherent` and two new snapshots.
- VoiceOver users lost the level readout and the Too loud hold was silent: applied (D11 value carries the verdict; D6 row announcements; tested in task 3.3).
- Writing looked the same as a failure under Reduce Motion: applied with the first finding. One correction to the finding's description: `halo-processing.svg` draws the ribbon in matte gold (`fill="url(#g)"`), not ink, with mark-light at 90 percent in the lower chamber (Design/Brand/README.md Glyphs table), so the plate's writing still is the matte gold ribbon, and failed stays ink-3.
- The quiet-microphone user got no line: applied (D6 quiet-microphone rule, tracker test).
- Too loud at -6 dBFS would almost never fire (nit): applied; the band edge is -12 dBFS.
- The line appeared from nothing and pushed the column down (nit): applied (reserved height and a fade, D6).
- Try it gave no level feedback under Reduce Motion (nit): resolved by the first finding (the fill steps without easing under Reduce Motion).

No finding was rejected.

Implementation review findings (2026-12-07), fixed in the review fix commit.

- The plate's live ribbon was about half as thick as the glossy mark it replaces (the 18 pt band scaled up), which the bounding-box test could not see: fixed by drawing the thick master's silhouette above 32 pt (D3 "Weight above 32 pt") with a pixel-overlap test.
- A device change during the Too loud hold scheduled the advance with no reading from the new device (nit, two reviewers): fixed with the `advanceHeld` flag (D6), tested in `verdictResetsOnDeviceChangeAfterHeard`.
- VoiceOver heard "Heard you" while the row said Too loud (nit, three reviewers): fixed in `announcement` (D6, D11), tested in `microphoneStatusIsCoherent`.
- `PlateAccessibilityTests` left the process-wide accessibility flags on (nit): fixed; the test turns them off again when it is done.
- Task 8.5's tick cited evidence that no longer exists, and the full `make test` still fails on `AneSchedulerTests.historyPassRunsAfterALaterFinalAndBeforePost` under load, also alone: 8.5's record is rewritten with the failures, and the full `make test` was rerun after the fixes: `Passed`, 1590 passed, 0 failed, 16 skipped (tasks.md 8.5); the starvation test and its code are outside this change (`HaloML` has no diff) and stay with the lead's `fix-test-stability`. The ledger had named the wrong suite for the timing failure (nit): corrected.
- Not changed (nits): the onboarding model still publishes the level about 30 times a second for the existing state (removing it is outside the D9 seam); the 150 ms writing delay spelled in three places; `MicrophoneLevelTracker.reset()` (named in the spec and the package guide); the `ribbonHeight` runtime resize path; the 48 px text shift between glyph and plain status lines (the glyph row is the attention state by design); the held Ready frame's turned gradient (the bar's own Ready, D4); the docs and snapshot counts after develop moves on (the lead's merge); the owner's local paths in tasks.md (the convention every change's ledger follows); the `LibraryAccessibilityTests` known-issue change (later reverted to develop's assertions in 7a395597, because the lead's `fix-test-stability` makes the same change; see integration).

## Review

Product review (2026-12-07, task 5.4), first-time-user lens and the quality bar, from the light and dark PNGs of `live-mark-family`, the `onboarding-microphone-*` and `onboarding-try-*` entries and `onboarding-welcome`.

- Halo hears you: yes, from the plate alone. The mark fills from the bottom with the voice over a 25 percent ghost, so silence reads as an empty ribbon, not a missing one (`onboarding-microphone-quiet`, `-good`, `-loud`, `onboarding-try-listening`), and the level steps without easing under Reduce Motion.
- Halo is writing: yes. The ribbon turns ink-3 with one gold streak on the figure-eight and no glow (`onboarding-try-writing`); under Reduce Motion it is the full matte gold ribbon, which never looks like the ink-3 failure still (`live-mark-family`).
- Halo is done: yes. Gold settles into the lower chamber after one half turn and stays while the result shows (`onboarding-try-result`); a failed attempt is the ink-3 still with no gold (`onboarding-try-error`).
- The status row says what to do and never contradicts itself: one line at a time in a fixed order. Too loud says "Move back a little." with the attention glyph, also after "Heard you" (`onboarding-microphone-heard-loud`); no sound after a quiet verdict shows only the no-sound line (`onboarding-microphone-no-sound-quiet`); the quiet and good lines are plain ink-2. The row wraps and is never cut.
- VoiceOver on Too loud: the mark reads "Halo, Listening, too loud" and the row announces "Too loud. Move back a little." once it has stood for 1 s, so the user learns the reason and the fix; the step advances by itself once the level drops, and Continue stays available (`tooLoudHoldsTheAdvance`, `PlateAccessibilityTests`).
- Placeholders or dead controls: none in the onboarding windows. One finding, fixed in this change: a live mark built while already paused (a Reduce Motion change mid-pause, the family window) drew an empty ink-3 ribbon, because only the Reduce Motion branch set the frozen fill; `HourglassMarkView.showPaused` now sets it for both renditions (`newPausedViewShowsTheFrozenFill`). The bar's Reduce Motion failed well in the family window is empty by design (the bar shows its notice card, not a mark), and its label says so.
- Against the competitor's mic test (a level meter plus Change microphone, and an AirPods warning; research 01 sections 3.21 step 5 and 3.17): Halo has the picker and the Bluetooth line as well, the brand mark itself is the meter with the same motion the user then sees on the bar, and a verdict line says whether the level is right and what to do, which a bare meter does not.
- The notch row in `live-mark-family` shows the island's waist-outward wing mark next to the bar's bottom fill, the gap D2 records for the notch redesign change.
