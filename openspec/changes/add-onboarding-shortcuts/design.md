# Design: add-onboarding-shortcuts

## Context

The owner asked on 2026-12-07 that "all things should feel very intuitive and easy to use" and that "during onboarding make sure shortcuts are set up as well and tell the user about the shortcuts". The lead added synthesis row 7c for it: onboarding sets up the dictation shortcuts and teaches them, so a first-time user knows every core shortcut without reading anything.

What exists on `develop` (read 2026-12-07):

- `App/Onboarding/OnboardingFlow.swift` orders the steps per permission regime: Welcome, Microphone, typing (and Input Monitoring when needed), Try it, Any app, Complete. A later change adds a step as one case, one view and one line (add-permissions-onboarding D12).
- Try it (`TryItSession`) listens in the onboarding window with a local `NSEvent` monitor (no Input Monitoring), for Fn (key code 63) or Control and Option, and Esc. While it shows, `DictationController.suspended` is true (add-dictation D12). Its headline is "Hold Fn and say hello." or, when the Globe key does something, "Hold Control and Option and say hello." Any app's `keyName` follows the same rule.
- `HaloPlatform` owns the keys: `DictationKey` (`fn`, `rightOption`, `rightCommand`), `KeyMapper` (pure, key and Control and Option chord; internal statics `keyCode(for:)`, `isDown`, `independentFlag`, `rightOptionBit` 0x40 and `rightCommandBit` 0x10), `DictationMachine` (pure; 300 ms minimum hold, 500 ms double-tap window, Fn + Space lock, tap behavior), `SessionKeys` (Esc, Space and the pause chord registered only while a session needs them, through `CarbonSessionHotkeys`), and `DictationShortcuts.swift`, the only file that imports KeyboardShortcuts 3.1.0 (lint guard 11). `ShortcutAction` has Toggle (no default), Pause (Control-Shift-Space, spike S1), Paste Last (Control-Command-V) and Copy Last (Control-Command-C). `ShortcutLookup` exposes recorded shortcuts as plain values: `menuKey` (layout-aware, from KeyboardShortcuts' `nsMenuItemKeyEquivalent`) and `chord` (Carbon key code plus modifiers). `ShortcutRecorder` wraps `KeyboardShortcuts.Recorder` with Halo's duplicate and in-app refusals (add-library-views D14).
- `DictationSettings` stores the key, the key behavior (hold or tap), `controlOption` (the fallback chord; on by default when the Globe key is not Do Nothing) and `keySpace` (Fn + Space, Fn only).
- Settings › Dictation's Shortcuts section has the key picker ("Hold to dictate"), the behavior picker, the Control and Option toggle, Fn + Space, the recorders and a static Cancel row. `GlobeKey.advice` and `SystemSettingsPane.keyboard.guideLines` already name the Globe fix: "Keyboard › Press 🌐 key to › Do Nothing" and "Keyboard › Dictation › Shortcut: a choice other than the 🌐 key".
- Diagnostics (`App/Diagnostics/DiagnosticsInputs.swift`) names its hotkey row "Fn key listening" with "Holding Fn in other apps won't start dictation.", and marks the Globe row as attention whenever the Globe key is not Do Nothing. The onboarding hotkey step's headline is "Let Halo notice the Fn key." (`OnboardingViewState`). Complete's listener row is `CompletionRow(name: "Fn key", ...)` in `OnboardingInputs`.
- The status item menu shows the chords of Paste Last and Copy Last only. The Help menu has Halo Diagnostics, Privacy Policy, Terms of Service and Acknowledgements.
- `LibraryShortcuts.table` lists every in-app chord and global default; `ShortcutCollisionTests` checks the main menu against it.
- KeyboardShortcuts 3.1.0 (checked in the pinned checkout): `isEnabled(for:)` requires `hasActiveHandlers(for:)`, which is false for any name in `disabledNames`; `disable(_:)` unregisters the name's hot key; `registerIfNeeded(for: name)` is guarded by `hasActiveHandlers`. Its change notification (`shortcutByNameDidChange`) is internal. `Recorder` reports only a saved shortcut (`onChange`); `RecorderCocoa` is an `NSSearchField` and has no focus callback.

The lead's brief lists Option-Space for pause and Fn + Space as a toggle. The code and the synthesis disagree, and this change follows them: the pause default is Control-Shift-Space (`ShortcutAction.defaultShortcut`, synthesis 3 "Pause / resume", spike S1: Option-Space is not reliably Halo's to take), and Fn + Space during an Fn hold turns push-to-talk into hands-free (`DictationMachine.space()`, `DictationSettings.keySpace`), which is a lock, not a separate toggle. Toggle Dictation is a recorded chord with no default.

The gap against the research: synthesis 4.10 lists "Onboarding: permissions, mic test, shortcut test, language, practice" as a v1 must; Wispr Flow's setup has a shortcut test and a practice step (docs/research/01-wispr-flow.md section 3.21, steps 6 and 8) and moves Macs without an Fn key to Ctrl+Opt (step 6); docs/research/02-dictation-competitors.md section 5 says Fn shortcuts only work on Apple keyboards and Halo must offer a non-Fn default for external keyboards. Halo has the mic test and Try it, but no shortcut test, no practice of the lock, pause, cancel or Paste Last, no detection of keyboards without Fn, and no shortcut reference after setup.

## Goals / Non-Goals

Goals:

- A first-time user leaves onboarding knowing how to start, lock, pause, cancel, paste and copy, with keys that work on their keyboard, having pressed each one once.
- Every surface names the same key: Try it, the Shortcuts step, Any app, Complete, the menu bar menu, the Keyboard Shortcuts window, Diagnostics and the hotkey step.
- A user whose Globe key or a chord conflicts sees the conflict and its exact fix in the step, with a one-click way around it.
- The shortcuts stay findable: the menu bar menu, Help › Keyboard Shortcuts and Settings › Dictation.

Non-Goals: new actions or default chords, more than one binding per action, rebinding Esc, mouse buttons, Command Mode, Transforms, Record Meeting (each stays with its own change; see proposal "Out of scope").

## Decisions

### D1. A numbered Shortcuts step between Try it and Any app

`OnboardingStep.shortcuts` (raw value `shortcuts`, plate name "Shortcuts") joins every regime right after Try it: `[..., .tryIt, .shortcuts, .anywhere, .complete]`. Reasons: Try it proves the microphone and the model with the starting key (D20) inside Halo's window, so the user has felt one dictation before choosing a key; Any app then uses the chosen key system-wide, which is the real test of the choice. This matches Wispr's order (mic test, shortcut test, practice; 01-wispr-flow 3.21). Rejected: before Try it (a choice before any experience of what the key does), and merged into Any app (Any app's focus is in TextEdit with the non-activating guide panel; practice there would split between two windows and could type into the user's document).

