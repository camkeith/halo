# Proposal: add-onboarding-shortcuts

## Why

The owner asked on 2026-12-07: "also all things should feel very intuitive and easy to use. also during onboarding make sure shortcuts are set up as well and tell the user about the shortcuts."

Onboarding today teaches one gesture. Try it says "Hold Fn and say hello", and Any app repeats that gesture in another app. Everything else lives only in Settings › Dictation: the choice of key, hold versus tap, the hands-free lock (double-tap, or Fn + Space during a hold), pause (Control-Shift-Space), cancel (Esc), Paste Last (Control-Command-V) and Copy Last (Control-Command-C). A first-time user never hears about the lock, pause, cancel or Paste Last unless they open Settings. A user whose Globe key opens Emoji, switches input sources or starts Apple Dictation is told about it in one line during Try it. A user whose keyboard has no Fn key learns about Control and Option from a footnote.

After onboarding there is no reference. The menu bar menu shows the chords of Paste Last and Copy Last only. Start Dictation, Pause, Cancel and the hold key show no key. The Help menu has no list of shortcuts.

Wispr Flow's setup includes a shortcut test ("press the displayed keys") and a practice step (docs/research/01-wispr-flow.md section 3.21, steps 6 and 8). Synthesis 4.10 marks "Onboarding: permissions, mic test, shortcut test, language, practice" as a v1 must. Halo has the mic test and the practice field but no shortcut test, and it does not teach the shortcuts. This change closes that gap. It follows `add-permissions-onboarding` (row 6), `add-dictation` (row 7), `add-app-settings` (row 7b), `add-floating-bar` (row 8) and `add-library-views` (row 15). Its synthesis row is 7c, added by this change.

## What Changes

