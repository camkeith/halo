# Tasks: add-writing-styles-and-languages

`HC` = `Packages/HaloCore/Sources/HaloCore`, `HP` = `Packages/HaloPlatform/Sources/HaloPlatform`, `HD` = `Packages/HaloData/Sources/HaloData`, `HU` = `Packages/HaloUI/Sources/HaloUI`. Tests sit in each package's `Tests/<Package>Tests`, app tests in `AppTests`. Sample people in fixtures are Cameron and Jon.

A ticked task is written and its package suites passed on the builder's Mac. App code and app tests are first compiled and run on CI (G2). No workflow renders snapshots: the lead runs `make snapshots` on a Mac with an unlocked session (G3).

## 1. Style by kind of writing

- [x] 1.1 `HC/Cleanup/WritingStyle.swift`: `WritingKind`, `FinalPeriod`, `WritingStyle` with `defaults(for:)`, `StyleChoice`, `WritingStyle.resolve(kind:choice:habits:)`, `StyleReach`, and D1's default bundle ids with their source in a comment. Verify: `WritingStyleTests`.
- [x] 1.2 `HC/Cleanup/CleanupRules.swift`: the lowercasing loop becomes `lowercaseSentenceStarts(_:protected:)`, and `finishStyle` goes: the pipeline finishes no style. New `HC/Cleanup/StyleFinisher.swift` with D4's period rules, Very casual included. Verify: `CleanupRulesTests`, `CleanupPipelineTests`, `StyleFinisherTests`.
- [x] 1.3 `HC/Cleanup/EmailLayout.swift` (D5). Verify: `EmailLayoutTests`, with every combination of 23 greetings, 13 bodies and 11 endings: the words stay, and a second pass changes nothing.
- [x] 1.4 `HP/Cleanup/CleanupSettings.swift`: keys `cleanup.kindStyles` and `cleanup.appKinds`, the kind and style of an app, moves, Restore Defaults, D3's one-time carry-over, and both keys in `resetCleanup()`. Verify: `WritingStyleSettingsTests`.
- [x] 1.5 `HP/Cleanup/DictationCleanup.swift`: parameter `kind:`, steps 1 to 4 of D4; `CleanedTranscript` gets `kind`, `droppedFinalPeriod` and `periodRepaired`. Verify: `DictationCleanupTests`; `CleanupRequestShapeTests` unchanged.
- [x] 1.6 `HP/Cleanup/DroppedPeriodMemo.swift`: the element token, count and hash of the inserted tail, and `CleanedTranscript.styleFields`. Verify: `DroppedPeriodMemoTests`.
- [x] 1.7 The controller's hook (design.md, Lead decisions 9): the period put back, and the style codes on the done line. Verify: `DictationControllerStyleTests`.
- [x] 1.8 Settings: `HU/Settings/CleanupSettingsSection.swift` loses the Style picker; `WritingStyleSection.swift`, `WritingStyleSheet.swift` and `WritingStyleRowsState` (D6); wiring in `App/Settings/`. Verify: `WritingStyleStateTests`; `SettingsInputsTests` on CI.
- [x] 1.9 Snapshot entries `settings-dictation-styles`, `-styles-off`, `-style-personal`, `-style-very-casual`, `-style-other`. Verify: G3.
- [x] 1.10 Docs: README.md, `docs/legal/privacy.md` and its copy, `docs/features.md`, CLAUDE.md, the package guides. Verify: `make docs-check`, `make lint`.

## 2. Languages per app

- [x] 2.1 `HP/Dictation/DictationSettings.swift`: `mainLanguage`, `otherLanguages`, `appLanguages`, `language` for the app in front, `choose`, `restore`, `setMainLanguage`, `addLanguage`, `removeLanguage`, `languageAfter`, per D7; both keys in `resetDictation()`. Verify: `DictationLanguagesTests`, and `DictationControllerLanguageTests` through the real controller.
- [x] 2.2 Every other reader of the dictation language: meetings, Try it, onboarding, Teach Halo, calibration, the model checks and the Models pane read `mainLanguage`; readiness at the notch and the status item reads the app in front. Verify: `grep -rn "settings\.language\b" App`.
- [x] 2.3 `App/Dictation/LanguageSwitch.swift` and the Language menu in `App/Island/NotchTools.swift`: the app in front, the toast with Undo, Edit Languages…, and the one-language menu as before. Verify: `LanguageSwitchTests` on CI.
- [x] 2.4 Shortcut: `ShortcutAction.switchLanguage` with no default chord, its row in Settings, and the handler. Verify: `DictationShortcutsTests` and `DictationSettingsViewStateTests`; `ShortcutSheetInputsTests` and `ShortcutCollisionTests` on CI.
- [x] 2.5 Bar and notch: `ShownLanguage` on `FloatingBarModel`, 26 pt in every dictation state, the label, the code in Martian Mono 11 and ink-2, `DictationAnnouncer.language`, and the notch reading. Verify: `FloatingBarTests`, `DictationAnnouncerTests`; `NotchHitTestTests` on CI. `NotchParityTests` does not exist on this branch.
- [x] 2.6 Settings › Dictation › Language: `HU/Settings/LanguageSettingsSection.swift` with Also dictate in, Add Language…, Remembered and the footer. Verify: `LanguageSettingsStateTests`; `SettingsInputsTests` on CI.
- [x] 2.7 Snapshot entries `settings-dictation-languages`, `settings-dictation-languages-unavailable`, five `floating-bar-language*`, `notch-capture-language`, `notification-toast-language`. Verify: G3.
- [x] 2.8 Docs: privacy.md and its copy, DESIGN.md, `docs/features.md`, CLAUDE.md, the package guides. Verify: `make docs-check`, `make lint`.

