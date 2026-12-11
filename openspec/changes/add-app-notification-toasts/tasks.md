## 1. Toast surface and in-app routes

- [x] 1.1 Adopt one compact accessible toast card using Halo tokens. Verify long messages, optional actions, dismissal, and rendering in both appearances.
  - Keyed 2x captures covered six inline scenarios in both appearances, including an oversized notice with its action and Dismiss visible. The mounted size and dismissal regression passed.
- [x] 1.2 Mount the toast in owned app windows and route personal and recovery events. Test expiration and replacement, action identity, announcement, and unchanged focus.
  - Mounted App tests covered replacement without a focus change. NoticeCenter tests verified personal and recovery action identity, expiration, replacement, and one announcement per notice. [Hosted CI](https://github.com/camkeith/halo/actions/runs/48733449461)

## 2. Background notices and notch

- [x] 2.1 Route dictation failures and other background feedback through a nonactivating toast. Verify the existing Paste, Open, and Undo actions preserve their target.
  - Signed two-process fixtures verified native Open, Paste, Teach Halo Undo, and accessibility Dismiss. Open used the original recovery ID once. Paste replaced only the selected text through a process-scoped accessibility relay with no clipboard use. Undo reverted the original word and alias while preserving newer entries. The external editor kept its focus, contents outside the selection, and scroll position.
- [x] 2.2 Retire expanded notice cards and duplicate transient menu status. Verify Recovered Dictations remains reachable and the notch cue preserves live animation and dial input.
  - Hosted tests verified one recovery target from toast and menu, no duplicate visible actions, and preserved notch animation and shortcut handling. The supported notch cue is optional. [Hosted CI](https://github.com/camkeith/halo/actions/runs/48736646358)
- [ ] 2.3 Exercise the native routes with VoiceOver, keyboard and pointer, Reduce Motion, light and dark, and notched and non-notched presentation.
  - Signed inline fixtures verified native Space on accessibility-focused Open and Dismiss controls, expiry pause, and preserved passive focus. Keyed captures covered both appearances, and rendered App tests covered Reduce Motion. Spoken VoiceOver, ordinary Tab navigation, and physical display coverage remain open.
  - Signed `50f090bb` exercised a rendered passive toast alongside an open pinned notch dial. The dial retained its focus and pin, and its Right and Activate handlers still reached the intended control. Physical dial input while a toast is visible and a physical non-notched display remain to be verified. [Native dial verification](https://github.com/camkeith/halo/issues/70#issuecomment-7620209341)

## 3. Library and Settings outcomes

- [x] 3.1 Deliver the Library's refused write, unavailable Undo, partially kept Undo and incomplete single-dictation erasure through the toast owner. Exercise a purged note, a later edit, a refused operation and a committed deletion with failed cleanup. Check the resulting data, Undo and Redo state and one announcement.
  - Local `dfa0043c`: reviewed Library routes passed 24 hosted App tests, including grouped Undo with a purged note and a later write failure, and 74 focused HaloUI tests. Compact receipts and SHA-256 manifest are in `.gstack/codex-artifacts/toast-passive-library-dfa0043c`.
- [x] 3.2 Route Dictionary and Snippets import refusals, zero-addition summaries and completed pane operations that failed to one dismissible toast each. Verify both panes with oversized and unsupported files, duplicates and invalid rows, positive-count Import and Cancel, and a failed Undo after an editor closes. Check that rejected and cancelled imports write nothing, a confirmed import creates one change set, and an open draft or locked pane keeps its feedback.
  - Local `425efb6f`: 21 hosted App, 78 HaloUI and 12 parser tests passed. Both panes exercised bounded file reads, duplicate and invalid counts, confirmed and cancelled previews, stale decisions, draft failures and failed Undo. The Settings close test invoked the delegate directly. Mounted keyboard and accessibility checks remain under 2.3 and 3.3. Receipts and hashes are in `.gstack/codex-artifacts/toast-passive-settings-425efb6f`.
- [ ] 3.3 Verify a mounted Library and Settings window preserve the current responder and scroll position. Exercise delayed delivery during capture or privacy suppression, replacement and dismissal, and an outstanding Teach Halo action. Inspect accessible text and announcements with private fixture values, then run the focused App and package tests and strict OpenSpec validation.
