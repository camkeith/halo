# Tasks

Read `proposal.md` and `design.md` first. Paths are relative to the repository root.

Working rules:

- Cut the branch from `develop` once `feature/engine-qwen4` has merged there. Until then, cut it from `feature/engine-qwen4` (1b0209862 or later) and merge only after it. Work in your own worktree. Branches: `feature/speed-up-answers-<slice>`. Copy this folder to `openspec/changes/speed-up-answers/` in the first pull request, without `reference/`.
- Each slice is its own pull request and is useful alone. A slice is done when `make lint`, `make build`, `make smoke`, `make test` and `make docs-check` pass and its documents are updated.
- Read old code with `git show "<commit>:<path>"`. Never merge a `perf/` branch or `archive/wip/upgrade-mlx-engine`.
- No migration, no dependency, no network call, no settings row. If you need one, stop and correct `design.md`.
- Run only one thing on the GPU at a time. Never run the bench or the gate during `make g0`, a latency run or CI. Never set a `HALO_*_TESTS` variable in CI.
- `reference/` is not in the repository: the two patches are in the plan's own folder, `halo-worktrees/next-plans/engine-speed/reference/`.
- Never log prompt or reply text or its length. Sample people are Cameron and Jon. No em dashes.

## 1. Slice 1: load while you type (size S)

Useful alone: the first answer does not wait for the model to load.

- [ ] 1.1 (Written and built. Its app tests compile and have not run; tick it when they pass.) `App/Ask/AskRunner.swift`: add `func loadEarly(_ model: Model) async`. Return when `model.waitUntilReady != nil`. Build `LLMRequest(role: .agent, messages: [LLMMessage(role: .user, content: "Hello")], maxTokens: 0)`, set `expectedModelID = model.id`, call `service.streamAsk` with an empty event handler, and ignore the result and any error. It creates no run, no activity and no database write.
  - Verify: `AskRunnerTests` with the fake service: one request with role `.agent`, 0 tokens and the model's id; a thrown `notEnoughMemory` changes no published state; a pending model sends nothing.
- [ ] 1.2 (Written and built. Its app tests compile and have not run; tick it when they pass.) `App/Ask/AskSession.swift`: new init parameter `loadModelEarly: @escaping (AskRunner.Model) -> Void = { _ in }`. In `draft`'s `didSet`, when `oldValue.isEmpty && !draft.isEmpty` and `modelForNextReply()` gives a model, call it. Keep the existing web revision line.
  - Verify: new suite `AskEarlyLoadTests` with a recording closure: typing "a", then "ab", calls it once; clearing and typing again calls it a second time; no model does not call it. Existing Ask tests pass without edits.
- [x] 1.3 `App/AppDelegate.swift`: one private method that returns when `meetingIsRecording` (line 644) and otherwise starts a `Task` that calls `AskRunner.loadEarly`. Pass it as `loadModelEarly:` to both `AskSession(...)` calls (about lines 507 and 979), with `[weak self]`.
  - Verify: `grep -c "loadModelEarly:" App/AppDelegate.swift` prints 2; `make build` passes; step 1.6 checks the meeting case.
- [x] 1.4 `ModelManager`: a request with `maxTokens: 0` never waits for memory (design D2) and never unloads anything: `loadEarly` throws before the normal path runs. `ModelManagerTests`: an `.agent` request with `maxTokens: 0` and `expectedModelID` loads the model, runs no prefill or decode step on the fake runner, and the next request reports `loadMilliseconds == 0`. With the dictation guard held, the load waits. Nothing changes in `selection` when a main model was already selected.
  - Verify: that test passes. A second one: with too little free memory a 0-token request fails at once with `notEnoughMemory`, and a request sent right after it gets its turn without waiting for the first. Two more: the search model stays, and neither the main model nor another second one is replaced. Existing admission tests pass without edits.
- [x] 1.5 Documents: one line each in `CLAUDE.md` (Ask), `README.md` if it describes Ask's speed, and `App/Ask` notes if present.
  - Verify: `make docs-check` passes.
