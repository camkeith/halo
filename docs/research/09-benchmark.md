# 09: Hands-on ASR benchmark on the Halo dev machine (M4 Max)

Status: measured 2026-11-30 on the actual dev machine. Every number in this document was produced by the commands in
[Reproduce](#reproduce); raw numbers are in [`09-benchmark-results.json`](09-benchmark-results.json).
Vendor numbers are quoted only where labelled "vendor claim".

## TL;DR

- **Dictation engine: FluidAudio (Swift, Core ML on the Neural Engine) running Parakeet TDT 0.6B.** Median
  end-of-speech-to-text latency for 3 to 10 s utterances was **40 to 44 ms** (p95 about 47 ms), nearly flat with
  utterance length up to about 15 s, warm model load about 0.19 s, and about 65 to 110 MB of process memory.
  Accuracy on the full LibriSpeech test-clean was 1.6 to 2.0 % WER depending on the Parakeet variant, in the same band
  as Apple SpeechTranscriber (1.76 %) and better than Whisper turbo on the 400-utterance subset.
- **The decisive result for Halo's architecture:** with the GPU saturated (a stand-in for the local LLM that Halo runs
  at the same time), FluidAudio on the ANE stayed at **41.5 ms**, while the same Parakeet v3 model on MLX/GPU went
  from 53 ms to **972 ms** median (18x slower). Apple's SpeechTranscriber went from 84 to 99 ms. Keep ASR off the GPU.
- **Model:** default to **Parakeet Ultra** (moondream's post-trained v3, 2026-09-22, 25 European languages,
  CC-BY-4.0). On the full LibriSpeech test-clean (52,576 words) it beat v3 by 0.19 points (1.76 % vs 1.96 %, paired
  95 % CI 0.10 to 0.29) at identical latency, which reproduces the vendor's claim. Keep **v3** as the conservative
  fallback (FluidAudio's library default). For English-only users, **Parakeet Unified EN** had the lowest WER of all
  (1.62 %, significantly better than Ultra) and true streaming tiers, but it is under the NVIDIA Open Model License
  and FluidAudio drops its final punctuation about half the time; **v2** (CC-BY-4.0) is a tie with Ultra on English.
- **Meetings:** the same FluidAudio Parakeet stack transcribes 10 minutes of audio in about **1.5 s (RTFx about 400)**
  with no dropped sentences. Whisper large-v3-turbo (mlx-whisper, WhisperKit) is about 7x to 18x slower, and both Whisper
  runtimes and parakeet-mlx (v3, 120 s chunks) **dropped whole sentences** or hallucinated on some inputs.
- **Apple SpeechTranscriber (macOS 26)** is a credible zero-download fallback: 2.02 % WER, 84 ms median latency, no
  model management, runs out of process, 0.58 % WER on the 10-minute clip when fed in 1 s buffers. It scales worse
  with utterance length (about 15 ms per second of audio, about 0.5 s for a 30 s utterance), runs about 5x slower than
  FluidAudio on long files (RTFx about 80), and silently returned only the last 145 s of text when given the whole
  10-minute file as one buffer.
- **MLX Swift could not be built on this toolchain.** Every mlx-swift release since 0.31.5 (2026-06-30) needs Swift
  tools 6.3, which ships with Xcode 26.4, which requires macOS 26.2 or later. This machine has macOS 26.1 and Xcode
  26.0.1 (Swift 6.2). This matters for Halo's LLM plans too (see [Failures](#failures-and-things-not-measured)).

## Test conditions (read this before trusting any absolute number)

| Item | Value |
|---|---|
| Machine | MacBook Pro, Apple M4 Max (12 performance + 4 efficiency CPU cores, 40-core GPU), 48 GB unified memory |
| OS / toolchain | macOS 26.1 (build 25B78), Xcode 26.0.1 (17A400), Apple Swift 6.2 (swiftlang-6.2.0.19.9) |
| Python side | uv 0.11.2 venv, CPython 3.12, mlx 0.32.5 (PyPI 2026-11-25), parakeet-mlx 0.8.0 (PyPI 2026-11-28), mlx-whisper 0.4.3 (PyPI 2025-08-29), jiwer 4.0.0, whisper-normalizer 1.0.1, numpy 2.5.5 |
| Swift side | FluidAudio v0.18.5 (tag 2026-11-29, commit 84f3724), WhisperKit CLI 1.1.1 (Homebrew bottle; argmax-oss-swift release 2026-10-08), Apple Speech framework from macOS 26.1 |
| Power | Phase 1 (WER runs, first downloads, cold runs) ran mostly **on battery in Low Power Mode** (`pmset` powermode 1 on battery). Phases 2, 3 and 4 and most of phase 6 (all latency, long-form, cold-load and contention numbers except Apple's) ran **on AC in High Power mode** (powermode 2). The laptop was unplugged from about 21:33 to about 21:40 local time (PST), so the Apple contention run, the Apple chunked 10-minute run, the parakeet-mlx short-window long-form reruns and the four FluidAudio runs of phase 7 (used for WER only) ran on battery. Each run's power source and load average is logged next to its raw result. |
| Background load | Not a quiet machine: other agents were compiling Rust and running a benchmark (one process pinned at 100 % of one core), a VM, iCloud and a browser were active. Load average was 5 to 7 during phases 2 to 7 (it hit 112 during the very first download). Engines were interleaved round-robin across 3 rounds so background noise is spread evenly; relative ordering is more trustworthy than absolute values. |
| Network | Model downloads from Hugging Face ran at about 1.5 to 3 MB/s from the FluidAudio and WhisperKit downloaders, so download times below are network-bound and not a property of the engine. |

## Test audio

All audio is 16 kHz mono 16-bit WAV (ffmpeg), with LibriSpeech reference transcripts (CC-BY-4.0).

| Set | Content | Size | Used for |
|---|---|---|---|
| `short` (dictation) | All clips 3 to 10 s from `hf-internal-testing/librispeech_asr_dummy` (LibriSpeech dev-clean speakers) | 53 clips, mean 5.9 s, 312 s, 755 words | latency (median and p95), short WER |
| `tc400` | 400 random utterances (seed 0) from LibriSpeech **test-clean** | 400 clips, 1.6 to 35 s, 52.7 min, 8,521 words | main WER, latency by length |
| `tcfull` | All of LibriSpeech test-clean | 2,620 utterances, 5.4 h, 52,576 words | WER for the fast engines (phase 7) |
| `clip60` | 12 consecutive utterances of test-clean chapter 2830-3980 joined with 300 ms gaps | 63.4 s, 178 words | RTFx, WER |
| `clip600` | chapters 2830-3980 then 672-122797, joined with 300 ms gaps | 610.2 s, 1,549 words | RTFx, long-form WER, memory |

Caveat: LibriSpeech is clean read audiobook speech. It says little about far-field meeting audio, accents, crosstalk,
jargon or code-switching. Treat WER here as a sanity floor, not a meeting-quality prediction.

## Method

- **Latency** is measured in-process, with the model already loaded and one warm-up inference done, from "complete
  16 kHz float samples are in memory" to "final text string returned". That is exactly the push-to-talk dictation
  path (key released, buffer handed to ASR). No file I/O and no ffmpeg in the timed region. Every short clip was
  transcribed 6 times (3 separate processes x 2 repeats; WhisperKit 3 processes x 1) and the per-clip median was
  taken; the table reports the median and the 95th percentile of those per-clip medians across the 53 clips.
- **Load time:** "warm load" is model load in a new process when the compiled model is already cached (median of 3
  processes). "Cold load" for Core ML engines was forced by copying the model folder to a never-seen path, which makes
  Core ML recompile and re-specialize it (3 copies each). "First inference" is the first transcription after load.
- **RTFx** = audio seconds / processing seconds (median of 3 runs in one process). FluidAudio used its built-in 15 s
  window chunking; parakeet-mlx used its CLI default 120 s chunks with 15 s overlap; Whisper runtimes used their
  standard 30 s windows.
- **WER:** jiwer 4.0.0 on text normalized with Whisper's `EnglishTextNormalizer` (the Open ASR Leaderboard convention:
  lowercase, punctuation stripped, "Mr." to "mister", numbers and British spellings normalized). A plain
  lowercase-and-strip-punctuation WER is also in the JSON. 95 % confidence intervals are a 1,000-sample bootstrap over
  utterances.
- **Memory:** `/usr/bin/time -l` "peak memory footprint" (includes GPU/Metal allocations) and "maximum resident set
  size". Important limitation: Core ML weights resident on the Neural Engine and Apple's out-of-process speech service
  are **not** attributed to the benchmark process, so FluidAudio, WhisperKit and Apple numbers undercount the
  system-wide cost.
- **ANE vs GPU** placement is from each engine's configured `MLComputeUnits` (FluidAudio encoder `.cpuAndNeuralEngine`
  by default, WhisperKit `cpuAndNeuralEngine` by default, MLX always GPU), corroborated by `aned` activity and by
  the GPU-contention experiment below. I did not have root for `powermetrics`, so placement is not directly profiled.

