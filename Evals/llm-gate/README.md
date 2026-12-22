# Halo's language model gate fixtures (`gateVersion 1`)

These files are the inputs of Halo's Swift gate runner, which `make catalog` runs on a maintainer's Mac to fill `App/Resources/ModelCatalog.json` (add-llm-service D15). The runner is the Debug-only `GateRunner` in `Packages/HaloML/Sources/HaloLLMEngine/`; it reads this directory from the path given by `-HaloGateFixtures`. The files are never bundled into the app or a service.

The tasks and meetings are public: anyone can read them, so a model could in principle be tuned to them. Scores are evidence for ranking Halo's own catalog, not a benchmark.

## Provenance

The original research scripts (the S2 tool-calling suite and the T1 meeting) were deleted with the research scratch directory. Everything here was re-authored for Halo on 2026-12-06 from the published task descriptions:

- The Ask tasks follow the S2 design in `docs/research/gap-local-llm-agent-summary-eval.md` section 2.1: 12 single calls (S01 to S12), 8 chains where a later argument comes from an earlier result (C01 to C08), 5 refusals or turns that need no call (R01 to R05) and 5 distractors with confusable tools (D01 to D05). The device set is the 11 task ids named in `docs/research/gap-hf-model-swap-qualification.md` section 4.3 (S03, S05, S06, S11, C03, C04, C05, R01, R02, D01, D03); the reference set is the other 19. The ids are disjoint and `Scripts/catalog-lint.py` checks it.
- The meetings follow `gap-local-llm-agent-summary-eval.md` section 2.2, but the transcripts are synthetic and written for Halo, not QMSum, AMI or ICSI text. Each has 6 planted action items (an explicit date, a relative date, one reassigned mid-conversation, one with no owner, one self-assigned by the meeting lead, one with no due date), 3 decoys (a rejected proposal, a hypothetical, work already done) and 3 checkable facts, spread from the start to the end of the meeting. Filler speech has no commitment language, so the planted items are the only commitments.

Because the fixtures are new, `gateVersion 1` scores are not comparable with the research numbers.

## Files

| File | What it holds |
|---|---|
| `tools.json` | 22 tools as flat JSON schemas with `additionalProperties: false`, in the order the chat template renders them; `core` lists the 5 tools every task offers and `sideEffecting` the tools whose duplicate calls fail a task |
| `world.json` | The deterministic mock world: the first rule whose `when` arguments match a call answers it (strings match when the argument contains them, ignoring case); else the tool's default; else an empty result list. Today is Tuesday 2026-12-01, 09:00 |
| `ask-device.json` | 11 device tasks (`ask-device-1`) |
| `ask-reference.json` | 19 reference tasks (`ask-reference-1`) |
| `notes-device.json` | The device meeting (`notes-device-1`): a hardware team's weekly, 8,552 prompt tokens on the Qwen3.5 tokenizer with the notes prompt |
| `notes-reference.json` | The reference meeting (`notes-reference-1`): a conference planning committee, 7,968 prompt tokens |

The latency bench (`make llm-latency`, `LatencyBench.swift`) reads the same files: its prompts come from the device meeting and its Ask turn is task C05. `latency.py` runs it and compares two builds; with `--no-keep` the service, or B in `compare`, sends the `ttft` scenarios without a count of removals, so they keep no prompt state. Each line also names the GPU operations per command buffer in effect (`operationsPerBuffer`, absent where MLX keeps its own 40 or 50), and `load` the longest single mapping of a weight (`longestMapMs`), which a key press may wait for. It scores nothing.

A task lists the tools offered beside the core tools (at most 8 in all), the calls that must occur in order with their key arguments, forbidden tools, facts the final answer must contain, or `noCalls` for a refusal. A meeting lists each planted item's owner, due phrase and the phrases a predicted task must contain to match it.

## Bars (D15)

- Ask, device set: at least 7 of 11 tasks, at least 90% of calls valid (parsed by mlx-swift-lm's parser for the model's dialect, a declared tool, arguments that pass the schema), no empty final answer after a tool result, no reasoning or template text in a final answer. Up to 4 model steps per task.
- Notes, device meeting: one JSON object with exactly `summary`, `decisions` and `action_items` (each item exactly `task`, `owner`, `due_phrase`), recall at least two thirds (4 of 6), strict precision at least 0.75, no decoy. A decoy in the reference meeting is recorded as a named limit.

The reference sets have no bar; their scores order the ranking (notes F1, then the Ask score) and mark ties by overlapping 90% Wilson intervals.

Changing any file here, a prompt in `GateProbes.swift` or a bar means a new `gateVersion` (or `promptVersion`) in `HaloCore`'s `ModelCatalog`, and a new `make catalog` run.
