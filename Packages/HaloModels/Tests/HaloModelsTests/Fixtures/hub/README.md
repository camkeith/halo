# Hugging Face replies

What Hugging Face served on **2026-12-21**, so the review is tested against what repositories look like and not only
against replies written for a test. No file here names a person.

| File | Address | Why it is here |
|---|---|---|
| `qwen3-4b.json` | `/api/models/mlx-community/Qwen3-4B-4bit?blobs=true` | an ordinary mlx-lm conversion with `quantization` and `quantization_config` |
| `gemma3-1b.json` | `/api/models/mlx-community/gemma-3-1b-it-4bit?blobs=true` | a text-only Gemma 3 with a `tokenizer_config.json` over 1 MB, and its own license |
| `lfm25-1b.json` | `/api/models/lmstudio-community/LFM2.5-1.2B-Instruct-MLX-4bit?blobs=true` | another publisher: license `other` with a name, `chat_template.jinja`, and a `tokenizer.json` outside LFS |
| `gated.json` | `/api/models/meta-llama/Llama-3.2-3B-Instruct?blobs=true` | a gated model: status 200 with `gated` as a word |
| `*-config.json` | `/<repository>/resolve/<commit>/config.json` | the file whole, unedited |

The API replies are trimmed to the keys the review reads: `id`, `private`, `gated`, `sha`, the license keys of
`cardData`, and each file's name, size and LFS digest (`gated.json` keeps one file). The other settings files are not
stored here: the test serves a stand-in with the listed size.

Statuses read on the same day, without an account:

| Request | Answer |
|---|---|
| `/api/models/<name that does not exist>` | 401, `Invalid username or password.` |
| `/api/models/<gated model>` | 200, `gated` is `"manual"` |
| `/api/models/<old or short name of a model>` | 307 to the current name |
| `/<repository>/resolve/<commit>/config.json` | 307 to `/api/resolve-cache/models/...` on huggingface.co, a relative `Location`, then 200 |
| `/<gated model>/resolve/main/config.json` | 401 |
| `/api/models?filter=mlx&search=...&limit=...` | 200 with a `Link` header whose `rel="next"` address holds a `cursor` |
