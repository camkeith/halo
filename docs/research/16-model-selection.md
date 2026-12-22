# 16. Choosing and testing local models

**Research proposal, December 2026.** The existing model store downloads and verifies pinned artifacts. The proposed picker answers a further question before someone switches models. Can this installed revision perform this job on this Mac?

## Settings and Ask

Settings › Models would show installed revisions, the jobs they serve and alternatives the Mac can run. Show the most limiting fact on each row. Details distinguish engine support, memory fit at the requested context, and qualification for the selected job. A model may load successfully and still fail to call a tool correctly.

Get Models would open a sheet with qualified local recommendations, explicit Hugging Face search and import from a repository identifier or folder. Opening Settings requires no network. Search and Show Popular contact Hugging Face on request. Offline mode blocks those requests. Test inputs are bundled examples, and device details, user transcripts and results stay on the Mac.

Settings chooses the main model and the starting model for new Ask conversations. The composer chip changes the current conversation. Check admission before changing the live selection, preserve the prior selection if loading fails and restore the main model after a borrowed slot is released. A meeting or dictation must retain its priority.

## Qualification and discovery

| Stage | Question |
|---|---|
| A, metadata | Does the pinned revision describe a supported architecture and artifact format? |
| B, static checks | Do configuration, tokenizer and file layout pass the engine and resource checks before a large download? |
| B0, local load | Can the shipping engine actually load the verified revision within the available budget? |
| C, protocol | Does it follow the required prompt or tool protocol? |
| D, role probes | Does it pass built-in examples for each requested role? |

Store the model revision, engine and test version with each result. An engine change can invalidate an earlier pass. An observed local failure takes precedence over a catalog result. Use comparable, role-specific lab results for recommendations. Small local probes establish eligibility and leave ties unresolved. Download popularity is useful for discovery and provides no evidence of task quality.

## Picks of 2026-12-18

The owner asked for the best model each Mac can hold, by Artificial Analysis. A pick has to fit the memory budget of the smallest Mac in its tier at the 40,000-token notes context, carry a permissive license, run on Halo's engine, score no worse than the earlier pick on Halo's Ask and Notes sets with thinking off, and be quick enough.

| Mac | Pick | Earlier pick |
|---|---|---|
| 8 GB and 16 GB | Qwen3.5-4B, 4-bit | the same |
| 24 GB and 32 GB | Qwen3.5-9B, 4-bit | the same |
| 48 GB and up | Qwen4-35B-A3B, 4-bit (`mlx-community/Qwen4-35B-A3B-4bit-text`) | Qwen3.6-35B-A3B, 4-bit |

**32 GB, revised on 2026-12-19.** The first pick here was the 3-bit build (`Thuul/Qwen4-35B-A3B-mlx-3bit-dwq`). It fits the budget and passes more Ask tasks than the 9B. But it needs about 19.2 GB of free memory to load, against 7.9 GB for the 9B, and nobody has run it on a 32 GB Mac. So the 9B stays the pick, and the 3-bit build can be installed by hand. A run on a 32 GB Mac can change this.

**Where the 48 GB pick is weaker.** Qwen4 4-bit passes 29 of 30 Ask tasks; Qwen3.6 passes 30. The missed task (C07) failed in all five runs. On Notes it found 12 of 12 action items in all five runs, where Qwen3.6 found 10 or 11, and 5 in one run whose reference answer was not valid JSON. Over both sets Qwen4 is no worse. On Ask alone it is one task worse, so a strict set-by-set reading of the rule would keep Qwen3.6. The 3-bit build also passes 29 of 30 (it misses C04), against 27 for Qwen3.5-9B. The gate records which task failed, not why.

### Scores

