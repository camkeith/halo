# Tasks: upgrade-llm-engine

## 1. Pins and build

- [x] 1.1 Pin mlx-swift 0.33.1 and the mlx-swift-lm commit (D1); update `EngineVersion.current` and `Package.resolved`. Verify: `make resolve`, and `catalog-lint.py` compares the same pins.
- [x] 1.2 Retire the MLX patch and keep the source and compiler checks (D4). Verify: `make test-mlx-preparation`, and a real `make build` writes its receipt.
- [x] 1.3 Notices, LICENSING.md, README.md, CLAUDE.md and `Packages/HaloML/CLAUDE.md`. Verify: `make notices-check`, `make docs-check`.

## 2. Loader

- [x] 2.1 Use `prepareCheckpoint`, throwing caches and `prepare()` on the CPU (D2). Verify: `HaloLoaderTests`, and `loaderParity` on the installed models.
- [x] 2.2 Map lookup tables (D3). Verify: `FileBackedEmbeddingTests`, and the memory of a loaded Qwen4-35B-A3B.

- [x] 2.3 Replace control marks in the content of every message (D6). Verify: `TokenizerBridgeTests` (every role, calls and thoughts, a model's own added tokens, unchanged tokens without marks), which failed before the change.
- [x] 2.4 A real model with a note that holds such marks and an order, before and after (D6). Result in design.md: forged turns stop, orders in plain words do not.
- [ ] 2.5 Test the real Ask and summary prompts with an order in plain words in a note and a transcript (D6).
- [x] 2.6 Plan for the memory a text-only build needs (D7). Verify: `aTextOnlyBuildPlansForTheServicesOwnMemory`, and the numbers in D7.

## 3. Measurements

- [x] 3.1 Old against new engine on the three tier defaults: `latency.py compare`, and the Ask and Notes sets. Verify: the tables in design.md.
- [x] 3.2 Qwen4-35B-A3B answers with thinking off; resident and peak memory, and decode with a cold and a warm table. Verify: design.md.

## 4. Follow-ups

- [x] 4.0 Keep a cold Qwen4 prefill step as short as a warm one before the model is offered (design.md, Risks). Verify: `latency.py` with the file cache dropped. Done in update-model-picks D2, on a busy Mac with four paired runs.
- [x] 4.1 Run `make catalog` on this engine once the engine changes have settled. Verify: `make lint`.
- [ ] 4.2 Move to the first mlx-swift-lm release that contains `qwen4_moe`. Verify: the gate.