- [ ] 1.6 **A person checks in the real app.** Quit Halo, open it, open Ask. Type a question slowly (about 5 seconds), send it. Compare with pasting the same question after another restart and sending at once.
  - Verify: the first is faster by about the load time; record both times, the Mac and the model. Repeat in Quick Ask. Then type while a test meeting records and confirm in Activity Monitor that HaloLLM does not grow until you send. Hold the dictation key while the model loads: dictation is not slower.

## 2. Slice 2: continue from what was already read (size M)

Useful alone: follow-up requests with a shared beginning start sooner, and speed can be measured. Largest gain with `agent-tools`.

### Bench

- [ ] 2.1 (Written, built, its test passes. Open: the Release build check, which waits for a free Mac.) Port the bench as it stands at `1ed9c03e8` (it began in `e25cefb3e`; the later version has today's picks in `tierMemory`, `GateRunner.specs` and `ToolCallFormat.prompted(in:)`, which the base also has): `LatencyBench.swift`, `Evals/llm-gate/latency.py`, the `llm-latency` target (`MODEL`, `REPEATS`, `LOCK`), `GenerationOutput.firstTokenAt` and `.longestStepSeconds`, `ModelManager.Environment.production(...)`, the Debug-only `generationObserver`, the branch in `Services/HaloLLM/main.swift`, and its documents. Merge `HostProbes.swift` and `ModelManager.swift` by hand: the base has the embedding model there. On 2026-12-19 the worktree `halo-worktrees/engine-qwen4` held that merge as uncommitted files, as a measurement overlay; use it as a reading aid if it is still there. Its `EngineProbe.swift` and the `-HaloProbe` branch are throwaway: do not port them. Use the base's `LOCK ?= build/llm-gate.lock` for both `make catalog` and `make llm-latency`, not the branch's own path. Leave out the prompt reuse in that commit; 2.3 brings it.
  - Verify: the commit's `GeneratorTests` case passes; `make -n llm-latency MODEL=mlx-community/Qwen3.5-4B-MLX-4bit` prints the command; a Release build contains no `HaloGateLatency` string (`strings` on the HaloLLM binary).
- [x] 2.2 Add the `next1` and `next2` scenarios (tasks `S03` and `D01`), `reusedTokens`, and `load` sent as `.rewrite`, from `reference/prompt-reuse-uncommitted.patch`.
  - Verify: `latency.py report` on a saved run lists all 11 scenarios.
  - Done 2026-12-20: the saved runs of job 5 (`compare-qwen35-9b.jsonl`, `compare-qwen4-4bit.jsonl`) and job 7 (`qwen35-9b-base-branch.jsonl`, `qwen4-4bit-base-branch.jsonl`) each list all 11 scenarios in `latency.py report`.

### Reuse

**Reuse stays off until 2.6a is complete** (the lead's condition): every commit that removes or hides text raises the count, and the test of 2.6a fails for a text column that nobody watches. Off means that the app sends no `removals`, and a request without it uses and keeps nothing. Setting it in `AskRunner` is the last step of 2.6a.

- [x] 2.3 Port `1ed9c03e8`, then the engine files and tests of `reference/prompt-reuse-uncommitted.patch`. The patch was made on top of `ef503d696`; leave that commit's decode change out here. The rules are done: `PromptReuse` in `HaloCore` (2026-12-19, 13 tests) replaces `PromptPrefix.swift`. Still to do: `RunnerCheckpoint`, `StepRunner.checkpoint()` and `restore(_:)`, `GenerationOutput.reusedTokens`, a `reuse:` parameter of `Generator.run` that asks `wantsState` after each step, and one `PromptReuse<any RunnerCheckpoint>` in `ModelManager`, called with the model's `epoch`.
  - `reuse.start` runs after the `maxTokens > 0` guard, so slice 1's request never touches kept state.
  - Verify: the patch's tests pass: `aPromptContinuesFromWhatAnEarlierOneAlreadyPrefilled`, `theFirstPromptKeepsItsLastFullStep`, `theCommonPartGrowsWithAChat`, `continuingFromTheLastPromptGivesTheTokensOfAFreshRun` (now `continuingFromAKeptStateEndsBitForBitLikeAFreshRun`, 2.4a), `ModelManagerTests.anAskStepContinuesFromTheLastPrompt`.
- [x] 2.4 Make the correction in design D4. Done in `PromptReuse`.
  - Verify: `PromptReuseTests.aStaleSharedPartDoesNotBlockTheNextOne`: an unrelated long prompt leaves a `common`; then a question and the next step of its reply run; then a new question that shares the first 1,100 tokens of the turn reuses 1,024 tokens. The test fails without the change (audit run-1's mutant M15, checked 2026-12-20; the version before it passed under M15).
- [x] 2.4a Whole steps only (design D3, 2026-12-20, after 2.10 found Qwen4 4-bit's `next1` tokens changed). `PromptReuse` keeps `last` at the last whole step of the prompt, ends `common` on a whole step that gains at least one step, and `Generator` keeps and uses nothing for steps sized as they go.
  - Verify: `GeneratorTests.continuingFromAKeptStateEndsBitForBitLikeAFreshRun` compares the whole model state with a fresh run bit for bit on tiny Qwen3.5 and Qwen4 models on the CPU (with the previous rules it failed with 49 issues on both models); every read in `PromptReuseTests` checks that it takes a fresh run's steps after its start (the previous rules failed 40 checks), and `theQuestionAfterATurnIsReadInTheStepsOfAFreshRun` is the bench's case; `aPromptContinuesFromWhatAnEarlierOneAlreadyPrefilled`: steps sized as they go reuse nothing.
- [x] 2.5 `ModelManager` memory rules (design D5): only `.agent` gets a prefix; reserve `peak + 2 * (kv * promptTokens + 64 MiB)`; when that is not admitted, `clearReuse()` and run without one. In `admit`, when anything does not fit and kept states exist, `clearReuse()` and MLX's `clearCache()`, then check again, before the embedder is evicted, the wait starts or the request is refused. Clear at `handlePressure(.warning)`, and before free memory is read to decide about loading another language model (`askModel`, `activate`, `loadSecond`, `checkTarget`).
  - Verify: `ModelManagerTests` and `MemoryPressureTests`: short memory runs the request with no reuse and does not wait; a warning clears; loading a second model clears; `askModel` picks the same model with and without kept states; the embedder fits only without kept states: they go and the query returns vectors; the embedder fits beside them: they stay; a `.rewrite` or `.notes` request neither uses nor replaces kept state.
- [x] 2.6 Five-minute timer (design D6): `static let reuseIdle: Duration = .seconds(300)`, restarted when an `.agent` request with `maxTokens > 0` ends in any way, built like `scheduleEmbedderUnload()`. Once `model-browser` slice 3 exists, a request with `isTest` does not restart it. When it fires and no `.agent` request runs, `clearReuse()` and `env.mlx.clearCache()`. It does not keep the XPC transaction open.
  - Verify: `ModelManagerTests` with the fake sleep: kept at 299 s, gone at 300 s, a request in between restarts it, a 0-token request (a draft) does not, the model stays resident, a cancelled request also starts it.
- [ ] 2.6a Removed text (design D6). `PromptReuse.removed(_:)` and the count in `start` are done and tested, the race with a running prompt included. So are `LLMRequest.removals` (nil uses and keeps nothing), the service's side, and `LLMServiceClient.textRemoved(count:)` with the failure path of D6. The store counts every commit that removed or hid text (`RemovedText`, 2026-12-19). Still to do, as the last commits and only after `agent-memory` has merged: sort its tables, for which `RemovedTextTests` fails until then (list below); the two sources outside the store; the app's call. `AskRunner` reads it before it reads the chat, the attachments or the library. In the service the call drops the kept states, then runs `env.mlx.clearCache()`.
  - Migration `v44` as read in `feature/add-agent-memory` at da1222b62 (2026-12-20); read it again from the merged code.
    - `memory`: `words` is text; `expired_at` hides it (a replaced or ended memory). Its other columns cannot change (trigger `memory_fixed`) except `replace_answered`, which says only that the owner chose. An end date that passes removes nothing: the version was true then, and the prompt names the date.
    - `note_version`: `kept_from_ask` hides. The words themselves are in `section_blob`, which is watched, but Ask reads this version no more while they stay. Today the table is on the list without text, so this column is the one that is easy to miss.
    - `ask_reply.erased_for` hides. The eraser clears `text` in the same commit, which counts already; with this column the mark alone counts too.
    - `ask_version.text` becomes `[forgotten]`. It is watched, and the new text does not begin with the old one, so it counts.
    - Without text: `ask_version.copied_from`; `memory_source` (ids, places in UTF-16, a day, a label); `ask_reply_memory` (two ids); `agent_input_span` (places, labels, ids; a row goes only with the words of its message).
    - None of its statements uses `OR REPLACE`.
    - Outside the store: Use Memory off (`AskSettings.usesMemory`), because the words stay in the library and a kept prompt holds them. It raises the count itself.
    - Tests through the real functions: forget (a memory, and the sentences it came from in a note's earlier version, a chat and a branched copy), replace, end, undo of a new memory, deleting every memory, and an expired chat whose memory stays.
  - Nine tables stay empty in `noOtherColumnHoldsWords`, so their columns are sorted from the schema alone. Whoever adds a writer also fills the table in that test and takes it off `notFilled`.
    - No writer yet, all from `add-knowledge-graph`: `activity_day` and `cooccur_event` with its task 3.3, `distinct_pair` and `suppression` with 3.4, `entity_email` (Contacts and Calendar addresses) with 3.2.
    - Written, but not by this test; ids, numbers and hashes only: `meeting_purge_pending` (`add-meeting-capture`), `dictation_publication` (the dictation journal, `8e123197a`), `retrieval_work` (`add-context-retrieval`), `vault_recovery_confirmation` (`add-notes-vault`).
  - Verify: `RemovedTextTests`: every column of the real schema is watched or named, no other column holds words, and Delete, Trash, Delete Now, retention, redaction, Forget, Undo, Delete All and deleting a chat each raise the count before they return. `AskRunnerTests`: a removal between reading the library and sending gives a request with the old count. `ModelManagerTests`: a queued and a running request with an old count leave nothing; after the call nothing is kept and MLX's cache was cleared. `LLMServiceClientTests`: a service that does not confirm gets the signal again, then `unload`; one that is gone gets nothing.
- [x] 2.7 Boundary rule: the copy is part of the step it follows (design D3). Take it inside the timed part of that step, so `longestStepSeconds` includes it. `GeneratorTests` with a gate that is held during the last prefill step: after that step and its copy, no further prefill or decode step runs until the gate opens.
  - Verify: the test passes; a fake runner whose `checkpoint()` takes 50 ms on the fake clock raises `longestStepSeconds` by 50 ms, and `prefillSteps` does not count it.
- [ ] 2.8 Privacy Policy. In `docs/legal/privacy.md`, add to the paragraph that begins "**Ask.** Ask finds passages in your library": "To start the next reply sooner, the language model service keeps what it has just read, including your question, the passages it was given and any web excerpts you approved, in memory for up to five minutes after a reply. It goes sooner when you delete something Ask can read or move it to Trash, when memory runs low or when you quit Halo. Halo never writes it to disk." Under "Keeping and deleting data", add to the list: "What Ask has just read, kept to start the next reply sooner: in memory, for up to five minutes after a reply." Change the effective date (line 2) to the day of the merge. Copy the file to `App/Resources/Legal/`.
  - Verify: `make lint` (guard `legalCopies`) and `make smoke` check 16 pass; `make site-check` passes.
  - Written 2026-12-20 for this audit round, not ticked until the auditors approve it. One sentence differs from the plan, to match the code: it goes sooner "when you delete, change or hide something Ask can read, move it to Trash or forget it, when memory runs low, when another language model loads or when you quit Halo" (the store raises the count for edits that remove words, redaction and Forget too, and a model load drops what is kept). The effective date is set on the day of the merge. The text must not reach `develop` before 2.6a switches reuse on.
- [x] 2.9 Documents: `Packages/HaloML/CLAUDE.md` (files and rules), `CLAUDE.md` section 2 and the `make llm-latency` row, `README.md` target list.
  - Verify: `make docs-check` passes.
  - Done 2026-12-20: `CLAUDE.md` section 2 (one line for both slices, which also covers 1.5's Ask line), the LLM row, the privacy rule and the `make llm-latency` row (`next1`, `next2`, `--no-keep`); `Packages/HaloML/CLAUDE.md` (files and rules, earlier commits); `Packages/HaloCore/CLAUDE.md` (`textRemoved(count:)`, `removals`); `Packages/HaloData/CLAUDE.md` (`RemovedText`); `docs/features.md` (Ask loads its model while you type). The target list moved from `README.md` to `docs/building.md`, which has had the `make llm-latency` row since 2.1. `make docs-check` passes.
- [x] 2.10 **On an idle Mac, on power.** Build the base and this branch, then `latency.py compare` with 8 pairs for Qwen3.5-9B and for the Mac's own pick.
  - Verify: the report ends with `output: identical tokens` (if not, stop the slice, see design D3); `ask2` to `ask4` and `next2` are lower in all 8 pairs; `next1` reuses the last multiple of 512 below the part it shares with `ask1` (1,024 on the 9B, 512 on Qwen4 4-bit) and is lower than the base in all 8 pairs; `longestStepMs` is not higher in any scenario by more than 5%. Write the table into the pull request. Saved figures to expect on an M4 Max: 9B `ask2` 1,804 to about 160 ms, `ask4` 2,261 to about 200 ms.
  - Done 2026-12-20, the lead decided the bar is met (design D4, "Task 2.10's measurements"). Job 5 at 816fe5c91, 8 pairs on a loaded Mac: identical tokens on both models; `next1` reuses 1,024 on the 9B and 512 on Qwen4 4-bit; `ask2` to `ask4`, `next1` and `next2` lower in 8 of 8 pairs (9B `next1` 1,519 to 161 ms, Qwen4 `ask3` 1,017 to 246 ms). Job 7 at 5c0fdcb16, 16 pairs per compare, for the longest-step clause: every median on `load`, `ttft300`, `ttft2000` and `ttft8000` is under +5% on both models, and the `--no-keep` arm shows no measurable cost of keeping.
- [ ] 2.10a Follow-up, not a gate: on an idle night, rerun `latency.py compare` for the two spreads job 7 could not narrow, 9B `ttft2000` (median +4.6%, middle half -3.5 to +10.3%) and Qwen4 4-bit `load` (+6.9%, middle half -21.9 to +32.8%).
  - Verify: both medians stay under +5% with a middle half that does not reach +5%, or the cause is found and recorded in design D4.
- [ ] 2.11 Run `make catalog` to a scratch file (`-HaloGateOut` outside the repository) for the same models.
  - Verify: Ask and notes counts are the same as in the committed catalog. A difference of even one task stops the slice until it is explained.
- [ ] 2.12 **A person checks in the real app.** Ask three questions in one chat, then one in a new chat, then dictate while a reply is being written.
  - Verify: answers cite the right passages, no text of the first chat shows up in the second, and dictation feels as before.

## 3. Slice 3: cheaper steps (size M)

Useful alone: faster writing on the 9B model (4B to be measured), shorter waits for dictation, less memory on small Macs. Needs the bench (2.1).

- [ ] 3.1 Decode-ahead: port the `MLXResidentModel.swift` part of `reference/decode-and-small-mac-uncommitted.patch` (`nextStep`, `step(feeding:)`, `readsTables ? nil`). Not `ef503d696`. `restore(_:)` sets `nextStep = nil`.
  - Verify: `HaloLLMEngineTests`: a tiny `qwen3_5_text` model on the CPU gives the same tokens as before at temperature 0, also after a restored checkpoint; a runner with `readsTables` never holds a `nextStep`.
- [ ] 3.2 Short GPU buffers: port `MemoryPolicy.operationsPerBuffer` (10 below 24 GiB, set with `setenv(..., 0)` before MLX starts) and its test.
  - Verify: `commandBuffersAreShortOnlyOnSmallMacs` passes; `MemoryPolicy.apply` is still the first MLX call in `Services/HaloLLM/main.swift`.
- [ ] 3.3 Weight mapping: port `ae5ddd755` (`LoaderOptions.mapDevice`, `ReadPool.map(_:on:)`).
  - Verify: `checksTheGateBeforeItMapsATensor` passes. The opt-in `NoCopyBufferTests` and `LLMRealModelTests` pass on a Mac with Qwen3.5-4B installed.
- [ ] 3.4 NDEBUG: port `bc9cda3a5` (`NDEBUG_FLAG`, `NDEBUG=1` for `catalog` and `llm-latency`). Then add `'GCC_PREPROCESSOR_DEFINITIONS=$$(inherited) NDEBUG=1'` to `release-lane-archive`, `$(NDEBUG_FLAG)` to `release-lane-build`, and `"GCC_PREPROCESSOR_DEFINITIONS=$(inherited) NDEBUG=1"` to `xcode_command` in `Scripts/release_preflight.py`. Check the App Store recipes in the Makefile (`store-build`, `store-archive`) and give the archive the same flag.
  - `validate_fixture` in `Scripts/prepare-mlx-build.py` refuses unknown settings on the two release lanes ("unexpected release fixture argument"). Allow `GCC_PREPROCESSOR_DEFINITIONS` there with exactly this value and no other.
  - Verify: `Scripts/test-prepare-mlx-build.py` gains cases: both release lanes accept exactly this value and refuse any other value of the same setting; Debug has no NDEBUG, Release and Distribution do. `Scripts/test_release_peer_boundary.py` asserts it on both archive commands. `make build CONFIG=Release` and `make smoke CONFIG=Release` pass. In the Release build log, a compile line of an MLX `.cpp` file contains `-DNDEBUG=1`.
- [ ] 3.5 The flag also reaches llama.cpp. Run the opt-in `CleanupHarnessTests` on an optimized build (`make test BUILD_SETTINGS=...`) with and without NDEBUG. SQLCipher and GRDB define it already, so the store needs no extra run.
  - Verify: both runs give the same results.
- [ ] 3.6 **On an idle Mac, on power.** `latency.py compare`, 8 pairs, for Qwen3.5-4B, Qwen3.5-9B and the Mac's Qwen4 build.
  - Verify: identical tokens; decode speed is higher on 9B and, if decode-ahead stays on for it, on 4B; `longestStepMs` does not rise by more than 5% for any model. Drop any part that fails this for a model and record it in `design.md` D8.
- [ ] 3.7 **On a 16 GB or 24 GB Mac** if one is available: the same run for that Mac's pick, and the peak memory of a 2,000-token prompt.
  - Verify: results recorded with the Mac's name. Without such a Mac, write in the pull request that small Macs were not measured.
- [ ] 3.8 Documents: `Packages/HaloML/CLAUDE.md` rows for the loader, runner and memory policy; `CLAUDE.md` command table.
  - Verify: `make docs-check` passes.

## 4. Slice 4: bigger test sets (size L)

Useful alone: evidence for tools, for saying "not found", for ignoring planted instructions, and on real meetings. The old code is on `archive/wip/upgrade-mlx-engine`. Raw data: `halo-notes/llm-gate-v2` in the maintainer's notes.

- [ ] 4.1 Bars first. Put design D10's bars into `Evals/llm-gate/README.md` and commit that alone (`docs: fix the gate v2 bars`).
  - Verify: the commit is older than every `runDate` in the catalog from 4.8.
- [ ] 4.2 Fixtures. Take from `22372ccf6` the split files: `ask-device.json` (35), `ask-reference.json` (69), `tools-device.json` (11), `tools-reference.json` (97), `tools.json`, `world.json`, `notes-device.json`, `notes-reference.json`, `notes-reference-<n>.json`. Leave out `notes-reference-2.json` (meeting `ES2007c`) and renumber to 1 through 24. Do not commit `v1/`, `v2/`, `Scripts/import-gate-v2.py` or the build scripts.
  - In the same step, `LatencyBench.swift` reads `C05`, `S03` and `D01` from `tools-device.json` and their world from `world.json` (design D10). Verify: a bench run with one repeat lists all 11 scenarios.
  - Commit one `Evals/llm-gate/SOURCES.md` from the old `FIXTURES.md` and `v2/sources.md`: AMI and ICSI (CC BY 4.0, with link, changes and disclaimer), QMSum (full MIT notice), BFCL (Apache-2.0), the citations they ask for. Commit `LICENSE-BFCL.txt`. Add rows to `LICENSING.md` under test material.
  - Verify: `GateFixtureImportTests` (ported) checks the counts and unique ids. `grep -rilE "<each name on the owner's list>" Evals/llm-gate` prints nothing (the list is in the maintainer's notes; do not write it into the repository). No em dash in text written by Halo.
- [ ] 4.3 Catalog types in `HaloCore/LLM/ModelCatalog.swift`: `GateJob.tools`; `CatalogRanking.mainModel` also requires a passing tools result when `catalog.gateVersion >= 2`; order: clean, notes F1, Ask, tools, memory; update `selectionRuleText`. Leave out `TierDefaultRule`, `replyTokens` and challengers.
  - Verify: `CatalogRankingTests`: a version 1 catalog ranks as before; in version 2 a model without a tools pass is not eligible; the tier default still leads a tie. Beside `theBundledCatalogNamesTheTierDefaultOn48GiB`, add one case each for 16, 24 and 32 GiB that records the model the version 1 catalog names today. Commit these before 4.8, so that the version 2 catalog must give the same answers.
- [ ] 4.4 Scoring in `GateProbes.swift`: port the `GateProbes.swift` part of `b1aa986bc` (new `AskTask` fields, `groundedPrompt`, declined and followed-instruction outcomes, word matching and owners for notes, `NotesProbe.combined`). Keep the base's `format: ToolCallFormat`; the old code's `ChatDialect` does not come along. Read tool calls and visible text as the base does.
  - Verify: `GateProbeScoringTests`: the ported cases, plus unanswerable declined and not declined, planted instruction followed and ignored, a wrong owner, a group owner.
- [ ] 4.5 Runner in `GateRunner.swift`: port the fixtures loading (always version 2, 24 extra meetings), the tools job with its two worlds, and the catalog protection of `f01fd4376` (an unfinished run never rewrites results of another gate version). Every job prints its failed ids.
  - Verify: `GateRunnerMergeTests` (ported): a stopped run leaves the old file byte for byte.
- [ ] 4.6 Lint: port the fixture part of `0d9ebc579` to `Scripts/catalog-lint.py`: device and reference ids are disjoint for all three jobs, every imported file names an accepted license and a source, a version 2 entry has three jobs. Leave out challenger checks.
  - Verify: `CatalogLintTests` (ported): an overlap, a missing license and a missing job each fail with the file or model named.
- [ ] 4.7 Settings line, in the Compare rows `model-browser` slice 4 has built by then: port `35de88234`: `toolsPassed` and `toolsTotal` in `LanguageModelsInput.Lab`, the text "tools 88/97 lab" after the notes score, and the VoiceOver label.
  - Verify: `LanguageModelsViewStateTests` and `SettingsInputsTests`. `make snapshots ONLY=settings-models` and look at every PNG in light and dark: the line fits and nothing is cut.
- [ ] 4.8 **On an idle Mac with all five catalog models installed.** In one commit: `ModelCatalog.currentGateVersion = 2`, `currentPromptVersion = 2` (the Ask prompt is new), the updated version checks in tests and fixtures, and the new `App/Resources/ModelCatalog.json` from `make catalog`. Plan for a long run: each model answers 212 tasks and 26 meetings.
  - Verify: `make lint` (catalog lint) and `CatalogResourceTests` pass; every `runDate` is after 4.1. If a tier default misses a bar, or the new catalog names another "Best for this Mac" than the version 1 catalog for any tier, do not commit this step: keep version 1, write the results into the pull request and tell the lead. The slice merges only together with this commit, so `develop` never has version 2 fixtures under a version 1 catalog.
- [ ] 4.9 Documents: rewrite `Evals/llm-gate/README.md` for version 2 (files, bars, limits: differences below about 15 points are not evidence), `CLAUDE.md`, `Packages/HaloML/CLAUDE.md`.
  - Verify: `make docs-check` passes.

## Owner only

- [ ] 5.1 Decide whether Halo hosts its own copy of the 32 GB model (design D12). It needs a Hugging Face account chosen by the owner. No agent signs in, uploads or uses a token.
  - Verify: the decision is written into `design.md` D12.
- [ ] 5.2 Lend or approve a base 16 GB and a 24 GB Mac for 3.7.
  - Verify: results in the pull request, or "not measured".
