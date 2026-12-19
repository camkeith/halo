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

## 5a. Review fixes

- [x] 5a.1 Everyday words written with a capital, and languages without a spell checker (D6). Verify: `SpellCheckerCommonWordsTests`, `WordCalibrationSessionTests.everydayWordsAreNeverOnByThemselves`.
- [x] 5a.2 Meetings block and end a take (D18). Verify: `aMeetingEndsTheTakeBeforeItRecords`, `blockNamesTheFirstThingInTheWay`.
- [x] 5a.3 A dictation that began during the warm-up keeps its session (D11). Verify: `aDictationThatCameFirstKeepsItsSession`, which fails without the check.
- [x] 5a.4 Neighboring words, symbols, four words, the check's place (D5, D10, D19). Verify: `CalibrationAlignerTests`, `CalibrationRulesTests`.
- [x] 5a.5 Undo in one transaction, no take during it, removed spellings off (D6, D9, D11). Verify: `TeachWordsTests`, `nothingStartsWhileUndoIsWriting`, `aSpellingRemovedByHandComesBackOff`.
- [x] 5a.6 A take ends with its window out of sight; the closed-library line follows the library. Verify: `theWindowEndsTheTake`, `theScreenFollowsTheLibraryOpening`.
- [x] 5a.7 Sentences in English only; sample words (D4). Verify: `CalibrationPromptsTests`, the `calibration-*` snapshots.
- [x] 5a.8 Recheck: small words around a spelling, standalone symbols, a partly failed undo (D5, D9). Verify: `smallWordsAroundAFormAreTrimmed`, `standaloneSymbolsCount`, `aFailedUndoSaysWhatHappened`.
- [x] 5a.9 Everyday words in the measurement (D16). Verify: `Evals/personalization/README.md`.

## 6. Acceptance with a real voice

- [ ] 6.1 Owner: run a session with five own words, then Say It for one, with and without the boosting model.
- [ ] 6.2 Owner: hold the dictation key during a take in another app; the dictation must insert as usual.
- [ ] 6.3 Owner: a full session with VoiceOver on and with the keyboard only.
