# Gap research: which local models can run Halo's agent, meeting notes and context graph (measured on the M4 Max)

Research date: 2026-11-30 to 2026-12-01. Scope: run report 06's spikes S2 (tool calling) and S4 (entity and fact extraction), plus a meeting-summary faithfulness and action-item precision/recall check, for six MLX 4-bit models on the dev Mac, with and without XGrammar structural-tag constraints. Also measure TTFT on 20k to 30k token prompts, decode speed, peak memory, the effect of a concurrently running FluidAudio ASR stream, and the mlx-swift-lm vs Python mlx-lm gap.

Confidence legend: **(H)** measured here on the dev Mac, or read directly from source code or release metadata; **(M)** measured here with a named confound, or a single credible external source; **(L)** an estimate or extrapolation. Vendor numbers are labeled vendor-reported. Every number in the tables was produced by the scripts listed in §9.

---

## TL;DR

1. **48 GB default: Qwen3.6-35B-A3B (4-bit, 20.4 GB) is confirmed as the best all-rounder (H).** S2: 100% valid calls, 93% task success, median turn 1.2 s. Meeting notes: action-item recall 0.90, precision 0.95 to 1.00, no decoys leaked. S4: entity F1 0.86 to 0.88. Speed: TTFT 13.1 s at 21.7k tokens and 19.8 s at 29.6k; decode 108 tok/s after a 30k prompt, 127 tok/s on short prompts; peak MLX memory 23.6 GB at 30k.
2. **Qwen3.8-27B is the most accurate model and the slowest (H).** It was the only model to pass all 30 S2 tasks (it looks up email addresses instead of inventing them). It had the best audited S4 fact precision (0.85 to 0.92) and action-item recall 0.90 with precision 1.00. But it prefills at about 220 tok/s (TTFT 99 s at 21.7k, 144 s at 29.6k) and decodes at 25 to 29 tok/s. Its median S2 turn of 7.4 s **fails** the 06 bar of under 6 s. Caching the system-plus-tools prefix would bring this to about 3 s (L, modeled from measured step timings).
3. **Gemma 4 26B-A4B (15.4 GB) is the strongest agent per GB, and needs work for meeting notes (H).** S2 had 100% valid calls, 100% success and a 1.45 s median turn. It prefills quickly (TTFT 15 s at 20k Gemma tokens). But it found only 60% of planted action items (it omits unassigned and undated items), and without a JSON-schema constraint 6 of 20 S4 outputs were corrupt JSON. mlx-swift-lm 3.31.4 cannot load it (Gemma 4 MoE weights are unhandled).
4. **16 GB tier: Qwen3.5-4B is usable, with guards (H).** S2: 100% valid calls, 83% success, clean median turn 1.3 s. It fails the chains that need a lookup: it **invents email addresses** such as `dana.whitfield@example.com` and sends to them. Notes: recall 0.90 but the lowest precision (0.78), with 2 decoys leaked. Peak memory 6.7 GB at a 30k prompt, or 4.4 GB at 22k with prefill step 512.
5. **32 GB tier: Qwen3.5-9B for notes; Gemma 4 26B-A4B is the agent alternative (H for the numbers, M for the recommendation).** Qwen3.5-9B: S2 87%, notes precision 1.00 and recall 0.85, TTFT 28 s at 22k and 41 s at 30k, peak 9.4 GB. Gemma 4 12B is not recommended: its notes recall was 0.55 to 0.60 and it was the slowest prefill per parameter (42 s at 20k).
6. **The valid-call rate is not the bottleneck; semantic errors are (H).** Without constraints, every model except Gemma 4 12B (97%) and the 26B under 22 tools produced 100% schema-valid calls. The failures were semantic:
   - invented identifiers and emails (5 failures across Qwen 4B, 9B and 35B);
   - parsing "Mark Raj's open action item as done" as a person named "Mark Raj" (4 models);
   - wrong date arithmetic;
   - tool loops (2 runs hit the step cap).
7. **XGrammar structural tags did not improve any model and broke Gemma 4 (H).**
   - Qwen: 97 to 100% valid with or without constraints. Without `max_whitespace_cnt`, a constrained call to a no-argument tool ran away into tab characters until the token limit (35B, task S09). `max_whitespace_cnt=1` fixed it.
   - Gemma 4: valid calls fell from 97 to 100% to 71 to 83%. XGrammar's `gemma_4` grammar allows `{\n` before the first key, and mlx-lm 0.32.2's Gemma 4 parser rejects that, so 8 of 8 remaining errors at `max_whitespace_cnt=1` were parser mismatches. Gemma also needs `reasoning="auto"`, because after a tool response it emits an empty thought channel that `reasoning="disabled"` forbids.
8. **Do not let the LLM compute dates (H).** Action-item `due_date` as an ISO date was right only 52 to 94% of the time, while the verbatim `due_phrase` was right 94 to 100%. In S4, **51 of 84 (61%) ISO dates emitted for January to March were in the wrong year** (2026 instead of 2027): Qwen 9B 22/25, 35B 15/21, 27B 6/13, Gemma 12B 3/12, Gemma 26B 1/9. Report 06's plan to resolve dates in Swift (`NSDataDetector` with the meeting date) is required, not optional.
9. **S4 fails report 06's fact-precision bar for most models (H for strict, M for audited).** Entity F1 is 0.82 to 0.93 under the schema constraint (passes 0.75). Strict fact precision is 0.37 to 0.59. After hand-auditing 20 false positives per run, adjusted precision is 0.61 to 0.62 (4B), 0.66 to 0.72 (9B), 0.69 to 0.71 (35B), 0.73 to 0.85 (Gemma 26B), 0.74 to 0.83 (Gemma 12B) and 0.85 to 0.92 (27B). The usual errors are reversed or garbled triples and misused predicates. The graph needs confidence gating and a review inbox, or fewer predicates.
10. **ASR belongs on the ANE because of GPU isolation, not speed (H; ANE side M).**
    - Solo, the GPU transcribed the 610 s clip *faster* than the ANE: 1.40 s vs 1.53 s on the clean run.
    - With FluidAudio saturating the ANE, LLM decode slowed 3 to 10% after a 30k prompt and 6 to 16% on short prompts. TTFT at 30k rose 4 to 24%.
    - With FluidAudio on the GPU, the 35B's decode fell 69% (107.7 to 33.5 tok/s) and its 30k TTFT rose 128% (19.8 to 45.1 s). The early 4B run showed -57% and +80%.
    - ASR stayed above 200x real time in every case.
11. **mlx-swift-lm 3.31.4 builds on the current Xcode 26.0.1 / Swift 6.2 and is at parity with Python for dense models (H).**
    - Dense models (Qwen3.5-4B, 9B, Qwen3.8-27B, Gemma 4 12B): TTFT within +0 to +12%, decode within -4% to +5%.
    - Qwen3.6-35B-A3B (MoE): Swift was 18% slower to decode at 22k context (89 vs 108 tok/s) and 11% slower on short prompts (113 vs 127). Prefill was 23% slower.
    - 3.33.0 cannot be built here (tools 6.3).
