# Tasks: update-model-picks

## 1. Engine

- [x] 1.1 Read table rows before the GPU step (D2). Verify: `GeneratorTests.stopsBetweenAStepsReadsAndItsGPUWork`; cold runs in design.md.

## 2. Picks

- [x] 2.1 Compare the candidates (D1). Verify: the tables in report 16.
- [x] 2.2 Pin both Qwen4 builds and split the 24 and 32 GB tiers. Verify: `RegistryTests`, `HardwareModelTiersTests`, `CatalogRankingTests`.
- [x] 2.3 Rebuild the catalog on the new engine. Verify: `make lint`.
- [x] 2.4 Update the Terms, LICENSING.md, the synthesis, README.md and the CLAUDE.md files. Verify: `make docs-check`, `make notices-check`.

## 3. Before release

- [ ] 3.1 Wait until the 3-bit pin is 7 days old (2026-12-20).
- [ ] 3.2 Run the hosted app tests and `make snapshots` for Settings, Models and Terms when the screen is free.
- [ ] 3.3 Run the 3-bit build on a 32 GB Mac beside dictation. Only after that may it become the default there (D1). Not needed for 0.0.2.
- [x] 3.4 Update the model names in the website's demonstrations. Verify: `make site-check`.
- [x] 3.5 Keep the chosen model through the engine update (D5). Verify: `LanguageModelCoordinatorTests`.
- [x] 3.6 End a check that finds no memory, and run it again by itself (D5). Verify: `aCheckWithoutMemoryEndsTheQuestionAndRunsAgainByItself`, `aSummaryIsWrittenOnceTheRefusedCheckFindsMemory`, `aCheckWithoutMemoryEndsAfterItsWait`.
- [x] 3.7 Keep Qwen3.5-9B on 32 GB and never offer a 35B build there (D1). Verify: `HardwareModelTiersTests`, `a35BBuildIsNeverOfferedOnA32GigabyteMac`.
- [x] 3.8 Tell the two Qwen4 builds apart by name (D1). Verify: `theHallmarkNamesTheModelWithoutItsConversion`.
- [x] 3.9 End a question's wait for a check after 2 minutes, or 30 s while memory pressure keeps the check from being sent, name the true cause, and let a check with its own model finish under a memory warning (D5). Verify: `aQuestionUnderAMemoryWarningEnds`, `aSlowCheckAnswersTheSameQuestion`, `aWarningDuringTheCheckDoesNotEndItsQuestion`, `aLateMemoryWarningEndsTheQuestion`, `aQuestionBehindAHeldCheckEnds`, `aQuestionThatGaveUpOnACheckSaysWhy`, `aQuestionOutlastsACheckThatTheServiceEnded`, `CheckMemoryTests`.
- [x] 3.10 Never load a model beside a check, and never load a checked model twice (D5). Verify: `anActivationDuringACheckNeverLoadsBesideIt`, `aQuestionForASecondModelEndsTheCheck`, `theMainModelComesBackWithoutACheckBesideIt`, `aWaitingCheckUsesTheModelThatLoadedMeanwhile`.

## 4. Follow-ups after 0.0.2

- [ ] 4.1 While another model is loaded, a check that does not fit beside it waits until that model has been idle for 5 minutes, and the other checks wait behind it (D5). A question ends after 2 minutes (3.9) and hears the same at every try until that check is done. Shorten that wait.
- [ ] 4.2 Count MLX's buffer cache (1 GiB limit) in the memory prediction. About 0.67 GB also stays in that cache after a check of the 4-bit Qwen4, until the next load, unload or warning: give it back when the check ends.
- [ ] 4.3 Refuse a lookup table without `biases` before loading. Upstream's `try!` ends the service today. No pinned model has such a table.
- [ ] 4.4 Check the type of a lookup table's `scales` and `biases`. Integer scales load without an error today.
- [ ] 4.5 Leave out of the prediction only the tables that the loader maps.
- [ ] 4.6 Search question embedding went from about 28 to 42 ms at the median with the new engine (Debug build). Find out why.
- [ ] 4.7 Limit how often a check runs again after its load ended the service (critical pressure). Today it starts again without a limit and reads the weights each time.
- [ ] 4.8 `checkTarget` does not look at `checking`, so the check of Use as Main Model that waited for memory can load beside an automatic check that yielded its turn.
- [ ] 4.9 When another load ends the check of Use as Main Model, Settings shows `cancelled`, which reads as if the service had stopped. Say what happened, or run the check again.
- [ ] 4.10 Test a load that fails after it ended a check, and give `returnMainHoldingToken` a memory test of its own.
- [ ] 4.11 A check of a model whose files are gone says there is not enough memory, because without `config.json` the prediction counts the lookup tables (32.10 instead of 21.48 GB for the 4-bit Qwen4). Name the missing files instead.
