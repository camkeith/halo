# Tasks

## 1. Rules (HaloCore)

- [x] 1.1 Prompts per language and the say-the-word prompt (D4). Verify: `CalibrationPromptsTests`.
- [x] 1.2 Alignment (D5). Verify: `CalibrationAlignerTests` (possessives, plurals, split, joined, repeated, missing, accents, casing, letters, ambiguity).
- [x] 1.3 Acceptance, merging of takes, take level and log lines (D6, D12, D13). Verify: `CalibrationRulesTests`, `PersonalizationLogLineTests`.

## 2. Library (HaloData)

- [x] 2.1 `teachWords`, its Undo with tombstones, and Clear Learned Words (D7 to D9). Verify: `TeachWordsTests`.

## 3. App

- [x] 3.1 The engine: takes, review, save, check, dictation wins (D1, D3, D10, D11). Verify: `WordCalibrationSessionTests`.
- [x] 3.2 The window, the Dictionary pane's entry points and the Home offer (D2, D15). Verify: `WordCalibrationViewStateTests`, `DictionaryPaneTests`, `LibraryWindowStateTests`.
- [x] 3.3 Snapshots of every state, reviewed in light and dark. Verify: `make snapshots ONLY=calibration,settings-dictionary,library-rail-teach`.

## 4. Measurement

- [x] 4.1 Same-speaker comparison in the opt-in harness (D16). Verify: a run on the test split, with the result in `Evals/personalization/README.md`.

## 5. Docs and gates

- [x] 5.1 Privacy Policy and its bundled copy, README.md, CLAUDE.md, package guides. Verify: `make docs-check`, `make lint`.
- [x] 5.2 `make lint`, `make build`, `make smoke`, `make test-core`, the touched suites.

## 6. Acceptance with a real voice

- [ ] 6.1 Owner: run a session with five own words, then Say It for one, with and without the boosting model.
- [ ] 6.2 Owner: hold the dictation key during a take in another app; the dictation must insert as usual.
- [ ] 6.3 Owner: a full session with VoiceOver on and with the keyboard only.