## Results

### Main table

Latency, RTFx, load and long-form WER come from phases 2 and 3 (AC power). The tc400 WER column comes from phase 1 and
the full test-clean column from phase 7 (WER does not depend on power state).

| Engine (compute) | Short-clip latency median / p95 (ms) | WER tc400 (95 % CI) | WER full test-clean | RTFx 63 s | RTFx 610 s | WER 610 s | Warm load (s) | First inference (s) |
|---|---|---|---|---|---|---|---|---|
| FluidAudio, Parakeet TDT **v3** (ANE) | **40.9 / 47.1** | 2.08 % (1.64 to 2.56) | 1.96 % (1.79 to 2.12) | 343 | 402 | 1.16 % | 0.19 | 0.09 |
| FluidAudio, Parakeet **Ultra** (ANE) | **40.4 / 46.5** | 2.18 % (1.73 to 2.66) | **1.76 %** (1.62 to 1.91) | 345 | 441 | 0.84 % | 0.20 | 0.11 |
| FluidAudio, Parakeet TDT **v2** EN (ANE) | 43.6 / 47.7 | 1.82 % (1.42 to 2.28) | 1.79 % (1.62 to 1.96) | 399 | **464** | 0.90 % | 0.21 | 0.09 |
| FluidAudio, Parakeet **Unified** EN, batch (ANE) | **39.8 / 44.5** | **1.77 %** (1.35 to 2.20) | **1.62 %** (1.47 to 1.77) | 237 | 246 | 0.58 % | 0.19 | 0.10 |
| FluidAudio, TDT v3, encoder on **GPU** (1 round) | 44.0 / 51.6 | n/a | n/a | 324 | 435 | 1.23 % | 0.31 | 0.18 |
| parakeet-mlx, TDT v3 bf16 (GPU) | 52.7 / 69.1 | 1.98 % (1.58 to 2.41) | 1.83 % (1.67 to 1.98) | 159 | 152 | **5.81 %** (dropped sentences) | 0.38 | 0.07 |
| parakeet-mlx, Parakeet Ultra (GPU) | 52.4 / 68.3 | 2.09 % (1.68 to 2.54) | 1.74 % (1.60 to 1.89) | 166 | 151 | 0.84 % | 0.34 | 0.07 |
| parakeet-mlx, TDT v2 bf16 (GPU) | 50.7 / 65.1 | **1.68 %** (1.30 to 2.12) | 1.64 % (1.50 to 1.79) | 168 | 155 | 0.52 % | 0.53 | 0.07 |
| Apple SpeechTranscriber (`.transcription`) | 83.7 / 143.1 | 2.02 % (1.57 to 2.51) | 1.76 % (1.61 to 1.91) | 75 | 80 (1 s buffers; 90 as one buffer) | 0.58 % with 1 s buffers (80.7 % as one 10-minute buffer, see notes) | 0.33 to 0.70 first `prepareToAnalyze`, then about 3 ms | 0.43 to 0.96 |
| Apple DictationTranscriber (`.longDictation`) | WER run only | 7.81 % (6.96 to 8.68) | n/a | n/a | n/a | n/a | n/a | n/a |
| mlx-whisper, large-v3-turbo fp16 (GPU) | 229.0 / 251.1 | 2.90 % (1.69 to 5.07) | n/a | 64 | 61 | 0.39 % | 1.06 to 1.29 | 0.33 |
| WhisperKit CLI, large-v3 turbo (ANE) | 500.5 / 599.0 | 1.95 % (1.53 to 2.40) | n/a | 22 | 25 | 3.62 % (dropped sentences) | 1.00 | 0.67 |
| WhisperKit CLI, large-v3 turbo (GPU, 1 round) | 506.0 / 590.7 | n/a | n/a | n/a | n/a | n/a | 18.0 (GPU compile) | 4.9 |

