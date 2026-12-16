# Design: add-app-settings

## Decisions

### D1. Only panes with data

DESIGN.md lists Meetings, a model browser and fineness under Settings. Those features are not built. This change shows General, Dictation, Models, Privacy, Advanced and About. A later change adds its own rows in the same change that ships the feature. CLAUDE.md records that rule. No Meetings, Notes or Ask pane is registered.

### D2. Models pane, the part that exists

The models design (`scratchpad/models/design.md`, section 3.2) describes the full pane after later changes. This change builds the slice that has data:

- A This Mac line: chip name, marketed memory (physical bytes rounded to the nearest gibibyte, labelled GB, as About This Mac does) and free disk in decimal GB (1 GB = 1,000,000,000 bytes).
- Speech: Automatic or a pin. Parakeet Ultra (required), Parakeet TDT v2 (optional English fallback) and the Apple languages already installed.
- Cleanup: S1-mini, required, with the sentence "Cleans up dictation once that step ships." There is no Rules-only switch, because cleanup does not run yet.
- Each row: size, short revision, SHA-256 hallmark only when the install is verified (the same "on this Mac · SHA-256" text as the ledger), Verify Now, Download / Resume / Re-download, Show in Finder, Remove. Parakeet Ultra and S1-mini have no Remove or Discard button; their rows keep the sentence that says why Halo needs them. A Remove in Settings keeps that model out of the next launch's download resume until a Download asks for it again.
- Storage totals the bytes on disk.
- Fit in words: "Fits this Mac. It runs on this Mac's processors." for speech, the cleanup sentence above, or a disk sentence when free space is short.
- One footer: "Downloads leave this Mac: huggingface.co." Gold is only the hallmark.

Search, the leaderboard, Get Models and language models are not in the state, so a later change can add sections without renaming these.

### D3. The speech pin

`DictationSettings.speechPin` is nil or a `SpeechEngineID`, key `dictation.speechPin`. `SpeechSessionRequest.preferredEngine` carries it. `SpeechServiceStatus.engine(for:preferred:ultra:v2:appleLanguages:)` returns the pin when `canServe` is true (Ultra ready and an Ultra language, v2 ready and English, Apple and the language installed). Otherwise it uses the existing table, so a pin cannot silence a language the automatic table can still serve. Prewarm takes the same pin. Try it and dictation both send the stored pin.

### D4. Legal text

`docs/legal/privacy.md` and `terms.md` started as the website's text, copied because this branch did not have `docs/legal`. They are corrected for this build. The app bundles `App/Resources/Legal/` as byte copies. Lint guard 12 compares the two trees. Smoke check 16 finds the Markdown in the built app and compares it to `docs/legal`. Smoke check 15 stays the SQLCipher binding check. The in-app view parses headings, paragraphs, lists, bold and links. A link to `privacy.md` or `terms.md` stays in Halo. An `http` or `https` link is drawn with an arrow and an accessibility hint "Opens in your browser", and `NSWorkspace` opens it. The same rule covers About's GitHub and issues buttons (`BrowserButton`).

Settings, Help and Welcome open that text inside this build, so it states what this build stores: dictation settings in UserDefaults and the last transcript in memory. It also states that Halo opens an encrypted library, that dictation text is not written into that library, and that there is no recovery-key screen and no Offline switch. It does not say that setup shows a recovery key, or that an Offline switch blocks the network.

### D5. Thick mark

`halo-mark-thick.svg` and `halo-mark-thick-on-light.svg` are the website's thick masters (the app icon ribbon, glass skin). `HaloBrand.glossyMark` and `largeMark(dark:)` load them. The onboarding plate (96 pt, always dark) and About (64 pt) use them. `smallMark` stays the optical small master for the 14 pt hallmark. Menu bar templates are unchanged. Lint guard 7 still requires the bundled SVG to match `Design/Brand/logo/`.

### D6. Reset

Run Setup Again clears onboarding completion, the saved step and skipped steps, then shows Welcome. Models and dictation settings stay. Reset Settings (Privacy and Advanced share the name and the question) calls `DictationSettings.resetDictation()` (language, key, microphone, speech pin) and `LiveShortcuts.resetToDefaults()` (every recorded shortcut back to its default; Pause stays disabled for Halo's own registration), then refreshes every surface that shows a chord, the open Keyboard Shortcuts window included. The login item registration is left alone. Delete Downloaded Models removes every registry install and its staging. The UI confirms each destructive action.

### D7. Windows

The Settings window stays 600 by 620, toolbar tabs, not resizable, ground under the toolbar, grouped forms. New snapshot names: `settings-models`, `settings-privacy`, `settings-advanced`, `settings-about`, `legal-privacy`, `legal-terms`. This change does not run `make snapshots`.

### D8. Destructive confirmations and the Advanced confirmation (QA round 1 tail, #177, #181)

- The system dialog's destructive label measured 2.152:1 in Aqua and 2.833:1 in Dark Aqua (#119). Every destructive confirmation now uses `HaloDestructiveConfirmation`: Remove and Discard in Models, Delete in Dictations (list and detail), and the library's Delete Now and Empty Trash, besides the Privacy, Advanced and Dictionary ones. Re-download, Run Setup Again, Delete Folder and Delete Tag keep the system dialog, because their buttons are not destructive.
- Lint guard 16 (`destructiveDialogs`) rejects `.destructive` in the actions of a system `.alert` or `.confirmationDialog`, so a later change cannot bring the dialog back.
- Delete in Dictations keeps its confirmation here. `add-trash-everywhere` replaces it with Move to Trash and Undo, and removes the two sheets with it.
- Advanced keeps its own "Copied" flag in `SettingsLive`, not the Diagnostics window's. That window's controller is created by the first copy, so Settings has nothing to observe before it.
- The Reset Settings question no longer names Always-on, which this build does not have. The reset still clears the stored Always-on choice, so a value written by an earlier build does not survive it. `docs/legal/privacy.md` still names it and belongs to `update-legal-terms`.

## Risks

- Removing a model while `HaloSpeech.xpc` has it mapped deletes the directory. macOS keeps the open mapping until the service reloads. The next session follows the routing table. Parakeet Ultra and S1-mini cannot be removed from the row. Delete Downloaded Models can still remove them, and the confirmation says dictation needs Parakeet Ultra.
- The legal parser covers the subset these two documents use. A later edit that adds a table or a fenced block would show that block as a paragraph until the parser grows.
- Six toolbar tabs at 600 pt may crowd the labels. The size stays the token. A snapshot, when an idle Mac is available, is the check.

## Documentation

README, CLAUDE.md, DESIGN.md, `docs/research/00-synthesis.md` row 7a, and the package guides name the panes, the pin, the bundled policy and the thick mark.