Artificial Analysis Progress Index v1, read on 2026-12-18 from its [index page](https://artificialanalysis.ai/evaluations/artificial-analysis-progress-index) and model pages (for example [Qwen4-35B-A3B](https://artificialanalysis.ai/models/qwen4-35b-a3b)). Halo keeps thinking off, so only the "off" column describes Halo. The index tests full-precision models, not the quantized builds Halo runs.

| Model | Thinking off | Thinking on |
|---|---|---|
| Qwen4-35B-A3B | 267.5 | 301.4 low, 300.7 high, 305.0 xhigh |
| Qwen3.8-27B | 256.1 | 280.0 low, 286.4 medium, 298.4 xhigh |
| Qwen3.6-35B-A3B | 245.8 | 260.2 |
| Qwen3.5-9B | 225.0 | 239.5 |
| Qwen3.5-4B | 212.6 | 231.1 |
| Solar Mini 4.5 | not listed | 305.4 |
| Inkling 2 Mini | not listed | 299.8 |
| Nanbeige4.3-33B | not listed | 299.2 |
| Nanbeige4.3-3B | not listed | 281.1 |
| MiniCPM5-15B-A2.5B | not listed | 264.4 |
| K2 Horizon 7B | not listed | 255.9 |
| K2 Horizon 3.7B | not listed | 238.9 |
| Ling 3.0 Tiny | not listed | 236.1 |
| MiniCPM5-2B | not listed | 221.6 |

### Halo's gate

`Evals/llm-gate`, thinking off, M4 Max, 2026-12-18. Device and reference sets are added together. Ask gave the same result in every run of a model. Notes varied, so it is a range.

| Model | Runs | Ask, of 30 | Notes items found, of 12 | Result |
|---|---|---|---|---|
| Qwen4-35B-A3B 4-bit | 5 | 29 | 12 | 48 GB pick |
| Qwen4-35B-A3B 3-bit DWQ | 4 | 29 | 12 | stays installable; first pick for 32 GB |
| Qwen3.6-35B-A3B 4-bit | 5 | 30 | 10 to 11, and 5 once (invalid JSON) | stays installable |
| Qwen3.5-9B 4-bit | 4 | 27 | 11 to 12 | 24 and 32 GB pick |
| Qwen3.5-4B 4-bit | 3 | 29 | 11 to 12 | 16 GB pick |
| Qwen3.8-27B 4-bit | 1 | 28 | 11 | rejected |
| Qwen4-35B-A3B plain 3-bit | 1 | 19 | 8 | rejected |
| MiniCPM5-15B-A2.5B 4-bit | 3 | 29 | 12, and 6 once (invalid JSON), with 19 and 26 listed in the other two | rejected |
| MiniCPM5-15B-A2.5B dynamic 4-bit | 3 | 29 | 6 (the reference answer was never valid JSON), with 11 to 20 listed | rejected |
| Nanbeige4.3-3B 4-bit | 1 | 23 | 11 | rejected |

The run counts include one run per Qwen3.5, Qwen3.6 and Qwen4 4-bit model from `upgrade-llm-engine`. With 42 checks in all, a difference of one or two is inside the noise.

### Speed and memory

M4 Max with other programs running. Medians of three runs, range in brackets. These numbers do not describe a base 16, 24 or 32 GB Mac.

| Model | First token, 2,000 tokens | First token, 8,000 tokens | Decode, tok/s | Ask turn | Longest step, 8,000 tokens | Peak at 40,000 tokens (one run) |
|---|---|---|---|---|---|---|
| Qwen3.5-9B | 2.4 s (2.3 to 3.6) | 10.6 s (10.2 to 12.3) | 73 (66 to 77) | 8.3 s (8.2 to 9.0) | 772 ms (681 to 931) | 8.5 GB |
| Qwen4 3-bit DWQ | 2.0 s (1.9 to 2.2) | 6.8 s (6.8 to 7.9) | 57 (21 to 58) | 8.2 s (6.5 to 11.5) | 385 ms (367 to 446) | 18.6 GB |
| Qwen3.6-35B-A3B | 1.2 s (1.2 to 1.2) | 5.1 s (5.1 to 5.8) | 83 (63 to 95) | 5.5 s (5.0 to 5.7) | 360 ms (348 to 387) | not run |
| Qwen4 4-bit | 1.9 s (1.9 to 2.1) | 6.7 s (6.6 to 7.5) | 78 (66 to 84) | 5.4 s (5.3 to 6.6) | 359 ms (358 to 456) | 21.8 GB |
| Qwen3.8-27B (one run) | not run | not run | 21 (gate) | not run | 5,022 ms at 40,000 tokens | 20.1 GB |

Budgets are 6.4 GB on a 16 GB Mac, 15.0 on 24, 20.8 on 32 and about 38 on 48. They already leave room for macOS, the apps and the dictation models; the language model was not measured on a Mac of those sizes.

Estimated time for an Ask step of 2,000 prompt and 100 answer tokens, from the lab speeds above, bytes read per token and each chip's memory bandwidth (`SpeedEstimator`):

| Model | M1 | M2 | M3 | M4 | M5 |
|---|---|---|---|---|---|
| Qwen3.5-4B | 15 s | 11 s | 9 s | 8 s | 4 s |
| Qwen3.5-9B | 34 s | 24 s | 20 s | 17 s | 7 s |
| Qwen4 3-bit DWQ | 22 s | 16 s | 14 s | 12 s | 7 s |
| Qwen4 4-bit | 19 s | 13 s | 12 s | 10 s | 5 s |

Halo's target is 6 s. On base M1 to M4 chips no model meets it, so the ranking in Settings names Qwen3.5-4B as Best there at every memory size, and the tier's model as the alternative. That was already so. On a base M5 below 48 GB it is Qwen3.5-4B as well: it meets the target and the 9B does not. The 3-bit Qwen4 build is estimated to be faster than the 9B on M1 to M4.

### Rejected

- **Qwen3.8-27B**: lower score with thinking off than Qwen4, about 5 tok/s estimated on a base M4, 256 s to the first token of a 40,000-token prompt here, and single steps of 4 to 5 s that a key press would wait for.
- **MiniCPM5-15B-A2.5B** (24 GB): a working port was written and dropped. On Notes it finds the action items but adds others: the official build's precision on the device meeting was 0.43, 0.67 and 0.75 (the bar is 0.75; Qwen3.5-9B scores 1.0), and one of its three reference answers was not valid JSON. The dynamic build never gave a valid reference answer.
- **Qwen4-35B-A3B plain 3-bit**: 19 of 30 Ask tasks, with invalid tool calls.
- **Nanbeige4.3-3B** (16 GB): fails the quick check (its turn end does not stop generation), and its two passes over the layers double the cache, to about 17 GB at 40,000 tokens.
- **Qwen3.5-9B on 16 GB**: 6.9 GB at the 16,000-token Ask context, over the 6.4 GB budget.
- **Not tested**: Solar Mini 4.5 (no Hugging Face build found), Inkling 2 Mini, K2 Horizon 7B and 3.7B, and Ling 3.0 Tiny (the engine lacks their architectures), Nanbeige4.3-33B (a dense 33B model, slower than the rejected 27B), MiniCPM5-2B (below Qwen3.5-4B even with thinking on).

## Delivery and verification

Build the Settings pane first, then implement admission, switching and rollback in the LLM service. Add the browser, qualification and explicit discovery actions next. Connect the conversation chip when Ask exists. Exercise offline browsing, failing imports, memory pressure during a switch, priority preemption, restoring a borrowed slot, and a model that loads but fails tool use. Validate on the shipping Swift runtime and supported memory tiers before publishing rankings. The synthesis defaults (executive point 5, D10 and section 2.5) follow the [picks of 2026-12-18](#picks-of-2026-12-18), pending measurements on those tiers. Broad external rankings, automatic catalog refresh and custom-model policy on the smallest Macs remain open.

## Delivery: add-llm-service

The first change on this proposal (synthesis section 10, row 13; `openspec/changes/add-llm-service`) ships these parts:

- The Language models rows in Settings › Models, with the speech rows' anatomy. This build shows the budget line and the rows of installed language models. The Download row, the Best for this Mac block and Use as Main Model... are built and reviewed but stay gated off until the first feature that sends text to a model turns the offer on.
- The switch transaction in `HaloLLM.xpc`: admission against free memory, the previous selection kept and reloaded when a switch fails, and beside or borrow for a second model with the main model restored after a borrow.
- Halo's own loader: safetensors headers parsed in Swift, tensors read in bounded chunks that pause while you dictate, and no vision tensors read for the text path.
- The headless Swift gate runner inside the Debug `HaloLLM` service and the maintainer target `make catalog`, which builds with `-O` and runs stages B, B0, C and D (Ask and notes probes from `Evals/llm-gate/`, `gateVersion` 1) on the installed tier defaults.
- The bundled catalog (`App/Resources/ModelCatalog.json`) with the three tier defaults and their lab results, the ranking that names the best main model for this Mac (ties within overlapping 90% Wilson intervals keep the tier default), and the Best block that shows it.
- Catalog downloads through the existing store: one at a time, queued, paused and resumed, with a disk check first.
- The quick check (stages B, B0 and C) and the speed check after each download, kept per model, revision and engine on this Mac with no text.
- Verified stamps, so a launch or a load checks a model's files by size, inode and modification time and hashes again only on a mismatch.

The gate: the three tier defaults (Qwen3.5-4B, Qwen3.5-9B, Qwen3.6-35B-A3B) passed stages B, B0 and C on an M4 Max, and the committed lab run passed stage D for the 9B and the 35B-A3B. The 4B missed the notes precision bar on its device meeting by one extra item and stays the 16 GB main model by the synthesis tiers. The ranking names the D10 default on 32, 48 and 64 GB. Row 14 (`add-model-browser`) then built adding a model by its name and searching Hugging Face, with a review before the download, on 2026-12-21. It stays hidden until something in Halo can use an added model: using one in Ask and as the main model, the test on this Mac and the comparison are still open there.

The design builds on the [model qualification research](gap-hf-model-swap-qualification.md) and [whole-stack resource budgets](gap-whole-stack-budget-min-hardware.md).
