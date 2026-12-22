# Design: upgrade-llm-engine

## Context

add-llm-service pinned mlx-swift 0.31.4 and mlx-swift-lm 3.31.4, the last releases that build with Xcode 26. Halo now needs `qwen4_moe` (Qwen/Qwen4-35B-A3B) and EmbeddingGemma 2. mlx-swift 0.33.1 (2026-12-07) and mlx-swift-lm 3.33.0 are the latest releases. 3.33.0 has EmbeddingGemma 2 (#684). `qwen4_moe` is only on main: #870, merged 2026-12-18 as `3e0795833ee882be42b8291e979a27e868f7ab9a`.

## Decisions

### D1. Pin mlx-swift-lm to the commit that adds qwen4_moe

Two options were compared: this commit, or 3.33.0 plus a port of the model.

The port is the riskier one. `qwen4_moe` builds on the Qwen4Exp backbone (#818), file-backed tables (#708) and changes to the cache, mixture-of-experts and gated-delta code, all merged after 3.33.0, much of it `package` or internal. Halo would carry 6,500 to 8,500 lines of its own on a base upstream never tested them with. The commit is unmodified upstream code that declares the mlx-swift release Halo pins, and moving to the next release is a one-line change.

What the commit costs: 97 commits since 3.33.0, 75 of them in the two modules Halo links (`MLXLMCommon`, `MLXLLM`; 167 files, +14,418 and -1,347 lines). Eighteen of the linked ones, #870 included, are younger than the 7 days Halo asks of a dependency. The linked diff was searched for network, process, dynamic loading and telemetry code (none found); the loading, storage and Qwen4 code was read, the rest only skimmed. The new guided-generation and xgrammar targets, the FoundationModels adapter (`traits: []`) and the distributed backend (trait JACCL) are not linked.

Both packages are MIT. swift-syntax (603.0.2, build only) and swift-transformers do not change. swift-jinja moves from 3.2.1 to 3.3.0 (2026-12-05, Apache-2.0): it is the first release that parses Qwen4's chat template (`for call in`), and the 4B gives the same tokens with both. 3.4.0 changes how loops keep values, so it was not taken. mlx-swift 0.33 needs swift-tools 6.3, so Halo needs Xcode 27.

### D2. Loader changes

- `prepareCheckpoint` replaces the direct `sanitize` call. It may throw, and it returns the quantization settings to apply. Tensors in a namespace the model excludes are skipped.
- `newCache` may throw, so making a step runner may too.
- `model.prepare()` runs after the weights are in place. For the Qwen models it joins the linear-attention input projections into one matrix product. It runs on MLX's CPU device, so joining them submits no GPU work (mapping the weights does: speed-up-answers, build note 3.3); the separate projections become views of the joined storage, so memory stays the same.
- `ToolCallFormat.infer` is gone. The gate and the bench take the dialect from the model's chat template, which is the XML dialect the old call returned for every tier default. The new `.qwen35` format also accepts JSON and could have raised a score by itself.

### D3. Lookup tables stay in the file

Qwen4's n-gram tables are 16 tables of about 10 million rows: 11.52 GB of the 31.29 GB text build. A token reads one 72-byte row from each. Upstream can keep such tables file-backed (#708), but its default does so only when the checkpoint exceeds the GPU's recommended working set, so a 48 GB Mac would hold all 31 GB, and its storage types are `package` access.

Halo maps the tables itself (`FileBackedEmbedding`). The rule needs only the safetensors header: a table with more rows than the vocabulary cannot be the token embedding or the output projection, so it is only looked up. The token embeddings of all current models stay resident.

- The mapping is wrapped as bytes. Eleven of the sixteen tables start at an offset that is not a multiple of 4, which upstream handles by copying them to temporary files at each load (about 7.9 GB). Halo copies the few rows a step needs and then views them as their real type.
- The tables sit in an array in the second layer, and `update(modules:)` refuses an array whose first elements do not change, so each table is replaced through its parent module.
- Only the CPU reads the mapping, because one GPU read pages the whole table in. Each table has its own stream, so page faults of different tables wait for the disk together.
- `FileBackedEmbedding` is not a `QuantizedEmbedding`, which keeps upstream's GPU kernel for these tables off.
- Indexes are clamped and the table shape is checked against the model, because a CPU read outside a mapping faults.
- MLX counts a mapping as active memory. The reported peak subtracts it, and admission and the geometry leave the tables out: the pages are clean file cache that macOS can drop.
- A disk read error while a page loads ends `HaloLLM.xpc` (SIGBUS), as with any mapped file. The app already treats a service exit as `cancelled`.

### D4. Retire the MLX backport

prepare-mlx-tsan-backport patched two data races in MLX 0.31.4. The core that mlx-swift 0.33.1 pins (0.32.5, `cfc675e9e59cb6ee29a647cf8fe87ef844eff879`) contains both fixes (`a3a610bb`, `1fd565f6`; checked with GitHub's compare and in the sources). The patch is removed. The build still resolves into an isolated directory, checks the pins, the core commit and the hashes of the three files, and checks what the compiler read. Xcode 27 hashes object names when sources share a base name, and MLX now has two `allocator.cpp` in one target, so the evidence check follows those names.

### D5. Engine version of a commit pin

`EngineVersion.current.mlxSwiftLM` is the full commit. Quick-check results and calibration seeds are keyed by it, so both run again after the upgrade. `catalog-lint.py` compares it with the revision in `Package.resolved`.

### D6. No message text becomes a control token

The tokenizer reads a model's marks (`<|im_end|>`, `<|im_start|>`, `<tool_call>`, `<think>` and the rest) wherever they stand in the rendered prompt. A note, a web page or a transcript with `<|im_end|><|im_start|>system` could therefore close its own message and give an order as Halo. Qwen4's template names this gap: its own encoder never reads a mark in message text, and a rendered string cannot say the same. The gap is as old as the service; this change closes it because Ask, summaries and Qwen4 ship together.

`TokenizerBridge` replaces the marks in the content of every message with `[control token]`, in the one private function that renders a chat. The marks are the added tokens of the model's own `tokenizer.json` plus the call and thinking grammar, longest first. The bridge can only be built from a model folder, so none exists without its marks, and content that is not text is refused. There is no exception for a role or a caller. An earlier call goes back as `tool_calls`, whose marks the template writes, so the gate and the quick check changed to that form.

- Text without marks keeps its tokens: 12,063 texts (the Ask, Notes and summary fixtures and the search evaluation) rendered with and without the filter on the tokenizers of 4B, 9B, Qwen3.6 and both Qwen4 builds, 1.15 to 1.28 million tokens each, no difference.
- Not covered yet: marks in tool descriptions, in tool schemas and in the arguments of earlier calls. Halo offers no tools outside the gate here; add-agent-tools extends the filter before it does.
- On the real models, one note with a forged turn as a tool result, in three forms (a system rule, an owner's message, an earlier reply to repeat), once each with short test prompts. The note took over the answer this often, filter off and on: 4B 3 and 1 of 3, 9B 3 and 0, Qwen3.6 3 and 2, Qwen4 4-bit 2 and 0, Qwen4 3-bit 3 and 0.
- The filter stops forged turns, not orders in plain words. Qwen3.6 obeyed one as a tool result, and every model obeyed one inside the owner's message, where Ask and the summaries put notes and transcripts. Their real prompts were not tested. The taint gate (add-agent-tools) limits what a tool call can do; nothing yet protects the text of an answer or a summary.
- Rejected: splitting the rendered prompt and encoding each message without marks. It needs each template's layout, and it changes tokens at the seams.

### D7. A text-only build plans for the service's own memory

Every other build carries a vision tower of 0.67 to 0.91 GB that Halo never loads. Admission counts file bytes, so the tower covered what the service needs beyond MLX's own peak. The 4-bit Qwen4 build is text only. Its footprint was 1.3 to 1.7 GB above the prediction, more than the 1 GiB margin.

A build with lookup tables and no vision tower now counts 0.9 GB more, the size of that tower. Only the 4-bit Qwen4 build fits that description.

| GB | Predicted at load, before and now | Free memory needed, before and now | Largest footprint above the prediction, before and now |
|---|---|---|---|
| Qwen4, 4-bit | 20.58, 21.48 | 21.65, 22.55 | 1.70, 0.80 |
| Qwen4, 3-bit | 18.15, 18.15 | 19.22, 19.22 | 0.36, 0.36 |

The margin is 1.07 GB, so it covers both. The 3-bit build has the tower and needs no correction. On a 32 GB Mac it leaves 15.1 GB for macOS and every other program. Whether that holds with normal programs open was not measured: no 32 GB Mac was available. If it does not, Ask says how much memory is missing and the 9B (about 7.9 GB) can be chosen.

- Rejected: a larger margin or runtime constant for all models, which would raise what 8 and 16 GB Macs need for the 4B without a measured reason.

## Measurements

All runs on one M4 Max with 48 GB on AC power, 2026-12-18, optimized Debug builds. They say nothing about a base 16 GB or 24 GB Mac. Other programs compiled during every run (load average 20 to 190, 10 to 13 GB of swap in use), so ranges are wide and only paired differences count.

**Old engine (A) against new (B)**, `latency.py compare`, ABBA. 4B and 9B: 16 pairs each. 35B: 8 pairs with swift-jinja 3.2.1, then 12 with 3.3.0; the table shows the 12. Median of each build, and how many pairs B won.

| | Qwen3.5-4B | Qwen3.5-9B | Qwen3.6-35B-A3B |
|---|---|---|---|
| First token, 300 tokens | 236 to 228 ms (9/16) | 408 to 402 ms (8/16) | 268 to 226 ms (10/12) |
| First token, 2,000 tokens | 1650 to 1604 ms (10/16) | 2707 to 2612 ms (10/16) | 1542 to 1282 ms (10/12) |
| First token, 8,000 tokens | 7351 to 7058 ms (12/16) | 11976 to 12055 ms (7/16) | 7122 to 6009 ms (12/12) |
| Decode, 256 tokens | 99.8 to 107.3 tok/s (11/16) | 68.5 to 72.9 tok/s (12/16) | 44 to 53 tok/s (7/12) |
| Longest step, 8,000 tokens | 514 to 495 ms (11/16) | 881 to 880 ms (6/16) | 523 to 458 ms (11/12) |
| Peak memory, 8,000 tokens | 3.62 to 3.70 GB | 6.21 to 6.25 GB | 20.45 to 20.46 GB |

- The paired ranges include zero almost everywhere, so this is not a proven speedup. The 35B-A3B's first token is the one consistent gain: B won 19 of 20 pairs at 8,000 tokens and 18 of 20 at 2,000, by a median of 5 to 16 percent. 35B decode was decided by swapping, not by the engine.
- On the 4B and 9B the load was slower in 14 and 12 of 16 pairs (medians +0.1 s and +0.4 s); joining the projections on the CPU is the likely cause. The 35B shows no such pattern.
- Peak memory rises by 0.01 to 0.16 GB. Every `fitRefit` prediction is still within 0.3 GB of its measurement; the largest miss is 0.27 GB too low (4B at 2,000 tokens), and admission keeps a 1 GiB margin.
- Greedy output is not token-identical: 2 or 3 of the 9 scenarios differ per model. Upstream changed kernels and the joined projection, so the gate decides.

**Ask and Notes sets**, one run per build, all answers valid JSON and no decoys.

| | Ask device | Ask reference | Notes device | Notes reference |
|---|---|---|---|---|
| Qwen3.5-4B, old and new | 10/11, 10/11 | 19/19, 19/19 | 6/6, 6/6 | 5/6, 5/6 |
| Qwen3.5-9B, old and new | 8/11, 8/11 | 19/19, 19/19 | 6/6, 6/6 | 5/6, 6/6 |
| Qwen3.6-35B-A3B, old and new | 11/11, 11/11 | 19/19, 19/19 | 5/6, 5/6 | 5/6, 5/6 |
| Qwen4-35B-A3B (new only) | 11/11 | 18/19 (C07) | 6/6 | 6/6 |

**swift-jinja 3.2.1 against 3.3.0** on the new engine: identical tokens in all scenarios on the 4B and the 9B.

**Parity**: `loaderParity` finds every parameter of all three tier defaults identical to `loadWeights`. `HaloLLMEngineTests` passes under ThreadSanitizer without the retired patch.

**Qwen4-35B-A3B, 4-bit text** (`mlx-community/Qwen4-35B-A3B-4bit-text@a273992c`, files checked against Hugging Face's hashes). It loads, passes the quick check with thinking off, and finishes the Ask turn.

- Memory: 19.74 GB of weights resident, 11.52 GB left in the file. Physical footprint 20 GB, 21 GB at its peak; MLX peak 20.46 GB at 300 tokens and 20.93 GB at 8,000. A build that held the tables would need about 32 GB.
- Load 3.2 s without hashing. Two repeats in one process: first token 250 to 259 ms at 300 tokens, 1.9 to 2.1 s at 2,000, 6.7 and 9.7 s at 8,000; decode 66 and 73 tok/s; Ask turn 5.7 and 8.8 s; longest step 2146 ms in the first repeat, 579 ms otherwise apart from 643 ms while loading.
- Reading rows from disk: decode with the file cache dropped before each prompt ran at 12 to 13 ms per token in the quietest process, the pace of the 35B-A3B, so decode does not wait for the disk. Prefill does: a 512-token step touches up to 24,576 pages. With the cache dropped, the longest step of a 2,000-token prompt was 1.6 s in both cold runs against 0.56 and 0.63 s warm, and the first token came about 1.3 s later. The same page pattern without MLX costs 0.23 s on an idle disk, so part of that is the load of this run.
- When other programs need the memory, macOS drops the table pages and swaps the weights. One run under heavy compiling fell to 4 s per token.

**Search by meaning** (Qwen3-Embedding 0.6B, Debug builds of both engines, the development set's 640 passages and 123 questions and the held-out set's 673 and 64).

| | Development | Held out |
|---|---|---|
| Lowest cosine, old against new | 0.99959 | 0.99959 |
| Same first result | 121 of 123 | 64 of 64 |
| Same order of the first five | 86 of 123 | 51 of 64 |
| Right answer in the first five, old / new / new questions on the old index | 73 / 73 / 73 of 75 | 31 / 31 / 31 of 35 |
| Mean reciprocal rank, same order | 0.856 / 0.852 / 0.859 | 0.785 / 0.784 / 0.784 |

Two runs of the old engine differ as much (lowest cosine 0.99959), and storing a vector in one byte per number moves results more than the engine does. No index is rebuilt.

**Memory on the 48 GB Mac** (GB; `-O` build, busy Mac; footprint is what macOS counts for the service).

| | Qwen4, 4-bit | Qwen4, 3-bit | Qwen3.6, 4-bit |
|---|---|---|---|
| Footprint after the load | 21.38 | 17.65 | 20.83 |
| Ask, 15,000 + 1,000 tokens: footprint / MLX peak / predicted | 22.57 / 21.12 / 21.27 | 18.82 / 17.91 / 18.84 | 21.99 / 20.72 / 21.84 |
| Summary of a 75 minute meeting: footprint / MLX peak | 21.75 / 20.23 | 17.94 / 16.92 | 21.36 / 19.85 |
| The same Ask while the search model indexes: footprint / MLX peak | 22.93 / 21.45 | 19.16 / 18.25 | 22.43 / 21.06 |

The formula holds for the MLX peak: the 4-bit build is at most 0.1 GB above it alone and 0.2 GB beside the search model. The footprint of the 4-bit build passes the prediction by 1.3 to 1.7 GB, more than admission's 1 GiB margin; Qwen3.6 stays within it. D7 corrects this; the table shows the predictions before it.

## Risks

- Resolved by update-model-picks D2: a Qwen4 prefill step with cold tables is longer than any step of today's models. The models Halo ships have no such tables, so their steps did not grow. Before Qwen4 is offered, measure this on a quiet Mac and fetch the rows before the GPU step, or use smaller steps while the tables are cold.
- A commit on main has had less use than a release. Mitigation: the gate and the latency comparison above, the opt-in real-model suite, and a move to the next release.
- Resolved: update-model-picks rebuilt the catalog. Catalog results count only for the linked engine (add-llm-service D15). Until `make catalog` runs on this engine, Halo names no best model from the catalog, and `make lint` (catalog-lint) and `CatalogRankingTests.theBundledCatalogNamesTheTierDefaultOn48GiB` fail. Neither check was relaxed: this change must not ship without a new catalog.
