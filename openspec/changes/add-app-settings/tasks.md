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
