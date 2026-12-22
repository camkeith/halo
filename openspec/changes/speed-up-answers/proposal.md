# Proposal: speed-up-answers

## Why

The owner asked on 2026-12-07: "should i use kv caching and other optimizations?", approved bigger test sets ("yes do the plan"), and asked for our own MLX builds "if it is promising". On 2026-12-19 this is where it stands:

- Every Ask request reads its whole prompt again from the first token. One reply is one request today, so that costs little. With tools (`agent-tools`) one reply is up to six requests that repeat everything before them, and on a small Mac most of the wait would be reading the same text again.
- The first question after Halo opens waits for the model to load: 5 to 6 seconds to the first word on the owner's M4 Max with Qwen4, most of it loading.
- Four branches (`perf/llm-latency` and its 16, 32 and 48 GB copies) hold measured speedups that were paused, never reviewed and never merged. Part of the work is uncommitted.
- The gate that tests models has 30 questions and 2 meetings. Bigger sets are ready and unused: 104 questions, 108 tool tasks (78 of them new) and 25 real meetings, of which 24 can be used (design D10).

## What changes

Four slices. Each merges and is useful alone.

1. **Load while you type.** When a draft starts in Ask or Quick Ask, Halo loads the model the reply will use.
2. **Continue from what was already read.** The service keeps the state after the last Ask prompt and after the part two prompts shared. The next request starts there. A latency bench (`make llm-latency`) comes with it.
3. **Cheaper steps.** The next decode step is built while the GPU runs this one, release builds stop running MLX's debug checks, weights are mapped for the GPU during the load, and Macs below 24 GiB use less memory while reading a prompt.
4. **Bigger test sets.** Gate version 2 with grounded questions, tool tasks and real meetings, and a new catalog measured on it.

**Our own MLX builds: not now.** The engine now runs Qwen4 itself, checked community builds exist for every tier, and the better recipes show no gain at 35B and about 2 points on the small models by their authors' own numbers (design D12). Publishing stays the owner's step.

## What the owner will notice

- The first answer of the day starts sooner, by up to the load time.
- With tools, later steps of a reply start in a fraction of a second instead of one to two seconds (measured on the M4 Max with Qwen3.5-9B).
- Writing is about 7% faster on Qwen3.5-9B. For Qwen3.5-4B the saved runs do not prove a gain; slice 3 measures it and drops the part there if there is none.
- Plain questions without tools gain little from slice 2. That is stated here so nobody expects more.
- Answers should not change. Every speedup is checked to give the same tokens as before on real models, and is dropped if it does not (design D3).

## Out of scope

Speculative decoding (DFlash, MTP, word lookup), compressed or on-disk caches, reuse for meeting summaries and other background work, changed tier picks, a settings row, quantizing or publishing models. Reasons are in design D11 and D12.

## Impact

- Code: `HaloLLMEngine`, two small hooks in `App/Ask` and their wiring in `AppDelegate`, the Makefile and release scripts, `Evals/llm-gate`, `ModelCatalog`.
- No table, no migration, no dependency, no shortcut, no network call.
- Privacy Policy: one addition to the Ask paragraph and one line in its list of what is kept (five minutes, in memory).
- Needs `feature/engine-qwen4` merged first. Slice 2 of `agent-tools` needs slices 1 and 2 of this change; its slice 1 does not.