The step is skippable like every step: its primary button is always Continue, nothing on it is required, and Continue records nothing in `onboarding.skipped`. `OnboardingProgress.step` stores it like any step, so a reopened onboarding resumes on it.

### D2. Control and Option becomes a dictation key

`DictationKey.controlOption` (raw value `controlOption`, display name "Control and Option") is a fourth key in the step and in Settings' "Hold to dictate" picker. With it chosen, the Fn key does nothing for Halo, so a Globe key set to Emoji or input switching no longer competes.

- `KeyMapper`: `.controlOption` has no key code of its own. `keyHeld` never becomes true for it, and the chord is allowed whenever VoiceOver is off (`controlOption || key == .controlOption`), so every press reaches `DictationMachine` as `keyDown(chord: true)`. `reconcile` and the VoiceOver rule are unchanged. The static switches over the key become exhaustive for the new case: `keyCode(for:)` returns `CGKeyCode?` (nil for `.controlOption`) and `independentFlag` returns an empty set, so the key path never fires and only the chord path runs.
- One public key test, `DictationKey.isDown(in flags: CGEventFlags) -> Bool`, replaces the internal `KeyMapper.isDown`: Fn by the function flag, Right Option by device bit 0x40, Right Command by device bit 0x10, and `.controlOption` true when both device-independent Control and Option flags are set. `KeyMapper`'s key path keeps using it for the three single keys (its chord path keeps its own rule); the practice (D3) uses it for all four, so the card and the hotkey cannot drift.
- `DictationSettings.controlOption` reads true while the key is `.controlOption` (its setter still stores the explicit choice), so existing readers keep working. `keySpace` stays Fn-only.
- Settings hides the "Control and Option also start dictation" toggle while the key is `.controlOption` (it would be a dead control); the behavior picker reads "Control and Option keys".
- The exhaustive key-name switches in `AppDelegate.chordName`, `IslandHost` and `DictationsModel` gain the case ("Control and Option").
- Downgrade: an older build reads the unknown stored value as `.fn` (`DictationKey(rawValue:) ?? .fn`), so nothing breaks.
- Later changes: `add-command-mode` (synthesis 4.1 and row 21: Command Mode Fn + Ctrl, Transforms Ctrl+Opt+1 and Ctrl+Opt+2) must define its chords relative to the chosen key and resolve Ctrl+Opt+digit against a held Control and Option dictation key, since with `.controlOption` chosen every Transforms chord starts as a held dictation chord and Fn has no dictation role. Task 10.2 adds this note to synthesis row 7c.

The existing "Control and Option also start dictation" toggle stays for the other three keys (synthesis 4.1, Wispr parity).

### D3. Live key caps with a local monitor

While the step is visible, a local `NSEvent` monitor for `.flagsChanged` and `.keyDown` feeds `ShortcutPractice` (D5). A thin `PracticeKeyReader` (App, pure) builds the set of dictation keys physically down as `DictationKey.allCases.filter { $0.isDown(in: flags) }` from `event.cgEvent?.flags`, and for a key-down the `SessionHotkey` pressed (Carbon key code plus modifiers); it decodes no key bit itself (D2). A local monitor sees only Halo's own events and needs no Input Monitoring (as Try it, add-permissions-onboarding D10).

Each event is first gated in the App monitor:

- It counts only while the onboarding window is key.
- It is passed through untouched (not read, not consumed) while the onboarding window's `firstResponder` is a field editor (`NSTextView` with `isFieldEditor`) or an `NSSearchField`, that is while a recorder (`RecorderCocoa` is an `NSSearchField`) is editing. The check runs per event, so the recorder sees every chord whatever order AppKit runs local monitors in, and practice comes back on the next event after an Esc cancel or a click away. No KeyboardShortcuts import is needed (lint guard 11).

