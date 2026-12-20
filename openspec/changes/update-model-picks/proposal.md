# Change: update-model-picks

## Why

Halo's recommended language models date from synthesis D10. Newer open models score higher on Artificial Analysis, and the new engine (upgrade-llm-engine) runs one of them, Qwen4-35B-A3B. The owner wants each Mac to get the best model its memory holds.

## What Changes

- 48 GB and up: Qwen4-35B-A3B, 4-bit, instead of Qwen3.6-35B-A3B.
- 24 GB and 32 GB: unchanged (Qwen3.5-9B). On 32 GB, Qwen4-35B-A3B with 3-bit experts can be installed by hand (design D1).
- 16 GB and 8 GB: unchanged (Qwen3.5-4B). Nothing tested beats it there within memory.
- Qwen3.6-35B-A3B stays in the registry: it can still be installed, and an installed copy keeps working and stays selected.
- A prefill step's lookup table rows are read from disk before the step's GPU work starts (design D2).
- `make catalog` takes `MODELS=<folder>`, and the catalog is rebuilt on the new engine.

## Out of scope

- A MiniCPM5 port, which was written, tested and dropped (design D3).
- Thinking. Halo keeps it off, so the recommended model is judged with it off.
- The website, which still names Qwen3.5-9B in its demonstrations.

## Impact

- Affected specs: `llm-service`, `model-catalog`, `model-store`.
- Affected code: `HaloCore` (registry, tiers, Ask admission), `HaloML` (step runner, generator, calibration, gate runner, bench), the bundled catalog, Settings fixtures, the Terms, LICENSING.md and the docs.
