# Model configurations

`config.json` as Hugging Face served it on **2026-12-21**, read from
`https://huggingface.co/<repository>/resolve/<commit>/config.json`. Each is the file whole, unedited, so the numbers
`AddedModelTests` checks are the real ones. No file here names a person.

| File | Repository | Commit | Why it is here |
|---|---|---|---|
| `qwen35-4b.json` | `mlx-community/Qwen3.5-4B-MLX-4bit` | `32f3e8ecf65426fc3306969496342d504bfa13f3` | Halo's 16 GB default: the KV figure must equal the catalog's |
| `qwen35-9b.json` | `mlx-community/Qwen3.5-9B-4bit` | `8b2b98c00a6b4d291155e4890773ca8f769aee53` | Halo's 32 GB default, same check |
| `qwen36-35b-a3b.json` | `mlx-community/Qwen3.6-35B-A3B-4bit` | `38740b847e4cb78f352aba30aa41c76e08e6eb46` | a mixture of experts: `num_experts` 256, hybrid attention |
| `qwen3-4b.json` | `mlx-community/Qwen3-4B-4bit` | `4dcb3d101c2a062e5c1d4bb173588c54ea6c4d25` | an ordinary mlx-lm conversion: `quantization` beside `quantization_config` |
| `gemma3-text-1b.json` | `mlx-community/gemma-3-1b-it-4bit` | `main` on 2026-12-21 | a text-only Gemma 3, which states its head counts |
| `gemma3-4b-multimodal.json` | `mlx-community/gemma-3-4b-it-4bit` | `93724907d4ed1745d2fe50baadf3b0b01a65abf2` | a multimodal Gemma 3, whose `text_config` states no head counts, so Halo cannot size it |

The file sizes of the three Qwen configurations equal the sizes `ModelRegistry` pins for them, which is one more
check that these are the pinned revisions.
