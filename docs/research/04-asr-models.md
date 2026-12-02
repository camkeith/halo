# 04: Whisper capabilities, fastest open ASR models, and Apple Silicon runtimes

Status: research report for Halo (native macOS dictation + meetings app). Snapshot date: **2026-11-30**.
Dev machine context: Apple M4 Max, 48 GB, macOS 26.1 (25B78), Xcode 26.0.1, Swift 6.2.

Confidence legend: **[H]** high (primary source checked or measured locally), **[M]** medium (single primary source or vendor doc), **[L]** low (secondary source, vendor marketing, or inference). "Vendor claim" marks numbers published by the party that sells or maintains the thing.

---

## 0. TL;DR

1. **The fastest accurate open ASR family on Apple Silicon is still NVIDIA's Parakeet FastConformer family (0.6B), run on the Neural Engine through Core ML.** As of 2026-11-30 there is no "Parakeet TDT v4" from NVIDIA; the newest NVIDIA releases are streaming and "unified" offline+streaming 0.6B models (Nemotron Speech Streaming, Parakeet Unified, Nemotron 3.5 ASR Streaming, Nemotron Unified ASR) plus a 30B-A4B speech-LLM (Nemotron 3.5 Transcribe). Community post-trainings of Parakeet TDT 0.6B v3 (moondream **Parakeet Ultra**, FluidVoice **Fluid Speech Pro**, Fermion **Phonon-2/2.5**) are now more accurate than the NVIDIA original at the same speed and license (CC-BY-4.0). [H]
2. **Runtime: Core ML on the ANE via FluidAudio (Swift, Apache-2.0) should be Halo's primary ASR runtime**, for both dictation and meetings. It is the most mature Swift SDK (v0.18.5, 2026-11-29), already powers dozens of shipping Mac dictation and meeting apps, and covers ASR, streaming ASR, custom-vocabulary boosting, Silero VAD, ITN, and four diarizers in one package. Running ASR on the ANE also keeps the GPU free for Halo's local LLM (MLX). [H for features, M for the contention argument]
3. **MLX Swift is the right *secondary* backend** for "swap in another HF ASR model" (Qwen3-ASR, Whisper, Voxtral Realtime, Cohere Transcribe, Granite Speech, Canary, etc.) through **mlx-audio-swift** (MIT). MLX beats Core ML for LLM-style autoregressive ASR decoders; Core ML/ANE beats MLX for FastConformer/CTC/TDT encoders. [M]
4. **Blocking toolchain finding:** current MLX Swift (mlx-swift >= 0.31.6, July 2026) and mlx-audio-swift (v0.2.x) declare `swift-tools-version: 6.3`. The dev machine's Swift 6.2 (Xcode 26.0.1) **refuses to build them** (verified locally). Xcode 26.4+ ships Swift 6.3 and requires macOS 26.2+. Upgrade macOS and Xcode before committing to MLX Swift anywhere in Halo (this also affects the LLM side). FluidAudio builds on Swift 6.0+. [H]
5. **Dictation recommendation:** push-to-talk audio is short (under the 15 s Parakeet window), so run **batch Parakeet TDT 0.6B v3-family (Parakeet Ultra weights) on release** via FluidAudio, with **CTC keyword boosting** for user vocabulary, **Silero VAD** for hands-free/always-on modes, and optionally **Parakeet EOU 120M or Parakeet Unified streaming** for a live preview in the floating bar. Expected release-to-text latency on M-series is roughly 0.1 to 0.3 s for a few seconds of speech. [M]
6. **Meetings recommendation:** live captions with a cache-aware streaming model (**Nemotron Speech Streaming 0.6B** English, or **Nemotron Unified ASR 0.6B** for 25 European languages) plus streaming diarization (**LS-EEND** or **Nemotron 3 Diarization**), then a **post-meeting re-transcription** of the full recording with batch Parakeet Ultra (1 h in roughly 10 to 25 s on M-series) and **offline pyannote community-1 diarization** (FluidAudio port, ~300x real time). Record mic and system audio as separate tracks. [M]
7. **Apple SpeechAnalyzer (macOS 26) is a strong zero-download fallback**: measured on this M4 Max at ~71x real time on an 80 s clip and 125 ms for a 4.8 s clip; 31 locales here, including zh/ja/ko/ar which Parakeet lacks. It has no diarization, no language ID, and no custom vocabulary on `SpeechTranscriber` (only on `DictationTranscriber`). [H]
8. **Whisper is no longer the speed/accuracy leader** (large-v3-turbo: 8.75 avg WER on the current leaderboard vs 7.04 for Parakeet v3 and 6.06 for Fluid Speech Pro), but it is still the reference for *capabilities* users expect: 99 languages, translate-to-English, language ID, prompts, word timestamps. Halo should cover the gaps (translation, LID, >25 languages) with a pluggable second engine rather than make Whisper the default. [H]

---

## 1. Method

- Hugging Face Hub API for model metadata (creation dates, licenses, parameter counts, languages) and raw model cards.
- **Open ASR Leaderboard**: data extracted directly from the live Gradio app config of `hf-audio/open_asr_leaderboard` (version **1.17.0, 26 Nov 2026**). The underlying results datasets are private, so the rendered table is the source of truth.
- GitHub API / `gh` for repo metadata, release dates, READMEs, Package.swift manifests.
- Vendor docs (FluidAudio Benchmarks.md, speech-swift asr-wer.md, NVIDIA/Qwen/IBM/Mistral cards).
- **Local measurements on this M4 Max** (macOS 26.1): Apple `SpeechTranscriber` locale list and a small speed test; Swift 6.2 vs tools-version 6.3 manifest test. Scripts lived in the session scratchpad only.
- No Python packages were installed and no models were downloaded into the user's caches (a separate benchmark agent owns hands-on benchmarking).

---

## 2. Part A: OpenAI Whisper capabilities (the feature baseline users expect)