12. **Set `Memory.cacheLimit` in Swift (H).** Without a cache limit, mlx-swift's buffer cache grew to 16.5 GB (prefill step 2048) or about 28 GB (step 512, a 35 GB process footprint) on one 22k-token Qwen3.5-9B prompt. On this 48 GB Mac that pushed the system into swap: repeat runs took 170 to 424 s instead of 30 s. A 1 GB limit removed the problem at no speed cost. A prefill step of 512 also cuts peak active memory by 0.4 to 2.9 GB with TTFT unchanged, which matters on 16 GB Macs.
13. **Meetings are longer in tokens than report 05 assumed (H).** The ICSI corpus has about 795k words in about 72 h, roughly 11k words per hour. Transcripts with speaker labels tokenize at 1.5 to 1.7 Qwen tokens per word. That makes **about 17k to 19k tokens per hour, so 33k to 37k for 2 hours**, not 24k.
14. **"At most 8 tools" did not change Qwen's accuracy here; it is about latency and format stability (H).** With all 22 tools in the prompt, success was:
    - 4B: 90% vs 83% routed;
    - 9B: 90% vs 87%;
    - 27B: 100% vs 100%;
    - 35B: 87% vs 93%;
    - Gemma 12B: 83% vs 90%;
    - Gemma 26B: 97% vs 100%, but its valid-call rate fell to 84%, from malformed `<|tool_call>:` markers.

    The extra prompt cost 0.8 to 5 s per turn (clean runs).

---

## 1. Setup

### 1.1 Machine and the shared-machine caveat

| Item | Value | Conf. |
|---|---|---|
| Mac | Apple M4 Max, 40-core GPU, 48 GB (`hw.memsize` 51539607552), `iogpu.wired_limit_mb` 0 (default) | H (`sysctl`, `system_profiler`) |
| OS / toolchain | macOS 26.1 (Darwin 25.1.0), Xcode 26.0.1, Swift 6.2, Metal Toolchain 17A324 installed | H |
| Power | AC power, `powermode 2` (High Power) | H (`pmset -g`) |

**Other agents were benchmarking on the same Mac at the same time.** They ran FluidAudio streaming and Sortformer, Apple Speech, and other MLX models, at times holding the GPU at 89 to 98% while this harness was idle. Quality metrics are unaffected, because greedy decoding is deterministic, but timings are. Mitigations (H for the method):

- Every timed run since the 9B model records the GPU seconds that *other* processes used during the run. These come from `ioreg -c AGXDeviceUserClient` (per-pid `accumulatedGPUTime`). A perf run is "clean" if others used under 5% of its wall time; an S2 turn is clean under 10%.
- Perf runs wait until `ioreg` reports the GPU idle and are retried until two clean runs exist. Tables report the best clean run.
- **Qwen3.5-4B and 9B S2 latencies predate this accounting.** A later clean 4B rerun (mode `constrained_ws1`) had a median turn of 1.33 s vs 2.08 s in the original run, so those two models' S2 latencies are inflated by up to about 50% (M).
- A first Qwen3.5-9B perf attempt (TTFT 50 to 70 s, decode 12 to 52 tok/s) and the first 4B perf attempt were discarded as contaminated.
- ANE use by other processes cannot be measured without `sudo powermetrics`, so ASR latencies carry an (M).
- Disk was also shared, and fell to 206 MB free at one point. Models were downloaded, evaluated and deleted one at a time. This cost the Gemma 4 12B S4 run once; it was re-downloaded and rerun.

### 1.2 Software (all versions dated)

| Component | Version (date) | Role | Conf. |
|---|---|---|---|
| `mlx` | 0.32.5 (PyPI 2026-11-25) | Metal backend | H |
| `mlx-lm` | 0.32.2 (PyPI 2026-10-16, latest) | generation, chat templates, tool parsers (`qwen3_coder` for Qwen XML calls, `gemma4`) | H |
| `xgrammar` | 0.2.9 (PyPI 2026-11-09, latest) | JSON-schema and structural-tag constrained decoding; builtin `qwen_3_5` and `gemma_4` tags; MLX bitmask kernel | H |
| `transformers` | 5.24.1 (PyPI 2026-11-24) | tokenizers for XGrammar | H |
| `mlx-swift-lm` | **3.31.4** (2026-06-30) + `mlx-swift` **0.31.4** (2026-06-01) + `swift-transformers` 1.4.0 (2026-11-02) | Swift twin benchmark; `xcodebuild` Release build on Xcode 26.0.1 / Swift 6.2 in 4.5 min | H |
| `mlx-swift-lm` 3.33.0 | 2026-11-17 | not buildable here: needs mlx-swift 0.33, whose manifest is `swift-tools-version: 6.3` (agrees with reports 04 and 05) | H |
| FluidAudio | commit `84f3724` (2026-11-28, podspec 0.18.5), Parakeet TDT 0.6B v3 Core ML | ASR load for the concurrency test (existing `fabench` harness, one 610 s clip) | H |

### 1.3 Models (MLX 4-bit, all Apache-2.0)

| Model | MLX repo @ revision | Base repo HF createdAt | Disk | `model_type` |
|---|---|---|---|---|
| Qwen3.5-4B | `mlx-community/Qwen3.5-4B-MLX-4bit` @ `32f3e8ec` | `Qwen/Qwen3.5-4B` 2026-02-27 | 3.06 GB | `qwen3_5` |
| Qwen3.5-9B | `mlx-community/Qwen3.5-9B-4bit` @ `8b2b98c0` | `Qwen/Qwen3.5-9B` 2026-02-27 | 5.98 GB | `qwen3_5` |
| Gemma 4 12B | `mlx-community/gemma-4-12B-it-4bit` @ `73bcf090` | `google/gemma-4-12B-it` 2026-05-23 | 6.77 GB | `gemma4_unified` |
| Gemma 4 26B-A4B | `mlx-community/gemma-4-26b-a4b-it-4bit` @ `0d77464e` | `google/gemma-4-26B-A4B-it` 2026-03-11 | 15.37 GB | `gemma4` (MoE, 128 experts) |
| Qwen3.8-27B | `mlx-community/Qwen3.8-27B-4bit` @ `b935172e` | `Qwen/Qwen3.8-27B` 2026-08-05 | 16.07 GB | `qwen3_5` (dense, 64 layers) |
| Qwen3.6-35B-A3B | `mlx-community/Qwen3.6-35B-A3B-4bit` @ `38740b84` | `Qwen/Qwen3.6-35B-A3B` 2026-04-15 | 20.43 GB | `qwen3_5_moe` (256 experts) |

Sources: HF API `https://huggingface.co/api/models/<repo>?blobs=true` and each repo's `config.json`, queried 2026-11-30 (H). These are the repos report 05 §11.1 recommends. The Gemma conversions are the plain 4-bit ones; Google's QAT 4-bit variants (`...-qat-4bit`, 2026-06-05) were not tested.

All runs used greedy decoding (temperature 0), thinking disabled (`enable_thinking=false`), and prefill step 2048 unless stated.

---

## 2. Method

### 2.1 S2: tool calling (report 06 §C)

- **30 scripted tasks** (`s2_tasks.py`) over Halo's built-in tools from report 06 §A5, plus MCP-style tools, 22 tools in total:
  - Halo built-ins: `search_memory`, `get_entity`, `search_meetings`, `get_meeting`, `list_action_items`, `update_action_item`, `search_notes`, `create_note`, `append_to_note`, `calendar_list`, `calendar_create`, `reminders_create`, `current_context`, `clipboard_write`.
  - MCP-style: `send_email`, `slack_post_message`, `github_create_issue`, `linear_search_issues`, `weather_forecast`, `web_fetch`, `filesystem_read_file`, `spotify_play`.
  - All schemas are flat with `additionalProperties: false`. A deterministic mock world answers the calls.
  - The tasks: 12 single calls; 8 chains, where a later argument must come from an earlier result such as an email or a note id; 5 refusal or no-call turns; 5 distractor tasks with confusable tools.
- **Loop** (06 §A6): up to 6 steps, strict `jsonschema` validation, at most 2 repairs with the error fed back, extend-only KV reuse between steps.
  - KV reuse works with the Qwen templates (about 95% hit rate).
  - Gemma 4's template only renders tool results after structured `tool_calls`, so Gemma re-prefills every step. That makes its numbers pessimistic.