## 3. Learning

- [x] 3.1 `HC/Personalization/StyleSigns.swift`: `StyleTrait`, `StyleSignValue`, `StyleSign`, `StyleSigns`, `RecordedStyleSign` and `StyleHabits` (D8). Verify: `StyleSignsTests`.
- [x] 3.2 Migration `v53-writing-signs` with D9's SQL, registered last and pinned, and its name in the migration lists. Verify: `MigrationTests`, `OpenTests`, `VaultMigrationTests`, `GraphSchemaTests`; `QuickAskPanelTests` on CI.
- [x] 3.3 `HD/LocalStore+WritingSigns.swift` and the `LearnedSources.willDelete` hook. Verify: `WritingSignsTests`, `PurgeScanTests`, `LearnedSourcesTests`.
- [x] 3.4 `App/Personalization/PersonalizationStore.swift`: store signs, compute habits at library open and after a change, and publish them to `CleanupSettings.habits`. Verify: `StyleSignsTests` for the log lines; `StyleNoticeTests` on CI.
- [x] 3.5 Correct… in `App/Dictations/DictationsModel.swift` records what the edit says, and its Undo takes it back. `HP/Cleanup/StyleLearning.swift` decides which text may teach. Verify: `StyleLearningTests`; `DictationsModelTests` on CI.
- [x] 3.6 Signs from the same field at the next dictation. Verify: `DictationControllerStyleTests`.
- [x] 3.7 Notice and Undo: `App/Personalization/StyleNotice.swift`, and the evidence line with Undo in the sheet; Restore Defaults forgets the kind's signs. Verify: `WritingStyleStateTests`; `StyleNoticeTests` on CI.
- [x] 3.8 The Learning footnote, and snapshot entries `settings-dictation-style-learned` and `notification-toast-learned-style`. Verify: `DictationSettingsViewStateTests`; G3.
- [x] 3.9 Docs: privacy.md and its copy, `docs/features.md`, CLAUDE.md, the package guides with the schema list. Verify: `make docs-check`, `make lint`.

## 4. Audit 1 (2026-12-22)

- [x] 4.1 "Hi, Jon," keeps the name in the greeting (D5). Verify: `EmailLayoutTests`, `DictationCleanupTests`.
- [x] 4.2 `writing_sign` holds no time, and Restore Defaults is offered as soon as a kind has a sign (D6, D9). Verify: `WritingSignsTests`, `WritingStyleStateTests`; `StyleNoticeTests` on CI.
- [x] 4.3 Very casual keeps the periods the spec keeps (D4). Verify: `DictationCleanupTests`, `StyleFinisherTests`.
- [x] 4.4 No style and no sign in Japanese and Chinese (D4, D8). Verify: `DictationCleanupTests`, `StyleSignsTests`.
- [x] 4.5 The evidence line counts the dictations Halo could check (D8). Verify: `WritingStyleStateTests`; `StyleNoticeTests` on CI.
- [x] 4.6 Tests for the guards the audit found bare: the rule text's style and layout, the glossary and the caret context in cleanup, `correctionSigns` with cleanup off, a language that was not added, a moved target, and Halo's own window. Verify: `DictationCleanupTests`, `StyleLearningTests`, `DictationLanguagesTests`, `DictationControllerStyleTests`.

## 5. Audit 2 (2026-12-22)

- [x] 5.1 After "Hi," a capitalized word joins the greeting only with a mark of its own, a day or a month never does, and a list of names or several names after a finished greeting leave the text as it is (D5). Verify: `EmailLayoutTests`, `DictationCleanupTests`.
- [x] 5.2 "Hi, Cameron here." greets nobody, and a second person greeted ("Hi Jon and Cameron can you") signs nothing (D5). Verify: `EmailLayoutTests`.
- [x] 5.3 The documents say who runs the snapshots, that a message without a letter keeps its period (D4), and what a sign in Trash does (D9).
- [x] 5.4 `ShippingRelocationTests` writes its recovery file with mode 0600, the same change as on `feature/agent-notes`: it failed on CI run 51021965910 when no other store had set the umask. Verify: `ShippingRelocationTests`.

## Gates

- [x] G1 `make lint`, `make docs-check` and the whole HaloCore, HaloUI, HaloData and HaloPlatform suites on the builder's Mac, on the tree merged with develop 04342f1ad. HaloCore passed whole. In the other three some waits and time limits ran out while the Mac was busy, and every suite they were in passed when run again on its own.
- [ ] G2 `make build`, `make smoke` and `make test` on CI.
- [ ] G3 `make snapshots`, run by the lead, with the 16 new entries reviewed in light and dark, above all `settings-dictation-style-learned` with its longer evidence line.
- [ ] G4 Person: dictate into Messages, Slack, Mail and Notes; a 60 word email with a greeting and a sign-off; a second language in one app over a restart; VoiceOver saying the language. With the hook: two dictations in one message, and a Slack habit over two days.
