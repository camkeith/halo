# Change: upgrade-llm-engine

## Why

Halo's language model engine (mlx-swift 0.31.4, mlx-swift-lm 3.31.4) cannot run two models Halo wants: Qwen4-35B-A3B (`qwen4_moe`) and EmbeddingGemma 2. Both need newer libraries. Qwen4 also keeps 11.5 GB of its 31.3 GB 4-bit text build in n-gram lookup tables, which would waste that much memory if Halo read them like other weights.

## What Changes

- Pin mlx-swift 0.33.1 and mlx-swift-lm to a commit on its main branch, and swift-jinja 3.3.0, the first release that parses Qwen4's chat template (design D1).
- Halo's loader uses the library's new checkpoint and model preparation steps (D2) and leaves lookup tables in their weight file (D3). Admission, the memory geometry and the reported peak leave those tables out.
- The MLX scheduler and allocator backport is retired, because the pinned MLX contains both fixes. The build still verifies the pinned sources and what the compiler read (D4).
- The Debug gate runner and latency bench accept a model the registry does not pin (`-HaloGateSpec`).

## Out of scope

- Adding Qwen4-35B-A3B or EmbeddingGemma 2 to the registry, the catalog or the app. Each needs its own product decision.
- Regenerating `App/Resources/ModelCatalog.json`. `make lint` fails on the catalog's engine versions until `make catalog` has run on this engine.
- The repository's Xcode pin. mlx-swift 0.33 needs swift-tools 6.3, so this change builds only with Xcode 27 and lands after that upgrade.

## Impact

- Affected specs: `llm-service`, `build-system`.
- Affected code: `Packages/HaloML` (manifest, loader, step runner, gate runner, bench), `HaloCore`'s `EngineVersion`, the MLX build scripts, `Scripts/catalog-lint.py`, the third-party notices.
