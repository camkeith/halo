# Proposal: add-app-settings

## Why

Halo already has a Settings window with General and Dictation, a model store, a health report and an About menu that opens the system panel. The owner asked for the terms, the privacy policy and Settings to live in the app, and for installed models to be visible and switchable where that choice exists today. Meetings, Notes, Ask, model search and a leaderboard do not exist yet, so those panes and controls must not ship as placeholders.

This change is row 7a of the synthesis change list. It follows `add-dictation`, which created the Settings window. The Privacy Policy and Terms are the same Markdown the website publishes in `docs/legal/`.

## What Changes

- The Settings window gains the panes that have real data: General (login item, appearance follows the system, the menu bar item stays, run setup again), Dictation (unchanged), Models (installed speech and cleanup models, the dictation engine choice, fit in words, storage), Privacy, Advanced and About. It still opens on Dictation.
- Models shows Parakeet Ultra, Parakeet TDT v2 and S1-mini with size, revision, a SHA-256 hallmark once verified, Verify Now, Download or Re-download, Show in Finder and Remove. Remove is off for Parakeet Ultra and S1-mini, with the reason. Downloads are labelled as leaving this Mac (`huggingface.co`). There is no model browser, search, leaderboard or language-model list.
- A stored speech pin (Automatic, Parakeet Ultra, Parakeet TDT v2 or Apple Speech) is sent with each session and each key-down prewarm. The service uses it only when that engine can serve the language, and otherwise keeps the automatic table.
- Privacy states that everything stays on this Mac, lists Microphone, typing and Input Monitoring from the health report, lists model downloads as the thing that leaves this Mac, and can delete downloaded models or reset dictation settings. Meeting audio, updates and MCP are not rows.
- Advanced opens Diagnostics, copies the report and resets dictation settings. The logs line says they stay on the Mac and contain no user text.
- About shows the version, the thick mark, model attribution (including the S1-mini naming clause) and the licenses Halo ships with. Privacy Policy and Terms open inside Halo. GitHub and issues open in the browser, and those controls say so.
- `docs/legal/privacy.md` and `terms.md` are bundled. Lint guard 12 and smoke check 16 keep the bundle identical to `docs/legal`. Help and Welcome open them inside Halo.
- Marks drawn at 24 pt or larger use the thick hourglass (`halo-mark-thick.svg` and `halo-mark-thick-on-light.svg`). The 14 pt hallmark and the menu bar templates stay on their small masters.
- A change that ships a feature adds that feature's Settings rows in the same change. Panes for features that are not built yet are not shown.

## Out of scope

- Meetings, Notes and Ask panes, and any control for a feature that is not built.
- The model browser, Hugging Face search, custom models, the leaderboard and language-model switching (`add-llm-service`, `add-model-browser`).
- Tiered verification stamps, the idle hash sweep and the Hub header fix. Verify Now runs the existing full SHA-256 check.
- Running `make snapshots`. The new windows are registered. Capturing them needs an idle Mac.

## Capabilities

### New Capabilities

- `app-settings`: the Settings panes, the speech pin, in-app legal documents, browser links and the thick mark at 24 pt or larger.

### Modified Capabilities

- None. `openspec/specs/` is still empty, so this change does not modify an archived requirement. Dictation's existing Settings requirements stay in `add-dictation`.

## Impact

- `HaloCore`: `SpeechSessionRequest.preferredEngine`, routing with a pin, `prewarm(language:preferredEngine:)`.
- `HaloML`: the speech engine and responder honor the pin.
- `HaloPlatform`: `DictationSettings.speechPin` and `resetDictation()`.
- `HaloModels`: `ModelStore.remove`, `stagedByteCount`, `ResourceCoordinator.verify`, `remove` and `redownload`.
- `HaloUI`: Models, Privacy, Advanced and About panes, the legal document view, the thick mark, Welcome's agreement line.
- App: the Settings window, menus, legal windows, onboarding restart, bundled Markdown.
- Docs: README, CLAUDE.md, DESIGN.md, the synthesis row, package guides.
