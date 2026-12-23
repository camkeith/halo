# Tasks: add-item-titles

A tick means implemented with a test. App tests run in the built app (`appcheck.sh` or CI); see the run reported for the branch head.

- [x] 1. `HaloCore/ItemTitles/`: prompt, check, titler. Verify: `ItemTitle*Tests`.
- [x] 2. Migration `v50-item-titles`, `LocalStore+ItemTitles`, `writtenTitle` on the dictation values. Verify: `ItemTitleStoreTests`, migration tests.
- [x] 3. `App/Titles/`: the coordinator and the setting's store. Verify: `TitleCoordinatorTests`.
- [x] 4. Dictations list, detail, Remove Halo's Title with Undo. Verify: `DictationTitleStateTests`, `DictationsModelTests`.
- [x] 5. Settings › General › Write short titles, off by default, with the no-model row; Reset Settings turns it off. Verify: `TitleSettingsTests`, `SettingsInputsTests`.
- [x] 6. `Evals/item-titles/` with 60 dictation cases and the opt-in `ItemTitleEvalTests`. Verify: `ItemTitleCasesTests`.
- [x] 7. Privacy Policy, Terms, CLAUDE.md and package guides.
- [ ] 8. Snapshots `dictations-titles`, `dictations-detail-title`, `settings-general-titles-no-model` are registered but not yet rendered or read in light and dark.
- [ ] 9. Release gate: the title eval on each shipped model, and the paired dictation latency check. The lead turns Write short titles on by default only after it passes (design, decision 4).
- [ ] 10. A person checks on their own library.
- [ ] 11. Independent audit of the legal text.

Deferred: titles for meetings and chats (their files belonged to other tracks); titles in library search and the library display (likewise); loading a model for titles (needs `LLMServiceClient.unloadIfUnused()`).
