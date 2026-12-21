# Change: reuse-prompt-prefix

## Why

An Ask turn with tools is several model requests. Each one repeats the whole prompt of the one before it and adds a little, yet `HaloLLM.xpc` prefilled every prompt from the first token. On an M4 Max, the second to fourth step of a turn each waited about 2 s for a first token from Qwen3.5-9B.

## What Changes

- An Ask request starts from the cache of an earlier one when its prompt repeats it: the whole last prompt, or the part that two prompts had in common, such as the system prompt and the tools (design D1, D2).
- The kept caches are copies in memory. They count in admission, and they go when memory is short, on a memory warning and with the model (D3).
- The decode loop builds the next step while the GPU computes the current one, without submitting it early (D4).
- The latency bench also times the next two questions after a turn, and reports how many prompt tokens were reused.

## Out of scope

- Keeping a cache on disk or across a model unload.
- Reuse for notes, rewrites and background work.
- Submitting GPU work ahead of a step boundary, and speculative decoding (D5).

## Impact

- Affected specs: `llm-service`.
- Affected code: `Packages/HaloML` (`PromptPrefix`, `Generator`, `MLXResidentModel`, `ModelManager`, `LatencyBench`).
