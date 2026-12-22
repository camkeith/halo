# Design: test-muse-glimmer

Evidence and links are in [report 18](../../../docs/research/18-frontier-options.md#1-muse-glimmer-15). This file holds the decisions.

## Decisions

### D1. Test in Python first

mlx-lm 0.32.2 has a text-only `muse_glimmer` model that skips the vision weights. Halo's engine has none. A screen in Python costs one script and a few hours of an idle Mac (D6). A port costs a text model, a new reply reader and changes in about a dozen files.

The screen is written for any model mlx-lm can load, because the next new architecture raises the same question. It has no plug-ins and no settings beyond what this run needs.

Its results are a proxy. The engine, the sampling and the reply reader differ from Halo's, so `Scripts/catalog-lint.py` already refuses such results in the catalog (`pythonProxy`). The screen writes no catalog entry at all.

### D2. The same tasks and rules as the gate

- It reads `Evals/llm-gate` as it is: 11 device and 19 reference tasks, 2 meetings.
- It uses the two system prompts of `GateProbes.swift`. They are copied into the script, and `screen.py selftest` fails when a copy differs from the Swift source.
- Scoring follows `AskProbe` and `NotesProbe`: at most 4 steps per task, calls checked against the tool's schema, the mock world's answers, the expected calls in order, no repeated side effect, and the required facts in the answer. For notes: one valid JSON object, items found, precision, decoys.
- `selftest` repeats the cases of `GateProbeScoringTests`, so both scorers agree on the same scripted replies.

**The control.** Qwen3.6-35B-A3B 4-bit is installed in Halo's store, and mlx-lm loads it. With thinking off and greedy decoding, Halo's gate gave it 30 of 30 Ask tasks in five runs, and 10 or 11 of 12 notes items in four of them. The screen must reach at least 29 and at least 10. If it does not, the script is wrong, and Glimmer's numbers are not used until it is fixed. Qwen4 cannot be the control: mlx-lm 0.32.2 has no such model.

### D3. Which files

`seudonym/Muse-Glimmer-1.5-30B-QAD-INT4-MLX-4bit` at `c41827b01d20e685bc6e6d5a6723fca846341d08`.

- It keeps the 4-bit values that Meta trained. Rounding them again would cost 3.1 to 3.7% perplexity by Meta's own figure.
- LM Studio's build keeps the same values: 64 random rows from 16 tensors, 207,872 bytes, are identical in both. But it stores its scales as float16 beside bfloat16 norms. By MLX's type rules, mlx-lm would then compute in 32 bits, which slows it down and doubles the cache.
- The publisher is an individual. Every file is checked by size and SHA-256 before it is loaded. The repository also holds a Python script, which is not downloaded. mlx-lm runs code from a model folder only with `trust_remote_code`, and the screen never sets it.

Halo uses a commit once it is 7 days old. This one is from 2026-12-18 23:56:41 UTC, so the run can start on **2026-12-25 at 23:56:41 UTC**.

| File | Bytes | SHA-256 |
|---|---|---|
| `model-00001-of-00004.safetensors` | 5,852,812,245 | `5e8aa1a344f284c0c539ec71ad5d27e456029b896cff24ab6a24ea6cc1f737ce` |
| `model-00002-of-00004.safetensors` | 5,808,543,136 | `07b571e4883151995b76c57929ae8577795226a4bb7ab6df8f422c10a2d3c1ec` |
| `model-00003-of-00004.safetensors` | 4,009,149,577 | `5d6beb52423a8a512202c65492565fdf02e3f4c91cbf18f8d106ac774cbc88b1` |
| `model-00004-of-00004.safetensors` | 1,705,738,290 | `b960ec03045f79829ccf1f2c0cd57a66399a36a96ccad94033629c16b9521ee2` |
| `model.safetensors.index.json` | 258,490 | `0c4c665cf9156358d903ca52510e10d22fc40e6954686850e95aa36e627d9885` |
| `config.json` | 73,231 | `fa121cf88fe889b8dc44084063ba0437f71f6489fbd606b0113c002e691b28ec` |
| `chat_template.jinja` | 17,034 | `ea996e9c9830d740c1527fbd51a3dd88ef2633bbfce9a6e969b2d617af5f5be3` |
| `generation_config.json` | 178 | `2d4f50d0d337945659503d0f6398e624cb38b7d43f9efb61272dac9851c6cff9` |
| `tokenizer.json` | 28,129,897 | `c9dbee66967b58f31a7c27f723c3760da3526ccd0427578e8905b0abb0031c4d` |
| `tokenizer_config.json` | 79,967 | `69a5398d64dd4b539c8dda2cd66a36397950241d6846acd3e24c75ef3586137f` |

The five largest hashes come from Hugging Face's file list. The other five were computed from the files on 2026-12-21.

The files go into a folder named on the command line, never into Halo's model store, and are deleted after the run. An external APFS volume works. The Mac's own volume stays above 30 GB free.

### D4. Four arms

| Arm | Reasoning | Sampling | Runs | Why |
|---|---|---|---|---|
| A | `low` | temperature 1.0, top-p 0.95, top-k 64 | 3, seeds 1 to 3 | What Meta recommends for this kind of work |
| B | `low` | greedy | 1 | What Halo does today. Meta warns that Glimmer 1.0 loops when greedy; nothing is said for 1.5 |
| C | closed at once | as A | 1 | The nearest thing to thinking off: the reasoning frame is opened and closed before the model writes. mlx-swift-lm uses this cut for 1.0. Untested on 1.5 |
| Control | off | greedy | 1 | D2 |

Arm A decides. B and C are there to learn from.

### D5. Reasoning is counted

- The gate allows 512 tokens per Ask step and 1,536 for notes. In the screen these limits count the reply only. Reasoning has its own limit of 2,048 tokens per step. A step that reaches it fails, and the result says so.
- Time includes reasoning, because a person waits for it.
- The reply is split at the model's own frames. `to=self` is reasoning, `to=commentary` is an update for the user, `to=user` is the answer, and any other name is a tool call. Generation stops at `<|eot|>` and `<|end_of_text|>`, never at `<|eom|>`, which only ends a frame.
- Reasoning, a frame mark or call markup in the answer is a leak, as in the gate.
- Tool calls are read with mlx-lm's own parser for this dialect (`tool_parsers/muse_spark.py`). It turns `"5"` into a number, so each value is read again by the type its schema names.
- Each tool result carries the tool's name, because the template refuses it otherwise.
- The template's date is fixed to 2026-12-01, the date in the gate's prompts.

### D6. Speed first, then the tasks

1. **Speed.** After one warm-up: 2,048 tokens read and 128 written, three times, and 8,192 tokens read once. Record tokens per second, peak memory, chip, macOS, power and load.
2. **Tasks.** All arms. By the estimates in report 18, one run reads about 115,000 tokens and writes about 18,000, so 20 to 25 minutes, and all five Glimmer runs about 2 hours. This is arithmetic, not a measurement.

The tasks run even when the speed misses Ask's target, because Thorough has no such target and the download is the larger cost. They are skipped only when the measured speed would make them last more than 4 hours.

The Ask turn is computed as Halo's ranking does, plus reasoning: 2,000 tokens read, and 100 plus arm A's median reasoning tokens written.

### D7. The bars are fixed now

| Question | Yes when | Then |
|---|---|---|
| Fast enough for Ask on a 48 GB M4 Max? | The Ask turn is under 6 s | |
| Good enough? | In each of arm A's three runs: at least 28 of 30 Ask tasks, at least 90% valid calls, no leak, 12 of 12 notes items, valid JSON, no decoy. And the median of the three is at least 29 | |
| Both yes | | A port is proposed as its own change |
| Good, but not fast | | A candidate for Thorough. Harder tasks decide when that mode is built |
| Not good | | Rejected in report 16, with the failed task ids |

For comparison, Qwen4 passes 29 tasks and 12 items in every run. 42 checks cannot rank two good models, so a pass never changes a tier.

### D8. What is kept

`Evals/model-screen/results/muse-glimmer-1.5.json` holds counts, task ids, times, versions, hashes and the Mac. The replies stay in `build/model-screen/`, which git ignores. The fixtures are made up, so nothing personal is read or written.

### D9. The Python side

`uv run --isolated --no-project --python 3.12` with `mlx-lm==0.32.2` and `mlx==0.32.5`, and `--exclude-newer 2026-12-14`, so every package is at least 7 days old. Only the download step uses the network. Everything after it runs with `HF_HUB_OFFLINE=1`.

## Risks

- **The estimate may be right.** Then the run confirms a rejection. That still replaces a guess, and the screen is there for the next model.
- **mlx-lm's Glimmer code was written for 1.0.** The text configuration of 1.5 differs only in the context length and the padding token, so it should run. If the first replies are nonsense, stop and record that.
- **The conversion rounds its scales to bfloat16,** about 0.5% on average by its own card. Small, and not checked here.
- **Python is not Halo's engine.** A good result can still get worse in a port. The gate decides then.
- **Memory.** Halo's formula gives 17.0 to 17.6 GB. Quit Halo and other heavy apps first.

## Open questions

1. When is an idle Mac free? Default: the first evening after 2026-12-25 without a merge, G0 or latency run.
2. Delete the files afterwards? Default: yes. They can be fetched again by hash.