Every card lights while its key is down (the shortcut test); clicking a card, or pressing Space while it has keyboard focus (the macOS convention for a focused button; Return stays Continue, the window's default button), makes it the dictation key at once (`DictationSettings.key`). Pressing a key does not change the choice, so an accidental Control and Option press never switches the key.

### D4. Global shortcuts step aside while the step shows

On entry the step sets `DictationController.suspended = true` (as Try it does: `OnboardingModel`'s `dictation.setSuspended(step == .tryIt)` becomes `[.tryIt, .shortcuts].contains(step)`) and calls a new `LiveShortcuts.suspend(true)`, which disables the always-on KeyboardShortcuts names (Toggle, Paste Last, Copy Last) with `KeyboardShortcuts.disable(_:)`; `suspend(false)` re-enables them and keeps Pause disabled as `install(onPress:)` does. Without this, Carbon would deliver Control-Command-V to the global handler and the window would never see it. Suspension is in memory only (KeyboardShortcuts keeps `disabledNames` in memory), so a crash or quit cannot leave a shortcut off. `stopStep()` resumes both on every exit path: Continue, Back, closing or hiding the window (all through `windowDidClose`) and Complete. Any app (next step) therefore runs with every shortcut live. Termination needs no resume because nothing is stored.

After any recorder `onChange` while `.shortcuts` shows (D8), the step calls `suspendShortcuts(true)` again, so a newly recorded Paste Last or Copy Last chord can never be live globally while the step shows, whatever KeyboardShortcuts does on a save.

The conflict check (D7) does not depend on this order: it never reads `isEnabled(for:)`.

### D5. Practice through the real key mapper and state machine

`ShortcutPractice` (App, `@MainActor`, no I/O) owns a `KeyMapper` (stored key, `controlOption`, VoiceOver) and a `DictationMachine` built from the stored `keyBehavior` and `keySpace`, with an injected clock (`TestClock` in tests). The reader's events go through the mapper; machine effects drive a demo bar instead of capture and speech:

| Effect | Demo bar |
|---|---|
| `startCapture` with a new push-to-talk or hands-free session | `listening(labeled: false)` for push-to-talk; `listening(labeled: true)` for hands-free (the bar's wide layout with the timer, as the live bar shows toggle and hands-free) |
| `pauseCapture` / `resumeCapture` | paused / listening |
| `finish` | writing for 400 ms, then ready (the 240 ms half turn), then hidden; the practice feeds `settled(.inserted)` back |
| `cancel`, `cancelKeepingTranscript`, a discarded tap | hidden at once |

While a practice session listens, the bar's level comes from `PracticeLevel`, the same scripted envelope the demo uses (D6): from key-down it rises above the bar's -60 dBFS floor within 100 ms and drifts gently between about -30 and -18 dBFS on the practice clock; it freezes while paused and stops when the session ends. So a hold fills the hourglass and moves it, the beat the step teaches, without a microphone.

Keys that are not the dictation key are matched as Carbon key code plus modifiers against `ShortcutLookup.chord(_:)` (positional, as Carbon delivers them): the pause chord feeds `.pause`, Esc (key code 53) feeds `.escape`, Space during an Fn hold feeds `.space` when Fn + Space is on, and a recorded Toggle chord feeds `.toggle`. Matched practice keys are consumed (the monitor returns nil), so Control-Command-C never reaches the Edit menu.

A row is practiced (it ticks) when its action happens:

- Hold to talk: a push-to-talk session that lasted at least the minimum hold and finished.
- Lock hands-free: a hands-free session started (double-tap, or Fn + Space).
- Pause or resume: the pause chord paused or resumed a locked practice session.
- Cancel: Esc ended a practice session.
- Paste last and Copy last: the chord was pressed. Nothing is pasted or copied; the clipboard is never touched.

When Pause or Cancel is pressed with no session for it to act on, its caps still light, and the row's condition caption ("While hands-free", "While dictating") steps from ink-3 to ink for 1 s, so the user learns when it works without a sentence appearing. With tap behavior (`keyBehavior == .tap`) the first row reads "Tap to start and stop" and ticks on a finished toggle session; the lock row is hidden, because tap mode has no double-tap lock.

The practice never starts the microphone, never opens a speech session and never writes a dictation.

### D6. The demo: the floating bar's motion, on the plate, in rehearsal ink

The demo plays on the plate, in the mark's slot: on the Shortcuts step `PlateView` shows a `FloatingBarView(rehearsal: true)` with the dictation key's cap above it where the 96 pt mark stands on other steps. The plate is already Halo's motion stage (DESIGN.md "Onboarding": the one authored moment), the bar is the mark's live form, and moving the demo there frees the content column for the cards and the practice list (D15). The step index and the ledger below it are unchanged (D17).

On entry it plays a scripted demo once: the dictation key's cap presses and holds for 1.4 s while the bar listens with the `PracticeLevel` envelope, the cap releases, writing for 0.6 s, ready's half turn, hide; then two quick taps, the bar listens in its labeled (hands-free) layout for 1.4 s, one tap, writing, ready, hide (about 7 s). The labels "Hold to talk" and "Double-tap to lock" under the bar take ink in turn with the phase they show. A Replay control (arrow glyph and "Replay", plain button) plays it again. Any practice key press stops the demo and hands the bar to the practice, which also plays on the plate. Reduce Motion plays the same phases as stills joined by the 120 ms opacity change (DESIGN.md Motion): `ShortcutsDemo` exposes, per phase, whether the transition is motion or a fade, and the Reduce Motion fixture (D15) renders a still.

Gold means only that Halo is listening (DESIGN.md, the one rule). The demo and the practice do not listen, so the bar draws them in rehearsal ink: the listening ribbon fill uses `graphite` instead of the mark gold, and the writing hourglass draws its body in `border` with the figure-eight streak in `ink` instead of the live ink-3 body and gold streak. Measured 2026-12-07 (WCAG relative luminance): ink-3 against graphite is 1.67:1 light and 1.60:1 dark, ink against ink-3 is 2.86:1 and 2.63:1, both under DESIGN.md's 3:1 for meaningful graphics; ink against border is 4.27:1 light and 4.02:1 dark. The `border`/`ink` pair joins `tokens.json` `contrastTests` as `rehearsal_streak_3` (non-text, 3:1, light and dark) and `FloatingBarTests` asserts it next to the no-gold check. `FloatingBarView` and `HourglassMarkView` gain one parameter, `rehearsal: Bool = false`; the live panel never sets it. The motion, durations and shapes are the bar's own. (Amended in D18: the streak is now `on-graphite`, which keeps 3:1 under Increase Contrast.)

### D7. Conflicts and their fixes

The step checks, on entry and on every app activation while it shows:

1. **Globe key** (only while the chosen key is Fn): `HealthReport.globe` is not `doNothing`. The step shows the existing `GlobeKey.advice` sentence, the guide lines of `SystemSettingsPane.keyboard` (System Settings › Keyboard › Press 🌐 key to › Do Nothing; Keyboard › Dictation › Shortcut: a choice other than the 🌐 key), Open Keyboard Settings (the existing guide panel and deep link), and, when VoiceOver is off, Use Control and Option, which sets the key to `.controlOption` in one click. The conflict clears live when the user changes the setting (the health monitor refreshes on activation).
2. **VoiceOver with Control and Option**: `NSWorkspace.shared.isVoiceOverEnabled` while the key is `.controlOption`. The line says VoiceOver uses Control and Option, so they won't start dictation while it runs, and offers the other keys.
3. **A chord macOS uses**: `KeyboardShortcuts.Shortcut.isTakenBySystem` for the stored Pause, Paste Last, Copy Last and Toggle chords. The row shows the attention glyph, "macOS uses this shortcut.", the path System Settings › Keyboard › Keyboard Shortcuts…, and Change (D8).
4. **A chord another app holds exclusively**: one mechanism for every action. While the step shows, D4 has disabled Halo's own KeyboardShortcuts registrations (Pause is always disabled outside a locked session), so the check registers and unregisters each stored chord (Toggle, Pause, Paste Last, Copy Last) through `CarbonSessionHotkeys`. A refused registration can then only mean another process holds the chord: "Another app uses this shortcut." with Change. A chord that Halo's session key registrar currently holds (`SessionKeyRegistrar.registered` with its `pauseChord`) is skipped and reads no conflict. `isEnabled(for:)` is not used, because KeyboardShortcuts 3.1.0 reads false for every disabled name.

Rules 3 and 4 run as `LiveShortcuts.conflicts() -> [ShortcutAction: ShortcutConflict]` (`ShortcutConflict`: `.system`, `.otherApp`) in `DictationShortcuts.swift` (lint guard 11), which uses `CarbonSessionHotkeys` directly inside HaloPlatform, with the decision itself a pure function of (taken by system, held by Halo's session registrar, probe result) for tests. `ShortcutLookup` stays a pure value lookup with no conflict closure. Onboarding gets one closure, `OnboardingDictation.shortcutConflicts`, with fixed values in tests. The step runs it on entry (after suspension), on activation and after every recorder change, so a re-check while suspended reads the truth. A chord another app uses without an exclusive registration cannot be detected before it is pressed (K4); Apple Dictation's "Press 🌐 twice" shortcut has no supported read (K3), so the Globe guide names its path instead.

### D8. Recording a different chord in the step

Each of Pause, Paste Last and Copy Last has a Change control on its row that turns the row's key caps into `InAppShortcuts.recorder(action)`: the same `KeyboardShortcuts.Recorder` with Halo's duplicate and in-app refusals that Settings uses, so a refused chord shows the same sentence. While the recorder edits, the practice monitor passes events through (D3). When editing ends (a saved chord, Esc, or a click away; detected by `NSControl.textDidEndEditingNotification` on the onboarding window, or by the first-responder check on the next event), the row goes straight back to word caps. After a saved chord, the step re-applies suspension (D4), reads `ShortcutLookup` again, runs the conflict check again (D7), and clears the row's practiced tick. The recorder writes through KeyboardShortcuts as Settings does; nothing new is stored. Toggle Dictation (no default) stays in Settings and appears in the sheet only when recorded, because the step teaches the defaults a first-time user has.

### D9. The Complete step's summary

Complete gains a compact "Your shortcuts" block in place of today's listener row (`CompletionRow(name: "Fn key", ...)` in `OnboardingInputs`): one line with the hold (or tap) caps and the lock caps of the instructed key (D20), each with a two-word label, the hold cell carrying the listener's Ready or Off status glyph and words, so the key appears once. Under it, a plain button "Keyboard Shortcuts" opens the Keyboard Shortcuts window (D12), which lists pause, cancel, paste last and copy last; the step has just taught them. The plate's model ledger (`App/Onboarding/Ledger.swift`, `PlateView`'s ledger rows) is not touched (D17).

### D10. One shortcut sheet model

`ShortcutSheet` (HaloUI, plain values) is the one description of the user's shortcuts, built in the App by `ShortcutSheetInputs.make(settings:globeActs:lookup:registry:)` from `DictationSettings`, the Globe state, `ShortcutLookup` and `LibraryShortcuts`. HaloUI does not import HaloPlatform, so key and chord values cross as plain strings and `KeyChord`, as Settings does today. Each chord's caps come from `ShortcutLookup.menuKey` (the key string, already translated for the current layout by KeyboardShortcuts, plus `NSEvent.ModifierFlags`, which map straight onto `KeyChord`), so the caps and the menu bar menu show the same character on Dvorak or AZERTY. `ShortcutLookup.chord` (positional key code plus Carbon modifiers) is used only to match practice presses (D5). It holds:

- Dictation rows, in order: hold to talk (or tap to start and stop), lock hands-free (double-tap; plus "Hold Fn, then Space" while Fn + Space is on), Toggle when recorded, pause or resume ("While hands-free"), cancel ("While dictating", Esc), paste last, copy last, then any other `ShortcutAction` case with a recorded chord, by its `title`. Iterating `ShortcutAction.allCases` keeps the sheet correct when `add-meeting-capture` (Record Meeting) and `add-personalization` (Teach Halo) merge.
- Window rows: the `.bound` menu rows of `LibraryShortcuts.table(registry: .shipping)`, which already match the menus by test.

The key it names is the instructed key (D20). The step's practice list, the Complete block, the Keyboard Shortcuts window and the status menu's subtitle all read it, so the keys never disagree. The step's practice list shows each row's primary caps only (the Fn + Space alternative appears in the window).

### D11. Key caps

`KeyCapView` (HaloUI) draws one key: `sunken` fill, 1 pt `border` stroke, radius `sm`, at least 24 by 22 pt, label in Martian Mono (`monoCode`, 12 pt) in `ink`. Labels are the words printed on Mac keys: `fn`, `control`, `option`, `command`, `shift`, `esc`, `space`, and letters in capitals. The side-specific keys read `right option` and `right command` (about 94 pt at Martian Mono 12, width 87.5, measured with CoreText), because the left keys do nothing for Halo. A double-tap is one cap followed by `×2` in Martian Mono (the glyph is in the bundled font, checked with CoreText), never two identical caps, which read as a chord. VoiceOver reads it as "Right Option, twice".

Notation: words on caps everywhere Halo draws caps, not ⌃⌥⌘⇧ symbols, because the bundled Martian Mono has no glyph for the modifier symbols, ⎋, ↩ or 🌐 (checked 2026-12-07 with CoreText against `MartianMono[wdth,wght].ttf`), and a fallback face inside a cap would break the type rule. The menu bar menu and `KeyboardShortcuts.Recorder` draw the system's symbols; that is accepted as the system's own notation, and the recorder shows only while it edits (D8), so a row never stays in two notations.

A cap that is down fills `graphite` with an `onGraphite` label and settles with the `snap` spring; Reduce Motion makes it a 120 ms opacity change. Never gold. A practiced row shows the success glyph in `ink`. VoiceOver reads a group as the key names joined ("Control, Shift, Space").

### D12. Help › Keyboard Shortcuts

`ShortcutSheetWindowController` opens one titled window, "Keyboard Shortcuts", 480 pt wide, content-sized up to 640 pt and then scrolling. Its view owns a scroll view that paints `ground` under the titlebar (full-size content view, no band, no separator), with the content inside the safe area and generous insets (fix-main-window-chrome D2, D3). Two sections, "Dictation" and "In Halo's windows", each a list of label and key caps from `ShortcutSheet`; then "Change Shortcuts…" (secondary button), which calls an injected show-settings closure with "Dictation". One instance; showing it again brings it forward.

Refresh: KeyboardShortcuts' change notification is internal in 3.1.0 and recorded chords are not observable, so every `ShortcutRecorder` `onChange` (the Settings recorders and the step's) goes through one App hook, `AppDelegate.shortcutsDidChange()`, which rebuilds the sheet in the open window (and the status menu on its next open). Settings values are observed with `withObservationTracking` on `DictationSettings`, as `SettingsWindowController` already does.

It opens from Help › Keyboard Shortcuts with Command-/ (a new `.bound` row in `LibraryShortcuts.table`, owner `add-onboarding-shortcuts`, so `ShortcutCollisionTests` covers it; Command-/ is in no row today), from the menu bar menu's "Keyboard Shortcuts…", from Settings › Dictation's "Show All Shortcuts…" button in the Shortcuts section, and from Complete's "Keyboard Shortcuts" button.

### D13. Keys in the menu bar menu

`StatusItemController.Menu.update` shows a key on every dictation item that has one:

- Start or Stop Dictation: the recorded Toggle chord when there is one, and the subtitle (`NSMenuItem.subtitle`, macOS 14.4 and later) on two lines, "Hold <key>" then "double-tap to lock", or "Tap <key>" then "to start and stop" for tap behavior, from `ShortcutSheet` (the instructed key, D20).
- Pause or Resume Dictation: the pause chord (the item shows only during a locked session, when the chord works).
- Cancel dictation: Esc.
- Paste Last and Copy Last: unchanged.
- A new "Keyboard Shortcuts…" item after "Settings…".

These key equivalents are what the global shortcuts do; while the menu is open, pressing one runs the same action. `StatusItemTests` asserts, for every key and behavior, that the menu with the subtitle is no wider than without it, measured by the menu's own layout (`NSMenu.size`), so no subtitle widens or truncates it.

Amended in task 8.2 (2026-12-07): the planned one-line subtitle "Hold <key> · double-tap to lock" widens the menu on macOS 26.1. Measured with `NSMenu.size` on the menu's items (base width 320 pt), it reaches 360 pt for Control and Option, 344 pt for Right Command, and the tap form "Tap Control and Option to start and stop" 338 pt; only the Fn forms fit. Breaking at the natural pause keeps every word and fits every key at 320 pt, so the subtitle is two lines. The item is one line taller; nothing else changes.

### D14. Try it follows the stored key

`TryItSession`'s key handling uses a `KeyMapper` built from the stored key, `controlOption` and VoiceOver instead of hard-coding Fn and the chord. Its headline names the instructed key (D20): "Hold Right Option and say hello.", and "Hold Control and Option and say hello." when the key is Control and Option or when it is Fn with the fallback on and the Globe key acting. On a first run the starting key (D20) applies. If VoiceOver reserves that chord, Try it explains the conflict and directs the user to the existing accessible Hold to Talk control. Skip still leads to Shortcuts, where the user can choose another key.

### D15. Layout budget, fixtures and snapshots

Layout (`OnboardingView`): the content column is 384 pt wide (760 minus the 280 pt plate minus 2 × `xl4`), and the step body has about 330 pt between the headline and the pinned actions row. The demo is on the plate (D6), so the column holds:

| Part | Width | Height |
|---|---|---|
| Key cards, 2 × 2 grid (cap group and name per card; widest cap `right command` about 94 pt, `control` + `option` about 110 pt) | 2 × 188 | 2 × 52 + 8 = 112 |
| Gap | | 16 |
| Practice list, one column of six rows: SF Pro label leading (about 70 pt), condition caption trailing the label in ink-3 11 pt (about 95 pt), caps trailing (widest `control shift space` about 177 pt) | 70 + 95 + 177 + 3 × 8 = 366 | 6 × 30 = 180 |
| Gap | | 16 |
| Total | ≤ 384 | 324 of about 330 |

Tap behavior has five rows. A conflict or an open recorder may scroll the column (the actions row stays pinned, as on every step). If the default state still does not fit when rendered, the step splits into two sub-states behind one numbered step (choose, then practice) rather than scroll.

Complete: the compact block (D9) is one line of cells (caps over a two-word label) with Keyboard Shortcuts at the end of the line when it fits (Fn), or under the cells when the caps are wide (`ViewThatFits`), and replaces the listener row. The fixture `onboarding-complete-shortcuts` uses every completion row this branch can show (Microphone, Typing, the shortcuts block, the model rows, Fastest test, Any app) plus one spare model row (Parakeet v2's hallmark) in the fixture only, so the no-scroll check keeps headroom after the lead merges; the lead re-renders after merging. Amended at task 9.2: the plan named two spare rows "for the rows `add-model-self-test` adds", but that change adds no Complete row (its design changes the model rows' values only: "Checking", "Didn't pass", "Uses <Fallback>"), and two rows could not fit beside the block; see Review notes.

`OnboardingFixtures` gains a fixed `ShortcutSheet` and step states; `App/WindowSnapshot.swift` registers, one line each, in their own block:

`onboarding-shortcuts`, `onboarding-shortcuts-pressed` (Fn down, bar listening with a non-empty fill, hold ticked), `onboarding-shortcuts-writing` (the rehearsal writing frame at a fixed phase with the streak mid-loop), `onboarding-shortcuts-locked`, `onboarding-shortcuts-practiced` (every row ticked), `onboarding-shortcuts-reduce-motion` (a demo still), `onboarding-shortcuts-globe`, `onboarding-shortcuts-voiceover`, `onboarding-shortcuts-taken` (Paste Last taken by macOS), `onboarding-shortcuts-other-app` (Copy Last held by another app), `onboarding-shortcuts-recording` (the Pause recorder open), `onboarding-shortcuts-refused` (the recorder's duplicate sentence), `onboarding-shortcuts-right-option`, `onboarding-shortcuts-tap`, `onboarding-complete-shortcuts`, `onboarding-try-it-right-option`, `shortcut-sheet`, `shortcut-sheet-custom` (Right Command, tap, a recorded Toggle), `shortcut-sheet-not-set` (Copy Last cleared), `settings-dictation-control-option`, `diagnostics-control-option` (the hotkey row and Globe row with the key Control and Option). That is 21 entries and 42 PNGs. Existing Complete and hotkey entries change and are re-rendered and reviewed too. The demo is captured at a fixed phase (`ShortcutsDemoPhase`), so snapshots are stable.

No-scroll rule: the step's default, pressed, writing, practiced, right-option and tap states, and `onboarding-complete-shortcuts`, fit 760 by 520 with no scrolling.

### D16. Accessibility, privacy and logging

- VoiceOver: each card is a button with the key name and "Selected"; caps groups read as key names ("Right Option, twice" for a double-tap); the demo is one element ("Demonstration: hold to talk, double-tap to lock") with Replay as a button; a newly practiced row posts "Pause works." style announcements through the existing `announcement` seam. Keyboard: Tab reaches the cards, Replay, the Change controls and Continue; Space chooses a focused card.
- Privacy: the practice sees only keys pressed in Halo's own window while the step shows; no key, character or chord is logged or stored. No microphone, no network. The keyboard check (D20) reads IORegistry properties only and stores nothing but the starting key.
- Log lines (codes only): `onboarding shortcuts key=<raw>`, `onboarding shortcuts practiced action=<raw>`, `onboarding shortcuts conflict kind=<globe|voiceover|system|otherApp> action=<raw>`, `onboarding starting key=<raw> reason=<globe|noFnKeyboard|default>`, `shortcut sheet open source=<help|menu|settings|complete>`.

### D17. Integration with in-flight changes

- `add-model-self-test` edits onboarding's ledger: `LedgerRow.Phase` and two `OnboardingActions` closures in `OnboardingViewState.swift`, `Ledger.swift`, `PlateView`'s `LedgerView` rows, `OnboardingModel.swift` (the engine poll), fixtures and `WindowSnapshot.swift`. This change does not touch `Ledger.swift` or the ledger rows. Seams the lead merges: `OnboardingActions` gains one property, `shortcuts: ShortcutsStepActions` (with a default), next to its new closures; `OnboardingViewState` gains one property, `shortcuts: ShortcutsStepState?`, and the `.shortcuts` cases in its copy switches; `PlateView` gains one branch in the mark slot (the demo on `.shortcuts`), above `StepIndexView`, away from `LedgerView`; `OnboardingInputs` replaces the listener `CompletionRow` with the shortcuts block; `OnboardingModel`'s `startStep`/`stopStep` gain the step's lines; `WindowSnapshot.swift` and `OnboardingFixtures.swift` gain lines in a separate block. All are additive or confined to lines the other change does not edit.
- `add-meeting-capture` and `add-personalization` add `ShortcutAction` cases and edit `DictationShortcuts.swift` and `StatusItemController.swift`. D10 iterates `allCases`, so their actions appear in the sheet once recorded. Their status menu edits (meeting items) and this change's (keys, subtitle, one item) touch different lines of `update(...)`; the lead merges them.
- `add-meeting-capture` (about 100 lines) and `add-personalization` (about 14 lines) also edit `FloatingBarView.swift`, `FloatingBarModel.swift` and `HourglassMarkView.swift` (the meeting bar and the Teach Halo notices). This change adds only one `rehearsal: Bool = false` init parameter and a color choice where the fill, body and streak colors are read; the lead merges it beside their new cases.
- `add-llm-service` edits `Ledger.swift` and `WindowSnapshot.swift`: additive.

### D18. Amendments

- DESIGN.md "Onboarding and permissions": the Shortcuts step after Try it in both step lists, the demo on the plate, the key-cap component, the rehearsal ink of the demo bar, and a Decisions Log row dated 2026-12-07.
- Rehearsal streak under Increase Contrast (decided 2026-12-13 at the develop merge with `add-design-contrast-check`): the new `make lint` contrast check measures every `contrastTests` group in Increase Contrast too, where `border` darkens to `#5b625f` light and lightens to `#8c928f` dark, so `ink` on `border` falls to 2.86:1 and 2.63:1. The streak moves from `ink` to `on-graphite` (white in every appearance): 4.20:1 light, 4.84:1 dark, 6.26:1 and 3.17:1 with Increase Contrast. Rationale: it is the only existing token that clears 3:1 against the `border` body in all four appearances, and on the always-dark plate it looks almost the same as the dark `ink` it replaces. `rehearsal_streak` joins the contrast check's non-text groups, and `FloatingBarTests` checks all four appearances. This supersedes the `ink` streak named in D6 and task 4.3.
- `docs/research/00-synthesis.md`: section 10 row 7c (`add-onboarding-shortcuts`, depends on 6, 7, 7b, 8; gate none; with the D2 note for `add-command-mode`) and section 4.10's onboarding row ("shortcut test and practice in the Shortcuts step").

### D19. Diagnostics and the hotkey step follow the key

This change creates the state "key is Control and Option", so the surfaces that speak only of Fn follow the key:

- Diagnostics: `DiagnosticsInputs` (which already has `var key: DictationKey`) names the hotkey row "<key> listening" ("Fn key listening", "Right Option key listening", "Control and Option keys listening") and its consequence "Holding <key> in other apps won't start dictation." The Globe row reads ready with "Not used by Halo" while the instructed key (D20) is not Fn, and keeps today's attention and Open Keyboard Settings only when Fn is the instructed key.
- The onboarding hotkey step's headline names the instructed key ("Let Halo notice the Right Option key.", "Let Halo notice Control and Option."), and `modifiersOnlyLine` names it as its example.

### D20. The starting key and the instructed key

Starting key: on a first run, when `dictation.key` has never been stored, onboarding stores a starting key on entering Try it (the first step that uses a key): `.controlOption` when the Globe key is not Do Nothing, or when no keyboard with an Fn key is attached; otherwise `.fn`. It is stored once and never overrides a choice. With it, a user whose Globe key opens Emoji, or whose only keyboard is a third-party one, meets Control and Option in Try it, the step, Any app, Complete and the menu alike; the step still shows the Fn card, and choosing it brings the Globe conflict (D7) if it applies. This matches Wispr (01-wispr-flow 3.21 step 6) and 02-dictation-competitors section 5.

No-Fn detection: `KeyboardInventory` (HaloPlatform) lists HID keyboards from the IORegistry (`IOServiceGetMatchingServices` on `IOHIDDevice` with primary usage page 1, usage 6) and reads only properties (`VendorID`, `Transport`, `Built-In`); it never opens a device, so it needs no Input Monitoring. A pure decision `hasFnKeyboard(_:)` returns true when a built-in keyboard is present or any keyboard has Apple's vendor ID (0x05AC on USB, 0x004C on Bluetooth), false when keyboards are listed and none qualifies, and nil when nothing is listed (treated as Fn present). Spike S2 (task 3.2) confirms on this Mac that the read needs no permission and returns the built-in keyboard; if it does need one, detection is dropped, the starting key uses the Globe rule only, and the decision is recorded here. A MacBook used with an external third-party keyboard reads as having Fn (its built-in keyboard); the step's cards cover that case.

Spike S2 result (2026-12-07, M4 Max MacBook, macOS 26.1, no external keyboard): the Debug probe (`open -n -W Halo.app --args -HaloPermissionProbe <file>`) wrote `keyboards=1 builtIn=1 fn=1`. Halo already holds Input Monitoring on this Mac, so the same IORegistry read also ran as a standalone binary started by `launchctl submit` (its own responsible process, `CGPreflightListenEventAccess()` false): it listed `keyboards=1 builtIn=1`, and `tccd` logged nothing for it, so no permission was requested or prompted. Decision: keep `KeyboardInventory.attached()`; the read needs no permission.

Instructed key: one rule in one place, `DictationSettings.instructedKey(globeActs:) -> DictationKey`: `.controlOption` when the stored key is `.fn`, the fallback chord is on and the Globe key acts; otherwise the stored key. Try it, Any app's `keyName`, the Shortcuts step's practice list, Complete, the menu subtitle, the Keyboard Shortcuts window, `AppDelegate`'s key name (library empty states, the island), Diagnostics' Globe row and the hotkey headline all read it. The step's selected card is the stored key; when the two differ (Fn chosen while the Globe key acts), the Globe conflict block is showing and says why. When VoiceOver reserves the instructed chord, the hotkey step describes permission without promising that the chord works, Any app explains the conflict before offering Skip, and Complete explains how to choose another key. These recovery states preserve the stored choice.

## Risks / Trade-offs

- **K1 Fitting the window.** Four cards and six practice rows in a 384 pt column. Mitigation: the demo on the plate (D6), the 2 × 2 cards and one-column list with the D15 budget table, the no-scroll check in the snapshot review, and the two-sub-state fallback.
- **K2 Globe key during practice.** With the Globe key set to Emoji and Fn chosen, a Fn press in practice opens Emoji & Symbols. Mitigation: the starting key (D20) avoids Fn on a first run; the Globe conflict shows on entry with its one-click fix.
- **K3 Apple Dictation's double-press shortcut.** macOS has no supported read of it, and it competes with double-tap lock. Mitigation: the Globe guide names its path; Diagnostics names it as today.
- **K4 Non-exclusive chord holders.** Carbon refuses a registration only when another process holds the chord exclusively; other overlaps are invisible until pressed. Mitigation: the Change control is always on the row.
- **K5 Right Option and Right Command start on a long hold.** `DictationMachine.otherKey` cancels a key-started push-to-talk only within the 300 ms minimum hold, so holding Right Option to type a character, or Right Command before Tab, for longer than that starts dictation (add-dictation behavior). Wispr and VoiceInk cancel on any other key within 1 s (01-wispr-flow 3.1). Not changed here: this change offers the keys and names them; widening the other-key window to 1 s for the modifier keys is a follow-up recorded for the owner's real-app checks of `add-dictation` (14.x).
- **K6 Suspension left on.** If `stopStep()` were skipped, Paste Last would stay off for the session. Mitigation: suspension is in memory, every exit path calls `stopStep()`, a recorder change re-applies it only while the step shows, and `OnboardingModelTests` checks Continue, Back, window close and Complete.
- **K7 Esc as a menu key.** In an open menu Esc closes the menu, so the Cancel item's Esc is shown for reference; with no session Cancel does nothing.
- **K8 Merge conflicts** with the changes in D17. Mitigation: additive seams recorded above.
- **K9 Keyboard heuristic.** A user with a third-party keyboard whose firmware passes Fn would start on Control and Option. Mitigation: the Fn card lights when pressed and one click chooses it.

## Migration Plan

No data migration. `dictation.key` gains one value; older builds read it as Fn. The starting key is written only when no key was ever stored. The new step appears for users who have not completed onboarding and for "Run Setup Again".

## Open Questions

- O1. Rehearsal ink (D6) versus the real gold in the demo. Decided: graphite fill and the border/on-graphite writing pair (on-graphite since the D18 Increase Contrast amendment), to keep the one rule; it is one parameter if the owner wants gold.
- O2. Command-/ for Help › Keyboard Shortcuts (D12). Decided: Command-/ (Command-? stays the system Help search).

## Dependency pins

No new dependency. KeyboardShortcuts stays at 3.1.0 (`sindresorhus/KeyboardShortcuts`, MIT, tag `3.1.0` at commit `772133d9dbe800fdac0473226822994c5c162c58`). Checked against upstream on 2026-12-07 with `git ls-remote --tags` (the annotated tag object `c1ae5382` peels to that commit) and a shallow clone of the tag: 3.1.0 is the newest release tag, and the license file is MIT. The APIs used are public in 3.1.0: `KeyboardShortcuts.disable(_:)`, `enable(_:)`, `getShortcut(for:)`, `Shortcut.isTakenBySystem`, `Shortcut.nsMenuItemKeyEquivalent` (through `ShortcutLookup.menuKey`). IOKit (`IOServiceGetMatchingServices`, `IORegistryEntryCreateCFProperty`) is a system framework.

## Review decisions

Plan review of 2026-12-07 (scope, platform, verification and product lenses). Applied:

- `.otherApp` while suspended (scope and platform findings): one probe mechanism after suspension, no `isEnabled(for:)`, session-registrar chords skipped (D4, D7, tasks 3.1, 7.2).
- Diagnostics and the hotkey step speak of the chosen key (D19, task 7.5).
- Caps from `menuKey`, positional `chord` only for practice (D10, task 6.0).
- `ShortcutLookup` stays pure; `LiveShortcuts.conflicts()` and one onboarding closure (D7).
- One public `DictationKey.isDown(in:)` shared by `KeyMapper` and the practice (D2, D3).
- The `add-command-mode` note (D2, task 10.2).
- Recorder focus by a per-event first-responder check (D3, D8).
- Space, not Return, chooses a focused card (D3, spec).
- The sheet window's refresh hook (D12, task 8.1).
- `right option` and `right command` caps and `×2` for double-tap (D11).
- Verify fixes: pipefail and the rehearsal flag in 5.2, exhaustive switches in 5.1, the sheet inputs moved before section 7 (task 6.0), fatal guards and a cleared result bundle, merge-base diffs, no termination test, counts derived from the registry.
- Re-suspension after a recorder change (D4, task 7.2), `ShortcutSheetWindowTests` (task 8.1), the missing scenario tests (tasks 2.2, 6.2, 7.2).
- Layout: demo on the plate, 2 × 2 cards, one-column practice list and the D15 budget table.
- Rehearsal ink contrast: the reviewer's proposed ink-on-ink-3 streak measures 2.86:1 and 2.63:1 (still under 3:1), so the writing body is `border` with an `ink` streak (4.27:1, 4.02:1), the reviewer's alternative (D6).
- Practice level envelope (D5), the instructed key and the starting key (D20), no-Fn keyboard detection behind spike S2 (D20, task 3.2), the compact Complete block (D9), notation choice (D11), the extra snapshot entries and a menu subtitle width test (D13, D15).

- Issue #134 completion (2026-12-13): the reserved-chord states got whole-window snapshot entries (Home Timeline and empty, Diagnostics, the Keyboard Shortcuts window); the status menu stays covered by its unit tests because an `NSMenu` cannot be captured as a window (D13). Turning VoiceOver on and off is owner acceptance (task 12.11): an agent does not toggle a system accessibility setting that speaks aloud on the owner's shared Mac.

Recorded, not changed:

- The 1 s other-key guard for Right Option and Right Command (product nit): recorded as a follow-up in K5 rather than changed here, because it changes live dictation behavior that `add-dictation`'s owner real-app checks own, and this change does not touch `DictationMachine`.
- A Debug-only render of the status menu (product nit): an `NSMenu` cannot be captured offscreen as a whole window by the snapshot harness; the reviewer's own alternative, a width test of the subtitles, is used instead (D13).

## Review notes

Task 9.2, 2026-12-07. `make snapshots` rendered every entry in light and dark; each new PNG and every `onboarding-complete*`, `onboarding-hotkey*`, `diagnostics*` and `settings-dictation*` PNG was opened as a whole window. Sibling worktrees ran their own snapshot runs at the same time, so early renders were inactive-window captures; they were used for layout review only, and the final run is the one the task's verify counts. Found and fixed before the final render:

- The rehearsal bar on the plate drew its Liquid Glass over its own content: the mark, "Listening", the timer and the buttons read as a blur, so the demo fill and the writing streak were unreadable. The same blur shows in every `floating-bar-*` capture on `develop` (key or not), so it is not this branch's regression; it is recorded for the lead (see below). Fix here: the rehearsal bar takes the solid plate (`barTint` with a `border` stroke, the Reduce Transparency plate), since glass on the stone plate has nothing to refract. The graphite fill, the `border` writing body with its `ink` streak and the Reduce Motion still now read clearly in both appearances.
- The labeled (hands-free) bar is 236 pt, wider than the plate's 220 pt column, so it widened the plate: the plate lost its 12 pt leading inset and its right corners met the column (`-locked`, `-tap`, `-reduce-motion`). The bar now sits in an overlay of a fixed-height slot and overhangs the plate's padding by 8 pt a side, 16 pt from the plate's edge.
- With Control and Option as the instructed key, the stage's caps, Replay and the stack spacing came to about 233 pt and widened the plate the same way (`-globe`, `-voiceover`). The header row now has no stack spacing besides its spacer (215 pt).
- `onboarding-shortcuts-other-app`: Copy last is the last row, so its "Another app uses this shortcut." sat below the fold with no cue. The step now scrolls the first row with a chord conflict into view when the conflict appears (`ScrollViewReader` in `ShortcutsStepBody`); `-taken` and `-other-app` show the sentence, the path and Change.
- `onboarding-complete-shortcuts` scrolled with the two planned spare rows; see the D15 amendment. With the one-line block and one spare row it fits.
- `OnboardingWindowTests.noOnboardingStepScrolls` now walks the 70 onboarding entries and exempts only the four D15 conflict states (`-globe`, `-voiceover`, `-taken`, `-other-app`); before the exemption it measured `-globe` at 584.5 pt of document in a 520 pt column.

Checked and passing in the final render:

- 760 by 520 with no scrolling: `onboarding-shortcuts`, `-pressed`, `-writing`, `-practiced`, `-right-option`, `-tap` and `onboarding-complete-shortcuts`. `-globe`, `-voiceover` and `-taken` scroll as D15 allows (a key or chord conflict), with the actions row pinned.
- No gold on the step or the plate's demo: the cap, the bar's fill (graphite), the writing body and streak, the labels and the practice ticks are ink, graphite or border; the only gold on the screen is the ledger's provenance hallmarks.
- Key caps in Martian Mono with no fallback glyph; `right option`, `right command`, `control` `option` and `×2` are not clipped on the cards, the practice rows, the plate and Complete.
- `-recording` shows the system recorder only on the Pause row while it edits; the other rows keep word caps (D11). `-refused` shows Halo's duplicate sentence as the recorder's sheet over the window.
- `shortcut-sheet`, `-custom` and `-not-set`: ground under the titlebar, no band or separator, 32 pt insets, "Not set" in ink-3, the recorded Toggle as `control` `option` `D`; the list scrolls inside the window.
- `settings-dictation-control-option`: the fallback toggle is hidden and the behavior picker names "Control and Option keys"; "Show All Shortcuts…" closes the Shortcuts section. `diagnostics-control-option`: "Control and Option keys listening" wraps inside its name column and the Globe row reads "Not used by Halo".
- `onboarding-try-it-right-option` and the `onboarding-hotkey*` entries name the instructed key; no clipped copy, placeholder or dead control anywhere. The demo bar's pause and hide buttons are drawn as the real bar draws them and take no clicks, like the rest of the demonstration.

For the lead (outside this change): the live floating bar (`FloatingBarView` with `GlassEffectContainer` and `.glassEffect(.regular.tint(...).interactive())` in `.background`) captures with the glass over its content in every `floating-bar-*` snapshot, on `develop` too. Whether the panel on screen shows the same blur needs an owner look at a real dictation; if it does, `add-floating-bar` owns the fix.

## First-time-user review

Task 9.3, 2026-12-07. Each task done from the snapshots and the tests only, with no other docs; each names the screen that answers it. Nothing needed a sentence longer than one line except where a one-click control does the same thing; the one task that failed on the first pass (the other-app conflict below the fold) was fixed in the UI first (Review notes).

- Choose a key: `onboarding-shortcuts`, the four key cards, each a cap over its name; clicking one moves the check and the ink outline, and the plate's cap and the practice caps follow (`onboarding-shortcuts-right-option`). Passed.
- Find out how to lock hands-free: the plate's demonstration plays hold, then two taps, with "Hold to talk" and "Double-tap to lock" taking ink in turn (`-writing`, `-locked`), and the practice row "Lock hands-free" shows `fn ×2`; the Keyboard Shortcuts window adds "or `fn` `space`". Passed.
- Pause a locked dictation: the practice row "Pause or resume" with "While hands-free" under it and `control` `shift` `space` (`onboarding-shortcuts`); the locked demo bar shows its pause button (`-locked`). Passed.
- Cancel: the row "Cancel", "While dictating", `esc` (`onboarding-shortcuts`); the menu bar's Cancel item shows Esc (`StatusItemTests.defaultMenuShowsEscOnCancelAndNoKeyOnStart`). Passed.
- Paste the last dictation again: the row "Paste last" with `control` `command` `V` (`onboarding-shortcuts`), the same caps in the Keyboard Shortcuts window (`shortcut-sheet`), and the chord on the menu bar's Paste Last Transcript (`StatusItemTests.chordsComeFromTheLookup`). Passed.
- Get around a Globe key set to Emoji: `onboarding-shortcuts-globe` already practices `control` `option` and offers "Use Control and Option" (one click) or "Open Keyboard Settings" with the numbered one-line path to Do Nothing; the sentence above them is not needed to act. Passed.
- Start with a third-party keyboard that has no Fn: Halo starts on Control and Option before Try it (`OnboardingModelTests.noFnKeyboardStartsOnControlAndOption`), so Try it's headline, the step's practice caps and Complete all say `control` `option` (the same path as `onboarding-try-it-right-option` and `onboarding-shortcuts-globe`). Passed.
- Change a chord that macOS uses: `onboarding-shortcuts-taken` marks Paste last with "macOS uses this shortcut." and the path System Settings › Keyboard › Keyboard Shortcuts…, next to Change on the same row; Change opens the recorder (`-recording`), and a chord Halo already uses is refused with one sentence (`-refused`). `-other-app` scrolls into view after the fix. Passed.
- Find the shortcuts again after setup: Complete's "Keyboard Shortcuts" button beside the summary caps (`onboarding-complete-shortcuts`); Help › Keyboard Shortcuts with Command-/ and the menu bar's "Keyboard Shortcuts…" (`StatusItemTests.keyboardShortcutsItemFollowsSettingsAndOpensTheWindow`, `ShortcutSheetWindowTests`); Settings › Dictation's "Show All Shortcuts…" (`settings-dictation-control-option`); the window itself (`shortcut-sheet`). Passed.
