# Tasks: add-app-settings

## 1. Spec

- [x] 1.1 Write the proposal, design, tasks and the `app-settings` requirements. Verify: `openspec validate add-app-settings --strict`.

## 2. Speech pin and model removal

- [x] 2.1 Add the preferred-engine routing, the session field and the prewarm argument. Verify: `SpeechContractTests` covers a pin that serves and a pin that falls back.
- [x] 2.2 Store `dictation.speechPin` and reset dictation settings. Pass the pin from dictation and Try it. Verify: `DictationSettingsTests`.
- [x] 2.3 Add remove, staged bytes, verify and redownload on the store and coordinator. Verify: `ModelStoreTests.removeDeletesTheInstallAndStaging`.

## 3. Panes and legal text

- [x] 3.1 Copy `docs/legal/privacy.md` and `terms.md` from the website text into this branch and into `App/Resources/Legal/`. Add lint guard 12 and smoke check 16. Verify: `cmp` of each pair, then `make lint` and `make smoke`.
- [x] 3.2 Build General additions, Models, Privacy, Advanced, About and the in-app legal window. Welcome, Help and About open the documents inside Halo. Off-Mac controls use `BrowserButton`. Verify: `ModelsSettingsViewStateTests`, `LegalDocumentTests`, `PrivacyAndAboutTests`.
- [x] 3.3 Switch the plate and About to the thick mark. Register the new snapshot windows. Do not run `make snapshots`. Verify: `HaloBrandTests` loads the thick mark.
- [x] 3.4 State this build's storage in the Privacy Policy and Terms. They do not say the library is an encrypted database, that setup creates a recovery key, or that an Offline switch blocks the network. Verify: `LegalDocumentTests.bundledPolicyDescribesThisBuild`.

## 4. Docs

- [x] 4.1 Update README, CLAUDE.md, DESIGN.md, the synthesis row and the package guides. Verify: `make docs-check`.

## 5. Not run

- [ ] 5.1 `make snapshots` for the new panes and the legal windows, light and dark. Needs an idle Mac. Not run in this change.
- [ ] 5.2 `make test` launches Halo as the test host and was not run, so the hosted app tests were not executed. Package tests were run with `swift test`.

## 6. QA round 1 tail

- [x] 6.1 #177: the Models, Dictations and library destructive confirmations use `HaloDestructiveConfirmation`, with lint guard 16. Verify: `Scripts/lint-guards.sh` prints `ok destructiveDialogs` (it named six places before the change); `DestructiveConfirmationTests` (Escape cancels, the button acts once) and `WindowSnapshotRunTests/destructiveConfirmationsOpenHalosSheet` pass.
- [x] 6.2 #181: Advanced's Copy Report reads "Copied" for a moment. Verify: `SettingsWindowTests/advancedCopyReportConfirms` and `PrivacySettingsViewStateTests/copyMatchesTheDesign` fail before the change and pass after it.
- [x] 6.3 The Reset Settings question does not name Always-on. Verify: `SettingsInputsTests/bothResetButtonsShareOneNameAndQuestion` fails before the change and passes after it.
- [x] 6.4 Snapshots in light and dark of `settings-models-remove`, `settings-models-remove-speech`, `settings-models-discard`, `settings-advanced-copied`, `dictations-list-delete`, `dictations-detail-delete` and `library-alert-empty-trash`, with each destructive label measured at 4.5:1 or better.
  Note (2026-12-14): every window was key. The destructive label measured 6.17:1 in light and 6.06:1 in dark in all six confirmations.

## Flow review (2026-12-23)

- [x] Name the notes-only scope of the writing tools switch in Settings and both privacy documents.
