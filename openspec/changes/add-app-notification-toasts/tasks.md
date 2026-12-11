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
