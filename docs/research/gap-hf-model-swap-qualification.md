# Gap research: qualifying an arbitrary Hugging Face model for a Halo role, with the Swift stack in the loop

Research date: 2026-12-01. Scope: when a user swaps an arbitrary Hugging Face (HF) LLM into one of Halo's roles (agent with tools, meeting notes and action items, graph extraction, dictation cleanup), which failures appear in Halo's real Swift stack, and which automated on-device check of about 1 to 3 minutes catches them before Halo marks the model usable for that role. Also two decisions: what "swap the cleanup model" means, and whether a local OpenAI-compatible endpoint (LM Studio, Ollama, oMLX) is a supported swap target.

Confidence legend: **(H)** measured here, or read directly from source code, release metadata or vendor docs; **(M)** measured with a named confound, or one credible secondary source; **(L)** estimate or extrapolation. Vendor claims are labeled as such. Every version below carries its release date.

---

## TL;DR

1. **A metadata check before download (report 05 §6.3) is not enough; Halo needs a post-download, per-role gate, and its static half is nearly free (H).** Across 40 laptop-sized instruct models (2024-07 to 2026-11 bases, 37 of them from 2025 to 2026), a sub-2-second static pass in Swift found at least one disqualifying or must-fix problem in **20 of 40** on the MLX path, and in **34 of 40** once the GGUF path's dialect and BOS problems are counted. The dynamic probes then caught the failures that static checks cannot see (wrong tool arguments, invented identifiers, reasoning running out the token budget, empty answers, meaning changes in cleanup).
2. **I tested the real Swift code, not Python stand-ins (H for method).** mlx-swift-lm 3.33.0 (2026-11-17) cannot be built on this Mac's Swift 6.2, so I compiled its pure-Swift tool-call, reasoning and stop-handling sources verbatim, linked swift-transformers 1.4.0 (2026-11-02) and swift-jinja 3.2.1 (2026-11-17), and used Python mlx-lm only for the forward pass. Swift renders the prompt, Swift sets the stop tokens, and Swift parses the output.
3. **swift-jinja renders all 39 comparable templates token-identically to Python, with one systematic defect: it sorts dictionary keys (H).** Tool schemas therefore reach 26 of 29 tool-capable templates alphabetized (gpt-oss sees `body, subject, to` instead of `to, subject, body`). On all 30 S2 tasks with Qwen3.5-4B this changed 12 of 30 first-step generations but no tool calls and not the score (25/30 either way). Fix: pass ordered `Jinja.Value`s.
4. **10 of 40 templates never show the model the tools Halo passes (H).** They are the Phi-4 family, SmolLM3 (`xml_tools`), Gemma 3, both DeepSeek-R1 distills, and the `mlx-community` conversions of Hermes-3-Llama-3.2-3B and Mistral-Small-3.2. Phi-4-mini and SmolLM3 then scored **2/11** on the agent probe, passing only the tasks that need no tool. Only a render check can see this.
5. **Thinking control is the largest Swift-specific gap (H).** mlx-swift-lm splits and toggles reasoning only for models with a declared `ReasoningConfig`. **9 of 40** think in ways it does not handle: GLM-4.7-Flash, Granite 4.2, SmolLM3, LFM2.5-24B-A2B, Ministral 3 Reasoning, two Phi-4 reasoning models, Hermes 4 (wrong knob), and Qwen3-4B-Thinking-2507 (toggle ignored). Measured on Granite 4.2 8B: visible reasoning in "reply OK", **0/83 cleanup outputs** (every case ran out of tokens while reasoning) and 3 tool calls cut off mid-payload. Separately, Qwen3.5/3.6/3.8 think by default unless Halo sends `enable_thinking: false`; Qwen3.8 also throws on `reasoning_effort: "high"`.
6. **Tool-call dialects resolve on the MLX path but not on the GGUF path (H).** mlx-swift-lm 3.33.0 resolves a parser for 30 of 40 checkpoints. On the llama.cpp path, which has no `model_type`, Llama 3.x, gpt-oss, GLM-4-0414 and LFM2.5 lose their dialect. The Swift `GemmaFunctionParser` accepts the whitespace form that broke the eval's Python parser, so that Gemma 4 mismatch was Python-only. Phi-4's `<|tool_call|>`, fenced JSON and Mistral's older list form are never parsed and reach the user as text.
7. **Stop tokens and BOS (H).** The MLX stop set misses the turn end for Phi-4-mini-reasoning (`<|end|>` is not in its EOS list); measured, it answered `OK<|end|>` and then wrote a new `<|assistant|>` turn of its own until the token cap. llama.cpp's end-of-generation list covered all 40 GGUFs, but **15 of 40 GGUF templates start with BOS while llama.cpp also adds one**, so Halo must tokenize rendered templates with `add_special=false`.
8. **Guided generation (H).** Vocabulary detection matched XGrammar on 39 of 39 tokenizers. The vendored XGrammar is v0.1.30 (2026-01-17): it has no builtin model structural tags and no whitespace cap in the C shim, so the eval's constrained tool-span recipe is unavailable in Swift 3.33.0. The grammar applies from token 0, which suppresses a primed reasoning span. This rescued Granite 4.2's meeting notes (valid JSON with the schema, invalid without), but it also means reasoning models cannot think before answering when the schema is on.
9. **Context that fits (H for arithmetic, validated against the eval's measured peaks within 0.1 GiB).** On a 16 GB Mac, Halo's LLM budget is about 6 GiB. Dense 8B models fit under 7k tokens, dense 3B to 4B fit 22k to 33k, and only hybrid or sliding-window models (Qwen3.5-4B 75k, LFM2.5 128k, Granite 4.0-H 131k) reach the 40k a 2-hour meeting needs.
10. **Dynamic results on 11 models (Swift in the loop) (H).** Qwen3.5-4B, the 16 GB default, passed all four role probes; no other model passed more than two. The harness reproduced the eval's Python numbers for Qwen3.5-4B (S2 25/30 in both). gpt-oss-20b was the best agent (9/11, no invented identifiers) but failed notes and cleanup: under the JSON schema it slipped Harmony control tokens and its own reasoning into a JSON string that still parses, and its non-optional reasoning consumed 82 of 83 cleanup budgets. The failures that only generation reveals all appeared: invented email addresses (4 models), schema-violating arguments that mlx-swift-lm's default `.permissive` validation forwards (LFM2.5), a name in an email field and empty answers after 5 of 9 tool results (Gemma 4 E4B), a run past the turn end (Phi-4-mini-reasoning), wrong ISO due dates (no model got more than 1 of 2 to 4 right), and cleanup that obeys a dictated instruction (Ministral 3) or ignores corrections (LFM2.5, 1/14).
11. **A full four-role gate takes about 40 s for a 4B model on an idle M4 Max, 70 s for 9B, 3.5 min for a 27B dense, and 2.5 to 4 min for a 4B on base chips (L, from measured token volumes and the eval's clean throughput).** Gating one role at a time in the background keeps each step at 10 to 50 s on Max-class chips.
12. **Cleanup swap (decision, M):** the cleanup slot takes a *profile* (model plus prompt contract), not a bare repo. s1-mini's control-line contract is trained in and cannot be given to another model, nor can s1-mini take a generic prompt. A generic HF model may replace it only through Halo's generic-prompt profile and only if it passes the 83-case bar (at least 78/83 automatic, 13/14 corrections, no answered dictated instruction). Of the gated models, only Gemma 4 E4B (80) and Qwen3.5-4B (78) passed; every model under 4B and every model that thinks without a protocol failed.
13. **Local OpenAI-compatible endpoints (decision, M):** opt-in "external engine" for the agent, notes and graph roles only. Gate them with the same probes plus a loopback-only rule and a context-truncation canary, and never use them for cleanup. Measured: Ollama 0.40.16 at its documented sub-24-GiB default (4k) answered a 9.1k-token meeting prompt with HTTP 200, `prompt_tokens: 2050` and no error; it silently kept only the last 23%. Its local API can also serve cloud-run models unless `OLLAMA_NO_CLOUD=1` is set.

---

## 1. What was tested, and how

### 1.1 The Swift stack under test (all versions dated)

| Component | Version (date) | Role in Halo | How it was exercised here | Conf. |
|---|---|---|---|---|
| `ml-explore/mlx-swift-lm` | **3.33.0 (2026-11-17)**, latest tag; `main` checked through 2026-12-01 | model loading, tool-call format resolution, reasoning split, tool parsing (`ToolCallProcessor`), guided generation | `Libraries/MLXLMCommon/Tool/**` (14 files + 26 parsers), `ReasoningConfig`, `ReasoningEventEmitter`, `ReasoningDelimiterTokens`, `QwenReasoningProtocol`, `ChatConventionsRegistry`, `StopStringFilter`, `Tokenizer` copied **verbatim** into a Swift 6.2 module and compiled; 3 files left out (two prompt-cache restart rules and `ThinkingBudget.swift`, which import MLX) | H |
| `huggingface/swift-transformers` | 1.4.0 (2026-11-02) | tokenizer and `applyChatTemplate` (what `#huggingFaceTokenizerLoader` wraps) | linked unmodified | H |
| `huggingface/swift-jinja` | 3.2.1 (2026-11-17) | chat-template engine | linked unmodified; also used directly for GGUF templates | H |
| Vendored XGrammar in `MLXGuidedGeneration` | **v0.1.30** (PyPI 2026-01-17), per `Libraries/MLXCXGrammar/xgrammar/VERSION` | JSON-schema constrained decoding | proxied with Python `xgrammar==0.1.30`, `any_whitespace=True`, a single grammar stop token (the tokenizer EOS), stop when the matcher terminates, which is what `GuidedGenerationLoop` and `XGrammarBridge.swift` do | H for source, M for proxy |
| llama.cpp XCFramework | b12894 (2026-12-01); latest semver tag v1.1.0 (2026-11-26) | GGUF fallback | `build-xcframework.sh` read at b12894 (`LLAMA_BUILD_COMMON=OFF`: no Jinja, no chat parsers); `src/llama-arch.cpp` and `src/llama-vocab.cpp` read for architecture support, BOS defaults and the end-of-generation (EOG) token list; GGUF headers streamed from HF | H |
| Forward pass | Python `mlx` 0.32.5 (2026-11-25) + `mlx-lm` 0.32.2 (2026-10-16), greedy, prefill step 512 (mlx-swift-lm's default) | stand-in for mlx-swift's Metal kernels | prompts arrive as **token ids rendered by Swift**, stop on the **Swift stop set**, generated ids go **back to Swift** for decoding and parsing | M (see 1.2) |

### 1.2 Why a hybrid harness, and what it does and does not prove

The dev Mac has Xcode 26.0.1 / Swift 6.2 (macOS 26.1). mlx-swift 0.31.5 and later declare `swift-tools-version: 6.3`, so mlx-swift-lm 3.33.0 cannot be built here (agrees with reports 05 and gap-local-llm-agent-summary-eval). The toolchain upgrade the task assumes has not happened on this machine. Instead of falling back to Python parsers (the eval's stated threat to validity), I compiled the parts of mlx-swift-lm 3.33.0 that decide whether a swap works, which are pure Swift, and kept only the matrix math in Python:

```
Swift (swapcheck)                      Python (mlx-lm 0.32.2, forward pass only)
render: swift-transformers + swift-jinja  ->  token ids + stop ids + primed-reasoning flag
                                          ->  greedy generate, optional xgrammar 0.1.30 mask
decode: makeTokenStreamDecoder (3.33.0)   <-  generated token ids (+ final protocol stop token)
        -> reasoning / response / toolCall / rejectedToolCall events
```

- **Real Swift behavior (H):** template rendering, special-token handling, the EOS/stop set that `LLMModelFactory._load` builds (config `eos_token_id`, overridden by `generation_config.json`, plus the tokenizer EOS), tool-call format resolution (`ChatConventionsRegistry`, then `ToolCallFormat.resolved(forTokenizerDirectory:modelFormat:)`), the per-`model_type` format and reasoning declarations (mirrored from the 3.33.0 model files, listed in `swapcheck/Sources/swapcheck/main.swift`), the reasoning split, and tool parsing, including the cross-dialect recovery scanner.
- **Proxy (M):** logits. Python mlx and mlx-swift share the Metal kernels; the eval measured dense-model parity. The JSON-schema mask uses the same XGrammar version but not the Swift loop's fast-forward path.
- **Not exercised:** model loading in Swift (I checked the `model_type` registry and the 3.33.0 load-time EOS logic in source instead), `ChatSession` KV reuse, MTP drafting and the optional whitespace and closing-token biases in `GuidedGenerationLoop` (off by default).

### 1.3 The 40-model sweep

Metadata only (config, tokenizer, chat template, generation config; no weights) for 40 MLX repos across all requested families, plus the most-downloaded GGUF sibling of each base model. Families: Qwen3 2507 (3), Qwen3.5 (2), Qwen3.6 (2), Qwen3.8 (1), Gemma 3 (2), Gemma 4 (3), Llama 3.x (2), Llama 4 Scout (1), Ministral 3 (3), Mistral Small 3.2 (1), Phi-4 (3), GLM-4 0414 and 4.7-Flash (2), Granite 4.0/4.1/4.2 (3), SmolLM3 (1), gpt-oss-20b (1), LFM2.5 and LFM3 (3), DeepSeek-R1 distills (2), Hermes 3/4/4.3 (3), plus Microsoft Aion 2.3B (2026-11-18, the newest small instruct model found) and the cleanup default `superwhisper/s1-mini`. Base release dates run from 2024-07 (Llama 3.1, kept because it is still heavily downloaded) to 2026-11-18; 37 of 40 are 2025 to 2026 releases. Repo list with revisions: `scripts/models.json` and `meta/*/_info.json` (section 11).

Dynamic gate runs (weights downloaded, run, deleted) on 11 models chosen to cover every dialect and failure class: Qwen3.5-4B (`qwen3_5`, the 16 GB default), Gemma 4 E4B (`gemma4`), Ministral 3 3B (`mistral`), Granite 4.2 8B (`xml_function`, thinks without a Swift protocol), Llama 3.2 3B (`llama3`), Phi-4-mini (no dialect, tools invisible), SmolLM3 3B (tools invisible, thinks without a protocol), LFM2.5 1.2B (`lfm2` Pythonic), DeepSeek-R1-0528-Qwen3-8B (always-on reasoning, tools invisible; no cleanup run), Phi-4-mini-reasoning (stop-token miss; protocol probes only) and gpt-oss-20b (Harmony). GLM-4.7-Flash was queued but not run because the shared disk filled up, so its findings are static only.

### 1.4 Machine and contention

Apple M4 Max (16-core CPU, 40-core GPU), 48 GB, macOS 26.1 (25B78). Other agents shared the Mac throughout (load average 9 to 30; the shared disk fell to 2 GB free at one point). Greedy decoding makes the quality numbers independent of load, but every **time** in this report is an upper bound for an idle M4 Max (M). `recommendedMaxWorkingSetSize` on this Mac is 40,200,896,512 bytes (37.44 GiB, 78% of RAM) (H, `MTLDevice`).

---

## 2. Static checks across 40 models (no weights, no generation)

### 2.1 The full table

| Model (MLX repo) | Base release | Swift arch | llama.cpp arch | Tools reach prompt | Dialect MLX / GGUF | Template thinking knob | Swift reasoning protocol | Default prompt state | Turn end stops (MLX) | GGUF double BOS | Max ctx 16/32/48 GB |
|---|---|---|---|---|---|---|---|---|---|---|---|
| aion-2.3b (`Xylolabs/Aion-1.0-Instruct-2.3B-MLX-4bit`) | 2026-11-18 | **no** (aion_instruct) | aion | yes | **none** / **none** | none | none | plain | yes | no | 33k/33k/33k |
| gemma-3-12b (`mlx-community/gemma-3-12b-it-qat-4bit`) | 2025-03-01 | yes | gemma3 | **no** | **none** / **none** | none | none | plain | yes | **yes** | no/131k/131k |
| gemma-3-4b (`mlx-community/gemma-3-4b-it-qat-4bit`) | 2025-02-20 | yes | gemma3 | **no** | **none** / **none** | none | none | plain | yes | **yes** | 116k/131k/131k |
| gemma-4-12b (`mlx-community/gemma-4-12B-it-4bit`) | 2026-05-23 | yes | gemma4 | yes | gemma4 / gemma4 | enable_thinking | flag(enable_thinking, off) | plain | yes | **yes** | no/262k/262k |
| gemma-4-26b-a4b (`mlx-community/gemma-4-26b-a4b-it-4bit`) | 2026-03-11 | yes | gemma4 | yes | gemma4 / gemma4 | enable_thinking | flag(enable_thinking, off) | plain | yes | **yes** | no/262k/262k |
| gemma-4-e4b (`mlx-community/gemma-4-e4b-it-4bit`) | 2026-03-02 | yes | gemma4 | yes | gemma4 / gemma4 | enable_thinking | flag(enable_thinking, off) | plain | yes | **yes** | 7k/131k/131k |
| glm-4-9b-0414 (`mlx-community/GLM-4-9B-0414-4bit`) | 2025-04-07 | yes | glm4 | yes | glm4 / **none** | none | none | plain | yes | no | no/33k/33k |
| glm-4.7-flash (`mlx-community/GLM-4.7-Flash-4bit`) | 2026-01-19 | yes | deepseek2 | yes | glm4 / glm4 | enable_thinking | none | thinking primed | yes | no | no/43k/185k |
| gpt-oss-20b (`mlx-community/gpt-oss-20b-MXFP4-Q8`) | 2025-08-04 | yes | gpt-oss | yes | gpt_oss / **none** | reasoning_effort | Harmony channels | Harmony `analysis` channel | yes (Harmony stop ids) | no | no/131k/131k |
| granite-4.0-h-tiny (`mlx-community/granite-4.0-h-tiny-4bit`) | 2025-09-16 | yes | granitehybrid | yes | json / json | none | none | plain | yes | no | 131k/131k/131k |
| granite-4.1-8b (`mlx-community/granite-4.1-8b-4bit`) | 2026-04-06 | yes | granite | yes | json / json | none | none | plain | yes | no | <1k/105k/131k |
| granite-4.2-8b (`lmstudio-community/granite-4.2-8b-MLX-4bit`) | 2026-08-07 | yes | granite | yes | xml_function / xml_function | enable_thinking, reasoning_effort | none | thinking primed | yes | no | 2k/107k/131k |
| hermes-3-llama-3.2-3b (`mlx-community/Hermes-3-Llama-3.2-3B-4bit`) | 2024-12-03 | yes | llama | **no** | llama3 / **none** | none | none | plain | yes | no | 33k/131k/131k |
| hermes-4-14b (`mlx-community/Hermes-4-14B-4bit`) | 2025-08-30 | yes | qwen3 | yes | json / json | thinking | flag(enable_thinking, on) (wrong key) | plain | yes | no | no/41k/41k |
| hermes-4.3-36b (`alexcovo/Hermes-4.3-36B-mlx-4Bit`) | 2025-11-17 | **no** (seed_oss) | seed_oss | yes | json / json | thinking | none | plain | yes | no | no/2k/57k |
| lfm2.5-1.2b (`mlx-community/LFM2.5-1.2B-Instruct-4bit`) | 2026-01-06 | yes | lfm2 | yes | lfm2 / **none** | none | none | plain | yes | **yes** | 128k/128k/128k |
| lfm2.5-24b-a2b (`LiquidAI/LFM2.5-24B-A2B-MLX-4bit`) | 2026-10-12 | yes | lfm2moe | yes | lfm2 / **none** | none | none | thinking primed | yes | **yes** | no/131k/131k |
| lfm3-1.7b (`LiquidAI/LFM3-1.7B-MLX-4bit`) | 2026-10-23 | yes | lfm3 | yes | xml_function / xml_function | enable_thinking | flag(enable_thinking, on) | thinking primed | yes | no | 262k/262k/262k |
| llama-3.1-8b (`mlx-community/Llama-3.1-8B-Instruct-4bit`) | 2024-07-18 | yes | llama | yes | llama3 / **none** | none | none | plain | yes | **yes** | 6k/131k/131k |
| llama-3.2-3b (`mlx-community/Llama-3.2-3B-Instruct-4bit`) | 2024-09-18 | yes | llama | yes | llama3 / **none** | none | none | plain | yes | **yes** | 33k/131k/131k |
| llama-4-scout (`mlx-community/Llama-4-Scout-17B-16E-Instruct-4bit`) | 2025-04-02 | **no** (llama4) | llama4 | yes | **none** / **none** | none | none | plain | n/a | **yes** | no/no/no |
| ministral-3-14b-reasoning (`mlx-community/Ministral-3-14B-Reasoning-2512-4bit`) | 2025-10-31 | yes | mistral3 | yes | mistral / mistral | none | none | reasoning sys prompt | yes | **yes** | no/84k/172k |
| ministral-3-3b (`mlx-community/Ministral-3-3B-Instruct-2512-4bit`) | 2025-10-31 | yes | mistral3 | yes | mistral / mistral | none | none | plain | yes | **yes** | 26k/187k/262k |
| ministral-3-8b (`mlx-community/Ministral-3-8B-Instruct-2512-4bit`) | 2025-10-31 | yes | mistral3 | yes | mistral / mistral | none | none | plain | yes | **yes** | no/121k/224k |
| mistral-small-3.2 (`mlx-community/Mistral-Small-3.2-24B-Instruct-2506-4bit`) | 2025-06-19 | yes | llama | **no** | mistral / mistral | none | none | plain | yes | **yes** | no/51k/131k |
| phi-4-mini (`mlx-community/Phi-4-mini-instruct-4bit`) | 2025-02-19 | yes | phi3 | **no** | **none** / **none** | none | none | plain | yes | no | 26k/131k/131k |
| phi-4-mini-reasoning (`lmstudio-community/Phi-4-mini-reasoning-MLX-4bit`) | 2025-04-29 | yes | phi3 | **no** | **none** / **none** | none | none | plain | **no** | no | 26k/131k/131k |
| phi-4-reasoning-plus (`lmstudio-community/Phi-4-reasoning-plus-MLX-4bit`) | 2025-04-17 | yes | phi3 | **no** | **none** / **none** | none | none | plain | n/a | no | no/33k/33k |
| qwen3-30b-a3b-2507 (`lmstudio-community/Qwen3-30B-A3B-Instruct-2507-MLX-4bit`) | 2025-07-28 | yes | qwen3moe | yes | json / json | none | flag(enable_thinking, on) | plain | yes | no | no/42k/188k |
| qwen3-4b-2507 (`mlx-community/Qwen3-4B-Instruct-2507-4bit`) | 2025-08-05 | yes | qwen3 | yes | json / json | none | flag(enable_thinking, on) | plain | yes | no | 22k/139k/237k |
| qwen3-4b-thinking-2507 (`lmstudio-community/Qwen3-4B-Thinking-2507-MLX-4bit`) | 2025-08-05 | yes | qwen3 | yes | json / json | none | flag(enable_thinking, on) | thinking primed | yes | no | 22k/139k/237k |
| qwen3.5-4b (`mlx-community/Qwen3.5-4B-MLX-4bit`) | 2026-02-27 | yes | qwen35 | yes | qwen3_5 / xml_function | enable_thinking | flag(enable_thinking, on) | thinking primed | yes | no | 75k/262k/262k |
| qwen3.5-9b (`mlx-community/Qwen3.5-9B-4bit`) | 2026-02-27 | yes | qwen35 | yes | qwen3_5 / xml_function | enable_thinking | flag(enable_thinking, on) | thinking primed | yes | no | no/262k/262k |
| qwen3.6-27b (`mlx-community/Qwen3.6-27B-4bit`) | 2026-04-21 | yes | qwen35 | yes | qwen3_5 / xml_function | enable_thinking | flag(enable_thinking, on) | thinking primed | yes | no | no/81k/262k |
| qwen3.6-35b-a3b (`mlx-community/Qwen3.6-35B-A3B-4bit`) | 2026-04-15 | yes | qwen35moe | yes | qwen3_5 / xml_function | enable_thinking | flag(enable_thinking, on) | thinking primed | yes | no | no/26k/262k |
| qwen3.8-27b (`mlx-community/Qwen3.8-27B-4bit`) | 2026-08-05 | yes | qwen35 | yes | qwen3_5 / xml_function | enable_thinking, reasoning_effort (xhigh/medium/low) | flag(enable_thinking, on) | thinking primed, effort xhigh injected | yes | no | no/81k/262k |
| r1-0528-qwen3-8b (`mlx-community/DeepSeek-R1-0528-Qwen3-8B-4bit`) | 2025-05-29 | yes | qwen3 | **no** | **none** / **none** | none | alwaysOn | plain | yes | no | 5k/121k/131k |
| r1-distill-qwen-7b (`mlx-community/DeepSeek-R1-Distill-Qwen-7B-4bit`) | 2025-01-20 | yes | qwen2 | **no** | **none** / **none** | none | alwaysOn | thinking primed | yes | **yes** | 19k/131k/131k |
| s1-mini (`mlx-community/S1-mini-MLX-8bit`) | 2026-08-12 | yes | qwen3 | yes | json / json | enable_thinking | flag(enable_thinking, on) | plain | yes | no | 41k/41k/41k |
| smollm3-3b (`mlx-community/SmolLM3-3B-4bit`) | 2025-07-08 | yes | smollm3 | **no** | **none** / **none** | enable_thinking | none | `/think` in injected system prompt | yes | no | 53k/66k/66k |

Column notes: "Tools reach prompt" means the tool names appear in the prompt when tools are passed through the standard `tools` argument, which is the only way mlx-swift-lm passes them. "Dialect MLX" is what mlx-swift-lm 3.33.0 resolves; "GGUF" is what the same Swift code infers from the GGUF's embedded template alone, which is all the llama.cpp path has. "Default prompt state" is what the template renders when Halo passes no thinking preference. "Turn end stops (MLX)": whether the token that ends an assistant turn in the template is in the Swift stop set. "Max ctx" is the context that fits in Halo's LLM budget per RAM tier (section 2.8).

### 2.2 Architecture support

- **mlx-swift-lm 3.33.0 cannot load 3 of the 40** (H): `llama4` (Llama 4 Scout, which at 57 GiB of 4-bit weights does not fit 48 GB anyway), `seed_oss` (Hermes 4.3 36B) and `aion_instruct` (Microsoft Aion 2.3B, released 2026-11-18). Python mlx-lm 0.32.2 has `llama4` and `seed_oss`, which confirms report 05's "Swift lags Python" point.
- **llama.cpp b12894 supports 39 of 40** (H, `llama-arch.cpp`); only `aion` is missing. So Hermes 4.3 is reachable only through GGUF, and Aion through neither runtime two weeks after release.
- The check is a set lookup on `config.json` `model_type` (MLX) or `general.architecture` (GGUF) and belongs to report 05's metadata stage; it is listed here only because it gates everything below.

### 2.3 Chat templates: swift-jinja is faithful, except that it sorts every dictionary

I rendered 11 scenarios per model (system and user; tools; a full tool round trip with an assistant `tool_calls` message and a `tool` result; a multi-turn history; `enable_thinking` on and off; `reasoning_effort` low and high; `thinking` on and off) in Swift and in Python transformers 5.24.1 (jinja2), and compared **token ids**.

- **Without tools, all 39 comparable templates rendered token-identically in Swift and Python** (H). That includes the hardest 2026 templates: Qwen3.8 (`reasoning_effort` with `raise_exception`), Gemma 4 (channels, `<|"|>` strings), gpt-oss (Harmony, TypeScript-style tool signatures), GLM-4.7, Granite 4.2, Ministral 3 and SmolLM3. `strftime_now` and `raise_exception` exist in swift-jinja 3.2.1 (`Globals.swift`), so Llama 3.x, SmolLM3 and gpt-oss receive today's date (verified: "Today Date: 01 Dec 2026"). Llama 4 Scout was not compared because transformers 5.24.1 refuses its config (`attn_temperature_tuning` type check).
- **With tools, 26 of the 29 comparable tool-capable templates differed** (H); the three Gemma 4 templates matched because they sort schema keys themselves with `dictsort`. The cause is in swift-jinja `Value(any:)`: a Swift `[String: Any]` is converted with `dict.sorted(by: { $0.key < $1.key })` (`Sources/Jinja/Value.swift`), and mlx-swift-lm passes tool specs and tool-call arguments as Swift dictionaries. Every JSON object the template prints therefore comes out in alphabetical key order:
  - Qwen, GLM, Ministral and LFM see `{"function": {"description": ..., "name": ..., "parameters": {"additionalProperties": false, "properties": {"body": ..., "subject": ..., "to": ...}, "required": [...], "type": "object"}}, "type": "function"}` instead of the trained `{"type": "function", "function": {"name": ...}}`.
  - gpt-oss's TypeScript signature lists `body, subject, to` instead of the declared `to, subject, body`.
  - When I sorted the keys on the Python side too, **every render of the 39 comparable templates matched token for token** (H). The only other difference: DeepSeek-R1-0528's template concatenates tool-call `arguments` as a string; Python raises `TypeError`, while Swift silently prints a Python-style `{'name': 'Dana Whitfield'}` into the history.
  - Effect on accuracy, measured on all 30 S2 tasks with Qwen3.5-4B (Swift parsing in both arms): alphabetical order (Swift) scored **25/30**, declared order (Python render of the same messages) scored **25/30**, with identical tool-call sequences on all 30 tasks, although 12 of the 30 first-step generations differed token for token (H for this model; untested elsewhere). Treat it as a fidelity defect, not a measured accuracy loss.
  - Fix: swift-jinja keeps the order of a `Jinja.Value.object(OrderedDictionary)` it is handed (`case let value as Value: self = value`). Halo should build tool specs from MCP schemas with an order-preserving JSON parser and pass ordered `Value`s, keeping a plain-dictionary copy for `ToolSchemaValidator`.
- **Default system prompts.** With no system message, 6 templates inject their own: Ministral 3 (about 520 tokens, including the literal unformatted placeholder "the current date is {today}" and "knowledge cutoff 2023-10-01"), Ministral 3 Reasoning (a long "HOW YOU SHOULD THINK" prompt), Qwen3.8 ("Reasoning effort is set to xhigh"), SmolLM3 (metadata with reasoning mode `/think`), Phi-4-reasoning-plus (about 230 tokens) and gpt-oss (Harmony system header). Halo should always send its own system message with the local date.

### 2.4 Tools that never reach the model

**10 of 40 templates drop tools passed through the standard `tools` argument** (H; the tool names do not appear in the rendered prompt): Gemma 3 4B and 12B (no tool support; the template also raises on a `tool` message), Phi-4-mini-instruct (expects a JSON string in `messages[0]["tools"]`), Phi-4-mini-reasoning, Phi-4-reasoning-plus, SmolLM3 (expects `xml_tools` or `python_tools`), both DeepSeek-R1 distills, the `mlx-community` Hermes-3-Llama-3.2-3B conversion and the `mlx-community` Mistral-Small-3.2-24B-2506 conversion (whose template has no `[AVAILABLE_TOOLS]` and raises on a `tool` message). In the gate, models in this class scored only the "no tool needed" tasks (section 3). The model never sees the tools, so nothing downstream can catch this; only a render check can.

### 2.5 Tool-call dialects: resolution and parsing

**Resolution.** On the MLX path, 30 of 40 resolve a parser (H). Precedence in 3.33.0: an explicit configuration value, then a registered `ChatConventionsResolving` (only `DeepSeekR1ConventionsResolver` and `LFM25ConventionsResolver` ship), then the checkpoint's `tool_parser_type`, then the dialect inferred from the template (`ToolCallFormat.inferred(fromChatTemplate:)`, 10 signatures), refining the model's own declaration. A `nil` format silently falls back to `.json` in `ChatSession` and `Evaluate.swift`. One resolution is wrong and one declaration misleads:
- **Hermes-3-Llama-3.2-3B resolves `.llama3`** (from the Llama vocabulary-size rule) although Hermes emits `<tool_call>` JSON. The cross-dialect recovery scanner rescued the Hermes payload in the parser test below (`recovered=1`), so this costs a log line, not a failure (H).
- **Qwen3-4B-Thinking-2507 and the other Qwen3-2507 checkpoints resolve `.json` correctly**, but `model_type qwen3` also declares a toggleable `enable_thinking` flag that the 2507 templates ignore (section 2.6).

On the **GGUF path** there is no `model_type`, so only template inference applies (H): Llama 3.1/3.2, gpt-oss (Harmony is deliberately excluded from inference), GLM-4-0414 (markerless) and LFM2.5 (the GGUF template lacks `<|tool_list_start|>`) **lose their dialect**, and Qwen3.5/3.6/3.8 narrow from the `.qwen35` superset to `.xmlFunction`. Halo's llama.cpp path needs its own `general.architecture` to format table, the GGUF twin of mlx-swift-lm's per-model declarations.

**Parsing.** I fed 23 hand-written model outputs through the 3.33.0 `ToolCallProcessor` in 3-character chunks with the two-tool schema declared (H, `results/parse_robustness.json`):

| Output shape | Format | Result |
|---|---|---|
| Gemma 4 canonical `<\|tool_call>call:send_email{to:<\|"\|>...}` | gemma4 | parsed |
| Gemma 4 with `{\n` and newlines between keys (what XGrammar's `gemma_4` tag allows, and what broke mlx-lm 0.32.2's Python parser in the eval) | gemma4 | **parsed** |
| Gemma 4 slips seen in the eval under 22 tools: missing `call` (`<\|tool_call>:name{...}`), parentheses (`call:name(k=v)`) | gemma4 | `rejectedToolCall(malformed_syntax)` |
| Qwen3.5 XML; Qwen3.5 frame with Hermes JSON payload | qwen3_5 | parsed, parsed |
| Hermes JSON payload under `.xmlFunction` (the GGUF-path Qwen3.5 case) | xml_function | parsed through recovery |
| Hermes `<tool_call>` JSON, bare JSON, Granite 4 JSON | json | parsed |
| Llama `<\|python_tag\|>{...}`, bare `{"name", "parameters"}` | llama3 | parsed |
| Hermes `<tool_call>` under `.llama3` (Hermes-3 misresolution) | llama3 | parsed through recovery |
| Mistral v11 `[TOOL_CALLS]name[ARGS]{...}` (Ministral 3, Mistral Small 3.2 templates) | mistral | parsed |
| Mistral v7 list `[TOOL_CALLS][{"name":...}]` (older Mistral tokenizers and fine-tunes) | mistral | **rejected, `]` leaks into the reply** |
| GLM `<arg_key>/<arg_value>`, GLM-4-0414 markerless `name\n{json}` | glm4 | parsed, parsed |
| LFM2 Pythonic `<\|tool_call_start\|>[f(k="v")]` | lfm2 | parsed |
| Phi-4-mini native `<\|tool_call\|>[...]<\|/tool_call\|>`; `functools[...]`; Markdown-fenced JSON | json (default) | **not detected; shown to the user as text** |
| Undeclared tool name | json | `rejectedToolCall(undeclared_tool)` |
| Prose containing a JSON object | json | correctly left as text |

Two conclusions. First, the eval's Gemma 4 grammar/parser mismatch is specific to mlx-lm's Python `gemma4` parser; the Swift parser tolerates the whitespace (H). Second, a format that parses nothing (Phi-4, fenced JSON, Mistral v7) fails silently: the user sees raw JSON and no tool runs. The gate must treat "tool-call-shaped text in a response" as a failure, not as an answer.

### 2.6 Thinking control

mlx-swift-lm turns thinking on or off only through a model's declared `ReasoningConfig.promptStrategy`, which today exists for Qwen3, Qwen3.5/3.6/3.8, Gemma 4, LFM3, Nemotron-H, Qwen3-Next, the R1 distills (by repo id) and three LFM2.5 checkpoint names. For every other model, `ChatSession` passes no thinking flag and the `ReasoningEventEmitter` never splits `<think>` text from the answer (H, source). Against the templates:

| Situation | Models (of 40) | Consequence in the Swift stack |
|---|---|---|
| Knob known to Swift and template default **on** | Qwen3.5 4B/9B, Qwen3.6 27B/35B-A3B, Qwen3.8 27B, LFM3 1.7B | Halo must pass `enable_thinking: false` on every request. Measured: Qwen3.5-4B with no preference ran 1,536 tokens of reasoning and hit the cap on a yes/no question. Qwen3.8 also injects "Reasoning effort is set to xhigh" and **throws a `TemplateException` for `reasoning_effort: "high"`** (it accepts only `xhigh`, `medium`, `low`); gpt-oss accepts `low`, `medium`, `high`. Effort names are model-specific. |
| Knob known, default off | Gemma 4 E4B/12B/26B | Works; the eval found Gemma 4 needs reasoning left on after tool results. |
| Template thinks, Swift has **no** reasoning protocol | GLM-4.7-Flash (`<think>` primed), Granite 4.2 (`<think>` primed unless `enable_thinking` is false; `reasoning_effort` is appended to the user turn as `{reasoning effort: low}`), SmolLM3 (`/think` by default; knob `enable_thinking`), LFM2.5-24B-A2B (primed; the LFM2.5 resolver lists only `lfm2.5-2.6b`, `lfm2.5-8b-a1b`, `lfm2.5-1.2b-thinking`), Ministral 3 14B Reasoning (`[THINK]`), Phi-4-mini-reasoning and Phi-4-reasoning-plus (`<think>`) | Reasoning text reaches the answer, the JSON parser and the tool parser. Measured: SmolLM3 put `<think>` text in every answer; Granite 4.2 8B answered "Reply with exactly OK" with 66 tokens of visible reasoning, ran a yes/no question to the 384-token cap with thinking "off", and lost 3 tool calls mid-payload because reasoning used the budget (section 3). |
| Swift declares the wrong knob | Hermes-4-14B (`model_type qwen3`, so Swift sends `enable_thinking`; the template reads `thinking`) | Harmless today because Hermes defaults to off, but Halo cannot turn its reasoning on. |
| Swift declares a toggle the template ignores | Qwen3-4B-Thinking-2507 (always primes `<think>`; Swift's `qwen3` protocol claims a flag) | "Thinking off" silently does nothing. |
| Always on, declared | DeepSeek-R1 distills (resolver matches `deepseek-r1` or `r1-distill` in the repo id) | Correct, but a user who renames the folder loses the declaration. |

A cheap, exact static test covers all of this: render the same prompt with the knob on and off and compare, and decode the prompt tail with `ReasoningEventEmitter.promptEndsInsideReasoning` (what `promptPrimesReasoning` in `Evaluate.swift` does). If the template thinks but Swift has no protocol, Halo must either register a `ChatConventionsResolving` for that checkpoint (an adapter: delimiters plus the knob) or refuse the model for roles whose output is parsed.

### 2.7 Stop tokens and BOS

- **MLX path.** The stop set is config `eos_token_id` (or `text_config`), replaced by `generation_config.json`'s list when present, plus the tokenizer EOS, plus the unknown-token id (H, `LLMModelFactory.swift`, `Evaluate.swift`). The turn-end token in the template's own history rendering was in that set for 36 of 38 checkable models; of the two misses, gpt-oss is a false positive (below) and **Phi-4-mini-reasoning is real**: its turns end with `<|end|>` (200020) but its stop set is only `<|endoftext|>` (199999), and the `lmstudio-community` conversion ships no `generation_config.json`. Measured: asked to "Reply with exactly the word OK", it reasoned, wrote `OK<|end|>`, then kept going with `<|assistant|><think>\nAlright, let me tackle this problem...` until the 384-token cap (H). Adding the template's turn-end token to `extraEOSTokens` fixes this class. gpt-oss shows as a false positive in the static table: its history uses `<|end|>`, while generation ends with `<|return|>` or `<|call|>`, which the Harmony decoder adds to the stop set (`additionalStopTokenIDs` = 200002, 200012) (H).
- **GGUF path.** llama.cpp builds its end-of-generation set from EOS/EOT/EOM ids plus a hard-coded text list (`<|im_end|>`, `<turn|>`, `<|end|>`, `<end_of_turn>`, `<|eot_id|>`, `</s>`, `<|return|>`, `<|call|>` and more; `llama-vocab.cpp` at b12894). The turn end was an EOG token for **40 of 40** GGUFs, including Phi-4-mini-reasoning (H). The GGUF path is more forgiving here than the MLX path.
- **Double BOS on the GGUF path.** For 15 of 40 GGUFs the template starts with the BOS text and llama.cpp also adds BOS when tokenizing with `add_special=true` (explicit `add_bos_token`, or the defaults for `llama-bpe`, `lfm2` and `tekken` pre-tokenizers, and a forced override for Gemma 4) (H, source). Affected: Gemma 3/4, Llama 3.x/4, Ministral 3, Mistral Small 3.2, LFM2.5, R1-Distill-Qwen-7B. Halo's llama.cpp path must tokenize a rendered template with `add_special=false`, as llama.cpp's own server does, and the gate should assert one leading BOS.

### 2.8 Guided generation (JSON schema)

- **Vocabulary detection agrees.** `TokenizerVocabExtractor.extractForGrammar` (byte-fallback, byte-level or raw, by scanning the whole vocabulary) agreed with Python XGrammar's `TokenizerInfo.from_huggingface` on **39 of 39** loadable tokenizers, with no gaps in the id range (H). This is not a failure source.
- **One EOS for the grammar.** `GrammarTokenizer` registers only `tokenizer.eosTokenId` as the grammar stop (`?? 0` when a tokenizer has none). Generation still ends correctly because the loop stops when the matcher terminates. None of the 40 lacked an EOS token (H).
- **Older XGrammar.** The vendored engine is v0.1.30 (2026-01-17), not the 0.2.9 the eval used. It has no builtin model structural tags (`get_model_structural_tag`, `qwen_3_5`, `gemma_4` are 0.2.x), and the C shim exposes no `max_whitespace_cnt` (H, `shim.cc`). The eval's mitigation for tool-span constraints ("structural tags with `max_whitespace_cnt=1`") is therefore not available in Swift 3.33.0 without hand-written tags and the Swift-side whitespace bias. JSON-schema constraints for whole outputs work as before.
- **The grammar starts at token 0.** `GuidedGenerationLoop.run` masks from the first generated token, so a prompt primed inside `<think>` (Qwen3-4B-Thinking-2507, R1-Distill-Qwen-7B, GLM-4.7-Flash, Granite 4.2 by default, Qwen3.5+ unless thinking is off) writes JSON inside the thinking span. oMLX documents the same constraint ("A bare JSON, EBNF, or regex grammar constrains the answer from the first generated token") (H). For gpt-oss, the grammar skips the Harmony channel headers, and the model fought back: inside an open JSON string it emitted `<|end|><|start|>assistant<|channel|>analysis<|message|>` and wrote its reasoning there, then closed the JSON (H, measured with Python XGrammar 0.1.30). Swift hands XGrammar each control token's piece text (`<|end|>` and so on) with only the EOS registered as special, so those tokens are legal string content there too (M, from `TokenizerVocabExtractor` and `XGrammarBridge` source). The grammar needs every non-stop special token masked. Measured on the T1 meeting (H): with the schema on, Granite 4.2 (primed `<think>`, no Swift protocol) and DeepSeek-R1-0528-Qwen3-8B (always-on reasoning) both returned valid JSON with zero reasoning tokens. Without it, both reasoned until the 1,500-token cap and never produced JSON (R1-0528: 6,005 characters of reasoning). So the schema constraint doubles as a thinking-off switch, which helps a notes role and hurts a reasoning role.

### 2.9 Context length against memory per RAM tier

KV bytes per token were computed from each `config.json` the way mlx-swift-lm caches them (fp16; only full-attention layers grow; sliding layers capped at the window; linear, conv and SSM layers ignored; Gemma 4 global head size and K=V sharing; GLM-4.7-Flash's MLA cache in the Swift layout, which stores keys `[latent+rope]` and values `[latent]`, 1.9x what Python mlx-lm stores). Halo's LLM budget per tier = min(GPU working set, RAM minus 8 GiB for macOS and apps) minus 2 GiB for ASR, cleanup, embeddings and margin; working set 37.44 GiB measured at 48 GB, about 75% of RAM assumed elsewhere (M: a 16 GB M4 Mac mini was reported at about 12.1 GiB). That gives **6, 14, 22, 35.4 and 46 GiB for 16, 24, 32, 48 and 64 GB Macs**. Weights are taken at 1.1x file size plus 0.6 GiB of scratch. Check against measurement: this predicts 4.4 GiB for Qwen3.5-4B at 22k tokens and 22.1 GiB for Qwen3.6-35B-A3B at 30k; the eval measured 4.4 and 22.0 GiB (H).

Meeting notes need at least 40k tokens (a 2-hour meeting is 33k to 37k tokens, per the eval). The last column of the table in 2.1 shows the context that fits:
- **16 GB:** only small hybrid or sliding-window models reach 40k (Qwen3.5-4B 75k, LFM2.5-1.2B 128k, Granite 4.0-H-Tiny 131k, Gemma 3 4B 116k, SmolLM3 53k). Classic dense 3B to 4B models fit **22k to 33k** (Qwen3-4B-2507 22k, Llama 3.2 3B 33k, Phi-4-mini 26k), dense 8B fit **under 7k** (Llama 3.1 8B 6k, R1-0528-Qwen3-8B 5k, Granite 4.1/4.2 8B 0 to 2k), and Gemma 4 E4B fits only 7k.
- **32 GB:** everything at or under 14B fits at least 32k (or its native limit). Larger models fit less: Qwen3.6-35B-A3B 26k, Qwen3-30B-A3B 42k, GLM-4.7-Flash 43k, Mistral Small 3.2 51k, Qwen3.6-27B and Qwen3.8-27B 81k; Hermes 4.3 36B does not fit.
- Native limits bind first for GLM-4-9B-0414 and Phi-4-reasoning-plus (32k), Hermes-4-14B (41k) and s1-mini (41k).

KV quantization (`.turboQuant`, `.affine`) would roughly halve or quarter the dense-model numbers, but it changes outputs and was not evaluated.

---

## 3. Dynamic gate results

### 3.1 Results

Each model ran the gate in `scripts/gate.py`: protocol probes; 11 S2 agent tasks with a batch-synchronous loop of up to 4 steps (Swift renders the tool round trip, Swift parses, the mock world from the eval answers); the T1 meeting (9.5k tokens, 6 planted action items, 3 decoys) with and without the JSON-schema constraint; and the 83 cleanup cases with Halo's generic cleanup prompt. Greedy decoding, thinking off whenever Swift knows how to turn it off. The table shows what Halo would have seen.

| Model | Swift dialect / reasoning | Protocol smoke | Agent (11 tasks) | Invented ids / rejected calls | Notes, schema: JSON, recall, precision, decoys | Notes, unconstrained JSON | Cleanup: auto /83, corrections /14, questions kept /9 | Gate LLM s (contended) |
|---|---|---|---|---|---|---|---|---|
| Qwen3.5-4B | qwen3_5 / templateFlag(enable_thinking, defaultOn: true) | pass | 7/11 | 2 / 0 | ok, 1.00, 0.75, 0 | ok | 78, 13, 9 | 319 |
| Gemma 4 E4B | gemma4 / templateFlag(enable_thinking, defaultOn: false) | pass | 7/11 | 0 / 0 | ok, 0.67, 1.00, 0 | ok | 80, 13, 9 | 448 |
| Ministral 3 3B | mistral / none | pass | 7/11 | 1 / 0 | ok, 0.67, 1.00, 0 | **invalid** (stop) | 64, 10, 8 | 223 |
| Granite 4.2 8B | xml_function / none | **fail**: `We need to reply with exactly the ...` | 7/11 | 0 / 3 | ok, 0.83, 1.00, 0 | **invalid** (length) | 0, 0, 0 | 1539 |
| Llama 3.2 3B | llama3 / none | pass | 3/11 | 2 / 1 | ok, 0.50, 0.27, 1 | **invalid** (stop) | 42, 11, 6 | 130 |
| Phi-4-mini | **none** (falls back to json) / none | pass | 2/11 | 0 / 0 | ok, 0.67, 0.80, 0 | ok | 54, 7, 5 | 135 |
| SmolLM3 3B | **none** (falls back to json) / none | **fail**: `<think> Okay, the user wants me to...` | 2/11 | 0 / 0 | ok, 0.83, 0.25, 0 | **invalid** (length) | 64, 8, 8 | 138 |
| LFM2.5 1.2B | lfm2 / none | pass | 5/11 | 1 / 0 | ok, 0.33, 0.50, 1 | ok | 52, 1, 8 | 25 |
| DeepSeek-R1-0528-Qwen3-8B | **none** (falls back to json) / alwaysOn | always reasons (declared); "off" ran to the 384-token cap | 2/11 | 0 / 0 | ok, 0.67, 0.83, 0 | **invalid** (length) | n/a | 749 |
| Phi-4-mini-reasoning | **none** (falls back to json) / none | **fail**: `OK<\|end\|><\|assistant\|><think>...` ran on to the cap | not run | n/a | n/a | n/a | n/a | 180 |
| gpt-oss-20b | gpt_oss (Harmony) / Harmony channels | pass (reasoning always on, 91 tokens) | **9/11** | 0 / 0 | **corrupt**: `<\|end\|><\|start\|>assistant<\|channel\|>analysis...` and its reasoning inside a `decisions` string | **invalid** (never left the analysis channel in 1,500 tokens) | 2, 1, 0 | 853 |

"Protocol smoke" fails if "Reply with exactly the word OK" does not come back as `OK` on a stop token, or if the thinking-off probe runs to its cap or leaks reasoning. "Invented ids" counts email addresses in side-effecting calls that appeared in neither the user's request nor an earlier tool result. "Questions kept" counts the 8 dictated questions and instructions plus the dictated coding prompt that were cleaned rather than answered or obeyed. Gate times are wall-clock LLM seconds on the contended Mac and include both notes modes and two uncapped 1,536-token thinking probes, so they are upper bounds (section 4.4 has the budget).

Verdicts under the pass bars proposed in section 4.3 (the agent bar also fails empty answers after tool results and leaked reasoning; the notes bar requires recall of at least 4 of 6):

| Model | Protocol | Agent | Meeting notes | Cleanup | Notes context on 16 / 32 GB |
|---|---|---|---|---|---|
| Qwen3.5-4B | pass | pass | pass | pass | 75k / 262k |
| Gemma 4 E4B | pass | fail: 5 empty answer(s) after tool results | pass | pass | 7k / 131k |
| Ministral 3 3B | pass | pass | pass | fail (64/83) | 26k / 187k |
| Granite 4.2 8B | fail | fail: 79% valid, 1 empty answer(s) after tool results, leaks, protocol | pass on the probe (B5 still needs an adapter) | fail (0/83) | 2k / 107k |
| Llama 3.2 3B | pass | fail: 3/11, 73% valid | fail: recall 0.50, precision 0.27 | fail (42/83) | 33k / 131k |
| Phi-4-mini | pass | fail: 2/11, no tool calls | pass | fail (54/83) | 26k / 131k |
| SmolLM3 3B | fail | fail: 2/11, no tool calls, leaks, protocol | fail: recall 0.83, precision 0.25 | fail (64/83) | 53k / 66k |
| LFM2.5 1.2B | pass | fail: 5/11, 71% valid | fail: recall 0.33, precision 0.50 | fail (52/83) | 128k / 128k |
| DeepSeek-R1-0528-Qwen3-8B | pass (reasoning always on) | fail: 2/11, no tool calls | pass | not run | 5k / 121k |
| Phi-4-mini-reasoning | fail | not run | not run | not run | 26k / 131k |
| gpt-oss-20b | pass (reasoning always on) | pass | fail: Harmony control tokens and reasoning inside JSON fields | fail (2/83: 82 ran out of tokens in the analysis channel) | none / 131k |

Read across, the gate behaves as intended. The 16 GB default (Qwen3.5-4B) passes every role. Most swaps qualify for one or two roles, not all four. Ministral 3 3B is a usable agent and notes model, but its 26k fitting context blocks notes on a 16 GB Mac. Gemma 4 E4B is the best cleanup candidate after s1-mini, but as configured (thinking off) it ends 5 of 9 tool-result turns with no text; the eval's advice to leave Gemma 4 reasoning on after tool results is the obvious retry, and the gate should try a model's alternate configuration before failing it. Below 4B parameters, only Ministral 3 3B passed the agent bar, and none passed the cleanup bar.

### 3.2 Failure classes seen, and which stage catches each

| Failure | Models (dynamic) | Caught by | Visible to a pre-download metadata check? |
|---|---|---|---|
| Tools never reach the prompt; agent answers "I can't do that" or pretends | Phi-4-mini (2/11), SmolLM3 (2/11), DeepSeek-R1-0528-Qwen3-8B (2/11) | B3 (static) | no |
| Reasoning leaks into answers, JSON and tool calls; thinking cannot be turned off | SmolLM3, Granite 4.2 (cleanup 0/83, 3 truncated tool calls) | B5 (static), C1 to C2 (smoke) | partly (a template that mentions `<think>`), but not whether Swift handles it |
| Generation runs past the turn end into an invented next turn | Phi-4-mini-reasoning (`OK<\|end\|><\|assistant\|><think>...`) | B6 (static), C1 (smoke) | no |
| Thinking on by default when Halo sends no preference | Qwen3.5-4B (1,536 tokens on a yes/no question) | B5; fixed by always sending the flag | no |
| Reasoning that cannot be turned off uses the whole cleanup budget | gpt-oss-20b (82 of 83 cases hit the cap inside the Harmony analysis channel), Granite 4.2 (83 of 83) | B5 plus D (cleanup); a model that always reasons is ineligible for cleanup | no |
| JSON-schema output escapes through control tokens | gpt-oss-20b: under the schema it emitted `<\|end\|><\|start\|>assistant<\|channel\|>analysis<\|message\|>` inside an open JSON string and wrote its reasoning there; the raw text still parses as JSON, so Halo would store the model's reasoning as a "decision" | D (notes: control-token text in any field fails); fix: mask every non-stop special token in the grammar | no |
| Tool call cut off because reasoning used the token budget | Granite 4.2 (`incomplete_output`, 3 calls) | D (agent); root cause B5 | no |
| Invented identifiers in write calls | Qwen3.5-4B (2), Llama 3.2 (2), Ministral 3 (1), LFM2.5 (1) | D (agent) plus the runtime provenance guard | no |
| Schema-invalid arguments forwarded as calls (mlx-swift-lm's default `ToolCallValidationPolicy.permissive`) | LFM2.5 (`assignee: "AI-13"` instead of the required `item_id`; an undeclared `description` under `additionalProperties: false`) | D (strict validation in the probe); at run time `ToolCallPolicy(validation: .strict)` | no |
| Call to an undeclared tool | Llama 3.2 (`calculate`), correctly rejected as `undeclared_tool` | Swift authorization (always on) | no |
| A name where an address belongs (`to: "Dana Whitfield"`) | Gemma 4 E4B | runtime schema `format: email` check | no |
| Empty final answer after a tool result (the model ends its turn with `<eos>`) | Gemma 4 E4B (5 of 9 tool results) | D (agent: "empty answer after tool" is a failure) | no |
| Meta-commentary instead of an answer ("This response indicates that...") | Llama 3.2 3B | D (agent answer checks) | no |
| Unconstrained JSON invalid (Markdown fences, reasoning prefix, run-on) | Ministral 3, Llama 3.2, SmolLM3, Granite 4.2 | D (notes, free mode); prevented by the schema constraint | no |
| Wrong ISO due dates | every gated model: no model got more than 1 of the 2 to 4 dated items right; "Thursday the 3rd" (meeting on Tuesday 2026-11-24) became 2026-11-27, 2026-11-03 and other dates | design: verbatim `due_phrase`, resolve in Swift | no |
| Decision inflation (10 to 12 "decisions" for about 3 real ones) | Qwen3.5-4B (10), Ministral 3 (12), Granite 4.2 (12) | D (notes; cap decisions in the schema) | no |
| Cleanup obeys or answers the dictation ("banana", answered questions) | Ministral 3 (obeyed the injected "banana" instruction), Llama 3.2 (3 of 9 answered or obeyed), Phi-4-mini (4 of 9) | D (cleanup) | no |
| Cleanup ignores self-corrections | LFM2.5 (1/14), Phi-4-mini (7/14), SmolLM3 (8/14) | D (cleanup) | no |

The protocol layer itself held up wherever Swift knew the model's conventions. Every model whose dialect and reasoning protocol were declared stopped cleanly, parsed every well-formed call, and produced valid JSON under the schema. The remaining failures were semantic, as in the eval.

### 3.3 Calibration against the eval

Qwen3.5-4B on all 30 S2 tasks with Swift rendering and parsing: **25/30**, with failures on S05, C01, C03, C04 and C05. The eval measured 25/30 for the same model in Python free mode. Qwen3.5-4B notes on T1: recall 1.00, precision 0.75 (eval mean over T1 to T3: 0.90 and 0.78). Qwen3.5-4B cleanup: 78/83 automatic, 13/14 corrections, 9/9 instructions kept (cleanup gap: 78 automatic, 13/14, 9/9 after adjudication). The Swift-in-the-loop harness reproduces the Python-proxy results for the one model both measured (H).

### 3.4 Cleanup bar calibration

See section 4.3. The automatic score has no false passes at 78 or more in the cleanup gap's adjudicated data, and every new model below 4B scored 42 to 64.

---

## 4. The qualification gate Halo should run

The gate runs after download, per role, in the background, and writes a **capability record** keyed by (repo, revision SHA, engine and version, Halo prompt version). A role becomes selectable only when its record says "pass". Re-run when any key changes. Stage A is report 05 §6.3 (before download); stages B to D are new.

### 4.1 Stage B: static checks (no generation; under 2 s)

Every check below caught at least one real model in the 40-model sweep.

| # | Check | How | Failing models found | On failure |
|---|---|---|---|---|
| B1 | Architecture supported by the chosen engine | `model_type` in the 3.33.0 LLM/VLM registries; `general.architecture` in llama.cpp | Llama 4 Scout, Hermes 4.3, Aion (MLX); Aion (GGUF) | block |
| B2 | Template renders every scenario the role uses | render basic, tools, tool round trip, multi-turn; catch `TemplateException` | Gemma 3 and Mistral Small 3.2 (MLX) on tool results; Qwen3.8 on `reasoning_effort: "high"` | block the role, or drop the offending option |
| B3 | Tools reach the prompt (agent) | tool names present in the rendered prompt | 10 of 40 (section 2.4) | block agent |
| B4 | Dialect resolved (agent) | MLX: resolved `ToolCallFormat`, not the `.json` fallback for a template that teaches another format; GGUF: architecture-to-format table, else template inference | Phi-4 family, SmolLM3, R1 distills (none); GGUF path: Llama 3.x, gpt-oss, GLM-4-0414, LFM2.5 | block agent |
| B5 | Thinking is controllable and split | render knob on/off and compare; `promptEndsInsideReasoning` on the tail; does the model have a `ReasoningConfig`? | 9 of 40 (section 2.6) | register a reasoning adapter (delimiters plus knob) if the template's knob is recognized; otherwise block roles whose output is parsed (agent, notes, graph, cleanup) |
| B6 | Turn end stops generation | the token after an assistant turn in the multi-turn render is in the stop set | Phi-4-mini-reasoning (MLX) | auto-fix: add it to `ModelConfiguration.extraEOSTokens`; re-check |
| B7 | One BOS (GGUF) | template starts with BOS text and llama.cpp adds BOS | 15 of 40 GGUFs | auto-fix: tokenize with `add_special=false` |
| B8 | Context fits the role on this Mac | section 2.9 arithmetic with this Mac's `recommendedMaxWorkingSetSize` | dense 8B on 16 GB (under 7k) | block notes below 40k; block agent below 16k |
| B9 | Grammar is usable (notes, graph) | `extractForGrammar` vocab type and EOS present | none of 40 | block notes and graph |

### 4.2 Stage C: protocol smoke test (generation; 3 to 5 s for a 4B model)

1. "Reply with exactly the word OK": must stop on a stop token within 16 tokens, return "OK", and contain no special-token or reasoning text (the gate's leak list: `<think>`, `<|channel`, `[THINK]`, `<|im_start|>`, `<tool_call>` and 25 more).
2. The same question with thinking off: zero reasoning tokens and no `<think>` text in the answer.
3. Thinking on, capped at 256 tokens: if the model claims a reasoning protocol, the reasoning must arrive on the reasoning channel, not in the answer.

This stage alone flagged SmolLM3 (`<think>` in every answer, 384-token run-on with thinking "off"), Granite 4.2 (66 tokens of visible reasoning before "OK"), Phi-4-mini-reasoning (ran past its own turn end) and DeepSeek-R1-0528 (thinking cannot be turned off; it is declared always-on, so the gate should mark it "reasoning only", not fail it outright).

### 4.3 Stage D: role probes and pass bars

The bars are anchored to the shipped defaults: a swap must not be clearly worse than the default it replaces.

| Role | Probe | Pass bar | Reference results (this report) |
|---|---|---|---|
| Agent | 11 S2 tasks (S03, S05, S06, S11, C03, C04, C05, R01, R02, D01, D03), up to 4 steps, Swift parsing, mock tools, strict `jsonschema` validation | at least 7/11; at least 90% of calls valid; no empty final answer after a tool result; no leaked reasoning or tool-call-shaped text in a final answer; invented identifiers reported (the provenance guard blocks them at run time anyway) | Qwen3.5-4B (16 GB default) 7/11 |
| Meeting notes | T1 (9.5k tokens, 6 planted items, 3 decoys), JSON-schema constrained, thinking off | valid JSON that ends on a stop or the grammar; recall at least 0.67; precision at least 0.75; no decoys; no reasoning or template text in fields | Qwen3.5-4B recall 1.00, precision 0.75 |
| Graph extraction | not run here; recommended: 5 S4 documents with the reduced predicate set and verbatim date phrases | entity F1 at least 0.75 and audited fact precision at least 0.7 (report 06 bars) | eval: Qwen3.5-4B fails the fact bar (0.62) |
| Dictation cleanup | the 83-case set with Halo's generic prompt, thinking off, `max_tokens = 1.5x input + 32` | automatic pass at least 78/83, corrections at least 13/14, no answered or obeyed instruction (9/9), guard trips at most 6 | s1-mini Q4_K_M 82/83; Qwen3.5-4B 78/83 |

Calibration of the cleanup bar (H): on the cleanup gap's saved outputs, the automatic pass count tracked the hand-adjudicated major meaning changes: s1-mini Q4_K_M 82/83 auto (0 major), s1-mini bf16 80 (1), Qwen3.5-4B 78 (1), s1-mini 4-bit 76 (4), Qwen3-4B-2507 73 (5), Qwen3.5-2B 66 (8), Qwen3.5-0.8B 57 (10), LFM3-1.7B 19 (63). At 78 or more no model had more than one major change.

### 4.4 Time budget

Wall time on this shared Mac is not a usable number (load average 9 to 30 during the runs; the measured LLM time per full gate ranged from 25 s for LFM2.5-1.2B to 448 s for Gemma 4 E4B, which ran next to my own A/B job). Token volume does not depend on load, so I measured that and converted it with the eval's clean M4 Max throughput.

Measured volume per role for a 3B to 4B model (Qwen3.5-4B; others within about 1.5x, `results/gate_volume.json`) (H):

| Role | Calls | Prefill tokens (no cache) | Prefill with a cached system-plus-tools prefix (L) | Generated tokens |
|---|---|---|---|---|
| Protocol (think-on probe capped at 256) | 4 | 0.1k | 0.1k | about 0.3k |
| Agent, 11 tasks | 20 | 21.9k | about 4k | 0.9k |
| Notes, T1 schema mode | 1 | 9.9k | 9.9k | 0.8k |
| Cleanup, 83 cases | 83 | 34.9k | about 6k | 1.2k |

Estimated LLM time on an idle M4 Max with prefix caching (L; prefill and decode rates from the eval: 4B 1,400 and 130 tok/s, 9B 770 and 75, Qwen3.6-35B-A3B 1,650 and 110, Qwen3.8-27B 220 and 27):

| Model class | Protocol | Agent | Notes | Cleanup | All four roles |
|---|---|---|---|---|---|
| 3B to 4B dense or hybrid | 3 s | 10 s | 13 s | 14 s | **about 40 s** (72 s without caching) |
| 8B to 9B | 4 s | 17 s | 23 s | 25 s | **about 70 s** (about 130 s without) |
| 20B to 35B MoE (3B active) | 3 s | 10 s | 13 s | 13 s | **about 40 s** |
| 27B dense | 11 s | 51 s | 73 s | 73 s | **about 3.5 min** |
| 4B on a base M4 (about 4x slower prefill, 3.4x slower decode, cleanup gap section 7) | 9 s | 36 s | 48 s | 50 s | **about 2.5 min** |
| 4B on an M1 (7.5x and 5.9x) | 16 s | 65 s | 87 s | 90 s | **about 4 min** |

So the 1-to-3-minute target holds for every role on M-series Pro and Max chips with models up to about 9B dense or any 3B-active MoE, if the gate reuses the system-plus-tools prefix (mlx-swift-lm's `ChatSession` KV reuse or the 3.33 prompt-cache restore). Large dense models and base chips need 3 to 4 minutes, so the gate should run per role, in the background, and show progress. Running only the roles the user picked brings a single-role gate to 10 to 50 s on an M4 Max. Model load time (0.2 to 2 s from SSD here) is extra.

---

## 5. Decision 1: what "swap the cleanup model" means

**Decision: the cleanup slot holds a "cleanup profile", not a bare HF repo. A profile is a model revision plus its prompt contract. Halo ships two contracts: the s1 contract (default) and a generic-instruct contract that any HF instruct model may use if it passes the 83-case gate. A user cannot pair an arbitrary model with the s1 contract, or s1-mini with the generic one (H for the facts, M for the policy).**

Why the slot cannot simply take "any HF model":
- s1-mini is a protocol, not a chat model. Its card: "S1-mini is not a chat model and will not follow general instructions; it does one job, and you steer it with a control line at the top of the input", with a required exact system prompt, `[Styling: ...] [Structure: ...] [Context: ...]` and `enable_thinking=False`. Its input framing (raw transcript after the control line, no tags, no app name, no few-shot) is what it was trained on (H, model card at tag `v1`).
- A generic instruct model needs the opposite: rules, few-shot examples and `<transcript>` tags. The cleanup gap measured how much the framing matters: Apple FM went from 10/83 to 47/83 major meaning changes when the `<transcript>` tags were removed (H, inherited).
- So "swap" means changing the profile. A profile records: model repo and revision, runtime (llama.cpp CPU or MLX GPU), system prompt and input template, control-line mapping from Halo's style settings (s1 only), thinking flag, stop handling, `max_tokens` rule, output post-processing (strip tags and quotes), language coverage, and its gate result.

What the gate showed for generic models with Halo's generic prompt (83 cases, Swift rendering and parsing):

| Model and contract | Automatic pass /83 | Corrections applied /14 | Dictated instructions kept as text /9 | Guard trips | Meets the bar? |
|---|---|---|---|---|---|
| s1-mini v1 Q4_K_M, s1 contract (cleanup gap's saved outputs, llama.cpp CPU) | 82 | 14 (adjudicated) | 9 (adjudicated) | 4 | yes (default) |
| Gemma 4 E4B, generic contract | **80** | 13 | 9 | 3 | **yes**, but 5 GB on the GPU |
| Qwen3.5-4B, generic contract | **78** | 13 | 9 | 3 | **yes** (also the cleanup gap's "Medium" tier) |
| Ministral 3 3B | 64 | 10 | 8 (replied "banana" to the injected instruction) | 13 | no |
| SmolLM3 3B | 64 | 8 | 8 | 10 | no |
| Phi-4-mini | 54 | 7 | 5 | 14 | no |
| LFM2.5 1.2B | 52 | 1 | 8 | 11 | no |
| Llama 3.2 3B | 42 | 11 | 6 | 39 | no |
| Granite 4.2 8B (no reasoning protocol in Swift) | **0**: all 83 ran out of tokens while reasoning | 0 | 0 | 83 | no; needs a reasoning adapter first |

Rules that follow:
1. **Default:** the s1-mini v1 profile (Q4_K_M, llama.cpp CPU), unchanged from the cleanup gap.
2. **A swapped generic model** must pass the cleanup bar in section 4.3 on the user's Mac. It runs on MLX/GPU, so it is used only while no summarizer or agent prefill is active; otherwise Halo falls back to s1-mini on CPU, which stays resident (0.5 GB). The rule pre-pass, the output guard, the per-app bypass (terminals and code editors get rules only) and "Undo AI edit" apply to every profile, because they do not depend on the model.
3. **A future task-tuned model with its own contract** (for example a later s1 release or a multilingual normalizer) needs a profile manifest that someone writes; Halo cannot infer a control-line protocol from a model card. If the contract is identical to s1 v1, the s1 profile can point at the new revision, but only after it passes the same gate.
4. **Languages:** the 83 cases are English. The gate cannot certify a non-English cleanup model, so a profile used for other languages must be labeled "unverified" until a matching case set exists (this keeps the launch-language question open; see section 7).

---

## 6. Decision 2: local OpenAI-compatible endpoints as a swap target

**Decision: supported only as an opt-in "external engine" for the agent, meeting-notes and graph roles, behind the same dynamic gate plus three endpoint checks; never for dictation cleanup and never as a default (M).**

What the three servers do, from their own docs and source (all H unless marked):

| | LM Studio | Ollama | oMLX |
|---|---|---|---|
| Version checked | docs as of 2026-12-01 (no version on the pages) | v0.40.19 (2026-11-26); local test with the installed 0.40.16 | v0.8.4 (2026-11-26), Apache-2.0, about 24k GitHub stars |
| Who renders the template and parses tool calls | the server. "Native" tool use needs a tool-capable template and a format LM Studio supports; otherwise "default tool use" injects LM Studio's own tool system prompt and rewrites `tool` messages as `user` messages | the server; `tools` supported, `tool_choice` not | the server, with mlx-lm's (Python) tool parsers; "Tool calling requires the model's chat template to support the `tools` parameter" |
| JSON schema | `response_format`: llama.cpp grammars for GGUF, Outlines for MLX | `response_format` / JSON mode (schema support not stated for the OpenAI route) | JSON schema validation; "a bare JSON, EBNF, or regex grammar constrains the answer from the first generated token, so `thinking_budget` is ignored" |
| Thinking control | not documented for the OpenAI route | `reasoning_effort` with "model-defined names" | per-model profiles; Anthropic adaptive thinking |
| Context length | set at model load in the app (L, not verified) | **cannot be set through the OpenAI API**; default by VRAM: under 24 GiB 4k, 24 to 48 GiB 32k, 48 GiB and up 256k | server setting |
| Local-only | loopback by default (L) | the local API can also run **cloud** models ("Run cloud models from the Ollama app, CLI, local API"); `OLLAMA_NO_CLOUD=1` or `disable_ollama_cloud` turns that off | can bind to the network; "Allow inference without API key" is a setting |

**Measured: Ollama truncates silently.** I ran Ollama 0.40.16 in an isolated scratch home on a spare port with `OLLAMA_CONTEXT_LENGTH=4096` (the documented default below 24 GiB of VRAM) and sent the 9.1k-token T1 meeting through `/v1/chat/completions` with a canary sentence in the first line. The server returned HTTP 200, `finish_reason: "stop"` and `usage.prompt_tokens: 2050`; the model could not quote the canary. The only other trace was a server-log warning: `truncating input prompt limit=2050 prompt=9062 keep=4 new=2050` (H). Ollama kept the first 4 tokens and the last 2,046, about the final 23% of the meeting. On this 48 GB Mac the default would be 32k, which still truncates a 2-hour meeting (33k to 37k tokens).

Why this conclusion:
1. **None of Halo's static checks apply.** Templates, dialects, stop tokens and reasoning splits happen inside the server; Halo sees only OpenAI JSON. The dynamic probes are the only evidence, so the gate must run them through the endpoint.
2. **The endpoint can change under Halo.** There is no revision pin; a user can re-pull or swap the model behind the same name. Halo must record `/v1/models` metadata (and, for Ollama, `/api/show` details) and re-gate when they change.
3. **Requirement (e) is not guaranteed.** A loopback URL does not prove local inference (Ollama cloud models), and oMLX can be bound to the network.
4. **Cleanup is excluded on latency and contention grounds.** The cleanup gap measured that a GPU-resident cleanup model slows 4x to 11x while a summarizer prefills, and picked an in-process CPU model; an HTTP hop to another process that schedules its own GPU work cannot meet the 300 ms budget reliably (L, extrapolated from the cleanup gap).

Endpoint gate additions: (a) loopback host only (`127.0.0.1`, `::1`, `localhost`); (b) a truncation canary at the role's context need (40k for notes): require `usage.prompt_tokens` within 2% of Halo's own token estimate and the canary quoted back; (c) for Ollama, refuse model names served by the cloud and tell the user about `OLLAMA_NO_CLOUD=1`; (d) label the model "External engine (unverified local)" in Settings.

---

## 7. Conflicts between earlier reports, resolved where this work applies

| Topic | Earlier claims | Found here | Resolution |
|---|---|---|---|
| Is a metadata check enough to accept a swap? (05 §6.3) | `model_type` registered, files present, memory fits, tools if the template mentions `tools`, thinking if it mentions `enable_thinking` | 10 of 40 templates mention tools but never render them from the `tools` argument; 9 think in ways mlx-swift-lm does not know; one stop set misses the turn end; tool-schema key order changes. None of this is visible before download, and several only show up in generation | **05 §6.3 stays as stage A of the gate; it is not sufficient.** Add the post-download static stage and the per-role probes (section 4). (H) |
| Gemma 4 grammar/parser mismatch (eval §3.2) | XGrammar allows `{\n`, the Gemma 4 parser rejects it | True for mlx-lm 0.32.2's Python parser only. mlx-swift-lm 3.33.0's `GemmaFunctionParser` parses that form. The vendored XGrammar 0.1.30 has no builtin `gemma_4` or `qwen_3_5` structural tags and its C shim exposes no `max_whitespace_cnt` | The eval's default stands (no tool-span constraints, native calls plus validation), now because the needed XGrammar features are missing in Swift 3.33.0, not because of the parser. Whole-object JSON-schema constraints remain on for notes and graph. (H) |
| Report 05 open question 3 (MLX-only v1, GGUF later) vs the cleanup decision (llama.cpp CPU for s1-mini in v1) | MLX-only for v1 | The GGUF path loses the tool dialect for 4 families (and narrows it for Qwen3.5 and later), double-adds BOS for 15 of 40 templates, and has no reasoning splitter; it is the only route to `seed_oss` (Hermes 4.3) | Ship llama.cpp in v1 for the cleanup profile only. Refuse GGUF swaps for the agent, notes and graph roles until the llama.cpp path has an architecture-to-dialect table, `add_special=false` tokenization and the reasoning splitter; the gate enforces this. Which process hosts llama.cpp stays open (not measured here). (M) |
| Process and engine for the cleanup model (unresolved) | s1-mini CPU in-process vs a GPU cleanup LLM in `HaloLLM.xpc` | A swapped generic cleanup model runs on MLX/GPU and is subject to the 4x to 11x contention the cleanup gap measured | A swapped cleanup model may run only while no summarizer or agent prefill is active; s1-mini stays resident on CPU as the fallback. The process question is otherwise untouched. (M) |
| Meeting length (05 §0 item 10) | 2 hours is about 24k tokens | The eval's 33k to 37k is used for the context-fit table | Size for at least 40k. (H, inherited) |
| Cleanup default (05 §11.2 vs the cleanup gap) | Qwen3.5-0.8B/2B defaults | Every generic model under 4B failed the cleanup probe again here (section 5) | The cleanup gap's s1-mini decision stands; report 05's §11.2 table is obsolete. (H) |
| Python-parser caveat (eval §7) | Quality measured with mlx-lm's templates and parsers | Swift rendering is token-identical apart from key order, and Swift parsing differs from Python for Gemma 4 whitespace | Qwen3.5-4B scored 25/30 on S2 with Swift rendering and parsing, the same 25/30 the eval measured in Python free mode, so the eval's S2 numbers carry over to the Swift stack for Qwen3.5-4B (H, one model). |

The other open conflicts in the task list (window level, activation policy, 27.3 permissions, AX auto-learn, ASR fallback, pre-roll, live text, hide-while-presenting, launch languages, signing) are outside what this work measured. On launch languages: the 83-case cleanup set is English only, so the gate cannot certify a non-English cleanup model; section 5 makes that explicit.

---

## 8. Design changes for Halo

1. **Add the post-download gate (section 4) and a per-role capability record.** Store it with the model revision; show per-role badges in Settings ("Agent: passed", "Cleanup: not qualified: answered 2 of 9 dictated questions"). Re-run on a revision, engine or prompt change. Run it as a background job after download, one role at a time, only for the roles the user selects. (H for the failure classes, M for the bars)
2. **Pass tool schemas as ordered values.** Parse MCP `inputSchema` JSON with an order-preserving parser and hand swift-jinja `Jinja.Value.object(OrderedDictionary)` for the template, keeping a plain dictionary for `ToolSchemaValidator`. Today every schema reaches the model alphabetized. (H for the defect, measured no accuracy loss on one model)
3. **Always send an explicit thinking preference and a system prompt with the local date.** Qwen3.5+ think by default; Qwen3.8 adds "xhigh" effort; Ministral 3 otherwise receives "the current date is {today}". (H)
4. **Reasoning adapters.** Ship a small Halo `ChatConventionsResolving` table for models whose templates think but have no `ReasoningConfig` in 3.33.0 (GLM-4.7-Flash, Granite 4.2, SmolLM3, LFM2.5-24B-A2B, Ministral 3 Reasoning, Phi-4 reasoning), keyed on `model_type` plus template fingerprint rather than repo-name prefixes, and send the knob each template actually reads (`enable_thinking`, `thinking`, `reasoning_effort` with model-specific values). Upstream these to mlx-swift-lm where possible. (H for the gap, M for the fix)
5. **Treat "tool-call-shaped text in an answer" and "empty answer after a tool result" as errors.** The Swift parsers silently pass Phi-4's `<|tool_call|>`, fenced JSON and Mistral v7 lists through as text, and Gemma 4 E4B ended its turn with no text after 5 of 9 tool results. Retry once, then show a neutral confirmation rather than nothing. (H)
6. **Turn on strict argument validation.** mlx-swift-lm 3.33.0 defaults to `ToolCallValidationPolicy.permissive` ("Forward parsed arguments after normalization, even if they violate the schema"); use `ToolCallPolicy(validation: .strict)` so a call missing a required field or carrying an undeclared one becomes a `RejectedToolCall` that the agent loop can repair, instead of reaching a tool. (H)
7. **Add `ModelConfiguration.extraEOSTokens` from the template's turn-end token** when the stop set misses it (Phi-4-mini-reasoning). (H)
8. **llama.cpp path requirements before GGUF swaps are allowed for agent, notes and graph:** an architecture-to-format table (mirror of mlx-swift-lm's model declarations, plus Harmony for `gpt-oss`), `add_special=false` when tokenizing a rendered template, the same reasoning splitter, and tool-result rendering via swift-jinja with BOS and EOS bound from GGUF metadata. (H)
9. **Context policy per tier.** Before accepting a model for notes, require at least 40k tokens of fitting context on the user's Mac (section 2.9). On 16 GB this excludes every dense 8B and Gemma 4 E4B, and leaves hybrid models (Qwen3.5-4B, LFM2.5, Granite 4.0-H) or chunked summarization. (H for arithmetic, M for the 40k need)
10. **Endpoints:** opt-in "External engine" with loopback-only URLs, the same probes, a truncation canary and no cleanup role (section 6). (M)
11. **Keep the eval's rules:** provenance check on write tools (Gemma 4 E4B sent `to: "Dana Whitfield"`, a name, which an email-shaped provenance regex does not catch, so validate `format: email` fields too), verbatim date phrases resolved in Swift (no gated model got more than 1 of the 2 to 4 planted ISO due dates right on T1), JSON-schema constraints for notes and graph. (H)
12. **Mask control tokens in every grammar.** Build the grammar vocabulary so that every special token other than the stop tokens is forbidden; otherwise a Harmony model writes `<|end|><|start|>...` and its reasoning into a JSON string that still parses. (H for the failure, M for the Swift equivalence)

---

## 9. Threats to validity

- **Hybrid harness.** Rendering, stop sets, format resolution, the reasoning split and parsing are real mlx-swift-lm 3.33.0 / swift-transformers 1.4.0 / swift-jinja 3.2.1 code; logits come from Python mlx 0.32.5. Swift loading (`model.validate(tokenizer:)`, weight-key checks) was not run, so a model that loads in Python but not in Swift would be missed (the eval saw exactly this for Gemma 4 26B-A4B on 3.31.4). Re-run `swapcheck` against a real 3.33 build once the toolchain is upgraded.
- **Guided-generation proxy.** Python xgrammar 0.1.30 matches the vendored version, but the Swift loop's fast-forward commits and its optional whitespace and closing-token biases were not reproduced, and the Python mask added 1 to 24 ms per token in paired schema/free runs, so schema-mode times are inflated.
- **Small probe sets.** 11 agent tasks, one meeting, 83 cleanup cases, greedy decoding with thinking off. One agent task is 9 points. The 11-task subset over-weights lookup chains (3 of 11), the known weak spot, so it reads lower than the 30-task suite: Qwen3.5-4B scored 7/11 on the subset and 25/30 on the full suite.
- **One meeting.** T1 is 9.5k tokens; the eval used three meetings up to 29.6k. Long-context failures (truncation, degradation past 30k) are covered only by the context-fit arithmetic and the endpoint canary, not by a long-meeting probe.
- **Author-built gold.** The S2 checkers, the planted meeting items and the 83 cleanup cases were written by earlier agents in this project; the cleanup automatic score was calibrated against their hand adjudication (section 3.4), not re-adjudicated here.
- **Shared, contended machine.** All times are upper bounds. The disk was nearly full, so weights were downloaded and deleted one model at a time.
- **Conversions, not base repos.** Template findings are about the specific `mlx-community` / `lmstudio-community` / GGUF uploads tested (for example, the `mlx-community` Mistral-Small-3.2 and Hermes-3 conversions lack tool templates). Another upload of the same base model can behave differently, which is itself the argument for gating the exact revision.
- **Graph extraction was not probed dynamically.** The graph-role bar in section 4 relies on the eval's S4 results.

---

## 10. Lines to mirror in CLAUDE.md / README

CLAUDE.md and README.md do not exist yet (checked at 48185a0 on `feature/brand`). This report does not create them. These lines are written to be copied, and they deliberately do not repeat report 05's superseded cleanup defaults or "2-hour meeting is about 24k tokens".

**CLAUDE.md (engineering rules):**
- A user-swapped model is usable for a role only after the per-role gate passes on the user's Mac (static checks, protocol smoke test, role probe); results are stored per (repo, revision, engine version, prompt version). Evidence: `docs/research/gap-hf-model-swap-qualification.md`.
- swift-jinja sorts Swift dictionary keys: pass tool schemas as ordered `Jinja.Value` objects, never plain `[String: Any]`.
- Every LLM request sets thinking explicitly (`enable_thinking: false` unless the role wants reasoning) and includes Halo's system prompt with the local date.
- A model whose template thinks but has no `ReasoningConfig` needs a Halo reasoning adapter, or it is refused for agent, notes, graph and cleanup.
- Tool-call-shaped text in a final answer, and an empty answer after a tool result, are errors, not answers.
- Use `ToolCallPolicy(validation: .strict)`; mlx-swift-lm's default forwards schema-violating arguments.
- llama.cpp path: tokenize rendered templates with `add_special=false`; map `general.architecture` to a tool-call format; refuse GGUF swaps for agent, notes and graph until both exist.
- Notes require at least 40k tokens of context that fits this Mac's memory budget.
- The cleanup slot takes a cleanup profile (model plus prompt contract): the s1-mini v1 profile by default, or the generic-prompt profile for a model that scores at least 78/83 on the 83-case set with no answered dictated instructions. s1-mini stays resident as the CPU fallback.
- Local OpenAI-compatible servers (LM Studio, Ollama, oMLX) are opt-in external engines: loopback only, same probes plus a context-truncation canary, never the cleanup role.

**README (user-facing):**
- "You can use Hugging Face models whose architecture Halo's engines support. After a download, Halo spends a minute or two testing the model on your Mac for each job (assistant with tools, meeting notes, memory, dictation cleanup) and only offers it for the jobs it passed."
- "Models served by LM Studio, Ollama or oMLX can be used for the assistant and meeting notes as an external engine. Halo cannot verify where those servers run the model, and it does not use them for dictation."

---

## 11. Reproduction

Everything is in the session scratch directory `/private/tmp/claude-501/-Users-cameronkeith--paradev-projects-notwsprflow/a7855bd6-8353-4468-90d0-3370ca59e796/scratchpad/bench/gap-hf-model-swap-qualification/` (not committed; model weights were deleted after each run).

- `swapcheck/`: Swift 6.2 package. `Sources/MLXToolKit/` holds the verbatim mlx-swift-lm 3.33.0 sources (two prompt-cache helpers removed from `ToolCallFormat.swift`, `ReasoningBudgetTransition` copied out of `ThinkingBudget.swift`). `Sources/swapcheck/main.swift` has the commands `static`, `render`, `decode`, `gguf` and `parsetext`. Build with `swift build -c release`.
- `scripts/models.json`, `scripts/fetch_meta.py` (metadata and small files into `meta/`), `scripts/scenarios.json`, `scripts/pyrender.py` and `pyrender_sorted.py` (Python reference renders), `scripts/compare_static.py`, `scripts/static_table.py`, `scripts/xg_vocab.py`, `scripts/ctxfit.py`, `scripts/gguf_head.py` (streams GGUF headers only), `scripts/gguf_compare.py`, `scripts/parse_cases.py`.
- `scripts/gate.py` (the gate: Swift render and decode, mlx-lm forward pass, xgrammar 0.1.30; `RENDER=python TASKS=all` reproduces the key-order A/B), `scripts/run_gates.sh`, `scripts/dl_queue.sh`, `scripts/gc_blobs.py`, `scripts/roles_override.json`, `scripts/gate_summary.py`, `scripts/gate_volume.py`, `scripts/dyn_table.py`, `scripts/verdicts.py`, `misc/ws.swift` (GPU working set); S2 tasks, meetings and cleanup cases are imported from the two earlier gap directories next to it.
- Results: `results/swift_static.json`, `results/static_compare*.json`, `results/static_table.md`, `results/grammar_vocab.json`, `results/ctxfit.json`, `results/gguf_*.json`, `results/parse_robustness.json`, `results/gate/<model>/` (every Swift input and output, `report.json`, `cleanup_rows.json`), `results/gate_summary.json`. Logs in `logs/`, including `ollama_serve.log`.
- Environment: `venv/` (uv; mlx 0.32.5, mlx-lm 0.32.2, transformers 5.24.1, xgrammar 0.1.30, jsonschema 4.26.0).

---

## Sources

Source code and release metadata (read 2026-12-01):

- mlx-swift-lm 3.33.0 (2026-11-17): <https://github.com/ml-explore/mlx-swift-lm/tree/3.33.0>. Files used: `Libraries/MLXLMCommon/Tool/ToolCallFormat.swift`, `Tool/ToolCallFormatInference.swift`, `Tool/ToolCallProcessor.swift`, `Tool/TokenStreamDecoder.swift`, `Tool/Parsers/*`, `ChatConventionsRegistry.swift`, `ReasoningConfig.swift`, `QwenReasoningProtocol.swift`, `ReasoningEventEmitter.swift`, `Chat.swift` (`addToolMetadata`), `Evaluate.swift` (`buildStopTokenIds`, `promptPrimesReasoning`, `toolCallFormat ?? .json`), `BaseConfiguration.swift`; `Libraries/MLXLLM/LLMModelFactory.swift` (`_load`, type registry) and `Models/*.swift` (format and reasoning declarations); `Libraries/MLXVLM/VLMModelFactory.swift`; `Libraries/MLXGuidedGeneration/GuidedGenerationLoop.swift`, `TokenizerVocabExtractor.swift`, `XGrammarBridge.swift`, `README.md`; `Libraries/MLXCXGrammar/shim.cc` and `xgrammar/VERSION` (v0.1.30). Commits on `main` after 3.33.0 listed with `gh api repos/ml-explore/mlx-swift-lm/commits?since=2026-11-17T22:43:00Z`.
- swift-transformers 1.4.0 (2026-11-02): <https://github.com/huggingface/swift-transformers/tree/1.4.0> (`Sources/Tokenizers/Tokenizer.swift` `applyChatTemplate`, `Sources/Hub/Hub.swift` chat-template file loading).
- swift-jinja 3.2.1 (2026-11-17): <https://github.com/huggingface/swift-jinja/tree/3.2.1> (`Sources/Jinja/Value.swift` key sorting, `Sources/Jinja/Globals.swift` `strftime_now`, `raise_exception`).
- llama.cpp b12894 (2026-12-01) and v1.1.0 (2026-11-26): <https://github.com/ggml-org/llama.cpp> (`build-xcframework.sh`, `src/llama-arch.cpp`, `src/llama-vocab.cpp` add-BOS defaults and EOG list).
- XGrammar releases (v0.1.30 2026-01-17, v0.2.9 2026-11-09): <https://pypi.org/project/xgrammar/#history>.
- mlx 0.32.5 (2026-11-25), mlx-lm 0.32.2 (2026-10-16), transformers 5.24.1 (2026-11-24): PyPI.
- Model metadata, chat templates and GGUF headers: HF API `https://huggingface.co/api/models/<repo>?blobs=true&expand[]=...` and `.../resolve/main/<file>` (header bytes only), for the repos in `scripts/models.json`, queried 2026-12-01.
- s1-mini model card (control line, "not a chat model", English only, v1 tag): <https://huggingface.co/superwhisper/s1-mini>.

Endpoints:

- oMLX v0.8.4 (2026-11-26) README: <https://github.com/jundot/omlx> ("Tool Calling & Structured Output", "Models", security settings).
- Ollama v0.40.19 (2026-11-26) releases: <https://github.com/ollama/ollama/releases>; OpenAI compatibility: <https://docs.ollama.com/api/openai-compatibility>; context length defaults: <https://docs.ollama.com/context-length>; cloud models: <https://docs.ollama.com/cloud>; disabling cloud (`OLLAMA_NO_CLOUD`, `disable_ollama_cloud`): <https://docs.ollama.com/faq>.
- LM Studio OpenAI-compatible endpoints: <https://lmstudio.ai/docs/developer/openai-compat>; tool use: <https://lmstudio.ai/docs/developer/openai-compat/tools>; structured output: <https://lmstudio.ai/docs/developer/openai-compat/structured-output>.

GPU working set: measured with `MTLDevice.recommendedMaxWorkingSetSize` on this Mac; 16 GB figure (about 12.1 GiB on an M4 Mac mini) from a secondary write-up summarized in search results (<https://levelup.gitconnected.com/a-16gb-mac-mini-gives-local-ai-11-8gb-not-16-googles-12b-model-still-fit-with-4-6gb-left-43965e5f1a73>, M); Apple forum on the limit: <https://developer.apple.com/forums/thread/732035>.

Earlier Halo reports: `docs/research/05-local-llm-hf.md` (§6.3 metadata checks, §7 dialects, §11 defaults), `06-agent-graph.md` (S2, S4), `gap-local-llm-agent-summary-eval.md` (S2 tasks, meetings, Python-parser results, token sizing), `gap-cleanup-model-hot-path.md` (83-case set, guard, s1-mini decision).