Reading the WER columns: with 8,521 words (tc400), the confidence intervals of every Parakeet variant, Apple
SpeechTranscriber and WhisperKit overlap, so tc400 cannot rank them. The full test-clean column (52,576 words, paired
bootstrap in [Full test-clean](#full-test-clean-phase-7)) can: Unified and MLX v2 are best, Ultra, Core ML v2 and
Apple are next, and FluidAudio's default v3 is last of the Parakeets.

### Latency versus utterance length (tc400, one pass)

Median ms per length bucket (clip count in brackets). Caveat: FluidAudio, parakeet-mlx and Apple numbers in this
table come from phase 1, which ran on battery in Low Power Mode; mlx-whisper and WhisperKit ran on AC. On the same
53-clip short set, FluidAudio v3 measured 42.7 ms median on battery (first-run log) vs 40.9 ms on AC, so the ANE
path is barely affected by the power state.

| Engine | 0 to 3 s | 3 to 6 s | 6 to 10 s | 10 to 15 s | 15 to 20 s | 20 to 36 s |
|---|---|---|---|---|---|---|
| FluidAudio v3 | 36 (68) | 41 (134) | 49 (91) | 59 (58) | 112 (25) | 115 (24) |
| FluidAudio v2 | 40 | 43 | 49 | 55 | 72 | 82 |
| FluidAudio Ultra | 37 | 42 | 49 | 59 | 105 | 110 |
| FluidAudio Unified | 36 | 39 | 45 | 51 | 93 | 105 |
| parakeet-mlx v3 | 39 | 51 | 76 | 111 | 143 | 213 |
| parakeet-mlx v2 | 36 | 46 | 69 | 90 | 120 | 158 |
| Apple SpeechTranscriber | 50 | 78 | 137 | 222 | 312 | 499 |
| mlx-whisper turbo | 222 | 230 | 250 | 264 | 274 | 324 |
| WhisperKit turbo | 443 | 483 | 570 | 646 | 745 | 941 |

Linear fits on the phase 2 data (AC): FluidAudio v3 about 31 ms + 1.8 ms per audio second; parakeet-mlx v3 about
22 ms + 5.2 ms/s; Apple about 7 ms + 14.8 ms/s; mlx-whisper about 207 ms + 4.7 ms/s; WhisperKit about 382 ms +
21.9 ms/s. FluidAudio's near-flat curve comes from its fixed 15 s Core ML window: anything under 15 s costs one window,
and the step at 15 s is the second window. parakeet-mlx is slightly faster than FluidAudio only below about 2.5 s.

### GPU contention: ASR while a local LLM is running (phase 6)

A Python process ran back-to-back 6144x6144 bf16 matmuls on the GPU via MLX for the whole test (a stand-in for local
LLM inference, which Halo will do concurrently). Same 53 short clips, 2 repeats.

| Engine | Median / p95 latency, idle GPU (ms) | Median / p95 latency, saturated GPU (ms) | Slowdown |
|---|---|---|---|
| FluidAudio TDT v3 (ANE) | 40.9 / 47.1 | **41.5 / 48.5** | none |
| parakeet-mlx TDT v3 (GPU) | 52.7 / 69.1 | **971.8 / 1245.1** | 18x |
| Apple SpeechTranscriber | 83.7 / 143.1 | 99.0 / 159.5 | 1.2x (confounded: the laptop was unplugged and switched to Low Power Mode just before this run) |

This is the single most important result for Halo: an MLX/GPU ASR engine competes with the LLM for the same GPU, and
dictation latency becomes unpredictable exactly when the agent or summarizer is busy. The ANE path is isolated.
(The reverse effect, ASR slowing the LLM, was not measured.)

### Cold start and download

| Engine / model | Download (on disk) | First-ever load (download + compile) | Cold load (compile only, new path, n=3) | Warm load (n=3) |
|---|---|---|---|---|
| FluidAudio v3 (`FluidInference/parakeet-tdt-0.6b-v3-coreml`) | 461 MB | 178 s (network-bound, battery) | 13.7 / 14.2 / 15.4 s | 0.17 to 0.19 s |
| FluidAudio v2 | 443 MB | 279 s (network-bound) | 13.3 / 13.4 / 13.8 s | 0.19 to 0.21 s |
| FluidAudio Ultra | 603 MB | 386 s (network-bound) | 11.2 / 11.4 / 12.1 s | 0.19 to 0.21 s |
| FluidAudio Unified (batch encoder only) | about 595 MB (each streaming latency tier adds about 560 MB) | 291 s (network-bound) | not measured | 0.18 to 0.19 s |
| parakeet-mlx v3 / v2 (`mlx-community`, fp32 safetensors) | 2.51 GB / 2.47 GB | n/a (hf download separate) | n/a | 0.24 to 0.58 s (first inference after a fresh download about 1.2 s, Metal kernel compile) |
| parakeet-mlx Ultra (`selcukkubur/parakeet-ultra-mlx`, 16-bit) | 1.25 GB | n/a | n/a | 0.34 s |
| mlx-whisper large-v3-turbo | 1.61 GB | n/a | n/a | 1.06 to 1.29 s (18 s on the first run after download) |
| WhisperKit large-v3 turbo (`openai_whisper-large-v3-v20240930_turbo`) | 1.64 GB | download plus **103 s** load (encoder ANE compile 97.5 s, on battery) | n/a | 1.00 to 1.05 s |
| Apple SpeechTranscriber en-US | system asset, size not exposed; en-US and 8 other English locales were already installed | n/a | n/a | first `prepareToAnalyze` 0.33 to 0.70 s per process, then about 3 ms per new analyzer |

Halo implication: ship or pre-download the Core ML model during onboarding and pre-compile it (load once in the
background) so the 11 to 15 s Core ML specialization never lands on the first dictation.

### Memory (process view, `/usr/bin/time -l`)

| Engine | Peak footprint, short run | Max RSS, short run | Peak footprint, 610 s run | Note |
|---|---|---|---|---|
| FluidAudio v3 / Ultra / v2 / Unified | 64 to 85 MB | 83 to 110 MB | 103 to 133 MB | ANE-resident weights not attributed to the process |
| FluidAudio v3, GPU encoder | n/a | n/a | 1,681 MB | GPU placement moves weights into the process footprint |
| parakeet-mlx v3 / v2 / Ultra | 5,873 to 5,932 MB | 819 to 1,363 MB | 5,921 to 6,033 MB | MLX's own peak was 2.1 GB; the rest is load-time fp32 to bf16 casting and MLX buffer cache |
| mlx-whisper turbo | 3,247 MB | 1,805 MB | 3,972 MB | |
| WhisperKit turbo | 303 to 308 MB | 251 to 257 MB | 434 MB | ANE-resident weights not attributed |
| Apple SpeechTranscriber | 17 MB | 29 MB | 60 MB | inference runs in `localspeechrecognition.xpc` (about 100 MB RSS, about 80 % CPU while busy) |

### Streaming and partial results (phase 6 probes)

| Engine / mode | What was measured | Result |
|---|---|---|
| FluidAudio `StreamingUnifiedAsrManager`, 640 ms tier ([70,7,1] frames) | 160 ms buffers appended as fast as possible, `processBufferedAudio()` after each | encoder step at most 17.5 ms per chunk, most calls about 0.01 ms (waiting for a full chunk); **finalization after end of audio 14 ms**; 63 s clip WER 1.12 % (same as batch); 20 short clips WER 1.74 % |
| FluidAudio Unified streaming, 2,080 ms tier (default) | same | finalization 17 ms; 20 short clips WER 0.70 % |
| parakeet-mlx `transcribe_stream` (v3, context 256/256, 1 s chunks) | 63 s clip | 172 ms compute per 1 s chunk (RTFx 5.9); WER **5.62 %** vs 1.69 % batch (punctuation and words lost at chunk edges) |
| Apple SpeechTranscriber | API supports volatile (progressive) results via `.progressiveTranscription`; only the final-results preset was timed | not timed |
| WhisperKit | `--stream` (microphone) and `--stream-simulated` exist; not timed | not timed |
| mlx-whisper | no streaming API | n/a |

Takeaway: for push-to-talk, batch-on-release at about 40 ms is already below perception, so streaming is only needed
for the live preview in the floating bar and for live meeting captions. FluidAudio's Unified streaming tiers give
that preview cheaply on the ANE (English only); for multilingual live preview, FluidAudio's `SlidingWindowAsrManager`
over v3 or Parakeet EOU 120M are the documented options (not timed here).

### Punctuation and casing

LibriSpeech references have no punctuation, so these are descriptive statistics over the 400 tc400 outputs, plus
reading the transcripts.

| Engine | Starts with capital | Ends with . ? ! | Commas per 100 words | All-lowercase outputs |
|---|---|---|---|---|
| FluidAudio v3 / Ultra | 0.89 / 0.87 | 0.84 / 0.89 | 7.5 / 7.7 | 5 to 7 % |
| FluidAudio v2 | 0.89 | **0.51** | 7.6 | 6 % |
| FluidAudio Unified | 0.89 | **0.47** | 5.7 | 6 % |
| parakeet-mlx v3 / v2 / Ultra | 0.89 / 0.90 / 0.87 | 0.90 / 0.89 / 0.87 | 7.5 to 7.9 | 6 to 7 % |
| Apple SpeechTranscriber | 1.00 | 0.99 | 6.7 | 0 % |
| Apple DictationTranscriber | 0.99 | 0.14 | 4.6 | 0 % |
| mlx-whisper turbo | 0.53 | 0.56 | 3.7 | **43 %** |
| WhisperKit turbo | 0.42 | 0.44 | 3.2 | **47 %** |

- Parakeet v2/v3/Ultra produce good sentence casing and punctuation. The same v2 weights end with terminal
  punctuation 89 % of the time in parakeet-mlx but only 51 % in FluidAudio, so FluidAudio is dropping the final
  punctuation token for v2 and Unified (its v3/Ultra paths are fine). Halo should add a "terminate sentence"
  post-processing rule or file this upstream. (Note: FluidAudio's own `Sources/FluidAudio/ASR/Parakeet/Unified/benchmark.md` and
  `Documentation/Benchmarks.md` say TDT v3 has "no punctuation"; that is wrong, v3 outputs punctuation and casing.)
- Apple formats every utterance as a sentence but lowercases some proper nouns ("saint Paul", "god", "church").
- Whisper turbo returned roughly half of these utterances entirely lowercase without punctuation.
- LibriSpeech "MISTER" is rendered "mister" by Parakeet and Apple and "Mr." by Whisper; the normalizer treats them as
  equal.

## Per-engine notes

**FluidAudio v0.18.5** (Apache-2.0 code; models CC-BY-4.0 from NVIDIA/moondream, except Unified, see licensing)
- Fastest and most consistent engine measured, and the only fast one that leaves the GPU free. Default v3 Core ML
  encoder is 6-bit palettized (425 MB on disk here; `palettized_lut6_mixed_fp16` in the model's `config.json`); Ultra
  ships an int8 encoder (vendor doc, `Documentation/ASR/ParakeetUltra.md`).
- Native Swift package with traits: `traits: []` builds ASR+VAD only. My ASR-only harness built in 85 s; the full CLI
  (TTS, diarization, NeMo text processing) took 13.7 minutes in release mode on the loaded machine.
- Downloads go to `~/Library/Application Support/FluidAudio/Models` unless a directory is passed
  (`AsrModels.download(to:)`, `UnifiedAsrManager.loadModels(to:)`); `ModelHub.offlineMode` exists for fully offline
  builds. The CLI's `--parakeet-variant` streaming path does not take a model directory.
- Also offers diarization (pyannote community-1 offline, LS-EEND, Sortformer), Silero VAD, custom-vocabulary boosting,
  ITN, Parakeet EOU and Nemotron streaming. None of these were benchmarked here.
- Quirks found: dropped trailing punctuation on v2/Unified (above). The `download()` call also compiles the model, so
  "download" timings include the first Core ML compile.
- Vendor claim (FluidAudio `Documentation/Benchmarks.md`, M5 Pro, macOS 27): v3 2.27 % / Ultra 2.13 % test-clean WER,
  about 150x RTFx on per-file test-clean. **Reproduced:** on the full test-clean with the same basic normalization I
  got exactly 2.27 % and 2.13 %, and 145 to 155x aggregate per-file RTFx (on battery). The 400-utterance subset was
  too small to separate them.

**parakeet-mlx 0.8.0** (Apache-2.0, Python, MLX on GPU)
- About 30 % slower than FluidAudio for typical dictation lengths and scales with length; slightly faster below about 2.5 s.
- 18x slowdown under GPU contention (above). About 6 GB peak process footprint because `from_pretrained` loads fp32
  weights then casts to bf16.
- Long-form: with the CLI default 120 s chunks, v3 dropped two whole sentences of the 10-minute clip (82 deleted
  words, at about 187 s and 308 s, not at chunk seams); v2 and Ultra did not. Shorter windows fixed it: 60 s chunks
  gave 1.42 % WER (RTFx 130) and 30 s chunks 0.65 % (RTFx 82), one run each on battery. So v3 with very long
  full-attention windows is the problem, not the weights; FluidAudio's 15 s windows (1.16 %) avoid it. Any Halo
  long-form pipeline should keep windows short (15 to 30 s). Streaming mode lost accuracy (5.6 % WER).
- It is a Python library; a native Halo app would need an MLX Swift port (blocked, see below) or an embedded Python.

**mlx-whisper 0.4.3** (MIT) with `mlx-community/whisper-large-v3-turbo`
- About 230 ms floor per utterance because Whisper always encodes a 30 s window.
- One classic hallucination loop on a 28 s test-clean clip ("i still need all these gifts..." repeated) produced 77 of
  its 248 tc400 errors; without it the WER would be about 2.0 %. This failure mode does not exist in transducer models.

**WhisperKit CLI 1.1.1** (MIT) with `openai_whisper-large-v3-v20240930_turbo`
- Slowest for dictation here (about 500 ms; encoder 0.33 s on the ANE plus about 0.19 s decoder predictions), with no
  gain from GPU placement on this M4 Max. First-ever load spent 97.5 s compiling the encoder for the ANE.
- Better WER than mlx-whisper on the same weights (1.95 vs 2.90 %), mainly because it did not hallucinate, but it
  dropped two sentences in the 10-minute clip (3.62 % WER).
- The CLI was used (one process, sequential files, per-file `fullPipeline` timing from its JSON report), not a custom
  harness, so its numbers include its own audio loading (about 2 to 4 ms).

**Apple SpeechAnalyzer / SpeechTranscriber** (macOS 26 Speech framework, closed model)
- Works from a plain command-line binary with no TCC prompt for file transcription (microphone capture will still
  need microphone permission). `AssetInventory.assetInstallationRequest` returned a request even though en-US was
  installed; `downloadAndInstall()` then took about 1.4 to 1.6 s.
- Accuracy on test-clean matched Parakeet. The older-style `DictationTranscriber` was much worse (7.8 % WER).
- Long-form gotcha: handing the analyzer the whole 10-minute clip as a single `AnalyzerInput` buffer produced final
  results only for 465 to 610 s (17 result ranges, 302 of 1,549 words, 80.7 % WER) with no error thrown. Feeding the
  same audio as 1 s buffers with explicit `bufferStartTime` produced 98 result ranges covering 0 to 609.6 s, **0.58 %
  WER**, 7.6 s per 10 minutes (RTFx about 80; this run was on battery and concurrent with another benchmark). A live
  microphone pipeline naturally feeds small buffers; file import code must chunk too. Clips up to 63 s were fine as
  one buffer.
- Inference runs in `localspeechrecognition.xpc`, so Halo cannot control its memory, placement or model version, and
  results can change with OS updates.

**MLX Swift Parakeet port**
- `Neywa-Labs/mlx-audio-swift` (formerly `Blaizzy/mlx-audio-swift`, MIT, v0.2.1 2026-11-19) has a Parakeet STT model and
  an `mlx-audio-swift-stt` CLI. `FluidInference/swift-parakeet-mlx` (2025-07) is archived; its README says the
  authors moved to Core ML/ANE because MLX "wasn't able to achieve the performance we wanted".
- Could not be built here; see next section.

## Failures and things not measured

| Item | What happened |
|---|---|
| mlx-audio-swift (MLX Swift Parakeet) | v0.2.1 declares `swift-tools-version:6.3`. v0.1.9 declares 6.2 but needs mlx-swift >= 0.33.0, and SwiftPM refused: "'mlx-swift' >= 0.31.5 contains incompatible tools version (6.3.0)". mlx-swift 0.31.4 (2026-06-01) is the last release with tools 5.12; 0.31.5 (2026-06-30), 0.32.3 and 0.33.0 (2026-10-27) all need 6.3. v0.1.5 depends on mlx-swift-lm 3.32.3, which pins mlx-swift 0.32.x (also 6.3) and pulls swift-syntax macros. Not measured. |
| Toolchain blocker | Apple's Xcode 26.4 release notes: "Xcode 26.4 includes Swift 6.3" and "requires a Mac running macOS Tahoe 26.2 or later". This Mac runs 26.1 with Xcode 26.0.1. Any Halo dependency on current MLX Swift (including mlx-swift-lm for the local LLM) requires an OS and Xcode upgrade first. |
| Apple 10-minute run as one buffer | silently returned only the last 145 s of text; fixed by feeding 1 s buffers (see Apple notes) |
| Not covered | test-other or noisy audio, accented speech, far-field or two-speaker meeting audio, non-English, custom vocabulary, diarization, energy use (no root for `powermetrics`), cold load after OS file-cache purge (no root for `purge`), Parakeet Redux / Phonon-2 / Bark 3.0 / Nemotron Unified / Nemotron 3.5 Transcribe Lite (all available in FluidAudio 0.18.x), Parakeet EOU streaming, ASR's effect on concurrent LLM throughput. |

## Recommendation

**Dictation (system-wide push-to-talk, toggle, always-on):** FluidAudio + **Parakeet Ultra** (Core ML, int8 encoder)
on the Neural Engine, batch transcription on key release, with Parakeet TDT **v3** as the conservative fallback.
Evidence: about 40 ms median and 47 ms p95 for 3 to 10 s utterances, about 110 ms for 15 to 35 s utterances,
unaffected by a saturated GPU, about 0.2 s warm load, about 100 MB in-process memory, good casing and punctuation,
25 languages, and 1.76 % WER on full test-clean (significantly better than v3's 1.96 % in FluidAudio). Offer an
English-only "accuracy" option with **Unified** (1.62 %, plus streaming tiers) once its NVIDIA licence is reviewed and
the trailing-punctuation issue is handled, or **v2** (CC-BY-4.0). Keep the model loaded while Halo runs and warm it up
at launch. For the live preview in the floating bar, use FluidAudio's Unified streaming (English; 14 ms to finalize)
or sliding-window v3/Ultra (not timed), and replace the preview with the batch result on release.

**Meetings (long recordings, notes, summaries):** the same FluidAudio Parakeet stack in batch mode on recorded chunks
(about 1.4 to 1.5 s per 10 minutes of audio, no dropped sentences in this test; keep windows at 15 to 30 s), plus
FluidAudio's diarization (to be benchmarked separately on AMI-style audio). Ultra for multilingual meetings (its
largest vendor-claimed gains are on meetings, noise and long-form: verify on Halo's own recordings).

**Fallback:** Apple SpeechTranscriber as a zero-download, zero-maintenance option for supported locales (1.76 % WER,
same as Ultra; about 84 ms), always fed in small buffers. **Do not** use Whisper large-v3-turbo as the primary
dictation engine (5x to 12x slower and hallucination or dropped-sentence risk); keep it only as an optional
"any-language" model if Parakeet's 25 languages are not enough. **Do not** put ASR on MLX/GPU next to the local LLM.

**Swappable-model requirement:** FluidAudio only loads Core ML conversions in its own format, so "any Hugging Face
model" for ASR realistically means "any model someone has converted to Core ML for FluidAudio" (FluidInference
publishes many; `mobius` is their converter). Arbitrary HF LLMs for the agent are a separate question, but note the
MLX Swift toolchain blocker above.

Caveats: single machine, loaded background, LibriSpeech only, one GPU-contention stand-in (matmuls, not a real LLM
decode loop), and phase 1 latency numbers taken in Low Power Mode. Re-run phases 2 and 6 on a quiet machine on AC
before quoting absolute numbers externally.

## Full test-clean (phase 7)

All 2,620 LibriSpeech test-clean utterances (5.4 h, 52,576 words), one pass per engine. WER uses the Whisper
normalizer; the "basic" column (lowercase, strip punctuation) is the convention FluidAudio's own benchmark uses, and
my basic-normalized numbers for v3 (2.27 %) and Ultra (2.13 %) match FluidAudio's published M5 Pro numbers exactly,
which is a good cross-check of both harnesses.

| Engine | WER (95 % CI) | WER, basic normalization | Sub / Del / Ins | Aggregate RTFx, per-file batch (power) |
|---|---|---|---|---|
| FluidAudio Parakeet Unified EN | **1.62 %** (1.47 to 1.77) | 1.88 % | 647 / 123 / 86 | 155 (battery) |
| parakeet-mlx v2 (bf16) | **1.64 %** (1.50 to 1.79) | 1.93 % | 662 / 117 / 88 | 81 (AC) |
| parakeet-mlx Ultra (bf16) | 1.74 % (1.60 to 1.89) | 2.11 % | 727 / 127 / 65 | 84 (AC) |
| FluidAudio Parakeet Ultra (int8 encoder) | 1.76 % (1.62 to 1.91) | 2.13 % | 726 / 125 / 81 | 145 (battery) |
| Apple SpeechTranscriber | 1.76 % (1.61 to 1.91) | 2.33 % | 712 / 108 / 108 | 46 (AC) |
| FluidAudio Parakeet v2 | 1.79 % (1.62 to 1.96) | 2.07 % | 680 / 157 / 107 | 148 (battery) |
| parakeet-mlx v3 (bf16) | 1.83 % (1.67 to 1.98) | 2.16 % | 755 / 128 / 83 | 64 (AC) |
| FluidAudio Parakeet v3 (6-bit palettized encoder) | 1.96 % (1.79 to 2.12) | 2.27 % | 770 / 131 / 132 | 146 (battery) |

Paired bootstrap differences (2,000 resamples over utterances; positive means the first is worse):

| Comparison | Difference (points) | 95 % CI | Verdict |
|---|---|---|---|
| FluidAudio v3 vs FluidAudio Ultra | +0.19 | 0.10 to 0.29 | Ultra better |
| FluidAudio Ultra vs FluidAudio Unified | +0.14 | 0.04 to 0.25 | Unified better |
| FluidAudio Ultra vs FluidAudio v2 | -0.02 | -0.14 to 0.10 | tie |
| FluidAudio Ultra vs Apple SpeechTranscriber | +0.01 | -0.11 to 0.12 | tie |
| FluidAudio v3 vs Apple SpeechTranscriber | +0.20 | 0.07 to 0.33 | Apple better |
| parakeet-mlx v3 (bf16) vs FluidAudio v3 (6-bit) | -0.13 | -0.22 to -0.04 | the 6-bit Core ML encoder costs accuracy |
| parakeet-mlx Ultra (bf16) vs FluidAudio Ultra (int8) | -0.02 | -0.07 to 0.03 | int8 conversion is lossless here |
| FluidAudio v2 vs parakeet-mlx v2 (bf16) | +0.15 | 0.06 to 0.24 | the Core ML v2 conversion costs accuracy |
| FluidAudio Unified vs parakeet-mlx v2 | -0.02 | -0.11 to 0.07 | tie |

Takeaways: (1) moondream's Ultra post-training is a real, if modest, improvement over v3 on clean English, and
FluidAudio's int8 Ultra conversion keeps all of it, while its default v3 encoder (`palettized_lut6_mixed_fp16`
according to the model's own `config.json`) gives up about 0.13 points; FluidAudio also ships an int8 `Encoder_v2`
for v3 (`--encoder-precision int8-v2`) that was not tested. (2) All of these differences are a fraction of a point on
clean read speech; on meetings, noise and accents (not measured) the spread is likely larger, and that is where the
vendor claims Ultra's bigger gains (moondream: AMI 10.86 to 9.77 %, noise 6.72 to 5.82 %, vendor claim).

## Reproduce

All work lives in one scratch directory; nothing is installed into the repo. Paths below use `$B` for that
directory (`.../scratchpad/bench`). Downloaded repos and data are treated as untrusted: each is cloned into its own
folder under `repos/`, and Python that reads downloaded data runs with `-I`.

```bash
B=/path/to/bench; mkdir -p $B/{audio,repos,scripts,results,models}
# Python env (MLX engines + scoring)
uv venv --python 3.12 $B/venv
VIRTUAL_ENV=$B/venv uv pip install --python $B/venv/bin/python parakeet-mlx mlx-whisper jiwer datasets soundfile numpy psutil whisper-normalizer
export HF_HOME=$B/models/hf
hf download mlx-community/parakeet-tdt-0.6b-v3; hf download mlx-community/parakeet-tdt-0.6b-v2
hf download selcukkubur/parakeet-ultra-mlx;   hf download mlx-community/whisper-large-v3-turbo
# FluidAudio (CLI build is optional; the harness below is what was timed)
git clone --depth 1 --branch v0.18.5 https://github.com/FluidInference/FluidAudio.git $B/repos/FluidAudio
(cd $B/repos/FluidAudio && swift build -c release --product fluidaudiocli)
(cd $B/scripts/fa-harness && swift build -c release)        # Package.swift: .package(path: "../../repos/FluidAudio", traits: [])
# WhisperKit CLI
brew install whisperkit-cli    # 1.1.1
whisperkit-cli transcribe --model large-v3-v20240930_turbo --download-model-path $B/models/whisperkit \
  --download-tokenizer-path $B/models/whisperkit/tok --audio-path some.wav --language en
# Apple SpeechAnalyzer harness
(cd $B/scripts/apple-sa && swiftc -O -parse-as-library -swift-version 5 main.swift -o applesa)
# Audio
curl -L -o $B/audio/raw/dummy.parquet https://huggingface.co/datasets/hf-internal-testing/librispeech_asr_dummy/resolve/main/clean/validation-00000-of-00001.parquet
curl -L -o $B/audio/raw/testclean/test-clean.tar.gz https://www.openslr.org/resources/12/test-clean.tar.gz
# clips: ffmpeg -i in.flac -ar 16000 -ac 1 -c:a pcm_s16le out.wav ; long clips: make_long.py (concatenate utterances with 0.3 s gaps)
```

Per-engine timed commands (every run is wrapped in `/usr/bin/time -l` and logs `pmset -g batt` and `uptime`):

```bash
# FluidAudio (Core ML / ANE); --compute gpu for the GPU-encoder variant; --engine unified for Parakeet Unified
fabench --engine tdt --version v3|v2|ultra --models $B/models/fluidaudio --list short.txt --repeats 2 --out r.json
fabench --engine ustream --chunk-frames 7 --right-frames 1 --models $B/models/fluidaudio --list short20.txt --repeats 1 --out s.json
# parakeet-mlx / mlx-whisper (MLX / GPU)
python -I bench_py.py --engine parakeet --model mlx-community/parakeet-tdt-0.6b-v3 --chunk 120 --list short.txt --repeats 2 --out r.json
python -I bench_py.py --engine whisper  --model mlx-community/whisper-large-v3-turbo --list short.txt --repeats 2 --out r.json
# Apple
applesa --module speech|dictation --list short.txt --repeats 2 --out r.json
applesa --module speech --chunk-sec 1.0 --list long600.txt --repeats 3 --out r.json   # long files: feed 1 s buffers
# WhisperKit (one process per pass; a warm-up clip is prepended and excluded)
whisperkit-cli transcribe --model-path $B/models/whisperkit/.../openai_whisper-large-v3-v20240930_turbo --language en \
  --concurrent-worker-count 1 --report --report-path DIR --audio-path warmup.wav --audio-path clip1.wav ...
# GPU contention: run this in the background while repeating the fabench / bench_py / applesa short-set runs
python -I gpu_load.py 240        # back-to-back 6144x6144 bf16 MLX matmuls
# Scoring (Whisper EnglishTextNormalizer + jiwer; bootstrap CIs; paired bootstrap for model-vs-model)
python -I aggregate.py $B summary.json
```

Phases: (1) every engine on tc400 once; (2) 3 interleaved rounds of every engine on `short` (2 repeats each);
(3) `clip60` and `clip600`, 3 repeats each; (4) Core ML cold compile via fresh copies; (6) GPU-encoder and
WhisperKit-GPU variants, streaming probes, GPU-contention runs; (7) full test-clean for the fast engines.

<details>
<summary>Core timing loop of the MLX harness (bench_py.py, abridged)</summary>

```python
audio = [sf.read(p, dtype='float32')[0] for p in paths]          # 16 kHz mono, in memory
t0 = time.perf_counter()
model = parakeet_mlx.from_pretrained(repo, dtype=mx.bfloat16); mx.eval(model.parameters())
load_s = time.perf_counter() - t0
def run(x):  # same path as BaseParakeet.transcribe(), minus ffmpeg; chunked with 15 s overlap when longer than --chunk
    return model.generate(get_logmel(mx.array(x), model.preprocessor_config))[0].text
run(audio[0])                                                      # warm-up (timed separately as first inference)
for _ in range(repeats):
    for i, x in enumerate(audio):
        t = time.perf_counter(); text = run(x); lat[i].append(time.perf_counter() - t)
# mlx-whisper: ModelHolder.get_model(repo, mx.float16) to load, then mlx_whisper.transcribe(x, path_or_hf_repo=repo, language='en')
```
</details>

<details>
<summary>Core timing loop of the FluidAudio harness (Swift, abridged)</summary>

```swift
let audio = try paths.map { try AudioConverter().resampleAudioFile(path: $0) }   // [Float] at 16 kHz
let dir = try await AsrModels.download(to: base.appendingPathComponent(name), version: version)
var t = now()
let models = try await AsrModels.load(from: dir, version: version, encoderComputeUnits: units)
let manager = AsrManager(config: ASRConfig(tdtConfig: TdtConfig(blankId: version.blankId),
                                           encoderHiddenSize: version.encoderHiddenSize))
try await manager.loadModels(models); loadSeconds = now() - t
// warm-up on clip 0, then:
for _ in 0..<repeats { for i in audio.indices {
    try await manager.loadModels(models)                      // re-attach (as FluidAudio's own CLI does); not timed
    var s = TdtDecoderState.make(decoderLayers: await manager.decoderLayerCount)
    let t0 = now(); let r = try await manager.transcribe(audio[i], decoderState: &s); lat[i].append(now() - t0)
}}
// Unified: UnifiedAsrManager(encoderPrecision: .int8).loadModels(to: base); transcribe(samples)
// Streaming: StreamingUnifiedAsrManager(config: UnifiedConfig(chunkFrames: C, rightFrames: R)); appendAudio 160 ms
//            buffers, processBufferedAudio() after each, time finish()
```
</details>

<details>
<summary>Core timing loop of the Apple SpeechAnalyzer harness (Swift, abridged)</summary>

```swift
let probe = SpeechTranscriber(locale: Locale(identifier: "en-US"), preset: .transcription)
if let req = try await AssetInventory.assetInstallationRequest(supporting: [probe]) { try await req.downloadAndInstall() }
let fmt = await SpeechAnalyzer.bestAvailableAudioFormat(compatibleWith: [probe])!   // 16 kHz mono Int16 here
let opts = SpeechAnalyzer.Options(priority: .userInitiated, modelRetention: .processLifetime)
// per clip (buffers pre-converted to fmt, outside the timed region):
let m = SpeechTranscriber(locale: locale, preset: .transcription)
let analyzer = SpeechAnalyzer(modules: [m], options: opts)
try await analyzer.prepareToAnalyze(in: fmt)                       // timed separately
let (stream, cont) = AsyncStream<AnalyzerInput>.makeStream()
let t0 = now()
let collector = Task { var s = ""; for try await r in m.results where r.isFinal { s += String(r.text.characters) }; return s }
try await analyzer.start(inputSequence: stream)
cont.yield(AnalyzerInput(buffer: buf)); cont.finish()
try await analyzer.finalizeAndFinishThroughEndOfInput()
let text = try await collector.value; latency = now() - t0
```
</details>

## Sources

Versions and dates were read from the registries on 2026-11-30.

- parakeet-mlx 0.8.0 (2026-11-28), Apache-2.0: https://pypi.org/project/parakeet-mlx/ , https://github.com/senstella/parakeet-mlx
- mlx 0.32.5 (2026-11-25): https://pypi.org/project/mlx/ ; mlx-whisper 0.4.3 (2025-08-29): https://pypi.org/project/mlx-whisper/
- FluidAudio v0.18.5 (2026-11-29), Apache-2.0: https://github.com/FluidInference/FluidAudio/releases/tag/v0.18.5 ; vendor benchmarks: https://github.com/FluidInference/FluidAudio/blob/v0.18.5/Documentation/Benchmarks.md ; Ultra notes: https://github.com/FluidInference/FluidAudio/blob/v0.18.5/Documentation/ASR/ParakeetUltra.md
- WhisperKit / argmax-oss-swift v1.1.1 (2026-10-08), MIT: https://github.com/argmaxinc/argmax-oss-swift ; Homebrew `whisperkit-cli` 1.1.1 ; models: https://huggingface.co/argmaxinc/whisperkit-coreml
- NVIDIA Parakeet TDT 0.6B v3 (HF 2025-08-04, CC-BY-4.0): https://huggingface.co/nvidia/parakeet-tdt-0.6b-v3 ; v2 (HF 2025-04-15, CC-BY-4.0): https://huggingface.co/nvidia/parakeet-tdt-0.6b-v2
- NVIDIA Parakeet Unified EN 0.6B (HF 2026-04-07, NVIDIA Open Model License): https://huggingface.co/nvidia/parakeet-unified-en-0.6b . Its Core ML conversion card (https://huggingface.co/FluidInference/parakeet-unified-en-0.6b-coreml, 2026-06-12) says CC-BY-4.0; a conversion cannot relicense the weights, so assume the NVIDIA licence applies (have this reviewed).
- Moondream Parakeet Ultra (HF 2026-09-22, CC-BY-4.0): https://huggingface.co/moondream/parakeet-ultra ; release post (2026-09-22): https://moondream.ai/blog/introducing-parakeet-redux-and-ultra ; Core ML: https://huggingface.co/FluidInference/parakeet-ultra-coreml (2026-09-24); MLX: https://huggingface.co/selcukkubur/parakeet-ultra-mlx (2026-09-22)
- MLX conversions: https://huggingface.co/mlx-community/parakeet-tdt-0.6b-v3 (2025-08-16), https://huggingface.co/mlx-community/parakeet-tdt-0.6b-v2 (2025-05-06), https://huggingface.co/mlx-community/whisper-large-v3-turbo
- OpenAI Whisper large-v3-turbo (HF 2024-10-01, MIT): https://huggingface.co/openai/whisper-large-v3-turbo
- Apple SpeechAnalyzer (macOS 26): https://developer.apple.com/documentation/speech/speechanalyzer ; WWDC25 session 277: https://developer.apple.com/videos/play/wwdc2025/277/
- Xcode 26.4 release notes (Swift 6.3; requires macOS 26.2+): https://developer.apple.com/documentation/xcode-release-notes/xcode-26_4-release-notes
- mlx-swift releases and tools versions: https://github.com/ml-explore/mlx-swift ; mlx-audio-swift: https://github.com/Neywa-Labs/mlx-audio-swift ; archived Swift port: https://github.com/FluidInference/swift-parakeet-mlx
- LibriSpeech (CC-BY-4.0): https://www.openslr.org/12 ; dummy subset: https://huggingface.co/datasets/hf-internal-testing/librispeech_asr_dummy
- Scoring: jiwer 4.0.0 https://pypi.org/project/jiwer/ ; whisper-normalizer 1.0.1 https://pypi.org/project/whisper-normalizer/

## Independent verification

Adversarial review done 2026-11-30, 22:05 to 22:50 PST, on the same M4 Max (macOS 26.1, AC power, High Power mode).
I read this document, the results JSON, every script in `bench/scripts`, the FluidAudio v0.18.5 source, and the raw
per-run files in `bench/results`. I then re-ran the decisive measurements with the same binaries, models and clip
lists. My scripts and raw outputs are in `scratchpad/verify` (next to `bench`): `phaseA.sh` (short-clip latency),
`phaseB.sh` and `phaseC.sh` (GPU contention), `fa-idle/` and `pm_idle.py` (latency after idle), `wer_check.py` and
`paired_check.py` (WER and stratified paired bootstrap), `fanorm/` (FluidAudio's own WER scorer compiled
standalone). Nothing in `bench` was modified.

### Verdicts at a glance

| # | Claim | Verdict | Note |
|---|---|---|---|
| 1 | FluidAudio Parakeet 40 to 44 ms median, 47 ms p95; 31 ms + 1.8 ms/s | **Confirmed, but it is a hot-loop number** | Re-run reproduced it within 1 ms. The first transcription after even a short pause takes about 80 ms (see below). |
| 2 | Saturated GPU: FluidAudio 41.5 ms, parakeet-mlx 972 ms (18x) | **Confirmed for the matmul stand-in; magnitude overstated for a real LLM** | Re-run: 41.4 vs 992 ms. With a real MLX LLM: 1.6x during decode, 10x during long-prompt prefill. |
| 3 | Ultra 1.76 % vs v3 1.96 %, paired diff 0.19 (0.10 to 0.29); matches vendor 2.13 / 2.27 under basic normalization | **Numbers confirmed; the explanation of the vendor match is wrong** | FluidAudio's own scorer is not "basic" normalization. |
| 4 | 6-bit v3 encoder costs 0.13 points vs bf16 MLX; int8 Ultra lossless | **Refuted as an attribution** | The gap sits almost entirely in utterances over 15 s (FluidAudio's multi-window path). On single-window clips it is 0.06 points and not significant. |
| 5 | Unified best English WER (1.62 %), finalizes in 14 to 17 ms, NVIDIA licence, about 53 % missing trailing punctuation | **Confirmed with caveats** | Tied with parakeet-mlx v2 (1.64 %); not better than Ultra on 3 to 10 s clips; the streaming WER numbers are 2 to 5 errors. |
| 6 | Apple SpeechTranscriber 1.76 %, 84 ms, no TCC prompt, runs in XPC, single-buffer truncation, 1 s buffers 0.58 % | **Confirmed** (from raw data; not re-run) | No Speech Recognition grant exists in the user TCC database, yet transcription ran. |
| 7 | Whisper turbo 5x to 12x slower; mlx-whisper loop 77 of 248 errors; WhisperKit dropped two sentences | **Confirmed** (from raw data) | |
| 8 | parakeet-mlx v3 chunk-length sensitivity on the 10-minute clip | **Confirmed** (from raw data), weak evidence | One clip; 60 s and 30 s runs were single runs on battery; 1.16 % vs 0.65 % is 18 vs 10 errors. |
| 9 | mlx-swift since 0.31.5 needs tools 6.3; cannot be built here | **Confirmed for the installed Xcode; "cannot be built" overstated** | Untested workarounds exist (swift.org toolchain, pin mlx-swift 0.31.4). |
| 10 | Cold compile 11 to 15 s; warm load about 0.2 s | **Confirmed, but warm is not durable** | 45 minutes after the original runs, the first load recompiled (17 to 21 s). |

### Re-run 1: short-clip latency of the top engines (claim 1)

Same `fabench` and `bench_py.py` binaries, same 53-clip `short.txt`, 3 interleaved processes x 2 repeats, per-clip
median then median and p95 across clips (identical aggregation to `aggregate.py`; I also recomputed the original
numbers from the raw run files and got exactly 40.9 / 47.1, 40.4 / 46.5 and 52.7 / 69.1).

| Engine | Original (AC, load 5 to 7) | Re-run, quiet (AC, CPU about 70 % idle) | Re-run, CPU storm (`searchpartyd` at 1,000 to 1,400 % CPU, load avg 38 to 54) |
|---|---|---|---|
| FluidAudio, Parakeet Ultra (ANE) | 40.4 / 46.5 ms | **40.8 / 46.8 ms**, fit 30.6 ms + 1.82 ms/s | 44.3 / 53.7 ms (p95 of all samples 83 ms, max 216 ms) |
| FluidAudio, Parakeet TDT v3 (ANE) | 40.9 / 47.1 ms | **40.0 / 46.2 ms**, fit 30.1 ms + 1.78 ms/s | 42.2 / 49.6 ms |
| parakeet-mlx, TDT v3 bf16 (GPU) | 52.7 / 69.1 ms | **53.6 / 69.9 ms**, fit 22.7 ms + 5.33 ms/s | 54.6 / 72.9 ms |

- The in-process timer is honest: wall-clock time of one process running 9 repeats minus one running 1 repeat gives
  44.1 ms per transcription, which includes the untimed `loadModels` re-attach (pure reference assignment in
  `AsrManager.loadModels`, no hidden warm-up inference) and loop overhead, against a 40.1 ms in-process median.
- No result caching inflates repeats: `BatchWindowReuseContext` is opt-in, defaults to `nil`, and only applies to
  audio longer than one 15 s window.
- Clips under 15 s are padded to the full 15 s window (`padAudioIfNeeded(..., targetLength: maxModelSamples)` in
  `AsrManager+Transcription.swift`), which explains the fixed ~31 ms cost. The 1.8 ms/s slope is fitted on 3.2 to
  9.9 s clips only; the phase 1 tc400 data (battery) gives 58.7 ms for 10 to 15 s against 53.6 ms predicted, so
  "linear up to 15 s" is approximately right.

**New finding: latency after a pause is about twice the hot-loop number.** Every number above comes from transcribing
clips back to back, which keeps the CPU and Neural Engine clocked up. In real push-to-talk the engine is idle while
the user speaks. I loaded the model, warmed it up 3 times, then repeatedly slept for a gap and timed one
transcription of a 6.0 s clip, followed immediately by a second one (`fa-idle`, `pm_idle.py`; gaps 0.2, 1, 3, 10, 30
and 60 s, 2 rounds, quiet machine):

| Engine | First call after a gap (median, range) | Call immediately after that |
|---|---|---|
| FluidAudio, Ultra (ANE) | **79.8 ms** (52 to 109 ms) | 51.1 ms |
| parakeet-mlx, v3 (GPU) | **77.4 ms** (65 to 87 ms) | 57.8 ms |

Even a 0.2 s gap cost about 30 ms. In this pattern the two engines are equally fast; FluidAudio's real advantage is
GPU isolation (below), not raw latency. About 80 ms is still well under what users perceive as lag, so the
recommendation stands, but Halo's latency budget should use about 80 to 110 ms, not 40 ms. Whether a dummy inference
at key-down, a higher task QoS, or a streaming preview that keeps the engine busy recovers the hot number was not
tested.

### Re-run 2: GPU contention (claim 2)

| Load on the GPU | FluidAudio Ultra (ANE) | FluidAudio v3 (ANE) | parakeet-mlx v3 (GPU) | Effect on the LLM |
|---|---|---|---|---|
| None (re-run 1, quiet) | 40.8 / 46.8 ms | 40.0 / 46.2 ms | 53.6 / 69.9 ms | n/a |
| Original stand-in: back-to-back 6144x6144 bf16 matmuls (`gpu_load.py`) | 41.9 / 49.0 ms | 41.4 / 47.9 ms | **992.0 / 1,252 ms** (18.5x) | n/a |
| Real LLM decode: Qwen3-4B-Instruct-2507 4-bit, mlx-lm 0.32.2, 128-token generations (162 tok/s alone) | 46.0 / 54.5 ms | 57.1 / 70.9 ms | **88.2 / 112.3 ms** (1.6x) | decode fell to 148 tok/s (-9 %) during FluidAudio Ultra, 155 tok/s (-5 %) during v3, **116 tok/s (-29 %)** during parakeet-mlx |
| Real LLM prefill: same model, 4,745-token "summarize this transcript" prompt, 1 output token (about 1,490 prompt tok/s alone) | 42.4 / 48.2 ms | 41.0 / 47.8 ms | **550.7 / 735.0 ms** (10x) | prefill fell 7 to 9 % in all three windows (2 to 18 samples each) |

The direction of the original conclusion holds and is now better supported: ASR on the GPU is hurt by a concurrent
LLM and also slows the LLM, while the ANE path is nearly isolated. But "18x" is the worst case of a compute-bound
synthetic load. A realistic decode loop costs parakeet-mlx 1.6x; a long-prompt prefill (exactly what meeting
summarization does) costs 10x. The FluidAudio v3 slowdown during LLM decode (57 ms) was a single process and was
not seen with Ultra; treat it as noise until repeated.

### WER checks (claims 3, 4 and 5)

I recomputed every full test-clean WER from the raw transcripts with jiwer and the Whisper normalizer and got the
same values (1.96, 1.76, 1.79, 1.62, 1.83, 1.74, 1.64, 1.76 %), and the same paired bootstrap differences and CIs
with a different seed and 5,000 resamples. Then I split the utterances at 15 s, FluidAudio's window length
(2,382 single-window utterances, 40,930 words; 238 longer ones, 11,899 words):

| Paired comparison (positive = first is worse) | All | Up to 15 s (single window) | Over 15 s (multi-window in FluidAudio) |
|---|---|---|---|
| parakeet-mlx v3 bf16 vs FluidAudio v3 (6-bit) | -0.13 (-0.22 to -0.04) | **-0.06 (-0.14 to 0.03), n.s.** | -0.36 (-0.67 to -0.11) |
| parakeet-mlx Ultra bf16 vs FluidAudio Ultra (int8) | -0.02 (-0.08 to 0.03) | +0.02 (-0.03 to 0.07) | **-0.18 (-0.34 to -0.03)** |
| parakeet-mlx v2 bf16 vs FluidAudio v2 (also 6-bit) | -0.15 (-0.24 to -0.05) | **+0.01 (-0.06 to 0.08), n.s.** | -0.67 (-1.03 to -0.36) |
| FluidAudio v3 vs FluidAudio Ultra | +0.19 (0.10 to 0.29) | +0.20 (0.12 to 0.29); 3 to 10 s: +0.21 (0.11 to 0.31) | +0.15 (-0.10 to 0.46) |
| parakeet-mlx v3 vs parakeet-mlx Ultra (weights only) | n/a | +0.12 (0.05 to 0.20) | -0.03 (-0.16 to 0.11) |
| FluidAudio Ultra vs FluidAudio Unified | +0.14 (0.04 to 0.25) | +0.09 (-0.02 to 0.21); 3 to 10 s: +0.05 (-0.10 to 0.20) | +0.32 (0.10 to 0.54) |

What this changes:

- **Claim 4 is mis-attributed.** On single-window audio, FluidAudio's 6-bit v3 and 6-bit v2 encoders are
  statistically tied with bf16 MLX. The accuracy cost appears on utterances over 15 s, for all three models,
  including the int8 Ultra build (-0.18, significant). The likely cause is FluidAudio's long-audio windowing and
  merging (`ChunkProcessor`), not quantization; v3's larger excess on long audio is consistent with the 6-bit encoder
  issue FluidAudio itself documents (issue #760, "flips tokens on some windows"). Note also that the v2 Core ML
  encoder is 6-bit palettized too (`storagePrecision: Mixed (Float16, Palettized (6 bits))` in its `metadata.json`),
  so "the Core ML v2 conversion costs accuracy" has the same explanation. Halo consequence: long dictations (over
  15 s) and meeting audio go through this path, so measure FluidAudio's windowing on Halo's own long recordings.
- **Ultra's advantage over v3 holds where dictation lives** (3 to 10 s: +0.21 points, CI 0.11 to 0.31). About 0.12
  points of it is the moondream post-training itself (MLX vs MLX), consistent with moondream's claimed 1.52 to 1.41 %.
- **Unified is not better than Ultra on dictation-length clips**; its overall lead comes from utterances over 15 s.
  It is also tied with parakeet-mlx v2 overall (1.62 vs 1.64 %).
- **Multiple comparisons:** with a Bonferroni correction over the 9 paired tests, Ultra vs Unified (lower bound 0.00)
  and parakeet-mlx v3 vs FluidAudio v3 (upper bound 0.00) are no longer significant; Ultra vs v3 still is (0.07 to
  0.34).
- **Claim 3's vendor cross-check rests on a wrong premise.** FluidAudio v0.18.5's `asr-benchmark` does not use
  lowercase-and-strip-punctuation: `WERCalculator.calculateWERAndCER` applies `TextNormalizer.normalize`, an Open ASR
  Leaderboard-style normalizer (British to American spelling, "mr" to "mister", contractions, number words), and the
  CLI prints the mean of per-file WERs. Scoring these exact transcripts with FluidAudio's own normalizer gives v3
  **2.06 %** and Ultra **1.88 %** corpus-level (2.46 % and 2.18 % as per-file means), not 2.27 / 2.13. The
  basic-normalized numbers do equal the vendor's to two decimals, which I confirmed, but how the vendor produced its
  numbers is unknown, so "reproduced" should read "matches numerically under one scorer". (FluidAudio's normalizer
  also has a quirk worth knowing if Halo reuses it: `replacingOccurrences(of: "a d", with: "ad")` has no word
  boundaries, so "idea did" becomes "ideadid".)
- **Published-number plausibility is good.** NVIDIA's model cards list test-clean WER of 1.69 % (v2), 1.93 % (v3)
  and 1.63 % (Unified, offline); this benchmark measured 1.64 %, 1.83 % and 1.62 %. Moondream's card reports v3 to
  Ultra 1.52 to 1.41 % (-0.11); parakeet-mlx here gave -0.09. WhisperKit's paper reports 0.46 s latency on an M3 Max
  (arXiv 2507.10860, July 2025); this benchmark measured about 0.50 s.

### Other corrections

- **TL;DR error:** "better than Whisper turbo on the 400-utterance subset" is false for WhisperKit: its tc400 WER was
  1.95 % against 2.08 % (FluidAudio v3) and 2.18 % (Ultra), with overlapping CIs. Only mlx-whisper was worse, and
  only because of one hallucination loop (77 inserted words in one 28 s clip, confirmed).
- **Punctuation (claim 5):** the 53 % (Unified) and 49 % (v2) missing-terminal-punctuation rates are confirmed
  (tcfull: 51.8 % and 50.0 %). For v2 the bug is FluidAudio's: in 1,017 of 2,291 utterances where parakeet-mlx v2
  ends with `.?!`, FluidAudio v2 does not, and 795 of those are otherwise identical. For Unified there is no
  reference runtime, so blaming FluidAudio is plausible but unproven. FluidAudio v3 is also slightly affected
  (84 % terminal punctuation vs 89 to 90 % in parakeet-mlx); Ultra is fine (89 %).
- **Streaming WER (claim 5):** 1.74 % vs 0.70 % on 20 short clips is 5 vs 2 errors in 286 words; ignore it. The 14.3
  and 17.3 ms finalization medians are confirmed from the raw `.stream.json` files (audio was fed faster than real
  time, so these are compute latencies at end of audio, which is the right quantity).
- **Long-form (claim 8):** all long-form WERs are from one 10-minute clip (1,549 words). parakeet-mlx v3 with 60 s
  chunks still deleted 12 words, so only 30 s chunks fully avoided the drop.
- **Cold and warm load (claim 10):** the 11 to 15 s cold compile values match the raw files (v3 13.7 to 15.4 s, v2
  13.3 to 13.8 s, Ultra 11.2 to 12.1 s); Unified's cold compile was not measured. WhisperKit's 97.5 s encoder compile
  is a single sample taken on battery during the first download (load average up to 112), so treat it as an upper
  bound. New: my first FluidAudio processes, about 45 minutes after the last original FluidAudio run, spent
  **17.3 s (Ultra) and 21.0 s (v3)** loading, that is a full recompile, under heavy CPU load; the next processes
  loaded in 0.27 s and 0.17 s. The cause (cache eviction policy, size limit, or something else) was not identified
  (no root). Halo should keep the ASR model resident in a long-lived process and treat a 10 to 20 s recompile as a
  possible event at any launch, not only on first install.
- **Apple (claim 6):** the user TCC database (`~/Library/Application Support/com.apple.TCC/TCC.db`) has no
  `kTCCServiceSpeechRecognition` entry for any client, and the harness never calls an authorization API, yet the
  runs produced transcripts, so file transcription from a CLI indeed needed no Speech Recognition grant. A sandboxed,
  notarized app was not tested. The process snapshot shows `localspeechrecognition` at 80 to 83 % CPU during runs.
- **MLX Swift (claim 9):** confirmed with `gh api`: `Package.swift` declares `swift-tools-version: 6.3` at mlx-swift
  0.31.5 (2026-06-30), 0.31.6, 0.32.2, 0.32.3 and 0.33.0 (2026-10-27), with no `Package@swift-6.2.swift` fallback;
  0.31.4 (2026-06-01) declares 5.12. Apple's Xcode 26.4 release notes state Swift 6.3 and a macOS Tahoe 26.2 minimum
  (Xcode 26.4 released 2026-03-24). But "cannot be built" is only true for the Xcode 26.0.1 toolchain. Untested
  alternatives: install a swift.org toolchain (swift.org currently offers 6.4.3 as a macOS package and says "Xcode
  is not required"; select it with `TOOLCHAINS` or `xcodebuild -toolchain`), pin mlx-swift 0.31.4 with a compatible
  older mlx-swift-lm, or upgrade macOS to 26.2+ and Xcode to 26.4+.

### Net effect on the recommendation

The main recommendation (FluidAudio with Parakeet Ultra on the Neural Engine, v3 as fallback, no ASR on the GPU next
to the LLM) survives verification, and the GPU-isolation argument is stronger with a real LLM because the GPU ASR
path also cut LLM decode throughput by 29 %. Three statements should be softened: dictation latency is about
80 ms after a pause rather than 40 ms; the GPU-ASR penalty is 1.6x (decode) to 10x (long prefill) rather than 18x;
and FluidAudio's accuracy loss is on audio over 15 s (windowing), not from 6-bit quantization.

Verification sources: FluidAudio v0.18.5 source (`AsrModels.swift`, `AsrManager.swift`,
`AsrManager+Transcription.swift`, `BatchWindowReuseCache.swift`, `ModelNames.swift`, `FluidAudioCLI/Utils/TextNormalizer.swift`,
`WERCalculator.swift`, `Commands/ASR/Parakeet/SlidingWindow/AsrBenchmark.swift`, `Documentation/ASR/ParakeetUltra.md`);
https://github.com/ml-explore/mlx-swift/releases ; https://developer.apple.com/documentation/xcode-release-notes/xcode-26_4-release-notes ;
https://www.swift.org/install/macos/package_installer/ ; https://swift.org/blog/swift-6.3-released/ ;
https://huggingface.co/nvidia/parakeet-tdt-0.6b-v2 ; https://huggingface.co/nvidia/parakeet-tdt-0.6b-v3 ;
https://huggingface.co/nvidia/parakeet-unified-en-0.6b ; https://huggingface.co/moondream/parakeet-ultra ;
https://huggingface.co/FluidInference/parakeet-unified-en-0.6b-coreml ; https://arxiv.org/abs/2507.10860 (WhisperKit);
https://github.com/senstella/parakeet-mlx (CLI defaults: 120 s chunks, 15 s overlap).
