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
- [ ] 3.3 Run the 32 GB pick on a 32 GB Mac beside dictation.
- [x] 3.4 Update the model names in the website's demonstrations. Verify: `make site-check`.
- [x] 3.5 Keep the chosen model through the engine update (D5). Verify: `LanguageModelCoordinatorTests`.
- [x] 3.6 End a check that finds no memory, and run it again by itself (D5). Verify: `aCheckWithoutMemoryEndsTheQuestionAndRunsAgainByItself`, `aSummaryIsWrittenOnceTheRefusedCheckFindsMemory`, `aCheckWithoutMemoryEndsAfterItsWait`.