Sources: [openai/whisper README](https://github.com/openai/whisper), [`transcribe.py`](https://github.com/openai/whisper/blob/main/whisper/transcribe.py), [`decoding.py`](https://github.com/openai/whisper/blob/main/whisper/decoding.py), [whisper-large-v3-turbo card](https://huggingface.co/openai/whisper-large-v3-turbo), [paper arXiv:2212.04356](https://arxiv.org/abs/2212.04356). Latest PyPI/GitHub release `v20250625` (2025-06-26). OpenAI has published **no new open Whisper weights since large-v3-turbo (2024-10-01)**; the HF `openai` org shows nothing newer, and OpenAI's newer `gpt-transcribe` is API-only. [H]

### 2.1 Model sizes

| Size | Params | English-only | Multilingual | VRAM (OpenAI est.) | Relative speed (A100) |
|---|---|---|---|---|---|
| tiny | 39 M | tiny.en | tiny | ~1 GB | ~10x |
| base | 74 M | base.en | base | ~1 GB | ~7x |
| small | 244 M | small.en | small | ~2 GB | ~4x |
| medium | 769 M | medium.en | medium | ~5 GB | ~2x |
| large (v1, v2, v3) | 1550 M | n/a | large | ~10 GB | 1x |
| turbo (large-v3-turbo) | 809 M | n/a | turbo | ~6 GB | ~8x |

`large-v3-turbo` is large-v3 with the decoder pruned from **32 to 4 layers** and fine-tuned; it is **not trained for translation** (with `--task translate` it returns the source language). [H]
Related: **distil-large-v3.5** (756 M, English-only, MIT; ~1.5x faster than turbo, usable as a speculative-decoding draft for large-v3). [H, [card](https://huggingface.co/distil-whisper/distil-large-v3.5)]

### 2.2 Capability inventory

| Capability | How Whisper does it | Notes for Halo |
|---|---|---|
| Multilingual transcription | 99 languages in the tokenizer; quality varies a lot by language | Parakeet v3 family covers 25 European languages; Qwen3-ASR 30 languages + 22 Chinese dialects; SpeechAnalyzer 31 locales |
| Translate to English | `task="translate"` (X to English only) | Not in turbo. Alternatives: Canary-1b-v2 (X<->En, 25 langs), Granite Speech 5.0 2B (AST), Nemotron 3.5 Transcribe (speech translation). Or ASR + Halo's LLM |
| Language identification | `detect_language()` on the first 30 s (99-way) | Parakeet v3 auto-detects internally but does not expose a language tag in common runtimes; Nemotron 3.5 ASR/Unified have `auto` + language tags; Qwen3-ASR outputs LID; SpeechAnalyzer has **no** LID (per [Argmax](https://www.argmaxinc.com/blog/apple-and-argmax)) |
| Segment timestamps | Timestamp tokens (20 ms grid) predicted by the decoder | TDT/RNNT/CTC models give token/word timing natively and more reliably |
| Word timestamps | `word_timestamps=True`: DTW over cross-attention "alignment heads"; punctuation merged via `prepend_punctuations` / `append_punctuations` | Parakeet: native word/segment timestamps; Qwen3-ASR needs separate Qwen3-ForcedAligner (5 min max, 11 langs); Cohere Transcribe: none |
| Prompting / vocabulary biasing | `initial_prompt` (prompt truncated to the last 223 tokens, i.e. `n_text_ctx // 2 - 1`); `carry_initial_prompt=True` re-prepends it on every 30 s window (PR #2343, merged 2024-10-26, first shipped in v20250625); `condition_on_previous_text`; `prefix` | Users expect "teach it my names/jargon". Alternatives: FluidAudio CTC keyword boosting, parakeet-mlx beam `boost.words`, Granite 5.0 keyword list (up to 2000), SpeechAnalyzer `DictationTranscriber` contextual strings |
| Temperature fallback | `temperature=(0.0, 0.2, ..., 1.0)`; retry when gzip compression ratio > 2.4 or avg logprob < -1.0 | Exists because seq2seq decoders loop/hallucinate. Transducer models (TDT/RNNT) do not need it |
| Silence handling | `no_speech_threshold=0.6` combined with logprob threshold; `hallucination_silence_threshold` skips long silences when a hallucination is suspected (needs word timestamps) | Use an external VAD (Silero) in front of any model |
| Decoding search | greedy, beam (`beam_size`, `patience`, `length_penalty`), sampling (`best_of`), `suppress_tokens`, `suppress_blank` | |
| Long-form | Sequential 30 s sliding window, seeking by the last predicted timestamp; `clip_timestamps` to process ranges; HF Transformers also offers a faster "chunked" algorithm | Parakeet: up to 24 min in one pass with full attention (A100), ~3 h with local attention; runtimes chunk at ~15 s (FluidAudio) or 120 s (parakeet-mlx) |
| Punctuation and casing | Implicit in training data | Parakeet v2/v3, Nemotron streaming/unified, Canary, Qwen3, Cohere, Granite all output PnC; Parakeet EOU 120M and some CTC models do **not** |
| Output formats | txt, vtt, srt, tsv, json; subtitle shaping (`max_line_width`, `max_line_count`, `max_words_per_line`); JSONL added on `main` 2026-07-28 (unreleased) | Trivial to reimplement |
| Streaming | **Not native** (30 s receptive field); "streaming" ports re-decode growing buffers | Native streaming: Nemotron cache-aware RNNT, Parakeet Unified, Parakeet EOU, Kyutai STT, Moonshine Streaming, Voxtral Realtime, SpeechAnalyzer |
| License | MIT (code and weights per repo; the HF card for large-v3 lists Apache-2.0) | Most permissive in the space |

**Known Whisper failure modes users have learned to expect:** hallucinated text on silence/music, repetition loops, dropped words at 30 s boundaries, weaker numerals/entities in some languages, and a latency floor when used for streaming. [H]

### 2.3 What the fast alternatives lack (gap matrix)

| Feature | Whisper | Parakeet v3 family | Nemotron streaming/unified | Qwen3-ASR | SpeechAnalyzer |
|---|---|---|---|---|---|
| Languages | 99 | 25 EU | 1 (EN) / 25 EU / 40 locales | 30 + 22 dialects | 31 locales (11 langs) |
| Translate to EN | yes (not turbo) | no | no | no (not advertised) | no |
| Language ID output | yes | implicit, not exposed | yes (`auto`, tags) | yes | no |
| Word timestamps | yes (DTW) | yes (native) | yes | via aligner model | yes (audio time ranges) |
| Prompt / vocab biasing | yes (prompt) | via external CTC boosting or beam boosting | not built in | not documented in open card | `DictationTranscriber` only |
| Native streaming | no | buffered only | yes | vLLM-only in Python | yes |
| PnC | yes | yes | yes | yes | yes, plus ITN ("3 p.m.") |

---

## 3. Part B: Fastest accurate open ASR models (as of 2026-11-30)

### 3.1 Open ASR Leaderboard snapshot (v1.17.0, 26 Nov 2026)

Source: live app config of [hf-audio/open_asr_leaderboard](https://huggingface.co/spaces/hf-audio/open_asr_leaderboard); methodology in [constants.py](https://huggingface.co/spaces/hf-audio/open_asr_leaderboard/blob/main/constants.py) and [GitHub README](https://github.com/huggingface/open_asr_leaderboard). [H]

Important methodology changes vs the 2024-2025 leaderboard most people remember:
- The default English average now uses **9 sets**: AMI-Cleaned, Earnings22-Cleaned-AA-chunked, GigaSpeech-Cleaned, SPGISpeech, URGENT24 (noisy), Voice Arena Monsoon (en-IN conversational), VoxPopuli-AA-Cleaned, and two **private** sets (scripted, conversational). LibriSpeech and TED-LIUM are no longer in the default average. Old numbers (e.g. "Parakeet v2 = 6.05") are **not comparable** to new ones.
- **RTFx is measured on 1x NVIDIA H200 with batching** via HF Jobs. It says nothing about single-stream latency on a Mac; use it only for relative ordering.
- New **VoiceCodeBench Entity Match** (code, identifiers, numbers; higher is better), relevant for dictation by technical users.

Selected rows (open-weight unless marked API; ranks are among all 70 rows):

| Rank | Model | Avg WER | RTFx (H200) | AMI-Cleaned | Entity Match | Params | License |
|---|---|---|---|---|---|---|---|
| 1 | yoob/yoob-asr-pro-v1 (API) | 4.47 | n/a | 4.93 | 84.21 | n/a | proprietary |
| 3 | ishiki-labs/ishiki-asr-1.0 (ensemble) | 5.02 | 281 | 6.11 | 79.76 | ensemble | open, ensemble |
| 8 | oruk/oruk-fourier-2b | 5.52 | 254 | 6.73 | 90.01 | 2.0B | **CC-BY-NC-4.0** |
| 10 | TheStageAI/thewhisper-large-v3-turbo | 5.65 | 1211 | 7.01 | 83.13 | 0.81B | CC-BY-4.0 weights, vendor SDK + token |
| 12 | Musci-research/Musci-ASR-qwen-1019-hf | 5.70 | 775 | 6.53 | 89.88 | 2.0B | Apache-2.0 |
| **17** | **FluidVoice-Labs/fluid-speech-pro** | **6.06** | **3690** | 7.55 | 83.87 | 0.63B | CC-BY-4.0 |
| 20 | nvidia/NVIDIA-Nemotron-3.5-Transcribe-30B-A4B | 6.13 | 473 | 7.78 | 85.70 | 33.7B (4B active) | OpenMDW-1.1 |
| 21 | Qwen/Qwen3-ASR-1.7B | 6.15 | 836 | 8.31 | 86.64 | 2.3B | Apache-2.0 |
| 23 | moondream/parakeet-ultra | 6.56 | 1198 | 8.42 | 84.41 | 0.63B | CC-BY-4.0 |
| 26 | Reson8/Rumble-2-Flash | 6.60 | 6338 | 9.24 | 85.29 | 0.51B | Apache-2.0 |
| 27 | ibm-granite/granite-speech-5.0-2b | 6.68 | 548 | 6.96 | 72.94 | 2.3B | Apache-2.0 |
| 28 | CohereLabs/cohere-transcribe-03-2026 | 6.72 | 924 | 7.02 | 79.62 | 2.1B | Apache-2.0 (gated click-through) |
| 35 | nvidia/canary-qwen-2.5b | 6.92 | 882 | 7.91 | 83.20 | 2.6B | CC-BY-4.0 |
| 36 | nvidia/parakeet-tdt-0.6b-v2 | 6.93 | 6148 | 9.09 | 85.70 | 0.6B | CC-BY-4.0 |
| 41 | nvidia/parakeet-tdt-0.6b-v3 | 7.04 | 6322 | 9.42 | 78.81 | 0.6B | CC-BY-4.0 |
| 43 | FermionResearch/Phonon-2.5-English | 7.05 | 2111 | 8.68 | 82.12 | 0.6B (156 MB low-bit) | CC-BY-4.0 |
| 44 | Qwen/Qwen3-ASR-0.6B | 7.07 | 750 | 9.33 | 80.84 | 0.94B | Apache-2.0 |
| 48 | ibm-granite/granite-speech-5.0-470m-turboctc | 7.41 | 21435 | 7.71 | 58.03 | 0.47B | Apache-2.0 |
| 49 | mistralai/Voxtral-Small-24B-2507 | 7.44 | 101 | 13.25 | 88.06 | 24B | Apache-2.0 |
| 50 | nvidia/nemotron-speech-streaming-en-0.6b | 7.47 | 1116 | 8.84 | 75.57 | 0.6B | NVIDIA Open Model License |
| 53 | openai/whisper-large-v3 | 8.24 | 471 | 13.63 | 87.31 | 1.55B | MIT |
| 54 | mistralai/Voxtral-Mini-3B-2507 | 8.32 | 180 | 13.57 | 84.68 | 4.7B | Apache-2.0 |
| 55 | nvidia/canary-1b-v2 | 8.43 | 1854 | 13.03 | 75.84 | 1.0B | CC-BY-4.0 |
| 58 | openai/whisper-large-v3-turbo | 8.75 | 809 | 13.88 | 85.76 | 0.81B | MIT |
| 62 | microsoft/VibeVoice-ASR | 9.54 | 218 | 12.02 | 83.20 | 8.7B | MIT |
| 63 | mistralai/Voxtral-Mini-4B-Realtime-2602 | 9.72 | 103 | 13.34 | 83.67 | 4.4B | Apache-2.0 |
| 68 | nvidia/nemotron-3.5-asr-streaming-0.6b | 11.09 | 1353 | 13.43 | 59.78 | 0.64B | OpenMDW-1.1 |

Long-form English (Earnings21/22, CORAAL): Nemotron 3.5 Transcribe 10.52; Cohere 11.88; **Parakeet v3 12.60 (RTFx 1419)**; whisper-large-v3-turbo 12.82; canary-qwen 12.94; Parakeet v2 13.08; distil-large-v3.5 13.31. [H]

Multilingual (8 languages incl. zh and hi; "ER" = WER or CER): Qwen3-ASR-1.7B 5.94 (best open model with full coverage); whisper-large-v3 7.76; Qwen3-ASR-0.6B 9.37; Voxtral Realtime 9.50; whisper-large-v3-turbo 9.94; Nemotron 3.5 ASR streaming 10.89. Parakeet v3 covers 6 of 8 (de 4.12, fr 5.40, it 4.73, es 3.71, pt 6.08, nl 7.53); Parakeet Ultra improves each (de 3.78, fr 5.01, it 4.14, es 3.40, pt 4.88, nl 6.69). [H]

Takeaways:
- **Best accuracy per parameter that runs comfortably on a Mac: Parakeet v3-family post-trainings (0.63B).** Fluid Speech Pro is the most accurate open model under 1B on the leaderboard; Parakeet Ultra is close and is FluidAudio's recommended default. [H]
- Bigger "speech-LLM" models (Qwen3-ASR-1.7B, Granite 5.0 2B, Cohere 2B, Nemotron 3.5 Transcribe 30B-A4B) buy roughly 0.5 to 1 WER point at 3x to 50x the compute. They are candidates for an optional "max accuracy" post-meeting pass, not for dictation latency. [M]
- **Whisper still wins Entity Match** among popular open models (large-v3 87.3), so for code/identifier-heavy dictation the gap to Parakeet is smaller than the WER suggests; Parakeet v2 (85.7) and Ultra (84.4) are close, Parakeet v3 (78.8) is notably worse. [H]

### 3.2 Per-candidate detail

All dates are Hugging Face repo creation or the card's stated release date. "LB" = Open ASR Leaderboard v1.17.0.

#### NVIDIA Parakeet / Canary / Nemotron (NeMo)

| Model | Released | Params | Langs | Arch | Streaming | Timestamps | PnC | License | Key numbers |
|---|---|---|---|---|---|---|---|---|---|
| [parakeet-tdt-0.6b-v2](https://huggingface.co/nvidia/parakeet-tdt-0.6b-v2) | 2025-05-01 | 0.6B | EN | FastConformer-TDT | buffered only | word + segment | yes | CC-BY-4.0 | LB 6.93; LS clean 1.69 / other 3.19 (card, old LB) |
| [parakeet-tdt-0.6b-v3](https://huggingface.co/nvidia/parakeet-tdt-0.6b-v3) | 2025-08-14 | 0.6B | 25 EU, auto-detect | FastConformer-TDT | buffered only | word + segment | yes | CC-BY-4.0 | LB 7.04; up to 24 min per pass (A100), 3 h with local attention; [tech report](https://arxiv.org/abs/2509.14128) |
| [canary-1b-v2](https://huggingface.co/nvidia/canary-1b-v2) | 2025-08-14 | 1.0B | 25 EU | FastConformer enc + Transformer dec | no | yes | yes | CC-BY-4.0 | LB 8.43; **ASR + translation X<->En** |
| [canary-qwen-2.5b](https://huggingface.co/nvidia/canary-qwen-2.5b) | 2025-06/07 | 2.6B | EN | SALM (FastConformer + Qwen3-1.7B) | no | no | yes | CC-BY-4.0 | LB 6.92 |
| [parakeet_realtime_eou_120m-v1](https://huggingface.co/nvidia/parakeet_realtime_eou_120m-v1) | 2025-10-10 | 120M | EN | cache-aware streaming + `<EOU>` token | **yes, 80-160 ms** | yes | **no PnC** | NVIDIA OML | end-of-utterance detection for voice agents |
| [nemotron-speech-streaming-en-0.6b](https://huggingface.co/nvidia/nemotron-speech-streaming-en-0.6b) | 2026-01-05, updated 2026-03-13 | 0.6B | EN | cache-aware FastConformer-RNNT | **yes**, chunk 80/160/560/1120 ms | yes | yes | NVIDIA OML | old-LB avg 6.93 @1.12 s, 7.07 @0.56 s, 7.67 @0.16 s, 8.43 @0.08 s; current LB 7.47 |
| [parakeet-unified-en-0.6b](https://huggingface.co/nvidia/parakeet-unified-en-0.6b) | 2026-04-07 | 0.6B | EN | unified offline + chunked streaming RNNT | **yes** (buffered), 160-2080 ms | yes | yes | NVIDIA OML | old-LB avg offline 5.91; 6.29 @1.12 s; 6.52 @0.56 s; 6.92 @0.32 s; 8.44 @0.16 s |
| [nemotron-3.5-asr-streaming-0.6b](https://huggingface.co/nvidia/nemotron-3.5-asr-streaming-0.6b) | 2026-06-04 | 0.64B | 40 locales, LID prompt, `auto` | cache-aware RNNT | yes, 80-1120 ms | yes | yes | OpenMDW-1.1 | LB 11.09 English (weaker than EN-only model) |
| [nemotron-labs-unified-asr-0.6b](https://huggingface.co/nvidia/nemotron-labs-unified-asr-0.6b) | 2026-08-21 | 0.6B | 25 EU | unified offline + streaming | yes (buffered) | yes | yes | OpenMDW-1.1 | "Nemotron Labs" (research-grade label) |
| [NVIDIA-Nemotron-3.5-Transcribe-30B-A4B](https://huggingface.co/nvidia/NVIDIA-Nemotron-3.5-Transcribe-30B-A4B) | 2026-10-07 | 33.7B total, ~4B active (MoE) | 40 | ~600M ASR encoder + 30B-A4B LLM | no | word timestamps, speaker labels | yes | OpenMDW-1.1 | LB 6.13; long-form 10.52; GGUF, FP8, NVFP4 and community MLX 4-bit exist |

Notes:
- License split matters: **CC-BY-4.0** (attribution only), **NVIDIA Open Model License** (commercial OK; ship the agreement + a "Licensed by NVIDIA Corporation under the NVIDIA Open Model License" notice; rights terminate if you bypass built-in guardrails; last updated 2025-10-24, [terms](https://www.nvidia.com/en-us/agreements/enterprise-software/nvidia-open-model-license/)), and **OpenMDW-1.1** (MIT-like permissive "deal without restriction", keep notices, patent-litigation termination, outputs unrestricted; [text](https://openmdw.ai/license/1-1/)). [H]
- FluidInference's Core ML repack of Parakeet Unified is tagged CC-BY-4.0 on HF while NVIDIA's upstream is NVIDIA OML; **treat the upstream license as governing**. [H for the discrepancy]
- NVIDIA now ships its own local runtime, **[NeMo-Speech.cpp](https://github.com/NVIDIA/NeMo-Speech.cpp)** (Apache-2.0, ggml/GGUF, C ABI, Metal build; v0.3.0 2026-10-30) with day-0 support for Nemotron/Parakeet/Sortformer. See Part C. [H]

#### Parakeet v3 derivatives (all CC-BY-4.0 unless noted, all 25 EU languages unless noted)

| Model | Released | What it is | Accuracy | Apple runtimes |
|---|---|---|---|---|
| [moondream/parakeet-ultra](https://huggingface.co/moondream/parakeet-ultra) | 2026-09-22 | full-precision post-training of v3, same arch/tokenizer | LB 6.56 (v3: 7.04); FluidAudio full LS clean/other 2.13/3.81 vs v3 2.27/4.12; FLEURS 24-lang mean 11.67 vs 14.81 | **FluidAudio Core ML (`.ultra`)**, mlx-audio-swift (dense export) |
| [FluidVoice-Labs/fluid-speech-pro](https://huggingface.co/FluidVoice-Labs/fluid-speech-pro) | 2026-10-30 (card: "November 2026") | v3 + one small extra block (0.63B); optional "Clean mode" (drops fillers/repeats) | LB 6.06, best open <1B; URGENT24 noise 9.83 | Core ML (FluidAudio, clean mode "not yet"), MLX (parakeet-mlx), ONNX, GGUF. **Very new; vendor claims** |
| [moondream/parakeet-redux](https://huggingface.co/moondream/parakeet-redux) | 2026-09-18 | ternary (2-bit) v3, 178-220 MB | FluidAudio: LS clean 2.71 (worse EN), FLEURS 13.06 (better than v3) | FluidAudio (macOS 15+), mlx-audio-swift |
| [FermionResearch/Phonon-2.5](https://huggingface.co/FermionResearch/Phonon-2.5) (+ English) | 2026-10-22 | low-bit v3 derivative, 156 MB | LB 7.16 (EN variant 7.05); FLEURS 25-lang 11.71 (vendor) | MLX (`fermion-research[mlx]`), FluidAudio (GPU encoder), mlx-audio-swift |
| Phonon-2 / Bark 3.0 (+Clean) | 2026 | English-only quantization-aware retrains of v3; Bark 3.0 Clean drops fillers | FluidAudio: Phonon-2 LS 2.47/4.62, fastest on ANE (159x); Bark test-other 4.96/4.66 | FluidAudio (macOS 15+) |
| oruk/orukeet | 2026 | v3 derivative | n/a | **CC-BY-SA-4.0** (share-alike; avoid unless reviewed) |

#### Whisper family

| Model | Released | Params | Notes |
|---|---|---|---|
| whisper-large-v3-turbo | 2024-10-01 | 809M | LB 8.75; long-form 12.82; 99 langs; no translation. MIT |
| whisper-large-v3 | 2023-11-07 | 1.55B | LB 8.24; translation supported |
| distil-large-v3.5 | repo 2024-12-05 | 756M | English; long-form 13.31; MIT |
| TheStageAI/thewhisper-large-v3-turbo | 2025-10-27, updated 2026-11-19 | 809M | LB 5.65 (rank 10). Weights CC-BY-4.0 but usage documented through TheStage's "Elastic Models" SDK with an access token; has an Apple/Core ML SDK. **Vendor lock-in risk; not evaluated further** [M] |

#### Speech-LLM and other non-NVIDIA models

| Model | Released | Params | Langs | Streaming | Timestamps | License | Notes |
|---|---|---|---|---|---|---|---|
| [Qwen3-ASR-1.7B / 0.6B](https://huggingface.co/Qwen/Qwen3-ASR-1.7B) | 2026-01-28 ([paper](https://arxiv.org/abs/2601.21337)) | 2.3B / 0.94B | 30 + 22 Chinese dialects, LID | yes, but only via vLLM in Python | via [Qwen3-ForcedAligner-0.6B](https://huggingface.co/Qwen/Qwen3-ForcedAligner-0.6B) | Apache-2.0 | LB 6.15 / 7.07; best open multilingual; MLX ports in mlx-audio-swift and speech-swift |
| [Cohere Transcribe 03-2026](https://huggingface.co/CohereLabs/cohere-transcribe-03-2026) | 2026-03-26 | 2B | 14 (no auto LID; must pass language) | no | **no** | Apache-2.0, gated click-through | LB 6.72; long-form 11.88; 35 s per-call cap in FluidAudio port |
| [Granite Speech 5.0 2B](https://huggingface.co/ibm-granite/granite-speech-5.0-2b) | 2026-10-07 | 2.3B | en, fr, de, es, pt, ja | no | n/a | Apache-2.0 | LB 6.68; **keyword-list biasing up to 2000 terms**; speech translation |
| [Granite Speech 5.0 470M TurboCTC](https://huggingface.co/ibm-granite/granite-speech-5.0-470m-turboctc) | 2026-08-25 EN-only; multilingual update 2026-10-21 | 0.47B | 7 | non-autoregressive CTC | CTC frames | Apache-2.0 (the `-nc` variant is CC-BY-NC-SA) | LB 7.41 (leaderboard still lists the English-only revision; IBM reports 5.51 vs 5.78 on its own 9-set average for the multilingual update), RTFx 21k; weak Entity Match (58) |
| [Reson8 Rumble-2-Flash](https://huggingface.co/Reson8/Rumble-2-Flash) | 2026-10-14 | 0.51B | 45 | no | n/a | Apache-2.0 | LB 6.60; options for digits/fillers/verbatim; Transformers/vLLM only so far (no Apple port found) |
| [Voxtral Mini 4B Realtime 2602](https://huggingface.co/mistralai/Voxtral-Mini-4B-Realtime-2602) | 2026-01/02 ([report](https://arxiv.org/abs/2602.11298)) | 4.4B | 13 | **yes, 80 ms to 2.4 s delay (480 ms recommended)** | n/a | Apache-2.0 | LB 9.72; FLEURS avg 8.72 @480 ms; MLX fp16 port in mlx-audio-swift. Heavy for dictation |
| Voxtral Mini 3B / Small 24B (2507) | 2025-07 | 4.7B / 24B | 8 | no | n/a | Apache-2.0 | LB 8.32 / 7.44. "Voxtral Mini Transcribe 2.0" appears API-only (no HF repo found) [M] |
| [Kyutai STT 1B en_fr / 2.6B en](https://huggingface.co/kyutai/stt-1b-en_fr) | 2025-06 | 1B / 2.6B | en+fr / en | **yes**, 0.5 s / 2.5 s delay; semantic VAD (1B) | token timestamps | CC-BY-4.0 | Not on current LB. Official MLX weights; Swift via speech-swift. Repo quiet since 2026-01 |
| [Moonshine Streaming tiny/small/medium](https://huggingface.co/moonshine-ai/moonshine-streaming-medium) | 2026-01-06 | 34M / 123M / 245M | EN (+ per-language small/tiny models, 2026-08) | **yes**, 80 ms lookahead encoder | n/a | MIT | Vendor old-LB avg 12.01 / 7.84 / 6.65; Swift bindings in [moonshine-ai/moonshine](https://github.com/moonshine-ai/moonshine) (v0.1.6, 2026-11-06). AR decoder can hallucinate |
| [VibeVoice-ASR](https://huggingface.co/microsoft/VibeVoice-ASR) (+ Streaming 1.5B/7B) | 2026-01-21 (+2026-09-02) | 8.7B (1.5B streaming = 2.8B total) | 51 | streaming variants | speaker-attributed long-form | MIT | LB 9.54; single-pass long-form with speakers; heavy |
| [MOSS-Transcribe-Diarize](https://huggingface.co/OpenMOSS-Team/MOSS-Transcribe-Diarize) | 2026-05-19 | 0.9B | en, zh | no | timestamps + speaker labels | Apache-2.0 | LB 6.91; ports in speech-swift and mlx-audio-swift |
| Meta Omnilingual ASR ([facebook/omniASR-*](https://huggingface.co/facebook)) | 2025-11-27 | 300M to 7B | 1600+ | no | CTC | Apache-2.0 | LB 9.5 to 13.3 English; only relevant for long-tail languages |

#### Apple SpeechAnalyzer / SpeechTranscriber (macOS 26+, iOS 26+)

Sources: [Speech framework docs](https://developer.apple.com/documentation/speech), [SpeechTranscriber](https://developer.apple.com/documentation/speech/speechtranscriber), [DictationTranscriber](https://developer.apple.com/documentation/speech/dictationtranscriber), [SpeechDetector](https://developer.apple.com/documentation/speech/speechdetector), [AnalysisContext](https://developer.apple.com/documentation/speech/analysiscontext), [WWDC25 session 277](https://developer.apple.com/videos/play/wwdc2025/277/).

- Modules: `SpeechTranscriber` (general/conversation, newer model), `DictationTranscriber` (system-dictation-like, older devices, **supports biasing and custom vocabulary**), `SpeechDetector` (VAD, gates a transcriber, sensitivity levels). `AnalysisContext.contextualStrings` exists but Apple only documents accuracy biasing for `DictationTranscriber`. [H]
- Options: reporting `volatileResults` (tentative partials), `fastResults` (lower latency, lower accuracy), `alternativeTranscriptions`; attributes `audioTimeRange` (timestamps) and `transcriptionConfidence`; transcription option `etiquetteReplacements` (redaction). Presets include `progressiveTranscription` and `timeIndexedProgressiveTranscription` for live audio. [H]
- **Measured locally on this M4 Max (macOS 26.1):** `SpeechTranscriber.isAvailable == true`; **31 supported locales** (ar-SA; de-AT/CH/DE; en-AU/CA/GB/IE/IN/NZ/SG/US/ZA; es-CL/ES/MX/US; fr-BE/CA/CH/FR; it-CH/IT; ja-JP; ko-KR; pt-BR/PT; yue-CN; zh-CN/HK/TW), 9 English locales pre-installed; `DictationTranscriber` reports 43 locales. [H]
- **Measured locally, speed** (`.transcription` preset, en-US, file input, warm, single run, synthetic `say` TTS audio so WER is not meaningful): 4.80 s clip in **0.125 s**; 80.6 s clip in **1.14 s (~71x real time)**. Output was verbatim with ITN ("3 p.m."). [H for this setup; real mic audio will differ]
- Third-party accuracy: Inscribe (M2 Pro, LibriSpeech): SpeechAnalyzer 2.12 / 4.56 WER (clean/other) vs WhisperKit Whisper Small 3.74 / 7.95; about 3x faster than Whisper Small ([source](https://get-inscribe.com/blog/apple-speech-api-benchmark.html), via [GIGAZINE 2026-07-14](https://gigazine.net/gsc_news/en/20260714-apple-speech-analyzer-benchmark/)). Argmax (2025-06-20, 10% Earnings22, M4 Mac mini, macOS 26 beta 1): SpeechTranscriber 14.0 WER / 70x vs Parakeet v2 (Argmax Pro) 11.7 / 359x ([source](https://www.argmaxinc.com/blog/apple-and-argmax)). [M]
- Limits: no diarization, no language ID, no translation, model assets managed by the OS (`AssetInventory`), closed source, behavior can change with OS updates. Free, zero app download size, likely the most power-efficient option. [H/M]

---

## 4. Part C: Runtimes on Mac and Swift integration

### 4.1 Runtime comparison

| Runtime | Lang / API | Accelerator | Models (ASR) | Streaming / partials | VAD / diarization | Swift effort | License | Latest release | Activity |
|---|---|---|---|---|---|---|---|---|---|
| **[FluidAudio](https://github.com/FluidInference/FluidAudio)** | Swift (SPM, tools 6.0; macOS 14+/iOS 17+) | **Core ML, ANE-first** (some models GPU) | Parakeet TDT v2/v3/Ultra/Redux, Phonon-2/2.5, Bark 3.0, TDT-CTC-110M, Parakeet Unified (batch+stream), Nemotron Streaming EN + multilingual, Nemotron Unified, Parakeet EOU 120M, Cohere Transcribe, SenseVoice, Paraformer, LFM3-Audio, Nemotron 3.5 Transcribe Lite | sliding-window for TDT; true streaming for EOU / Nemotron / Unified; volatile + final; EOU events | Silero VAD (Core ML); diarization: pyannote community-1 offline, pyannote 3.1 online, Sortformer, LS-EEND, Nemotron 3; speaker embeddings | **Lowest** (native async Swift, model download/cache, `ModelHub.offlineMode`, custom registry, package traits) | Apache-2.0 (models: per upstream) | v0.18.5, 2026-11-29 | Very high; 3.3k stars; dozens of shipping Mac apps |
| **[mlx-audio-swift](https://github.com/Neywa-Labs/mlx-audio-swift)** (formerly Blaizzy) | Swift (SPM, **tools 6.3**, macOS 14+) | MLX (GPU) | ~30 STT families: Parakeet (incl. Ultra/Redux), Nemotron ASR (streaming sessions), Qwen3-ASR + aligner, Whisper (all sizes), Voxtral Mini + Realtime, Cohere, Granite (2B, NAR, TurboCTC), Canary, Moonshine, VibeVoice ASR, MOSS, GLM-ASR, FunASR, SenseVoice, Nemotron 3.5 Transcribe, SOV-Transcribe | `generateStream` tokens; Nemotron `makeStreamSession` | Silero VAD, FSMN VAD, Sortformer, SmartTurn | Low/medium; **needs Xcode 26.4+** | MIT | v0.2.1, 2026-11-19 | High, weekly releases, pre-1.0 API |
| **[soniqo/speech-swift](https://github.com/soniqo/speech-swift)** | Swift (SPM, macOS 15+/iOS 18+) | MLX + Core ML | Qwen3-ASR (MLX+CoreML), Parakeet TDT (CoreML), Nemotron streaming, Parakeet-EOU, Kyutai STT, Whisper (native CoreML), Cohere, Voxtral, Omnilingual, MOSS | yes | Silero/pyannote/FireRed VAD; pyannote + Sortformer diarization | Medium; pins `mlx-swift-lm` exact 3.31.4 (dependency-conflict risk with Halo's LLM stack) | Apache-2.0 | v0.0.30, 2026-11-27 | High, pre-1.0 |
| [parakeet-mlx](https://github.com/senstella/parakeet-mlx) | **Python** | MLX (GPU) | Parakeet TDT/RNNT/CTC/TDT-CTC (any mlx-community repo, e.g. Fluid Speech Pro MLX) | `transcribe_stream` (local attention, finalized + draft tokens) | none | High (embed Python or port to Swift) | Apache-2.0 | 0.8.0, 2026-11-28 (PyPI) | Active, 1.0k stars |
| [WhisperKit / Argmax OSS](https://github.com/argmaxinc/argmax-oss-swift) | Swift | Core ML (ANE) | **Whisper only** in OSS (Parakeet, real-time with speakers, custom vocabulary are paid Pro SDK) | real-time transcription, word timestamps, VAD | SpeakerKit (pyannote) in OSS | Low | MIT | v1.1.1, 2026-10-08 | Active |
| [whisper.cpp](https://github.com/ggml-org/whisper.cpp) | C/C++, XCFramework (nightly assets) | Metal GPU + Core ML encoder on ANE (optional ANEForge, private ANE dispatch) | Whisper family only | `stream` example (re-decode) | built-in Silero VAD (v6.2.0 GGML); tinydiarize | Medium (C API bridging) | MIT | v1.9.6, 2026-11-23 | Very high |
| [NeMo-Speech.cpp](https://github.com/NVIDIA/NeMo-Speech.cpp) | C++ with C ABI | ggml (CPU, Metal, CUDA) | Nemotron 3.5 ASR streaming, Nemotron streaming EN, Parakeet TDT v3, Parakeet CTC 1.1B, Nemotron 3.5 Transcribe | yes (160 ms chunks) | Silero VAD, Sortformer, Nemotron 3 diarization, PnC, ITN | Medium/high (young; Apple-specific perf undocumented) | Apache-2.0 | v0.3.0, 2026-10-30 (repo created 2026-07) | Active, 285 stars |
| [sherpa-onnx](https://github.com/k2-fsa/sherpa-onnx) | C/C++ with Swift API | ONNX Runtime (CPU; optional Core ML EP) | Parakeet, Moonshine, SenseVoice, Qwen3-ASR, Whisper, Zipformer, many more | yes (Zipformer etc.) | Silero VAD, diarization, speaker ID, KWS | Medium | Apache-2.0 | v2.0.3, 2026-11-22 | Very high |
| [Moonshine Voice](https://github.com/moonshine-ai/moonshine) | C core + Swift bindings | CPU-oriented edge runtime | Moonshine (streaming) | yes, streaming-first | built-in | Low/medium | MIT | v0.1.6, 2026-11-06 | Active |
| mlx-whisper ([mlx-examples](https://github.com/ml-explore/mlx-examples)) | Python | MLX | Whisper | no | no | High | MIT | 0.4.3, 2025-08-29 | **Low** (repo last push 2026-04) |
| Apple SpeechAnalyzer | Swift (system) | Apple-managed (likely ANE) | Apple models | yes (volatile results) | `SpeechDetector` VAD; no diarization | **Lowest** | Proprietary OS API | macOS 26 (2025-09) | Apple |

### 4.2 Measured / published speed on M-series

| Setup | Hardware | Result | Source / confidence |
|---|---|---|---|
| FluidAudio Parakeet v3, LibriSpeech test-clean (2620 files) | M4 Pro, macOS 26.0 | 2.5% avg WER, **155.6x** overall RTFx (README claims ~190x) | [Benchmarks.md](https://github.com/FluidInference/FluidAudio/blob/main/Documentation/Benchmarks.md) [M, vendor] |
| FluidAudio Parakeet v2, same | M4 Pro | 2.1% WER, 145.8x | same [M] |
| FluidAudio v3 vs Ultra vs Phonon-2, 60-min Earnings22 concat | M5 Pro, macOS 27 | v3 335x / 16.5% WER; **Ultra 457x / 13.5%**; Phonon-2 480x / 17.2% | same [M] |
| FluidAudio FLEURS 24 langs, v3 | M4 Pro | 14.7% avg WER, ~210x | same [M] |
| FluidAudio Parakeet Unified batch / streaming | M5 Pro | 2.15% / 2.21% WER; 123x / 29x | same [M] |
| FluidAudio Nemotron Streaming EN (560 / 1120 / 2240 ms) | Apple Silicon | 2.71% / 2.58% / 2.64% WER; 40.7x / 24.3x / 87.4x | same [M] |
| FluidAudio Parakeet EOU 120M (320 / 160 ms) | M2, macOS 26 | 4.88% / 8.23% WER; 19.3x / 5.8x | same [M] |
| speech-swift cross-engine, LS clean first 200 utts, isolated processes | M5 Pro 48 GB | Parakeet TDT v3 Core ML INT8: 2.37%, **117x**, 897 MB; Qwen3-ASR 1.7B MLX 8-bit: **1.52%**, 30.5x, 2.7 GB; Qwen3-ASR 0.6B MLX 8-bit: 1.82%, 66x, 1.3 GB; Qwen3-ASR 0.6B **Core ML** INT8: 3.02%, 10.2x; WhisperKit large-v3-turbo: 1.71%, 11.9x, 427 MB; Nemotron streaming Core ML: 2.82%, 17.1x | [asr-wer.md](https://github.com/soniqo/speech-swift/blob/main/docs/benchmarks/asr-wer.md) [M, vendor] |
| mac-whisper-speedtest, one short clip | M4 MBP 24 GB | FluidAudio Core ML Parakeet v2 **0.19 s**; parakeet-mlx 0.50 s; mlx-whisper turbo 1.02 s; whisper.cpp turbo q5 1.23 s; WhisperKit large-v3 2.22 s | [repo](https://github.com/anvanvan/mac-whisper-speedtest) [L, single run] |
| Apple SpeechTranscriber (this machine) | **M4 Max, macOS 26.1** | 4.8 s in 0.125 s; 80.6 s in 1.14 s (~71x) | local test [H for setup] |

Interpretation: on M-series, Parakeet 0.6B on the ANE processes speech at roughly 100x to 450x real time depending on clip length and chip; a 5 s dictation should finish in well under 100 ms of model time once warm, so end-to-end latency will be dominated by audio capture tail, VAD hangover, and text insertion. [M]

### 4.3 Core ML / ANE vs MLX / GPU: which is better for Halo?

Evidence:
- **FastConformer encoders (Parakeet, Nemotron, Sortformer, Silero) are faster on the ANE via Core ML than on the GPU via MLX**: FluidAudio Core ML beat parakeet-mlx ~2.6x on a single clip (M4) [L]; Parakeet Core ML INT8 runs 117x in speech-swift's matched harness [M].
- **LLM-style autoregressive ASR (Qwen3-ASR, Voxtral, Cohere decoder) is faster on MLX**: Qwen3-ASR 0.6B 66x on MLX vs 10x on Core ML; Omnilingual 222x vs 7.8x (speech-swift, M5 Pro) [M]. FluidAudio itself runs some encoders on the GPU when the ANE is slower (Nemotron 3.5 Transcribe Lite encoder is ~2.5x slower on the ANE; Phonon-2.5's dense LUT3 encoder runs on GPU) [M].
- **Contention**: Halo's agent/summarizer LLM will run on the GPU (MLX). Keeping ASR on the ANE means dictation stays fast while the LLM is generating, and it does not compete for GPU time. FluidAudio explicitly designs for "avoiding GPU/MPS entirely" for always-on workloads. No published wattage measurements were found; **power and contention must be measured** (`powermetrics`, concurrent MLX generation). [M]
- **Core ML costs**: first-load compilation (FluidAudio: encoder ~3.4 s cold on iPhone 16 Pro Max, ~0.16 s warm; Redux "several-minute first compile"; Nemotron 3 diarizer ~80 s first ANE compile), static shapes, and every new model needs a conversion (FluidInference's [möbius](https://github.com/FluidInference/mobius)). That makes "load any HF model" impractical on Core ML. [M]
- **MLX costs**: requires Swift 6.3 for current versions (Section 4.4), higher memory (Qwen3 1.7B 8-bit 2.7 GB), GPU contention with the LLM; benefits are fast iteration, quantization flexibility, and a huge `mlx-community` catalog.
- Apple announced **Core AI** at WWDC26 for macOS/iOS 27 as the successor to Core ML, with Core ML and MLX Swift still supported ([InfoQ](https://infoq.com/news/2026/06/apple-core-ai-wwdc), [9to5Mac](https://9to5mac.com/2026/03/01/apple-replacing-core-ml-with-modernized-core-ai-framework-for-ios-27/)). FluidAudio already publishes Core AI variants for some models (macOS 27+). Not usable on macOS 26.1; plan for it, do not depend on it. [M]

**Verdict:** Core ML/ANE (FluidAudio) is the better runtime for Halo's default ASR, VAD and diarization (fastest for these architectures, frees the GPU for the LLM, mature Swift SDK, offline mode). Use MLX Swift (mlx-audio-swift) as the pluggable secondary engine for models that only exist as HF/MLX checkpoints and for LLM-style ASR. Keep Apple SpeechAnalyzer as the no-download fallback and for zh/ja/ko/ar/yue locales.

### 4.4 Toolchain constraint (verified)

- mlx-swift `0.31.6` (2026-07-02) and later, including `0.33.0` (2026-10-27), declare `// swift-tools-version: 6.3;(experimentalCGen)`. mlx-audio-swift v0.2.x declares 6.3 and requires mlx-swift `>= 0.33.0`. [H]
- On this machine, a manifest with that header fails: `package ... is using Swift tools version 6.3.0 but the installed version is 6.2.0`. [H, local test]
- Xcode 26.4 ships Swift 6.3 and requires macOS Tahoe 26.2+ ([Michael Tsai, 2026-03-25](https://mjtsai.com/blog/2026/03/25/xcode-26-4/)). [M]
- FluidAudio: tools 6.0 (builds on Swift 6.2; package traits need 6.2+). WhisperKit, whisper.cpp, sherpa-onnx: no 6.3 requirement found.
- **Action:** upgrade the dev machine to macOS >= 26.2 and Xcode >= 26.4 before adopting MLX Swift (for ASR or the LLM). Otherwise pin mlx-swift <= 0.31.5 and an older mlx-audio-swift, which loses recent model support.

### 4.5 VAD options usable from Swift

| Option | Notes | License |
|---|---|---|
| **Silero VAD** v6.3 (2026-11-23) | New 16k/8k models: short pauses detected much better (160-256 ms pauses 91% vs 82%), near-zero median end-of-speech delay, fewer false positives; slightly stricter at equal threshold ([release](https://github.com/snakers4/silero-vad/releases/tag/v6.3)). Swift: FluidAudio Core ML port (256 ms hop, streaming API with speechStart/End events), mlx-audio-swift, speech-swift, whisper.cpp (GGML), sherpa-onnx. Check whether the Core ML ports have picked up v6.3. | MIT |
| Apple `SpeechDetector` | Only works together with SpeechAnalyzer transcribers | OS |
| Parakeet EOU `<EOU>` token / Kyutai semantic VAD / Pipecat Smart Turn v3 | Semantic end-of-turn signals; useful for hands-free "stop when I finish the sentence" | NVIDIA OML / CC-BY-4.0 / (check) |
| FSMN-VAD, FireRedVAD | Available in mlx-audio-swift / speech-swift / FluidAudio benchmarks | various |
| TEN VAD | Prebuilt libs incl. iOS/macOS; custom license (GitHub shows NOASSERTION), last release 2025-07 | check before use |

### 4.6 Speaker diarization options usable from Swift

| Option | Type | Speakers | Accuracy (published) | Swift path | License |
|---|---|---|---|---|---|
| **pyannote community-1** (offline: powerset segmentation + WeSpeaker + VBx) | offline | any | pyannote published AMI (IHM) DER 17.0%; FluidAudio Core ML port 18.3-20.3% overlap-scored, 9.4-10.6% with 0.25 s collar and overlap skipped; **~300x real time** on M5 Pro (PyTorch CPU ~1.5-2x, MPS ~20-25x) | FluidAudio `OfflineDiarizerManager` | model CC-BY-4.0 (gated upstream; FluidAudio repack "scoped-cc-by-4.0"); pyannote-audio MIT (v4.1.1, 2026-11-19) |
| pyannote 3.1 online pipeline | streaming (chunked) | any | worse than offline; needs >= 5 s chunks | FluidAudio `DiarizerManager`, Argmax SpeakerKit (OSS) | MIT |
| **LS-EEND** | streaming end-to-end | up to 10 | AMI SDM 20.7% DER (FluidAudio) | FluidAudio (default online diarizer) | research model (check upstream) |
| **Sortformer streaming v2 / v2.1** | streaming end-to-end | 4 | AMI SDM 31.7% DER in NVIDIA high-latency config (FluidAudio); better identity stability, misses some speech | FluidAudio, mlx-audio-swift, speech-swift | v2: CC-BY-4.0; v2.1: NVIDIA OML |
| **Nemotron 3 Diarization** (2026-09-23) | streaming + offline, Sortformer successor | 8 | see [paper arXiv:2611.12246](https://arxiv.org/abs/2611.12246) | FluidAudio (`Nemotron3Diarizer`, presets by latency), NeMo-Speech.cpp | OpenMDW-1.1 |
| multitalker-parakeet-streaming-0.6b-v1 | speaker-attributed streaming ASR | n/a | n/a | none found on Apple | NVIDIA OML |
| Model-native speaker labels (MOSS-Transcribe-Diarize, VibeVoice-ASR, Nemotron 3.5 Transcribe) | offline, single model | varies | MOSS VoxConverse 28% DER (speech-swift, 5 files) | speech-swift, mlx-audio-swift | Apache-2.0 / MIT / OpenMDW |

Practical note for meetings: **capture the microphone and system audio as separate tracks** (Core Audio process tap). "Me vs them" then needs no diarization at all, and diarization only has to split remote participants. Several FluidAudio-based meeting apps do exactly this (e.g. Thoth, echo99, Meeting Transcriber in the FluidAudio showcase). [M]

---

## 5. Recommendations

### 5.1 Dictation (short utterances, lowest latency)

Primary pipeline (all FluidAudio, Core ML/ANE):
1. **Capture** 16 kHz mono; keep a ring buffer with ~300 ms pre-roll so the first syllable is never clipped.
2. **Mode handling**: push-to-talk and toggle need no VAD to start/stop; **always-on / hands-free** uses Silero VAD (stream API) with ~0.4 s min silence, plus optional semantic end-of-utterance (Parakeet EOU) to avoid cutting mid-sentence.
3. **Final transcript on release**: batch **Parakeet TDT 0.6B v3-family** in one pass (utterances under ~15 s fit a single window). Default weights: **Parakeet Ultra** (`AsrModelVersion.ultra`, CC-BY-4.0, more accurate than v3 at equal speed per FluidAudio and the leaderboard). English-only users may prefer **v2** (higher English recall, better Entity Match). Keep `.v3` as fallback.
4. **Live preview in the floating bar** (optional): either (a) re-run batch Parakeet on the growing buffer every 300 to 500 ms (cheap at 100x+ real time), or (b) a true streaming model: Parakeet EOU 120M (English, 160/320 ms, no punctuation, preview only) or Parakeet Unified streaming (English with PnC). The committed text should still come from the batch pass.
5. **Custom vocabulary**: FluidAudio CTC keyword boosting (Parakeet CTC 110M/0.6B rescoring; Earnings22 KWS vocab precision 99.3%, recall 85.2%, vendor). This is Halo's answer to Whisper's `initial_prompt`.
6. **Formatting**: FluidAudio ITN (text-processing-rs, 7 languages) for numbers/currency; optional filler removal via a "clean" model (Bark 3.0 Clean, Fluid Speech Pro clean mode) or a fast pass through Halo's local LLM when the user enables "polish".
7. **Fallbacks**: Apple `SpeechTranscriber` (no download; first-run experience before models finish downloading; and for zh/ja/ko/ar/yue locales). Whisper large-v3-turbo via MLX or WhisperKit for the remaining languages.

Candidates to A/B in the benchmark stage: Ultra vs v2 vs Fluid Speech Pro (Core ML) vs SpeechTranscriber, measuring release-to-text latency and WER on real dictation with jargon.

### 5.2 Meetings (long-form, streaming, diarization)

Two-pass design:
1. **Live pass** (captions + live notes during the meeting):
   - ASR: **Nemotron Speech Streaming 0.6B** (English; cache-aware, no recomputation; FluidAudio 1120 ms tier 2.58% LS-clean WER; NVIDIA OML) or **Parakeet Unified streaming** (English, 0.32 to 2.08 s latency). For non-English: **Nemotron Unified ASR 0.6B** (25 EU languages, OpenMDW) or Nemotron 3.5 ASR Streaming (40 locales, weaker English).
   - Diarization: **LS-EEND** (up to 10 speakers) or **Nemotron 3 Diarization** (8 speakers, streaming presets). Sortformer if 4 speakers is enough and identity stability matters.
   - Separate mic and system-audio tracks.
2. **Final pass** (after the meeting, minutes later, used for the stored transcript, summary and action items):
   - ASR: batch **Parakeet Ultra** over the full recording (FluidAudio 60-min Earnings22: 457x, 13.5% WER on M5 Pro; expect 1 h in roughly 10 to 25 s on M4 Max, to be measured).
   - Diarization: **offline pyannote community-1** (FluidAudio, ~300x real time), then word-to-speaker alignment using Parakeet word timestamps.
   - Optional "max accuracy" re-run on the GPU via MLX when the machine is idle: Qwen3-ASR-1.7B (multilingual), Cohere Transcribe, Granite 5.0 2B, or Nemotron 3.5 Transcribe 30B-A4B in 4-bit (~17 GB+, best long-form WER of the open models; heavy). Make this user opt-in.

### 5.3 Runtime decision

- **Default: Core ML/ANE via FluidAudio** for ASR, VAD, diarization, ITN. Pin a version; FluidAudio ships weekly and API names have changed across releases.
- **Secondary: MLX Swift via mlx-audio-swift** behind the same `ASREngine` protocol for user-selected HF models (Qwen3-ASR, Whisper, Voxtral Realtime, Cohere, Granite, Canary, Moonshine, Parakeet variants). Requires Swift 6.3 toolchain.
- **Tertiary: Apple SpeechAnalyzer** engine (zero download).
- Avoid for v1: Python runtimes (parakeet-mlx, mlx-whisper, NeMo) inside the app; WhisperKit Pro (paid) unless Argmax-specific features are needed; ANEForge (private ANE dispatch, App Store risk); TheStage SDK (token-gated).
- **"Swap ASR for any HF model" is only realistic per architecture family**: a runtime must implement the model's architecture (mlx-audio-swift covers ~30 families; FluidAudio needs a Core ML conversion per model). Design the model picker around supported families plus "compatible checkpoints of family X" (e.g. any Parakeet-TDT fine-tune, any Whisper fine-tune), not arbitrary repos.

Suggested engine abstraction (sketch):

```swift
protocol ASREngine: Sendable {
    var id: String { get }                       // "fluidaudio.parakeet-ultra", "mlx.qwen3-asr-1.7b", "apple.speechtranscriber"
    var capabilities: ASRCapabilities { get }    // languages, streaming, wordTimestamps, vocabularyBoosting, languageID, translation
    func prepare() async throws                   // download/compile/warm up
    func transcribe(_ samples: [Float], options: ASROptions) async throws -> Transcript   // 16 kHz mono
    func stream(options: ASROptions) -> AsyncThrowingStream<PartialTranscript, Error>?   // nil if unsupported
}
```

### 5.4 What the benchmark agent should measure on the M4 Max

1. Release-to-text latency for 2, 5, 10, 15 s utterances: FluidAudio v3 / Ultra / v2 / Fluid Speech Pro (Core ML), SpeechTranscriber, mlx-audio-swift Parakeet v3, parakeet-mlx (reference).
2. RTFx and peak RSS on a 60 min meeting file for the same engines plus Nemotron streaming and Unified streaming.
3. The same measurements **while an MLX LLM is generating** (contention), and package power via `powermetrics` (ANE vs GPU).
4. WER on a small in-house set: dictated jargon, code identifiers, names, plus a real multi-speaker meeting (AMI-like), not only LibriSpeech.
5. Cold start: first-ever Core ML compile time and warm load time per model.
6. Diarization DER on 2 to 3 real meetings: offline community-1 vs LS-EEND vs Nemotron 3.

---

## 6. License summary for shipping

| Asset | License | Obligation |
|---|---|---|
| FluidAudio, sherpa-onnx, speech-swift, NeMo-Speech.cpp, parakeet-mlx | Apache-2.0 | Include license + NOTICE |
| mlx-audio-swift, mlx-swift, WhisperKit OSS, whisper.cpp, Moonshine, Silero VAD, pyannote-audio | MIT | Include license |
| Parakeet v2/v3, Canary, Parakeet Ultra/Redux, Fluid Speech Pro, Phonon, Kyutai STT, Sortformer v2, pyannote community-1 | CC-BY-4.0 | Attribution in app credits/about; note modifications |
| Parakeet EOU, Nemotron Speech Streaming EN, Parakeet Unified, Sortformer v2.1, multitalker Parakeet | NVIDIA Open Model License | Ship agreement + NVIDIA notice file; do not bypass guardrails; NVIDIA may update terms |
| Nemotron 3.5 ASR Streaming, Nemotron Unified ASR, Nemotron 3 Diarization, Nemotron 3.5 Transcribe | OpenMDW-1.1 | Keep agreement and notices |
| Qwen3-ASR, Cohere Transcribe, Granite 5.0, Voxtral, Rumble-2-Flash, MOSS | Apache-2.0 | Include license (Cohere is click-through gated on HF) |
| Whisper | MIT | Include license |
| Avoid | CC-BY-NC (oruk-fourier-2b, granite turboctc-nc), CC-BY-SA (orukeet), Moonshine legacy non-English non-streaming models (non-commercial community license) | Not for a commercial app without review |

No GPL/AGPL code was identified in the recommended stack. FluidAudio acknowledges sherpa-onnx (Apache-2.0) for diarization techniques.

---

## 7. Open questions

1. Launch languages: English only, English + 25 European, or also CJK/Arabic/Hindi? This decides whether Parakeet alone is enough or Qwen3-ASR / SpeechAnalyzer / Whisper must ship in v1.
2. Distribution: Mac App Store (sandbox, model download UX, no private APIs) or direct (notarized)? Affects ANEForge-style tricks and system-audio capture permissions.
3. Will the dev machine be upgraded to macOS >= 26.2 and Xcode >= 26.4 (Swift 6.3)? Required for current MLX Swift (ASR and LLM).
4. Is translate-to-English a v1 feature? If yes, pick Canary-1b-v2 (needs Apple port) vs ASR + local LLM translation.
5. Are NVIDIA Open Model License terms (notice file, guardrail clause, unilateral updates) acceptable, or should v1 prefer CC-BY/OpenMDW/Apache models only (e.g. Nemotron Unified instead of Nemotron Streaming EN)?
6. Fluid Speech Pro is two weeks old with vendor-only claims; adopt only after independent WER/latency checks.
7. Real-world accuracy of SpeechTranscriber on conversational meeting audio is unmeasured (published tests are read speech).
8. Has FluidAudio's Silero Core ML model been updated to Silero v6.3 (2026-11-23)?

---

## 8. Suggested CLAUDE.md / README entries (per the user's request that both stay up to date)

Not written by this research step (to avoid conflicting edits from parallel agents). Ready to paste:

**CLAUDE.md, "Speech stack" section**
- ASR default: FluidAudio (Core ML/ANE), Parakeet TDT 0.6B v3-family (Ultra weights) for dictation and post-meeting transcripts; Nemotron Speech Streaming 0.6B (or Parakeet Unified streaming) for live captions.
- VAD: Silero via FluidAudio. Diarization: pyannote community-1 offline + LS-EEND / Nemotron 3 streaming via FluidAudio.
- Secondary engines: mlx-audio-swift (MLX, needs Swift 6.3 / Xcode 26.4+), Apple SpeechAnalyzer fallback.
- All engines implement `ASREngine`; never call a runtime directly from UI code.
- Toolchain: macOS >= 26.2, Xcode >= 26.4 required for MLX Swift.
- Model licenses: CC-BY-4.0 / NVIDIA OML / OpenMDW notices must be shipped in the app's About > Licenses.
- Research reference: `docs/research/04-asr-models.md` (snapshot 2026-11-30).

**README, "Speech recognition" section**
- One paragraph on the default models, offline operation, supported languages, and how to switch ASR engines in Settings, with model license attributions.

---

## 9. Sources

Leaderboard and evaluation
- Open ASR Leaderboard app (v1.17.0, 2026-11-26): https://huggingface.co/spaces/hf-audio/open_asr_leaderboard
- Leaderboard eval repo (H200 HF Jobs): https://github.com/huggingface/open_asr_leaderboard
- Open ASR Leaderboard paper: https://arxiv.org/abs/2510.06961

Whisper
- https://github.com/openai/whisper (README, transcribe.py, decoding.py); release v20250625
- https://huggingface.co/openai/whisper-large-v3-turbo
- https://huggingface.co/distil-whisper/distil-large-v3.5
- https://huggingface.co/TheStageAI/thewhisper-large-v3-turbo

NVIDIA
- https://huggingface.co/nvidia/parakeet-tdt-0.6b-v2 ; https://huggingface.co/nvidia/parakeet-tdt-0.6b-v3 ; https://arxiv.org/abs/2509.14128
- https://huggingface.co/nvidia/canary-1b-v2 ; https://huggingface.co/nvidia/canary-qwen-2.5b
- https://huggingface.co/nvidia/parakeet_realtime_eou_120m-v1
- https://huggingface.co/nvidia/nemotron-speech-streaming-en-0.6b
- https://huggingface.co/nvidia/parakeet-unified-en-0.6b
- https://huggingface.co/nvidia/nemotron-3.5-asr-streaming-0.6b
- https://huggingface.co/nvidia/nemotron-labs-unified-asr-0.6b
- https://huggingface.co/nvidia/NVIDIA-Nemotron-3.5-Transcribe-30B-A4B
- https://huggingface.co/nvidia/Nemotron-3-Diarization ; https://huggingface.co/nvidia/diar_streaming_sortformer_4spk-v2.1
- https://github.com/NVIDIA/NeMo-Speech.cpp ; https://github.com/NVIDIA-NeMo/Speech
- NVIDIA Open Model License: https://www.nvidia.com/en-us/agreements/enterprise-software/nvidia-open-model-license/
- OpenMDW-1.1: https://openmdw.ai/license/1-1/

Parakeet derivatives
- https://huggingface.co/moondream/parakeet-ultra ; https://huggingface.co/moondream/parakeet-redux
- https://huggingface.co/FluidVoice-Labs/fluid-speech-pro
- https://huggingface.co/FermionResearch/Phonon-2.5

Other models
- https://huggingface.co/Qwen/Qwen3-ASR-1.7B ; https://arxiv.org/abs/2601.21337
- https://huggingface.co/CohereLabs/cohere-transcribe-03-2026
- https://huggingface.co/ibm-granite/granite-speech-5.0-2b ; https://huggingface.co/ibm-granite/granite-speech-5.0-470m-turboctc
- https://huggingface.co/Reson8/Rumble-2-Flash
- https://huggingface.co/mistralai/Voxtral-Mini-4B-Realtime-2602 ; https://arxiv.org/abs/2602.11298
- https://huggingface.co/kyutai/stt-1b-en_fr ; https://github.com/kyutai-labs/delayed-streams-modeling
- https://huggingface.co/moonshine-ai/moonshine-streaming-medium ; https://github.com/moonshine-ai/moonshine
- https://huggingface.co/microsoft/VibeVoice-ASR ; https://huggingface.co/OpenMOSS-Team/MOSS-Transcribe-Diarize

Apple
- https://developer.apple.com/documentation/speech ; SpeechTranscriber / DictationTranscriber / SpeechDetector / AnalysisContext pages
- https://developer.apple.com/videos/play/wwdc2025/277/
- https://get-inscribe.com/blog/apple-speech-api-benchmark.html ; https://gigazine.net/gsc_news/en/20260714-apple-speech-analyzer-benchmark/
- https://www.argmaxinc.com/blog/apple-and-argmax
- Core AI (WWDC26): https://infoq.com/news/2026/06/apple-core-ai-wwdc ; https://9to5mac.com/2026/03/01/apple-replacing-core-ml-with-modernized-core-ai-framework-for-ios-27/
- Xcode 26.4 / Swift 6.3: https://mjtsai.com/blog/2026/03/25/xcode-26-4/

Runtimes
- https://github.com/FluidInference/FluidAudio (README, Documentation/Models.md, Benchmarks.md, ASR/ParakeetUltra.md, ASR/NemotronTranscribeLite.md, Diarization/Nemotron3.md)
- https://github.com/Neywa-Labs/mlx-audio-swift ; https://github.com/ml-explore/mlx-swift
- https://github.com/soniqo/speech-swift (docs/benchmarks/asr-wer.md)
- https://github.com/senstella/parakeet-mlx ; https://pypi.org/project/parakeet-mlx/
- https://github.com/argmaxinc/argmax-oss-swift
- https://github.com/ggml-org/whisper.cpp ; https://github.com/sbryngelson/ANEForge
- https://github.com/k2-fsa/sherpa-onnx
- https://github.com/ml-explore/mlx-examples (mlx-whisper)
- https://github.com/anvanvan/mac-whisper-speedtest
- https://github.com/snakers4/silero-vad/releases/tag/v6.3 ; https://github.com/pyannote/pyannote-audio ; https://github.com/TEN-framework/ten-vad

---

## Independent verification

Adversarial re-check performed 2026-11-30 by a separate agent, using primary sources (HF Hub API and raw model cards, the live leaderboard Gradio config, GitHub API and raw manifests at release tags, Apple developer docs JSON) plus local re-runs on this M4 Max (macOS 26.1, Swift 6.2, Xcode 26.0.1). The body above was not edited; corrections live only in this section.

### Verdicts on the decision-critical claims

| # | Claim (short) | Verdict | Evidence | Correction / nuance |
|---|---|---|---|---|
| 1 | No NVIDIA "Parakeet TDT v4"; newest NVIDIA ASR = Nemotron Speech Streaming EN, Parakeet Unified, Nemotron 3.5 ASR Streaming, Nemotron Labs Unified, Nemotron 3.5 Transcribe 30B-A4B | **Confirmed** [H] | `huggingface.co/api/models?author=nvidia&pipeline_tag=automatic-speech-recognition&sort=createdAt` and name searches (parakeet, nemotron, asr, transcribe, diar) on 2026-11-30: no v4. A search for `parakeet-tdt-0.6b-v4` returns only a third-party Lithuanian sherpa-onnx repo. Card "Release Date" sections give 2026-01-05 (Jan checkpoint) and 2026-03-13 (update), 2026-04-07, 2026-06-04, and HF creation 2026-08-21 and 2026-10-07. | HF `createdAt` differs from public release for two repos (nemotron-speech-streaming 2025-12-17, nemotron-3.5-asr-streaming 2026-05-15); the report correctly uses card release dates. Not listed but also new: parakeet-ctc-0.6b-Vietnamese (2026-01-15), Nemotron-3-Diarization (card release 2026-09-23), and FP8/NVFP4/GGUF variants of Nemotron 3.5 Transcribe (2026-10-12 / 10-21). |
| 2 | Leaderboard v1.17.0 (26 Nov 2026): Fluid Speech Pro 6.06, Parakeet Ultra 6.56, v2 6.93, v3 7.04, Qwen3-ASR-1.7B 6.15, whisper-large-v3-turbo 8.75; RTFx on 1x H200 with batching | **Confirmed** [H] | Parsed `hf-audio-open-asr-leaderboard.hf.space/config` ("Last updated on 26 November 2026 (v1.17.0)"); all six numbers match. GitHub README "as of 26 November 2026" lists only the `h200` flavor; `nemo_asr/submit_jobs_*.sh` pass `--batch_size` per model. | **Fluid Speech Pro's 6.06 is a best-case configuration**: its card says leaderboard numbers use beam search with 4 beams (about 0.6% fewer errors than greedy) and SPGISpeech was scored in clean mode. Its Core ML build decodes greedily and has no clean mode yet. HF metadata lists `moondream/parakeet-ultra` as a base model, so it is an Ultra fine-tune plus the extra block, not a fresh v3 post-training. |
| 3 | mlx-swift >= 0.31.6 (incl. 0.33.0) and mlx-audio-swift v0.2.x declare tools 6.3; Swift 6.2 refuses; Xcode 26.4+ needs macOS 26.2+ | **Confirmed, with corrections** [H] | Raw `Package.swift` at tags: mlx-swift 0.31.4 = `5.12`, **0.31.5 (2026-06-30) = `6.3;(experimentalCGen)`**, 0.31.6 and 0.33.0 = 6.3. Local `swift package describe` on a 6.3 manifest: `is using Swift tools version 6.3.0 but the installed version is 6.2.0`. Local `swift package resolve` of `mlx-swift from: "0.30.6"` on Swift 6.2 resolved to **0.31.4**. Apple's [Xcode support table](https://developer.apple.com/support/xcode/): Xcode 26.4.1/26.5/26.6 ship Swift 6.3 and need macOS 26.2+. | (a) The 6.3 boundary is **0.31.5**, not 0.31.6, so the fallback in 4.4 "pin mlx-swift <= 0.31.5" is wrong; the last Swift-6.2-compatible release is **0.31.4 (2026-06-01)**. (b) mlx-audio-swift v0.2.0 (and v0.1.4 to v0.1.9) declare tools 6.2; only v0.2.1 declares 6.3. But v0.1.9+ require mlx-swift >= 0.33.0, so they still cannot build on Swift 6.2. (c) The current Xcode is **27.2 (Swift 6.4), which requires macOS Tahoe 26.6+**; Xcode 26.6 is the newest Swift 6.3 option (macOS 26.2+). The upgrade target should be stated as macOS >= 26.6 with Xcode 27.x, or macOS >= 26.2 with Xcode 26.4 to 26.6. |
| 4 | FluidAudio Apache-2.0 v0.18.5 (2026-11-29), tools 6.0, macOS 14+; ~155x (M4 Pro, LS clean), up to 457x (Ultra, 60 min, M5 Pro); streaming EOU/Nemotron/Unified, CTC boosting, Silero, ITN, 4 diarizers | **Confirmed** [H for repo facts, M for vendor speed] | `gh release list`: v0.18.5 published 2026-11-29T02:35Z. `Package.swift`: `swift-tools-version: 6.0`, `.macOS(.v14)`. Benchmarks.md: v3 155.6x, v2 145.8x (M4 Pro, Tahoe 26.0); v3/Ultra/Phonon-2 60-min 335x/457x/480x (M5 Pro, macOS 27). README feature list and `Diarizer` trait (pyannote, Sortformer, LS-EEND, Nemotron 3). | ~155x is v3 only; Ultra was never measured on M4 Pro (151x test-clean on M5 Pro, and 126.7x vs v3 128.6x in ParakeetUltra.md on an unnamed machine), so expect 125x to 155x on short sets. Several models need macOS 15+ (Redux, Phonon-2, Bark 3). FluidAudio links a **prebuilt binary xcframework** (`NemoTextProcessing`, from text-processing-rs v0.3.4) unless the trait is disabled (Swift 6.2+ manifest); flag it for supply-chain review. |
| 5 | Core ML/ANE faster than MLX for FastConformer; MLX faster for LLM-style decoders | **Unverifiable as a general rule** [L] | Numbers are quoted correctly: mac-whisper-speedtest README (M4 24 GB) 0.1935 s vs 0.4995 s; speech-swift asr-wer.md (M5 Pro) Parakeet Core ML INT8 117.4x, Qwen3-ASR 0.6B MLX 66.0x vs Core ML 10.2x. | (a) mac-whisper-speedtest was last pushed 2025-08-04: one clip, mid-2025 versions of both runtimes. (b) speech-swift has **no MLX Parakeet row**, so the 117x is not a matched Core ML vs MLX comparison for the same model. (c) The same harness shows Omnilingual **CTC** 300M (non-autoregressive, not LLM-style) at 222.1x on MLX vs 7.8x on Core ML; section 4.3 mislabels it as LLM-style. This points to port quality, not architecture class. (d) FluidAudio's own ParakeetUltra.md shows Core ML **GPU ≈ ANE** (96.7x vs 96.4x on test-other). The real argument for the ANE is freeing the GPU for the LLM, which still needs the contention test in 5.4. |
| 6 | SpeechTranscriber on this Mac: available, 31 locales, 43 for DictationTranscriber, 80.6 s in 1.14 s, 4.8 s in 0.125 s; biasing only documented for DictationTranscriber; no diarization, no LID | **Confirmed (reproduced)** [H] | Re-ran locally: `isAvailable true`, 31 supported (same list), 9 installed (English), DictationTranscriber 43. Speed (`.transcription`, `say` TTS): 4.8 s clip 0.127 / 0.124 s warm (**1.55 s on the first, cold call**); 204 s clip 2.79 to 3.03 s (~70x). Apple docs JSON: `AnalysisContext.contextualStrings` discussion starts "With the DictationTranscriber module"; biasing/custom vocabulary text is on the DictationTranscriber page only. Speech "updates" page: the June 2026 additions are only `AssetInputSequenceProvider`, `CaptureInputSequenceProvider`, `AnalyzerInputConverter`. | Keep a warm analyzer for dictation: the cold first call costs ~1.5 s. Synthetic audio only; WER on real mic audio is still unmeasured. Behaviour on macOS 27 was not checked (this machine runs 26.1). |
| 7 | Parakeet Ultra (moondream, CC-BY-4.0, 2026-09-22), same arch/speed as v3, LS 2.13/3.81 vs 2.27/4.12, FLEURS 11.67 vs 14.81; `AsrModelVersion.ultra` | **Confirmed** [H for metadata, M for vendor WER] | HF API: created 2026-09-22, `license:cc-by-4.0`, `model.safetensors` 1.26 GB. FluidAudio ParakeetUltra.md table matches exactly; `AsrModels.swift` has `case ultra`; speed "at parity with v3 (within 1-4%)". | The card's own numbers (Photon, NVIDIA GPU, OAL pipeline) are different: LS 1.41/2.98 vs 1.52/3.13, FLEURS 25-lang 9.55 vs 11.62. The card says the weights carry a small extra VAD head on the subsampler. All accuracy numbers come from moondream or FluidInference; none is independent yet apart from the leaderboard 6.56. |
| 8 | Nemotron Speech Streaming EN: cache-aware RNNT, no recomputation; 6.93/7.07/7.67/8.43 at 1.12/0.56/0.16/0.08 s; FluidAudio 2.58 to 2.71% LS clean; NVIDIA OML with notice + guardrail | **Confirmed** [H] | Card: "there are no overlapping computations"; WER tables match (section is titled "w/o PnC"). FluidAudio Benchmarks.md: 2.71 / 2.58 / 2.64% at 560 / 1120 / 2240 ms. NVIDIA OML page (Last Modified 2025-10-24): Notice text file "Licensed by NVIDIA Corporation under the NVIDIA Open Model License"; Guardrail-bypass termination; "NVIDIA may update this Agreement ... comply with any updated license or cease". | The FluidAudio port only offers **560 / 1120 / 2240 ms** chunks (no 80 or 160 ms), and its int8 WER at 1.12 s (2.58%) is a bit above NVIDIA's 2.32%. NVIDIA's WERs ignore punctuation and casing. v0.18.4 (2026-11-19) added "Nemotron streaming on M2/M3 Neural Engines", so test on older chips. |
| 9 | Whisper capability baseline (99 langs, translate not in turbo, prompts truncated to 223 tokens, carry_initial_prompt merged 2024-10-26, fallback thresholds, sizes, no new open weights since 2024-10-01) | **Confirmed** [H] | `transcribe.py` defaults (temperature 0.0 to 1.0, 2.4, -1.0, 0.6); `decoding.py` `prompt_tokens[-(self.n_ctx // 2 - 1):]` (448 ctx gives 223); PR #2343 merged 2024-10-26T14:17Z, first released in v20250625; README size table and turbo "not trained for translation"; turbo `config.json` decoder_layers 4; HF `openai` org has no ASR repo after 2024-10-01 (newest repos are gpt-oss, privacy-filter). | Minor: `tokenizer.py` lists **100** languages (Cantonese `yue` added for large-v3, so also turbo); 99 applies to v1/v2-era models. OpenAI's newer ASR is API-only (`openai/gpt-transcribe`, leaderboard 6.80). |
| 10 | Offline pyannote community-1 via FluidAudio ~300x (M5 Pro); AMI DER 18.3 to 20.3% overlap-scored (pyannote 17.0%), ~10% with collar; streaming LS-EEND 20.7%, Sortformer 31.7% (AMI SDM) | **Confirmed, but the Sortformer figure is one of several** [M, vendor] | Benchmarks.md: offline table average RTFx 323.2 (2026-07-03, M5 Pro); overlap-scored 20.3% (CLI defaults) and 18.3% (step 0.1); collar 0.25 s with overlap skipped 10.6% (older), 9.4% (2026-10-30). pyannote-audio README: community-1 AMI IHM 17.0, AMI SDM 19.9. LS-EEND 20.7% (measured on **M4 Max, CPU only**); Sortformer 31.7% (measured on **M2**, high-latency V2 config). | FluidAudio's Sortformer.md lists **`balancedV2_1` (~1.04 s latency) at 20.6% DER on AMI SDM**, which ties LS-EEND, and Benchmarks.md gives `highContextV2_1` 26.4% (collar 0.25) at 835x. The streaming DERs use a 0.25 s collar, so compare them with the lenient ~10% offline figure, not with the 18 to 20% overlap-scored one. On that scale streaming is about 2x worse than offline. The "ami-sdm" CLI dataset reads the headset mix (pyannote's IHM row), per FluidAudio's own note. |

### Important items the report missed or understated

1. **FluidAudio already ships Canary-1B-v2 on Core ML, including speech translation** (en to and from 24 European languages, pause-aligned long-form) since v0.18.0 (2026-10-28; `Sources/FluidAudio/ASR/Canary`, `ModelNames.Repo.canary1bV2`). Open question 4 ("Canary-1b-v2 (needs Apple port)") and the translate rows in 2.2 and 2.3 are outdated: a native Swift translate-to-English path exists without Whisper.
2. **Fluid Speech Pro's Core ML build needs a fork of FluidAudio.** Its card loads `AsrModels.load(..., version: .fluidParakeetPro)` from `github.com/altic-dev/FluidAudio` (a fork of FluidInference/FluidAudio). Upstream `AsrModelVersion` only has v2, v3, redux, ultra, phonon2, phonon25, bark3, bark3Clean, tdtCtc110m, tdtJa. Treat it as unavailable in upstream FluidAudio until it is merged. Its own Core ML greedy check is on 400 clips only (WER 3.43 vs NeMo 3.53).
3. **Toolchain target**: macOS 27 and Xcode 27.x are current (Xcode 27.2 stable, 27.3 beta 2; Swift 6.4; requires macOS 26.6+). Several FluidAudio benchmarks and the Core AI variants assume macOS 27. Open question 3 should name the concrete target.
4. **mlx-swift fallback pin**: on Swift 6.2, SwiftPM resolves `mlx-swift` to 0.31.4 on its own (verified locally). 0.31.5 is already tools 6.3.
5. **ANE vs GPU speed parity for Parakeet inside Core ML** (FluidAudio's own measurement, 96.4x vs 96.7x). The case for the ANE rests on GPU contention with the LLM and on power. Both are unmeasured, so treat 5.4 item 3 as required work, not optional.
6. **Sortformer v2.1 `balancedV2_1`** (about 1 s latency, 20.6% DER) is a real streaming option next to LS-EEND (20.7%) and Nemotron 3. It is licensed under NVIDIA OML, while LS-EEND is a research prototype whose upstream license still needs checking.
7. **Apple SpeechTranscriber has a ~1.5 s cold first call** (local test). WWDC26 added only input-provider APIs to Speech, so there is still no diarization or language ID.
8. **More accurate Apache-2.0 Qwen3-ASR fine-tunes are on the leaderboard**: `oruk/orukqwen-asr-1.7b` (5.97, 2026-11-02, base Qwen3-ASR-1.7B) and `Musci-research/Musci-ASR-qwen-1019-hf` (5.70). They could plausibly run in existing Qwen3-ASR MLX ports, but no Apple runtime lists them explicitly yet (unverified). Also new and unmentioned: `salesforce-sovereign-intelligence/SOV-Transcribe-1` (5.96, Apache-2.0, built on Gemma 4 26B-A4B, so too heavy for dictation) and `SpeedAudio261119/SpeedASR-v1-65M` (7.38 at a claimed 65M parameters, created 2026-11-19, no downloads yet, unvetted).
9. **Leaderboard entries come in runtime-specific variants**: "fast-gpu-asr" rows (for example parakeet-tdt-0.6b-v3 at 6.95 / RTFx 14,320) differ from the default rows. Quote the default row when comparing.

### Reliability assessment

Overall **medium-high**. Every number spot-checked matched its cited source, and the local SpeechTranscriber and Swift 6.3 findings reproduced. The main weaknesses: (a) the Core ML vs MLX conclusion rests on stale or unmatched evidence; (b) the mlx-swift version boundary and fallback pin are off by one release; (c) Fluid Speech Pro is presented as a FluidAudio option, but its 6.06 comes from beam search with clean mode and its Core ML build needs a fork; (d) Canary translation in FluidAudio and the Xcode 27 / macOS 26.6 toolchain reality were missed.

Verification sources (all queried 2026-11-30): https://huggingface.co/api/models?author=nvidia&pipeline_tag=automatic-speech-recognition&sort=createdAt ; https://hf-audio-open-asr-leaderboard.hf.space/config ; https://github.com/huggingface/open_asr_leaderboard (README, nemo_asr/submit_jobs_*.sh) ; https://raw.githubusercontent.com/ml-explore/mlx-swift/0.31.4/Package.swift and /0.31.5/Package.swift ; https://github.com/Neywa-Labs/mlx-audio-swift (Package.swift at v0.1.4 to v0.2.1) ; https://developer.apple.com/support/xcode/ ; https://mjtsai.com/blog/2026/03/25/xcode-26-4/ ; https://github.com/FluidInference/FluidAudio (Package.swift, README, Documentation/Models.md, Benchmarks.md, ASR/ParakeetUltra.md, Diarization/Sortformer.md, Diarization/Nemotron3.md, Diarization/LS-EEND.md, Sources/FluidAudio/ModelNames.swift, ASR/Parakeet/SlidingWindow/TDT/AsrModels.swift, release v0.18.0) ; https://huggingface.co/FluidVoice-Labs/fluid-speech-pro and /fluid-speech-pro-coreml ; https://huggingface.co/moondream/parakeet-ultra ; https://huggingface.co/nvidia/nemotron-speech-streaming-en-0.6b ; https://www.nvidia.com/en-us/agreements/enterprise-software/nvidia-open-model-license/ ; https://github.com/pyannote/pyannote-audio (README benchmark table) ; https://github.com/soniqo/speech-swift/blob/main/docs/benchmarks/asr-wer.md ; https://github.com/anvanvan/mac-whisper-speedtest ; https://github.com/openai/whisper (transcribe.py, decoding.py, tokenizer.py, PR #2343) ; https://developer.apple.com/tutorials/data/documentation/speech/analysiscontext/contextualstrings.json ; https://developer.apple.com/tutorials/data/documentation/updates/speech.json .