- **A Shortcuts step in onboarding.** It sits after Try it and before Any app, on every permission regime. The step:
  - Offers four dictation keys as key-cap cards: Fn, Right Option, Right Command, and Control + Option. Every card lights while its key is physically down, so the user finds the key by pressing it. This is the shortcut test. Clicking a card makes it the dictation key at once.
  - Plays a short demo once on entry, and again on request, on the onboarding plate where the mark stands. Key caps press, and a floating bar responds with the bar's real motion. A hold fills the hourglass and ends in Ready. A double-tap locks hands-free, and one more tap ends it. Because Halo is not listening, the demo and practice bar draw in rehearsal ink (a graphite fill, and a white on-graphite writing streak on a border-toned body, 3:1 or better with and without Increase Contrast), never gold (DESIGN.md's one rule).
  - Shows the core shortcuts as key caps in Martian Mono, labelled with the words printed on Mac keys (fn, control, option, command, shift, esc, space, "right option" and "right command" for the side keys, "×2" for a double-tap), because the bundled Martian Mono has no modifier symbols: hold to talk, double-tap to lock, pause or resume, cancel, paste last and copy last. The user can practice each one in the window. A press lights its caps, drives the demo bar through Halo's real dictation state machine (the 300 ms minimum hold and the 500 ms double-tap window included) with a scripted moving level, and ticks the row. The step never turns on the microphone.
  - Detects conflicts and offers the fix:
    - The Globe key is set to Emoji & Symbols, input sources or Apple Dictation. The step shows the exact System Settings path, offers Open Keyboard Settings with the Settings guide, and offers a one-click switch to Control + Option.
    - VoiceOver is running while Control + Option is chosen.
    - A recorded chord is taken by macOS, or another app holds it (a registration probe made while Halo's own registrations are off).
  - Lets the user record a different chord for pause, paste last or copy last, inline, with Halo's existing duplicate and in-app refusals.
  - Can be passed with Continue at any point. Nothing on the step is required.
- **Control + Option becomes a dictation key.** It is a fourth choice next to Fn, Right Option and Right Command, in onboarding and in Settings › Dictation. With it chosen, Fn no longer starts dictation, so a Globe key set to Emoji or input switching no longer competes with Halo. The existing "Control and Option also start dictation" toggle stays for the other three keys.
- **The Complete step summarizes the chosen keys.** A compact "Your shortcuts" block replaces the "Fn key" listener row: the hold and lock caps of the chosen key with the listener's Ready or Off status, and a Keyboard Shortcuts button that opens the full list.
- **One key everywhere, and a starting key that works.** On a first run, onboarding starts on Control and Option when the Globe key does something or no keyboard with Fn is attached (Wispr parity, 01-wispr-flow 3.21 step 6), and Fn otherwise. Try it, the step, Any app, Complete, the menu, the Keyboard Shortcuts window, Diagnostics and the hotkey step all name the same key.
- **Try it follows the stored key.** Try it's headline and its in-window key handling use the stored key.
- **Diagnostics follows the key.** The hotkey row is named after the key, and the Globe row needs attention only while the key is Fn.
- **Shortcuts are discoverable after onboarding:**
  - Help › Keyboard Shortcuts (⌘/) opens a cheat sheet window. It lists the dictation shortcuts with the user's actual keys and the Halo window shortcuts this build binds, from the same tables the menus and the collision check use. A button opens Settings › Dictation.
  - The menu bar menu shows a key on every dictation item that has one: Start or Stop Dictation (the recorded Toggle chord, with "Hold Fn" and "double-tap to lock" as the item's two-line subtitle), Pause, Cancel (⎋), Paste Last and Copy Last. It gains a "Keyboard Shortcuts…" item.
  - Settings › Dictation's Shortcuts section gains Show All Shortcuts…, which opens the same window. Its key picker gains Control + Option.
- **Snapshots** for every new state: each Shortcuts step state, the Complete summary, the cheat sheet window, the Settings pane with Control + Option, and Try it with another key. All are reviewed in light and dark, with a first-time-user review of each task.

## Out of scope

- New actions or default chords. Command Mode (Fn + Control), Transforms, Record Meeting (`add-meeting-capture` owns ⌥⌘R), hide while presenting, and mouse buttons as triggers stay with their own changes or later.
- Rebinding Esc, more than one binding per action, and keys other than the four offered as the hold key (Caps Lock, Left Option). Wispr parity rows for these stay as they are in synthesis 4.1.
- Detecting the Apple Dictation "Press 🌐 twice" shortcut programmatically. The step names its System Settings path in the Globe guide, but there is no supported read of that preference (design.md K3).
- Detecting a chord that another app uses non-exclusively. macOS gives no answer before the user presses it (design.md D7).
- Changes to Diagnostics beyond naming the key and the Globe row's status, the island dial, and the live floating bar's behavior (the bar view only gains a rehearsal ink parameter that the live panel never sets).
- The 1 s other-key cancel window for Right Option and Right Command (design.md K5, a follow-up).
- Any network call, microphone use or new dependency.

## Capabilities

### New Capabilities

- `onboarding-shortcuts`: the Shortcuts step (key choice with live key caps, the demo, practice, conflicts, recording) and the Complete summary.
- `shortcut-reference`: the Keyboard Shortcuts window, the menu bar menu's keys and subtitle, and the Settings link.
- `dictation-keys`: Control + Option as a fourth dictation key, the shared key test, the starting key, Diagnostics and the hotkey step naming the key, and Try it following the stored key.

### Modified Capabilities

- None. `openspec/specs/` is empty, so every requirement here is ADDED. Requirements of the unarchived `add-permissions-onboarding`, `add-dictation` and `add-app-settings` changes that this change extends are cited in design.md.

## Impact

- `HaloPlatform`:
  - `DictationKey.controlOption` and the public `DictationKey.isDown(in:)`; `KeyMapper` treats `.controlOption` as chord-only; `DictationSettings.controlOption` reads true for it, `keySpace` stays Fn-only, and `instructedKey(globeActs:)` names the key every surface shows.
  - `LiveShortcuts`: `suspend(_:)` over `KeyboardShortcuts.disable` and `enable`, plus `conflicts()` over `Shortcut.isTakenBySystem` and a `CarbonSessionHotkeys` registration probe. Everything that imports KeyboardShortcuts stays in `DictationShortcuts.swift` (lint guard 11); `ShortcutLookup` stays a pure lookup.
  - New `KeyboardInventory` (IORegistry keyboard properties, no device opened) and the starting-key decision.
- `HaloUI`:
  - `OnboardingStep.shortcuts`, its copy and state (`ShortcutsStepState`, `ShortcutsStepActions`), `ShortcutsStepBody`, the demo in `PlateView`'s mark slot, `KeyCapView`, the `ShortcutSheet` model and `ShortcutSheetView`, the Complete summary block, the hotkey headline, and `FloatingBarView(rehearsal:)`.
  - `DictationSettingsViewState.Key.controlOption` and its Show All Shortcuts action.
  - A ⌘/ row in `LibraryShortcuts.table`.
- App:
  - `OnboardingFlow`, `OnboardingModel` (step start and stop, practice wiring, the starting key), `OnboardingInputs` (state and completion), and `DiagnosticsInputs` (the hotkey and Globe rows).
  - New `App/Onboarding/ShortcutPractice.swift` and `App/Onboarding/PracticeKeyReader.swift`, and `TryItSession`'s key handling.
  - New `App/Shortcuts/ShortcutSheetWindowController.swift` and `App/Shortcuts/ShortcutSheetInputs.swift`.
  - `MainMenu` (Help item), `StatusItemController` (keys, subtitle, item), `AppDelegate` (the window, the shortcut change hook), `SettingsPanes`, key-name switches in `AppDelegate`, `IslandHost` and `DictationsModel`.
  - Fixtures and `WindowSnapshot.swift`.
- Tests: `AppTests` (`PracticeKeyReaderTests`, `ShortcutPracticeTests`, `ShortcutSheetInputsTests`, `ShortcutSheetWindowTests`, `DiagnosticsReportTests`, and the flow, model, state, Try it, status item, Settings window and collision suites), `HaloPlatformTests` (`KeyMapperTests`, `DictationSettingsTests`, `DictationShortcutsTests`, `DictationControllerTests`, `KeyboardInventoryTests`) and `HaloUITests` (`KeyCapTests`, `ShortcutSheetTests`, `OnboardingShortcutsStateTests`, the floating bar, library shortcut and Settings state suites).
- Docs: README.md, CLAUDE.md, `Packages/HaloPlatform/CLAUDE.md`, `Packages/HaloUI/CLAUDE.md`, DESIGN.md (the Onboarding section and a decision-log row), `Design/System/tokens.json` (one contrast test), and synthesis section 10 row 7c.
- Not touched: `App/Onboarding/Ledger.swift` and `PlateView`'s ledger rows (`add-model-self-test` owns them; design.md "Integration with in-flight changes").