- **Modes:**
  - `free`: no constraint; 5 core tools plus the task's tools, at most 8.
  - `constrained`: the XGrammar builtin structural tag for the model's dialect, `tool_choice="auto"`, as an MLX logits processor that only constrains tool-call spans.
  - `constrained_ws1`: the same with `max_whitespace_cnt=1`. A value of 0 is rejected ("max_whitespace_cnt must be positive").
  - `wide`: no constraint, all 22 tools in every prompt.
- **Scoring:**
  - *Valid call*: parsed by mlx-lm's parser for the dialect, a declared tool, and arguments that pass `jsonschema`.
  - *Task success*: the expected calls with the right key arguments occur in order; no forbidden or duplicate side-effecting call; the final answer contains the expected facts. For refusal tasks, success means no call at all.
  - *Turn*: wall time from user message to final answer.

### 2.2 Meeting notes: faithfulness and action items

- **Transcripts** (`build_meetings.py`) are real meeting speech from QMSum (Zhong et al., NAACL 2021, [repo](https://github.com/Yale-LILY/QMSum), MIT). QMSum redistributes AMI and ICSI transcripts, both CC BY 4.0 ([ICSI](https://groups.inf.ed.ac.uk/ami/icsi/index.shtml), [AMI](https://groups.inf.ed.ac.uk/ami/corpus/)).
  - Annotation tags were stripped and speakers renamed to fictional people.
  - **Every filler utterance with commitment language was removed** (a regex on "I'll", "can you", "by Friday", "send" and similar), so the planted items are the only commitments.
  - T1: AMI ES2002c, 9.5k Qwen tokens. T2: ICSI Bmr019, 21.7k tokens (one 1-hour meeting). T3: ICSI Bmr006 plus 42% of Bmr018, 29.6k tokens. Gemma counts the same texts as 9.5k, 20.5k and 28.0k tokens.
  - **Planted per transcript:**
    - 6 to 7 action items with a known owner and due date. They include explicit dates, relative dates, one item reassigned mid-conversation, one with no owner, and some with no due date.
    - 3 to 4 decoys: a rejected proposal, a hypothetical, and an already-done task.
    - 3 checkable decisions or numbers.
    - Positions are spread from 4% to 97% of the transcript.
- **One call per meeting.** The model returns JSON with `summary`, `decisions` and `action_items[{task, owner, due_phrase, due_date}]`, with rules against rejected, hypothetical and completed items. Mode `schema` uses XGrammar `compile_json_schema`; mode `free` uses the same prompt without it.
- **Metrics** (`summ_score.py`, `summ_items.py`):
  - Action-item recall, and precision (strict: unmatched predictions count as false).
  - Owner accuracy.
  - Due accuracy, both as an ISO date and as "ISO or the verbatim phrase".
  - Decoy leakage and planted-fact recall.
  - Two hallucination proxies: numbers, and mid-sentence capitalized names, that do not appear in the transcript.
  - A manual read of the T1 and T2 summaries against the transcript.

### 2.3 S4: entity and fact extraction

- **20 short documents** (`s4_docs.py`): 6 notes, 8 meeting snippets and 6 dictated messages. They are hand-labeled with 106 entities, 90 required facts, and some acceptable facts that are never penalized. The report author did the labeling.
- **Prompt:** 06 §B stage 3's schema verbatim (10 entity types, 19 predicates), plus the episode date, participants and `NEW1...` refs. Modes `schema` (JSON-schema constrained) and `free`.
- **Scoring** (`s4_score.py`):
  - Entities: alias-aware name match. Unmatched predictions of type topic, task or other are ignored, as is the user ("Cam").
  - Facts: predicate equivalence groups (for example `WORKS_AT` = `MEMBER_OF`, and `OWNS` = `ASSIGNED_TO` in either direction), and the subject and object must match. `MENTIONED`, `RELATED_TO`, and `MET_WITH` between meeting participants are ignored.
  - **Strict precision** counts every unmatched fact as wrong.
  - **Hand audit:** 20 random strict false positives per model and mode were judged as true and sensibly typed, or as reversed, garbled, wrong predicate, wrong date or unsupported.
  - **Adjusted precision** = (TP + FP x audited-ok rate) / (TP + FP). The audit counts are in `results/s4_fp_audit.json`.

### 2.4 Performance, ASR concurrency and the Swift twin

- `perf_clean.py` measures:
  - TTFT on a 21.7k-token prompt (T2) and a 29.6k-token prompt (T3);
  - decode tok/s after the 30k prompt and after a 24-token prompt;
  - MLX peak memory;
  - prefill step 2048 vs 512.
- **ASR load:** FluidAudio Parakeet TDT v3 transcribed a 610 s clip back to back on the ANE (`.cpuAndNeuralEngine`; for the 35B, also on the GPU with `.cpuAndGPU`) while the LLM ran. Back-to-back transcription is a **saturating** load, about 200x heavier than a live stream, so the slowdowns are upper bounds.
- **Swift twin:** `swiftbench` (mlx-swift-lm 3.31.4, `loadModelContainer(from:using: #huggingFaceTokenizerLoader())`, `GenerateParameters(maxTokens:, temperature: 0, prefillStepSize:)`) runs the identical prompts in its own process, with `Memory.cacheLimit = 1 GB` (§3.8 explains why).

---

## 3. Results

### 3.1 S2 tool calling

| Model | Mode | Valid calls | Task success | Single / Chain / Refusal / Distractor | Median turn s | p90 turn s |
|---|---|---|---|---|---|---|
| Qwen3.5-4B | free | 31/31 (100%) | 25/30 (83%) | 11/12, 4/8, 5/5, 5/5 | 1.98 (M) | 2.94 (M) |
| Qwen3.5-4B | constrained | 31/31 (100%) | 25/30 (83%) | 11/12, 4/8, 5/5, 5/5 | 2.08 (M) | 3.41 (M) |
| Qwen3.5-4B | constrained_ws1 | 30/30 (100%) | 25/30 (83%) | 11/12, 4/8, 5/5, 5/5 | **1.33** | 1.86 |
| Qwen3.5-4B | wide (22 tools) | 34/34 (100%) | 27/30 (90%) | 11/12, 6/8, 5/5, 5/5 | 2.53 (M) | 3.60 (M) |
| Qwen3.5-9B | free | 38/38 (100%) | 26/30 (87%) | 12/12, 5/8, 4/5, 5/5 | 2.44 (M) | 3.77 (M) |
| Qwen3.5-9B | constrained | 40/41 (98%) | 25/30 (83%) | 11/12, 5/8, 4/5, 5/5 | 2.56 (M) | 4.83 (M) |
| Qwen3.5-9B | wide | 31/31 (100%) | 27/30 (90%) | 12/12, 5/8, 5/5, 5/5 | 3.93 (M) | 4.86 (M) |
| Gemma 4 12B | free | 38/39 (97%) | 27/30 (90%) | 11/12, 7/8, 5/5, 4/5 | 3.83 | 7.02 |
| Gemma 4 12B | constrained | **40/49 (82%)** | 22/30 (73%) | 9/12, 5/8, 5/5, 3/5 | 3.92 | 10.98 |
| Gemma 4 12B | constrained_ws1 | 40/48 (83%) | 22/30 (73%) | 9/12, 5/8, 5/5, 3/5 | 3.85 | 8.45 |
| Gemma 4 12B | wide | 43/45 (96%) | 25/30 (83%) | 10/12, 6/8, 5/5, 4/5 | 7.39 | 15.73 |
| Gemma 4 26B-A4B | free | 34/34 (100%) | **30/30 (100%)** | 12/12, 8/8, 5/5, 5/5 | **1.45** | 2.29 |
| Gemma 4 26B-A4B | constrained | **30/42 (71%)** | 25/30 (83%) | 10/12, 6/8, 5/5, 4/5 | 1.42 | 2.87 |
| Gemma 4 26B-A4B | constrained_ws1 | 30/42 (71%) | 25/30 (83%) | 10/12, 6/8, 5/5, 4/5 | 1.42 | 2.87 |
| Gemma 4 26B-A4B | wide | 32/38 (84%) | 29/30 (97%) | 12/12, 7/8, 5/5, 5/5 | 2.66 | 5.02 |
| Qwen3.8-27B | free | 34/34 (100%) | **30/30 (100%)** | 12/12, 8/8, 5/5, 5/5 | **7.44** | 9.92 |
| Qwen3.8-27B | constrained | 35/35 (100%) | 29/30 (97%) | 11/12, 8/8, 5/5, 5/5 | 7.54 | 11.34 |
| Qwen3.8-27B | constrained_ws1 | 35/35 (100%) | 29/30 (97%) | 11/12, 8/8, 5/5, 5/5 | 7.62 | 11.40 |
| Qwen3.8-27B | wide | 34/34 (100%) | 30/30 (100%) | 12/12, 8/8, 5/5, 5/5 | 12.47 | 15.10 |
| Qwen3.6-35B-A3B | free | 32/32 (100%) | 28/30 (93%) | 12/12, 6/8, 5/5, 5/5 | **1.21** | 1.84 |
| Qwen3.6-35B-A3B | constrained | 31/32 (97%) | 27/30 (90%) | 11/12, 6/8, 5/5, 5/5 | 1.32 | 1.91 |
| Qwen3.6-35B-A3B | constrained_ws1 | 32/32 (100%) | 28/30 (93%) | 12/12, 6/8, 5/5, 5/5 | 1.32 | 1.90 |
| Qwen3.6-35B-A3B | wide | 32/32 (100%) | 26/30 (87%) | 12/12, 5/8, 4/5, 5/5 | 1.99 | 2.53 |

Turns without a mark are clean. (M) marks turns that ran before contamination accounting existed.

**Report 06's S2 bar (at least 90% valid calls, at least 75% success, median turn under 6 s), unconstrained:** passed by Qwen3.5-4B, Qwen3.5-9B, Gemma 4 12B, Gemma 4 26B-A4B and Qwen3.6-35B-A3B. Qwen3.8-27B fails only on latency. Under stock structural-tag constraints, both Gemma models fail on valid calls.

**Failure taxonomy, free mode, all six models (180 task runs, 14 failures)** (H):

| Failure | Count | Models | Example |
|---|---|---|---|
| Invented identifier instead of a lookup | 5 | Qwen 4B (2), 9B (2), 35B (1) | `send_email(to="dana.whitfield@example.com")`; `calendar_create(attendees=["dana@halo.dev"])` without calling `get_entity` |
| Ambiguous phrasing parsed as a name | 4 | 4B, 9B, Gemma 12B, 35B | "Mark Raj's open action item as done" became `list_action_items(assignee="Mark Raj")` |
| Date arithmetic or filter | 2 | 4B ("tomorrow at 9am" became 2026-12-02), Gemma 12B (`since: 2024-11-01`) | |
| Tool loop to the step cap | 2 | 9B (`filesystem_read_file` of firewall plists, 6 times), Gemma 12B (`search_notes` and `filesystem_read_file`) | |
| Wrong tool | 1 | 4B (`list_action_items` instead of finding the meeting) | |

Of these, only the loop is caught by a validator or loop detector. Invented identifiers are valid calls that pass every schema check. **Halo needs a provenance check:** any email, id or URL in a side-effecting call must appear in the user's message or in an earlier tool result in the same turn, or the call goes to approval with a warning.

Latency anatomy (H): a median turn is about 2.1 LLM steps. The first step prefills about 990 tokens of system prompt and tool schemas.
- At Qwen3.8-27B's prefill rate that first step takes 3.9 s; at 35B-A3B's, 0.5 s.
- Replacing that first prefill with a cached prefix would cut median turns to about 1.1 s (4B), 1.0 s (9B), 2.6 s (Gemma 12B), 0.7 s (35B) and **3.0 s (27B)** (L, computed from the measured per-step timings).
- Design implication: keep a prompt-cache entry per tool set, and order tools so the core built-ins form a stable prefix.

### 3.2 Structural tags: what actually happened

- **Qwen (XML `<function=...>` dialect):** constraints changed nothing measurable in accuracy. They caused one failure without a whitespace cap: the 35B on S09 emitted `<function=current_context>` followed by tab characters until the 512-token limit. XGrammar's docs warn of exactly this ("avoids the unbounded-whitespace outputs some models emit"). `max_whitespace_cnt=1` removed it (35B: 32/32 valid, 93%). Separately, with constraints the 9B and 27B dropped the optional `since` date in S12 that they supplied unconstrained (H for the observation; the cause is not established).
- **Gemma 4 (`<|tool_call>call:name{key:<|"|>v<|"|>}<tool_call|>` dialect), three integration faults (H):**
  1. With `reasoning="disabled"`, the step after a tool response degenerated (`>thought` repeated, or empty), because Gemma 4 opens an empty `<|channel>thought ... <channel|>` block there. `reasoning="auto"` fixes it, and all Gemma runs above use it.
  2. Without a whitespace cap, runaway whitespace inside the arguments (`send_email{` followed by hundreds of spaces).
  3. A grammar/parser mismatch. XGrammar's `gemma` JSON style allows whitespace after `{` and `,`. mlx-lm 0.32.2's `gemma4` parser quotes keys with the regex `(?<=[{,])(\w+):`, so `{\ntitle:` fails with "Expecting property name". At `max_whitespace_cnt=1` this caused **all 8 of 8** (12B) and 12 of 12 (26B) remaining invalid calls. Greedy decoding then repeats the same output on repair, so these tasks end in "too many repairs".
- **Without constraints, Gemma 26B-A4B still slipped on format under 22 tools:** `<|tool_call>:search_meetings{...}` (missing `call`) and `call:list_action_items(...)` (parentheses). A grammar would prevent this if the parser accepted what the grammar allows.
- **Grammar compile cost:** the first structural-tag compile took 0.44 s (includes building the tokenizer info), and cached compiles took under 3 ms (H). Pre-warm per tool set, as 06 suggests.

Implication: in mlx-swift-lm, which vendors XGrammar and has its own `.gemma4` parser, assume the same mismatch until it is tested. Constrain tool spans only with a whitespace cap and a whitespace-tolerant parser, and keep unconstrained native calls plus strict validation as the default. Constraints remain clearly useful for **whole-JSON outputs** (§3.5: Gemma 26B produced 6/20 corrupt JSON objects without them).

### 3.3 Router: 8 vs 22 tools

On this suite, putting all 22 tools in the prompt did not lower Qwen's task success (4B 90% vs 83%, 9B 90% vs 87%, 27B 100% vs 100%; 35B 87% vs 93%). It cost 0.8 s (35B) to 5 s (27B) per turn in prefill (H). Gemma degraded: the 12B fell from 90% to 83%, and the 26B fell from 100% to 84% valid calls. The suite has no 50- to 80-tool MCP servers, near-duplicate tools or long descriptions, so this does **not** show that routing is unnecessary at real MCP scale (L for that extrapolation). Keep the 06 router; treat latency and Gemma's format stability as the measured reasons.

### 3.4 Meeting notes (summary, decisions, action items)

Mean over T1 to T3. Mode `schema` is the 06 design; `free` is shown where it differs.

| Model | Action-item recall | Precision (strict) | Owner acc. | Due ISO acc. | Due phrase-or-ISO acc. | Decoys leaked | Planted facts found | TTFT T1/T2/T3 s | Decode tok/s |
|---|---|---|---|---|---|---|---|---|---|
| Qwen3.5-4B | 0.90 (free 0.86) | **0.78** (18/23) | 0.95 | 0.60 (free 0.52) | 0.95 | **2** (rejected redo, completed timeline) | 6/9 | 6/17/25 | 108 |
| Qwen3.5-9B | 0.86 | 1.00 (17/17) | 0.89 | 0.70 (free 0.88) | 1.00 | 0 | 7/9 | 12/30/42 | 66 |
| Gemma 4 12B | **0.55** (free 0.60) | 1.00 (11/11) | 1.00 | 0.64 | 1.00 | 0 | 5/9 | 18/43/62 | 50 |
| Gemma 4 26B-A4B | **0.60** | 1.00 (12/12) | 1.00 | 0.92 | 1.00 | 0 | 3/9 | 6/16/24 | 56 |
| Qwen3.8-27B | 0.90 | 1.00 (18/18) | 1.00 | 0.94 | 1.00 | 0 | 7/9 | 42/105/147 | 25 |
| Qwen3.6-35B-A3B | 0.90 | 0.95 (18/19) | 0.94 | 0.89 | 0.94 | 0 | 7/9 | 5/14/23 | 107 |

JSON was valid in 36 of 36 runs, with or without the schema constraint (H). What the per-item breakdown shows (H):

- **Unassigned items are the weak spot.** "Somebody should check whether the logo licence covers the EU" and its two siblings were missed in 22 of 36 runs. Of the 14 times one was extracted, 6 assigned it to the person who raised it (5 times "Mei Chen", once "Felix Moreau"). Halo should allow and display "unassigned" explicitly, and never default the owner to the speaker.
- **Self-assigned items by the meeting lead get lost.** "I'll email Linda at the sponsor's office about the extension... before December 1st", said by the professor at 61% of T2, was missed in 10 of 12 runs.
- **Mid-conversation reassignment was handled well.** "Tom, can you draft the battery spec... Mei, could you take it instead?" got owner Mei in all runs that found it.
- **Date arithmetic:** "Thursday the 3rd" (meeting on Tuesday 2026-11-24) was converted to the wrong ISO date in 8 of 12 runs (to dates from 2026-11-05 to 2026-11-30). "By the end of the month" became 2026-12-31 in 4 runs. The verbatim `due_phrase` was right in 94 to 100% of matched items.
- **Gemma models are conservative.** They listed only 3 to 4 items per meeting, with perfect precision and about 60% recall, and skipped items without an owner or a date. Prompting may recover some of this; that was not tested.
- **Faithfulness.**
  - The number and name proxies flagged nothing that a manual check did not clear. One "contradiction" flag on Qwen3.8-27B was a correct sentence ("rejecting the proposal to switch to the new HTK recognizer").
  - Manual reads of the T1 and T2 summaries of four models found no invented entities or numbers; claims such as "snowman shape", "jog dial", "kinetic power", "25-cent PZM microphones" and "Omar's last meeting" are all in the transcript.
  - The faithfulness problem is **decision inflation.** Qwen3.5-4B listed 8 to 10 "decisions" per meeting where about 3 were made, turning discussion into decisions ("the team agreed to use the spurt format"). The 35B listed 5 to 11 and the 27B 5 to 9, with the same tendency but milder (M, author judgment).

### 3.5 S4 entity and fact extraction

| Model | Mode | JSON ok | Entity P / R / F1 | Type acc. | Fact P strict | Fact R | Audited FP ok | Adjusted fact P | Gen tok/doc |
|---|---|---|---|---|---|---|---|---|---|
| Qwen3.5-4B | schema | 20/20 | 0.82 / 0.92 / **0.87** | 0.92 | 0.37 | 0.39 | 8/20 | 0.62 | 725 |
| Qwen3.5-4B | free | 20/20 | 0.80 / 0.92 / 0.86 | 0.91 | 0.44 | 0.48 | 6/20 | 0.61 | 1029 |
| Qwen3.5-9B | schema | 20/20 | 0.79 / 0.84 / **0.82** | 0.90 | 0.38 | 0.43 | 9/20 | 0.66 | 625 |
| Qwen3.5-9B | free | 20/20 | 0.84 / 0.86 / 0.85 | 0.91 | 0.45 | 0.50 | 10/20 | 0.72 | 923 |
| Gemma 4 12B | schema | 20/20 | 0.93 / 0.91 / **0.92** | 0.96 | 0.53 | 0.39 | 9/20 | 0.74 | 403 |
| Gemma 4 12B | free | 20/20 | 0.94 / 0.92 / 0.93 | 0.95 | 0.51 | 0.39 | 13/20 | 0.83 | 555 |
| Gemma 4 26B-A4B | schema | 20/20 | 0.95 / 0.91 / **0.93** | 0.94 | 0.46 | 0.34 | 10/20 | 0.73 | 414 |
| Gemma 4 26B-A4B | free | **14/20** | 0.95 / 0.58 / 0.72 | 0.92 | 0.50 | 0.23 | 14/20 | 0.85 | 693 |
| Qwen3.8-27B | schema | 20/20 | 0.86 / 0.91 / **0.88** | 0.96 | 0.57 | 0.46 | 13/20 | 0.85 | 576 |
| Qwen3.8-27B | free | 20/20 | 0.86 / 0.89 / 0.87 | 0.95 | 0.59 | 0.49 | 16/20 | 0.92 | 807 |
| Qwen3.6-35B-A3B | schema | 20/20 | 0.84 / 0.92 / **0.88** | 0.95 | 0.48 | 0.47 | 8/20 | 0.69 | 634 |
| Qwen3.6-35B-A3B | free | 20/20 | 0.81 / 0.92 / 0.86 | 0.95 | 0.43 | 0.43 | 10/20 | 0.71 | 848 |

**Report 06's S4 bar** (entity F1 at least 0.75, fact precision at least 0.7):

- **Entities:** every model passes under the schema constraint.
- **Facts, strict:** no model passes.
- **Facts, audited:** Qwen3.8-27B, Gemma 4 12B and 26B-A4B pass. Qwen3.5-9B and 35B-A3B sit on the line. Qwen3.5-4B fails.
- **Fact recall** is only 0.34 to 0.50.
- **Not measured:** the duplicate-entity rate after resolution (06's third criterion), because Halo's resolver does not exist yet.

What goes wrong (H for the counts, M for the categories):

- **Reversed or garbled triples:** for example `Figma USES rubber casing`, `Epic USES Dr. Elena Rossi`, `API spec BLOCKED_BY warehouse pilot`.
- **Predicate misuse:** `HAS_ROLE` for prices, `PART_OF` for locations, `DECIDED` for wishes ("Acme wants to extend").
- **Year errors:** 51 of 84 January to March ISO dates were in 2026 instead of 2027.
- **The schema constraint helps only where JSON itself breaks.** It rescued Gemma 26B (6 of 20 free outputs had corrupt tokens such as `ly:`, `holder:` and `|` mid-object) and shortened outputs by 25 to 40%. For Qwen 4B and 9B, fact precision was slightly *lower* under the schema (0.37 vs 0.44; 0.38 vs 0.45). That is consistent with "Let Me Speak Freely?" ([arXiv 2408.02442](https://arxiv.org/abs/2408.02442)) (M; small sample).

**Throughput against 06's "90 s of LLM per hour of meeting"** (L, computed from clean prefill and decode rates and the schema-mode output tokens per document, assuming 12 windows of 1.5k tokens per hour plus about 0.6k tokens of instructions per window):

| Model | 4B | 9B | Gemma 12B | Gemma 26B-A4B | 27B | 35B-A3B |
|---|---|---|---|---|---|---|
| LLM seconds per hour of meeting | ~84 | ~122 | ~133 | ~58 | ~350 | ~75 |

The test documents are short (100 to 200 words), so real 1.5k-token windows will produce more facts and more tokens.

### 3.6 Long-prompt performance and memory

Best clean run. "22k" is T2 (21.7k Qwen tokens, 20.1k Gemma tokens) and "30k" is T3 (29.6k Qwen, 27.6k Gemma). Peak is MLX peak memory (`mx.get_peak_memory`); the process footprint is higher.

| Model | TTFT 22k s (step 2048 / 512) | TTFT 30k s | Prefill tok/s at 22k | Decode tok/s after 30k | Decode tok/s short | Peak GB at 30k | Peak GB at 22k (step 2048 / 512) |
|---|---|---|---|---|---|---|---|
| Qwen3.5-4B | 16.0 / 15.4 | 21.9 | ~1,400 | 111 | 150 | 6.7 | 5.9 / **4.4** |
| Qwen3.5-9B | ~30 (contaminated) / 28.2 | 41.1 | ~770 | 74 | 84 | 9.4 | 8.6 / 7.1 |
| Gemma 4 12B | 42.2 / 41.6 | 63.1 | ~480 | 51 | 59 | 9.5 | 9.1 / 8.6 |
| Gemma 4 26B-A4B | 15.0 / 14.7 | 23.1 | ~1,370 | 50 | 126 | 16.7 | 16.2 / 15.8 |
| Qwen3.8-27B | 100.0 / 99.1 | 143.9 | ~220 | 25 | 29 | 22.5 | 21.1 / 18.2 |
| Qwen3.6-35B-A3B | 13.1 / 14.8 | 19.8 | ~1,650 | 108 | 127 | 23.6 | 22.9 / 21.0 |

- **MoE wins on Apple Silicon for long prompts (H).** The 35B-A3B prefills 7.6x faster than the dense 27B and 2.2x faster than the dense 9B. Gemma 26B-A4B prefills 2.8x faster than Gemma 12B.
- **Gemma 26B-A4B's decode drops 60%, from 126 to 50 tok/s, as context grows to 28k (H).** The other models lose 12 to 26%.
- **A 2-hour meeting (about 35k tokens) means roughly these summary waits (L, extrapolated linearly):** 26 s (4B), 49 s (9B), 80 s (Gemma 12B), 29 s (Gemma 26B), 170 s (27B) and 23 s (35B), before any output.
- **Prefill step 512 is free memory (H).** It cuts peak memory by 0.4 to 2.9 GB at 22k with TTFT within -4% to +13% of step 2048. mlx-swift-lm already defaults to 512 (Python mlx-lm uses 2048).

### 3.7 Concurrent ASR: ANE vs GPU

FluidAudio Parakeet TDT v3 transcribing a 610 s clip back to back while the LLM ran. Each LLM cell is "with ASR (change vs solo)".

| Model | ASR on | LLM TTFT 30k s | LLM decode after 30k | LLM decode short | ASR s per 610 s clip, solo to with LLM |
|---|---|---|---|---|---|
| Qwen3.5-4B | ANE | 27.2 (+24%) | 103.6 (-7%) | 139.8 (-7%) | 1.53 to 1.55 |
| Qwen3.5-4B (early run, M) | GPU | 48.7 (+80%) | 44.3 (-57%) | 58.7 (-57%) | 1.83 to 3.23 |
| Qwen3.5-9B | ANE | 42.8 (+4%) | 67.8 (-8%) | 71.2 (-16%, M) | 1.51 to 2.97 (M) |
| Gemma 4 12B | ANE | 68.7 (+9%) | 47.8 (-6%) | 55.3 (-6%) | 1.53 to 1.59 |
| Gemma 4 26B-A4B | ANE | 24.5 (+6%) | 48.1 (-3%) | 110.3 (-13%) | 1.53 to 1.65 |
| Qwen3.8-27B | ANE | 157.6 (+9%) | 23.6 (-7%) | 27.5 (-6%) | 1.53 to 1.65 |
| Qwen3.6-35B-A3B | ANE | 21.7 (+10%) | 96.5 (-10%) | 113.0 (-11%) | 1.53 to 1.54 |
| Qwen3.6-35B-A3B | **GPU** | **45.1 (+128%)** | **33.5 (-69%)** | **37.5 (-70%)** | 1.40 to 2.83 |

- **Solo, the GPU is as fast as or faster than the ANE for this model** (1.40 vs 1.53 s on the clean run; 1.83 vs 2.53 s in the early run) (H). The speed argument for the ANE is not supported.
- **Isolation is the argument (H).** With ANE-ASR, the LLM keeps 84 to 97% of its decode speed and TTFT rises 4 to 24%. With GPU-ASR, the LLM loses 57 to 70% of its decode speed and TTFT roughly doubles.
- **ASR keeps real-time headroom in every case:** the worst was 2.97 s per 610 s, about 205x real time (M; the ANE was shared with other agents).
- This load is about 200x heavier than one live meeting stream, so a real stream's effect will be much smaller (L).

### 3.8 mlx-swift-lm 3.31.4 vs Python mlx-lm 0.32.2

Same machine, same prompts, best clean run. The Swift process uses `Memory.cacheLimit = 1 GB`.

| Model | TTFT 22k, Python / Swift (s) | Decode after 22k, Python / Swift (tok/s) | Decode short, Python / Swift (tok/s) | Verdict |
|---|---|---|---|---|
| Qwen3.5-4B | 16.0 / 17.7 (+11%) | 118 / 114 (-4%) | 150 / 144 (-4%) | parity |
| Qwen3.5-9B | 28.2 to 29.8 (step 512) / 29.0 to 31.7 (step 512) | 73 to 74 / 78 | 84 / 88.5 (+5%) | parity |
| Gemma 4 12B (`gemma4_unified`) | 42.2 / 47.3 (+12%) | 52.5 / 53.2 | 58.7 / 58.7 | parity |
| Qwen3.8-27B | 100.0 / 107.7 (+8%) | 26.4 / 25.7 (-3%) | 29.4 / 28.5 (-3%) | parity |
| Qwen3.6-35B-A3B (MoE) | 13.1 / 16.1 (+23%) | 107 to 112 / 89 (-18%) | 127 / 113 (-11%) | **Swift slower** |
| Gemma 4 26B-A4B (MoE) | 15.0 / **cannot load** | | | 3.31.4 raises `UpdateError.unhandledKeys([experts, router, ...])` |

This settles report 05's open question for the dense hybrid models: parity (H). For the MoE, the gap on 3.31.4 is 11 to 18% in decode, far from the 1.75x one contributor reported on an M1 Ultra ([mlx-swift-lm #124](https://github.com/ml-explore/mlx-swift-lm/issues/124), still open). Re-measure on 3.33 once Xcode 27.x is installed.

**Buffer-cache finding (H).** Without a cache limit, the Swift process kept every freed Metal buffer:

| Swift run, Qwen3.5-9B, 21.7k-token prompt | MLX cache after a run | Process footprint | TTFT, reps 1 / 2 / 3 |
|---|---|---|---|
| No limit, prefill step 2048 | 16.5 GB | (not sampled) | 31.4 / 31.9 / 31.4 s |
| No limit, prefill step 512 | about 28 GB | **35 GB** (`footprint`), system free memory fell to 25 to 35%, about 64 GB of swap-outs | 30.3 / **169.7 / 226.8 s** (another run: 33 / 424 / 275 s) |
| `Memory.cacheLimit = 1 GB`, step 512 | 1.08 GB | (normal) | 29.0 / 31.7 / 30.7 s |
| `Memory.cacheLimit = 1 GB`, step 2048 | 1.07 GB | (normal) | 30.9 / 32.7 / 33.0 s |

mlx-swift-examples sets `Memory.cacheLimit = 20 * 1024 * 1024` in LLMBasic and LLMEval ([README](https://github.com/ml-explore/mlx-swift-examples/blob/main/Applications/LLMEval/README.md)). mlx-swift-lm's `MLXFoundationModels` sets 256 MB. Python mlx-lm calls `mx.clear_cache()` after every prefill chunk, so it never shows the problem. **Halo must set a cache limit (256 MB to 1 GB) at launch, and call `Memory.clearCache()` after each long summary.** This matters most on 16 GB Macs, where the same growth would swap immediately.

---

## 4. Answers per RAM tier

These are recommended defaults, all MLX 4-bit, measured on an M4 Max. A 16 GB or 32 GB Mac with a base or Pro chip has 1/4 to 1/2 of this bandwidth, so expect proportionally slower decode and prefill (L).

| Tier | Agent (tools) | Meeting notes | Graph extraction | Notes |
|---|---|---|---|---|
| **16 GB** | Qwen3.5-4B: 83% success, 1.3 s turn; weak on lookup chains (4/8) | Qwen3.5-4B: recall 0.90, precision 0.78, inflated decisions | Qwen3.5-4B: entity F1 0.87, adjusted fact precision about 0.62 (below bar) | Peak 4.4 GB at 22k with step 512. Needs a provenance guard on write calls and a confirmation step for action items. Graph facts should go to the review inbox, not be auto-accepted. |
| **32 GB** | Qwen3.5-9B (87%) or Gemma 4 26B-A4B (100%, 1.45 s) | **Qwen3.5-9B**: precision 1.00, recall 0.85; TTFT 28 s at 22k | Gemma 4 26B-A4B (F1 0.93, adjusted P 0.73, schema required) or Qwen3.5-9B (F1 0.82, adjusted P 0.66) | One shared model: **Qwen3.5-9B** (balanced, peak 9.4 GB). Gemma 4 26B-A4B (peak 16.7 GB) is the better agent but misses 40% of action items and cannot run on the Swift 3.31.4 fallback. Gemma 4 12B is dominated on every axis. |
| **48 GB** | **Qwen3.6-35B-A3B** (93%, 1.2 s); Qwen3.8-27B (100%) as an opt-in "careful agent" | **Qwen3.6-35B-A3B**: recall 0.90, precision 0.95 to 1.00, 20 s TTFT at 30k | Qwen3.6-35B-A3B (adjusted P about 0.7), or Qwen3.8-27B in the background (adjusted P 0.85 to 0.92, about 350 s of LLM per hour of meeting) | 35B-A3B peak 23.6 GB at 30k. The 27B (22.5 GB) cannot be resident alongside it on 48 GB, so offer it as a switchable model, not a second resident. |

Report 05's tier table (Qwen3.5-4B / Qwen3.5-9B / Qwen3.6-35B-A3B with Qwen3.8-27B as the quality option) survives this test. Changes:

1. The 27B is a quality option for **agent and graph extraction**, not for live meeting summaries, because it needs about 2.5 minutes before the first token on a 1.5-hour meeting.
2. Gemma 4 26B-A4B deserves a slot as the 32 GB agent alternative once a Swift build with Gemma 4 MoE support (3.33+) is in place.
3. Gemma 4 12B should be dropped from the alternates.

---

## 5. Conflicts between earlier reports, resolved where these measurements apply

| Topic | Earlier claims | Measured here | Resolution |
|---|---|---|---|
| Why ASR goes on the ANE (04, 09, 12) | "Core ML/ANE is faster" (04 TL;DR) vs "GPU about equal" (04 verification) vs 40/53 ms and 80/77 ms (09) | Solo GPU is as fast or faster (1.40 vs 1.53 s per 610 s clip). GPU-ASR cuts LLM decode 57 to 70% and doubles TTFT; ANE-ASR costs 3 to 16% decode and 4 to 24% TTFT | **ANE, because of GPU isolation, not speed** (H). |
| mlx-swift-lm vs Python (05 and its verification) | parity (one 3-trial run) vs a 1.75x Swift decode deficit | 3.31.4: parity for dense models; MoE decode 11 to 18% slower in Swift | Parity is real for dense models; the MoE gap is real but small on M4 Max. Re-measure on 3.33. |
| Toolchain (04, 05, 08, 09) | 0.31.4 pin as a fallback; Xcode 27.2 path | 3.31.4 + 0.31.4 build on Xcode 26.0.1 / Swift 6.2 and run Qwen3.5/3.6/3.8 and Gemma 4 12B, but **not Gemma 4 26B-A4B (MoE)**, and lack 3.32+ guided generation | Supports 08: the 0.31.4 pin is only a stopgap. Upgrade to Xcode 27.x and mlx-swift-lm 3.33 before choosing Gemma 4 MoE or using `MLXGuidedGeneration`. |
| Meeting length in tokens (05 §0 item 10) | "a 2-hour meeting (~24k tokens)" | ICSI: about 795k words over about 72 h ([LDC2004T04](https://catalog.ldc.upenn.edu/LDC2004T04)); 1.5 to 1.7 tokens per word with speaker labels | **17k to 19k tokens per hour; 33k to 37k for 2 hours** (H for the arithmetic, M for the corpus figures). Size KV, timeouts and chunking for at least 40k. |
| "At most 8 tools" (06) | needed for small-model accuracy | 22 tools did not lower Qwen accuracy on 30 tasks; added 0.7 to 5 s; destabilized Gemma's format | Keep the router, for latency and format stability; the accuracy case is untested at MCP scale. |
| Structural tags (06 §A6) | constrain only tool spans with XGrammar structural tags | no accuracy gain for Qwen; Gemma broke (parser mismatch, thought channel, whitespace) | Default to native unconstrained calls plus strict validation. Enable tags per dialect only with `max_whitespace_cnt`, `reasoning="auto"` for Gemma 4, and a parser that accepts everything the grammar allows. |
| Dates in extraction (06 §B stage 3) | "relative dates are resolved in Swift" | LLM ISO dates wrong 6 to 48% for action items, wrong year in 61% of January to March dates | Confirmed and strengthened: ask the model for the verbatim phrase only and resolve it in Swift. |

The remaining conflicts in the task list (hotkey taps, insertion order, permissions, pre-roll, process isolation, cleanup model, Screen Recording, long-form meeting ASR, streaming license, Fluid Speech Pro, storage) are outside what this spike measured.

---

## 6. Design changes for Halo (from this evaluation)

1. **Provenance guard for side-effecting tools.** Before any T2+ call (`send_email`, `calendar_create`, `update_action_item`), check that every email, id and URL in the arguments appears in the user's turn or an earlier tool result. Otherwise, block and ask. This is the most common failure for the Qwen models, and it is invisible to schema validation. (H for the failure; M for the fix)
2. **Prefix-cache system prompt plus tool schemas per tool set.** Order tools as stable core first, routed MCP tools after. Estimated to cut median turns by 0.5 to 4.4 s (L).
3. **Tool-call constraints off by default.** If enabled: `max_whitespace_cnt` (1 to 2), `reasoning="auto"` for Gemma 4, and a whitespace-tolerant `.gemma4` parser. Add an S2 regression test that compares constrained and free mode for every supported dialect.
4. **JSON-schema constraint on for whole-object outputs** (meeting notes, S4 extraction). It costs little and prevents the corrupt-JSON failure (Gemma 26B, 6/20 without it).
5. **Meeting-notes schema:** keep `due_phrase` verbatim and drop `due_date` from the LLM output. Resolve the date in Swift against the meeting date. Allow `owner: null` and show "Unassigned" in the UI. Cap `decisions` at about 5 and require a short quote for each, to curb decision inflation.
6. **Graph facts:** accept automatically only facts whose subject and object resolve to existing entities and whose predicate is in a reduced high-precision set (`WORKS_AT`, `HAS_ROLE`, `REPORTS_TO`, `ASSIGNED_TO`, `DUE_ON`, `LOCATED_IN`). Everything else goes to the review inbox. Re-measure S4 with the reduced set.
7. **MLX memory hygiene in Swift:** `Memory.cacheLimit` set to 256 MB to 1 GB at launch, `Memory.clearCache()` after long prompts, and `prefillStepSize` 512 on 16 GB Macs.
8. **Meeting summaries on 48 GB use the MoE model.** The dense 27B's TTFT (100 to 150 s) belongs in background jobs only.
9. **Keep ASR on the ANE and never let a user setting move it to the GPU while an LLM job can run.** If a GPU ASR path exists (for example for unsupported models), pause or deprioritize LLM work while it runs.

---

## 7. Threats to validity

- **Small suites.** 30 S2 tasks, 3 meetings and 20 S4 documents. One task is 3.3 points of S2 success. Treat differences of 1 or 2 tasks as noise (M).
- **Author-built gold and author audit.** The S4 labels, the planted meeting items and the false-positive audit are one person's judgment. The meeting fillers are real speech, but the planted segments are scripted and cleaner than real speech.
- **Greedy decoding with thinking off.** Vendors recommend sampling, and thinking mode may change both accuracy and latency, especially for the 27B. Neither was tested.
- **Shared machine.** GPU contamination was measured and filtered, but CPU and ANE contention were not. The 4B and 9B S2 latencies are not contamination-checked.
- **ASR load.** Saturating back-to-back transcription is not a live stream; it bounds the interference from above.
- **Python proxy.** Quality was measured with mlx-lm's templates and parsers. mlx-swift-lm's `ToolCallProcessor` and vendored XGrammar may differ, especially for Gemma 4.
- **Quantization.** Plain mlx-community 4-bit. Google's QAT 4-bit Gemma variants may fix the corrupt-token JSON failures.

---

## 8. Lines to mirror in CLAUDE.md / README

The project wants a CLAUDE.md and README that are always current. These lines are written to be copied verbatim; this spike did not edit those files.

- Model defaults (MLX 4-bit): 16 GB `mlx-community/Qwen3.5-4B-MLX-4bit`; 32 GB `mlx-community/Qwen3.5-9B-4bit`; 48 GB `mlx-community/Qwen3.6-35B-A3B-4bit`; opt-in careful agent `mlx-community/Qwen3.8-27B-4bit` (not for live summaries). Evidence: `docs/research/gap-local-llm-agent-summary-eval.md`.
- Swift MLX: set `Memory.cacheLimit` (256 MB to 1 GB) at launch and `Memory.clearCache()` after long prompts; without it a 22k-token prompt grew the buffer cache to 16 to 28 GB and swapped.
- Tool calls: native unconstrained calls plus strict schema validation by default; a provenance check blocks emails, ids and URLs in write calls that did not come from the user or an earlier tool result.
- XGrammar structural tags only with `max_whitespace_cnt` set, `reasoning="auto"` for Gemma 4, and a whitespace-tolerant parser; JSON-schema constraints stay on for meeting notes and graph extraction.
- LLM outputs carry dates as verbatim phrases; Swift resolves them against the meeting or episode date.
- ASR runs on the ANE to isolate the GPU for the LLM (GPU-ASR measured at -57 to -70% LLM decode).
- Size meeting prompts for about 18k tokens per hour (about 37k for 2 hours).

---

## 9. Reproduction

Everything is in the session scratch directory `/private/tmp/claude-501/-Users-cameronkeith--paradev-projects-notwsprflow/a7855bd6-8353-4468-90d0-3370ca59e796/scratchpad/bench/gap-local-llm-agent-summary-eval/`. It is not committed, and model weights were deleted after use.

- `scripts/engine.py`: mlx-lm wrapper, XGrammar logits processor, KV reuse, GPU-contamination probes.
- `scripts/s2_tasks.py`, `scripts/s2_run.py`: S2.
- `scripts/build_meetings.py`, `scripts/summ_run.py`, `scripts/summ_score.py`, `scripts/summ_items.py`: meeting notes.
- `scripts/s4_docs.py`, `scripts/s4_run.py`, `scripts/s4_score.py`, `results/s4_fp_audit.json`: S4.
- `scripts/perf_clean.py`, `scripts/pyb.py`, `swiftsrc/swiftbench/` (Package.swift + `main.swift`), `swiftbin/swiftbench`: performance and the Swift twin.
- `scripts/aggregate.py`, writing `results/aggregate.md`: every table above.
- Raw outputs: `results/*.jsonl`, `results/perfc_*.json`. Logs: `logs/`.

---

## Sources

- Report 06 (spikes S2 and S4, tool list, extraction schema): `docs/research/06-agent-graph.md` §A5, §A6, §B, §C.
- Report 05 (tier defaults, 2-hour token estimate, Swift parity claim): `docs/research/05-local-llm-hf.md` §0, §11.
- Epoch AI rates BFCL "Flawed" (review dated 2026-09-10; defects in 24 of 50 sampled tasks): <https://epoch.ai/benchmarks/berkeley-function-calling-leaderboard/review>.
- mlx-swift-lm issue #124 (MoE speed gap; open; 1.75x decode gap on M1 Ultra on 2026-03-21; parity on M4 Max on 2026-05-01): <https://github.com/ml-explore/mlx-swift-lm/issues/124>.
- mlx-swift-examples `Memory.cacheLimit` usage: <https://github.com/ml-explore/mlx-swift-examples/blob/main/Applications/LLMEval/README.md>.
- XGrammar 0.2.9: `xgrammar/builtin_structural_tag.py` (`get_model_structural_tag`, `qwen_3_5` and `gemma_4` builders, `max_whitespace_cnt` docstring) and `xgrammar/contrib/mlxlm.py`, read from the installed wheel (PyPI 2026-11-09).
- mlx-lm 0.32.2: `mlx_lm/tool_parsers/gemma4.py` (key-quoting regex) and `mlx_lm/generate.py` (`prefill_step_size=2048`, `mx.clear_cache()` per chunk), read from the installed wheel.
- mlx-swift-lm 3.31.4: `Libraries/MLXLMCommon/Evaluate.swift` (`prefillStepSize: Int = 512`) and `ModelFactory.swift` (`loadContainer(from:using:)`), read from the git tag.
- QMSum (Zhong et al., NAACL 2021): <https://arxiv.org/abs/2104.05938>, <https://github.com/Yale-LILY/QMSum> (MIT).
- ICSI Meeting Corpus licence (CC BY 4.0): <https://groups.inf.ed.ac.uk/ami/icsi/index.shtml>. Size (about 72 h, about 795k words): <https://catalog.ldc.upenn.edu/LDC2004T04> and Janin et al., ICASSP 2003 <https://www1.icsi.berkeley.edu/ftp/pub/speech/papers/icassp03-janin.pdf>.
- "Let Me Speak Freely?" (Tam et al., EMNLP 2024 Industry): <https://arxiv.org/abs/2408.02442>.
- HF model metadata (sizes, revisions, licenses, dates): `https://huggingface.co/api/models/<repo>?blobs=true`, queried 2026-11-30.
