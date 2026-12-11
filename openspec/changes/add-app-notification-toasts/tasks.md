## 1. Toast surface and in-app routes

- [x] 1.1 Adopt one compact accessible toast card using Halo tokens. Verify long messages, optional actions, dismissal, and rendering in both appearances.
  - Keyed 2x captures covered six inline scenarios in both appearances, including an oversized notice with its action and Dismiss visible. The mounted size and dismissal regression passed.
- [x] 1.2 Mount the toast in owned app windows and route personal and recovery events. Test expiration and replacement, action identity, announcement, and unchanged focus.
  - Mounted App tests covered replacement without a focus change. NoticeCenter tests verified personal and recovery action identity, expiration, replacement, and one announcement per notice. [Hosted CI](https://github.com/camkeith/halo/actions/runs/48733449461)

## 2. Background notices and notch

- [ ] 2.1 Route dictation failures and other background feedback through a nonactivating toast. Verify the existing Paste, Open, and Undo actions preserve their target.
  - A signed two-process fixture verified native Open and accessibility Dismiss on the background panel. The captured recovery ID reached the action once, and both interactions preserved the synthetic editor's focused field, selection, contents, and scroll. Live Paste and Undo checks remain open.
- [ ] 2.2 Retire expanded notice cards and duplicate transient menu status. Verify Recovered Dictations remains reachable and the notch cue preserves live animation and dial input.
- [ ] 2.3 Exercise the native routes with VoiceOver, keyboard and pointer, Reduce Motion, light and dark, and notched and non-notched presentation.
