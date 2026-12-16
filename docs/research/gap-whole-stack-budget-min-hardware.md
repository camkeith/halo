# Gap research: whole-stack memory budget, energy, base chips and the minimum supported Mac

Date: 2026-12-01 (all measurements 04:20 to 07:20 PST).
Machine: Apple M4 Max (12 P + 4 E cores, 40-core GPU), 48 GB, macOS 26.1 (25B78), Xcode 26.0.1, Swift 6.2, AC power, High Power mode.
Scope: the four questions of the "whole-stack budget and minimum hardware" gap: (1) total resident memory and behaviour under memory pressure with everything Halo keeps loaded, for 8, 16 and 32 GB budgets; (2) energy and thermals of a 60 to 120 minute two-track meeting; (3) base chips (M1, M2, M3, M4 base, plus the 2026 MacBook Neo); (4) one-pass versus incremental meeting summaries and time-to-summary per tier.

Confidence tags: **[H]** measured here or read from primary source code, SDK headers or vendor spec pages; **[M]** measured here with a named confounder, or one credible external source; **[L]** estimate or extrapolation. Vendor claims are labelled.

> **Read this before trusting any latency or energy number below.**
> 1. **The Mac was heavily shared.** Other research agents ran LLM, ASR and diarization jobs the whole time: load average 14 to 52 on 16 cores, the GPU busy most of the time, and 25 to 28 GB of the 48 GB wired by other processes during the LLM runs. Memory *sizes* are unaffected (they are deterministic). Latencies are inflated about 3 to 5x for GPU work and 2 to 7x for ANE calls; I give modelled clean numbers next to measured ones and say which is which.
> 2. **No root.** `sudo` needs a password, so `powermetrics` (SoC power rails, temperatures) and `memory_pressure -S` (simulated pressure, which needs the `kern.memorypressure_manual_trigger` sysctl: "Operation not permitted") could not run. Building the sudoless IOReport monitor `macmon` from source was refused by this session's permission policy, so I did not pursue private power APIs. Energy below is therefore **per-process CPU energy from the kernel (`proc_pid_rusage`, `ri_energy_nj`) plus modelled ANE and GPU energy**, not rail measurements.
> 3. **I did not apply real memory pressure.** `memory_pressure -l warn` without `-S` works without root but allocates memory until the whole Mac reaches the warn level. With other agents' jobs resident and the data volume at 98 to 99 % full (8.9 to 18 GB free, so swap had almost no room), that risked crashing other agents and the machine. The 8/16/32 GB budgets are built from measured per-component footprints plus Metal and MLX limits read from source, not from a balloon test. Section 9 has the protocol for a real 8 GB and 16 GB machine.
> 4. **Shared data vanished mid-run.** Another agent deleted the real-audio report's data and models (`gap-real-audio-meeting-quality/data`, its FluidAudio model home, and the cleanup report's s1-mini GGUF) at about 04:40. I re-downloaded the small models and rebuilt inputs in my own scratch folder; the AMI two-track audio I had already copied survived.

---

## TL;DR

1. **Minimum supported Mac: any Apple silicon Mac on macOS 26, 8 GB included; recommend 16 GB.** Four tiers chosen by RAM: 8 GB "Essentials" (all speech features, notes only after the call), 16 GB (Qwen3.5-4B), 32 GB (Qwen3.5-9B), 48 GB+ (Qwen3.6-35B-A3B). Treat macOS 26.2 as the floor for LLM features: MLX uses the M5's GPU neural accelerators only from 26.2 (3.3 to 4x faster time-to-first-token than M4, Apple). [M]
2. **Halo's whole speech and dictation stack needs about 1 to 2 GB, measured.** Idle with dictation ready: 1.05 to 1.2 GB. During a live two-track meeting with dictation: 1.65 to 2.1 GB. The parts:
   - speech process footprint 135 to 202 MB for Ultra, v2, the CTC spotter, Silero VAD, the community-1 diarizer and LocalVQE together;
   - Neural Engine memory 578 to 819 MB in use;
   - s1-mini 0.55 to 0.7 GB;
   - UI and database caches about 0.3 GB.

   The end-of-meeting batch pass and diarization add a ~1.2 GB transient for a 60-minute track. [H]
3. **ANE memory is charged to a separate ledger, `ri_neural_footprint`, not to the footprint.** The ledger is in the macOS 26 SDK's `rusage_info_v6`, and kernel_task's `AppleH16ANEInterface.DMA` category shows the same numbers. Ultra takes 578 MB, v2 438 MB and the CTC spotter 98 MB. **The ANE driver releases an idle model about 11 s after its last use** (9.3 to 11.4 s in 20 trials); the next call pays a reload of +20 to 60 ms on the M4 Max. That reload is the idle penalty the topology report measured. A loaded but unused v2 fallback therefore costs only ~30 MB. [H]
4. **What does not fit 8 GB: any LLM while a meeting app is open.** A one-pass 4B summary of a 2-hour meeting (36.8k tokens) peaks at 5.44 GB of MLX memory and 6.65 GB of process footprint. That is over the 5.7 GB Metal working set of an 8 GB Mac even before macOS and the meeting client. **Qwen3.5-2B is not a fallback**: on 30k to 37k-token meetings it had recall 0.29 and precision 0.10, and it looped: one action item 19 times on T4, and the rejected "hire a second agency" decoy 17 times on T3. [H]
5. **Nothing in the stack sheds memory on its own when macOS signals pressure.** FluidAudio, MLX and llama.cpp have no pressure handlers. MLX's "memory limit" only triggers cache frees (mlx v0.32.5 allocator), and the wired limit mlx-lm sets during generation made 1.6 to 2.3 GB of a 4B model unswappable here. Metal's working-set figure ignores other processes: llama.cpp PR #32801 reports an M1 Pro 32 GB kernel panic from exactly that. Halo needs an admission check against free + inactive pages, plus the shedding ladder in section 4.2. [H/M]
6. **Energy, from 60 minutes of a real-time two-track meeting.** The meeting ran with AEC, VAD, sliding-window captions with 2 s previews and a dictation every 2 minutes. Kernel CPU energy was **0.19 W for the speech process** and at most 0.04 W for s1-mini. Most of that is the LocalVQE echo canceller (about 0.12 W, so run it only on speakers, as the real-audio gap says) and the 2 s caption previews (about 0.05 W of CPU plus four times the ANE calls). With modelled ANE and GPU energy, a 2-hour meeting plus a 4B summary costs about 0.8 to 1.3 Wh on the M4 Max and 1 to 2.5 Wh on base chips. That is **2 to 5 % of a MacBook Air battery** (3 to 7 % of the 36.5 Wh MacBook Neo), roughly 10 to 25 % on top of what the video call itself drains. Thermal state stayed nominal. These are not power-rail measurements: there was no root for `powermetrics`. [L/M]
7. **Base chips (estimated from published data, no hardware here).**
   - **Dictation:** ASR plus s1-mini cleanup takes about 170 to 275 ms p50 on M4/M5 base, 260 to 420 ms on M2/M3, and 370 to 570 ms on M1 and the Neo.
   - **Summary time-to-first-token:** a 2-hour one-pass 4B summary is about 27 s on the M4 Max, 30 to 45 s on M5 base, ~110 s on M4 base and ~225 s on M1, before fanless throttling.
   - **Cleanup threads:** the MacBook Neo has only 2 P-cores, so the cleanup report's fixed 4 threads must become `min(4, P-cores)`. [L]
8. **Summaries: prefill during the meeting, then finish at stop.** Each approach was tested on 1.2 to 2-hour transcripts with planted action items (Qwen3.5-4B):
   - **One pass at stop** is the most precise (mean recall 0.81, precision 0.96). It takes 32 s on a clean M4 Max and about 2 to 4 minutes on base chips.
   - **Rolling notes and extract + merge** have notes ready 7 to 11 s after stop (43 to 70 s on M1) at 3.5 GB peak. But precision was only 0.46 to 0.51, because they turn discussion into tasks, and a stricter prompt did not help (0.40 on the 2-hour meeting).
   - **Incremental prefill** keeps the one-pass prompt in a KV cache that grows during the meeting. Notes are ready **8 s after stop on the M4 Max (about 21 to 51 s on base chips)**, and "catch me up" starts answering in under a second.

   Use incremental on 16 GB and up. On 8 GB, write draft notes after the call. [M]
9. **Put s1-mini in HaloSpeech.xpc, not HaloLLM.xpc.** It needs no GPU, costs 0.6 to 0.7 GB (0.23 GB with llama.cpp's `--no-repack`, at about 1.3 to 1.5x the latency), and HaloLLM.xpc is the first thing the shedding ladder kills. This resolves the open process question between the cleanup and topology reports. [M]

---

## 1. Decision: minimum supported Mac and the tier table

**Minimum supported Mac: any Apple silicon Mac (M1 or later, including the 8 GB A18 Pro MacBook Neo) on macOS 26.** Advertise **16 GB as recommended**. Apple still sells an 8 GB Mac in 2026 (MacBook Neo: 2 performance cores, 60 GB/s, 36.5 Wh), and the speech side of Halo fits 8 GB comfortably (section 3), so refusing 8 GB would give up Halo's core feature to save the LLM features. Treat **macOS 26.2** as the floor for the LLM features, because MLX only uses the M5 GPU's neural accelerators from 26.2 on (3.3 to 4x faster time-to-first-token on the base M5 Air, Apple). [M]

The tier is chosen from `hw.memsize` at launch and can step down at run time under memory pressure (section 4.2):

| | **8 GB "Essentials"** (M1 to M3 8 GB, MacBook Neo) | **16 GB "Standard"** | **32 GB** | **48 GB and up** |
|---|---|---|---|---|
| Dictation ASR | Parakeet Ultra (ANE) + key-down prewarm; v2 fallback loaded (costs ~30 MB until used) | same | same | same |
| Cleanup | s1-mini Q4_K_M, ctx 1024, threads `min(4, P-cores)`, ~250 ms deadline then rules; `--no-repack` under pressure | s1-mini, 4 threads | s1-mini, 4 threads | s1-mini, 8 threads on chips with 8+ P-cores |
| Live captions | 11 s confirmed windows; previews every 4 s on AC, off on battery and in Low Power Mode | 11 s windows + 2 s previews | same | same |
| AEC, VAD, diarization | LocalVQE or AEC3 on speakers, Silero VAD, offline community-1 after the meeting (stream audio from disk, not RAM) | same | same | same |
| Meeting notes | **After the call only**, when the admission check finds ~4 GB free: Qwen3.5-4B extract + merge, shown as draft notes; queued otherwise. **No 2B fallback** | **Qwen3.5-4B, prefilled during the meeting**; notes ~8 s (M4 Max) to ~50 s (M1) after stop | Qwen3.5-9B prefilled during the meeting | Qwen3.6-35B-A3B prefilled during the meeting |
| "Catch me up" | from the live transcript only (no LLM during calls) | first token < 1 s from the warm cache | same | same |
| Agent | off by default; on demand outside meetings with the 4B | Qwen3.5-4B (the same resident model) | Qwen3.5-9B, or Gemma 4 26B-A4B once mlx-swift-lm loads it (eval report) | Qwen3.6-35B-A3B; Qwen3.8-27B as the opt-in careful agent, not resident alongside |
| Embeddings and graph | FTS5 only during meetings; EmbeddingGemma 2 text path on charger and idle | EmbeddingGemma 2 text path (0.54 GB bf16), loaded on demand after the summary; graph extraction on AC | same | same, resident |
| Memory Halo needs | 1.05 to 2.1 GB | 6.8 to 7.7 GB during a meeting with notes | ~10 to 12.5 GB | ~26.5 GB |

The same four tiers as report 05, with two changes: an explicit 8 GB tier with no LLM during calls, and incremental prefill instead of one pass at stop.

---

## 2. Whole-stack memory census (measured)

### 2.1 How memory was attributed

Three ledgers matter on macOS 26.1, and the third was the missing piece in earlier reports:

| Ledger | What it holds | How read without root | Conf. |
|---|---|---|---|
| `phys_footprint` (Activity Monitor "Memory") | dirty anonymous memory, Metal/MLX buffers, malloc | `task_info(TASK_VM_INFO)` in-process, or `proc_pid_rusage(RUSAGE_INFO_V6).ri_phys_footprint` for any same-user pid | H |
| File-backed resident pages | mmapped `.mlmodelc` weight files, GGUF mmaps | `resident_size` minus footprint; reclaimable under pressure | H |
| **Neural Engine memory** | the compiled ANE program and weights, DMA-mapped for the ANE | **`rusage_info_v6.ri_neural_footprint`** (per process, in the macOS 26 SDK `sys/resource.h`) and, system-wide, kernel_task's footprint category `com.apple.driver.AppleH16ANEInterface.DMA.ane0` (`footprint -p 0` works without root) | H |

The topology report saw a 32 MB footprint for a process holding Parakeet Ultra and concluded ANE weights are "not attributed to the process". They are attributed, to a separate ledger: `ri_neural_footprint` read 690.7 MB for the meeting process while its `phys_footprint` excluded it. macOS 27's release note ("Neural Engine memory usage is now attributed to your app process instead of the system", 174796039, cited in the topology report) is consistent with Apple folding this ledger into the footprint in 27. **Halo's ResourceCoordinator should read `ri_neural_footprint` on macOS 26 and must not double count it on 27.** [H for 26.1; M for the 27 behaviour]

### 2.2 Speech-side models (HaloSpeech.xpc equivalent)

Harness `stackbench --mode census` (FluidAudio 0.18.5, commit 84f3724, 2026-11-28), warm Core ML cache, models loaded in Halo's planned order, one inference each, three runs (runs 7 to 9). The ANE column is the change in kernel_task's ANE DMA category over the step; the deltas were identical in all three runs.

| Component (compute units) | On-disk weights | Process footprint added | ANE (neural) memory added | Notes |
|---|---|---|---|---|
| Parakeet TDT 0.6B **Ultra** (int8 encoder; ANE) | 568 + 23 + 12 MB | +35 to 40 MB | **+578 MB** | Same in every run |
| Parakeet TDT 0.6B **v2** fallback (ANE) | 425 + 14 + 3 MB | +25 to 35 MB | **+438 MB** | Released again when idle (2.3) |
| parakeet-ctc-110m keyword spotter (ANE) | 97 MB | +13 to 17 MB (one run -20 MB, allocator noise) | **+98 MB** | Only when a dictionary is set |
| Silero VAD v6.2.1 (ANE) | 1 MB | +1 MB | ~0 | |
| community-1 offline diarizer (segmentation, WeSpeaker embedding, PLDA; `.all` + FBank on CPU) | 21 MB | **+98 to 120 MB** | +12 MB | Footprint is buffers for 60 s of audio |
| LocalVQE v1.3 AEC (CPU only by default) | 19 MB | +7 to 14 MB | 0 | |
| `SlidingWindowAsrManager` + second `AsrManager` sharing Ultra | 0 | +0 to 3 MB | 0 (shares Ultra) | Instances share one `AsrModels` |
| **Total, everything loaded and recently used** | 1.18 GB | **135 to 202 MB steady** over six runs (resident 450 to 462 MB incl. clean mmaps) | **1,114 MB** if Ultra, v2 and CTC all ran in the last ~11 s; **578 to 690 MB** in normal use | Lifetime peak footprint 818 to 851 MB during load and diarization |

Sources: `results/census_run{4..9}.jsonl`. [H]

### 2.3 The ANE releases idle models after about 11 seconds, and that is the idle-latency penalty

`stackbench --mode evict` loaded Ultra, ran it, then waited 2 to 60 s while sampling the ANE DMA category every 0.5 s, then timed the next two calls (two repetitions, 10 gaps each):

| Idle gap | ANE memory at end of gap | First call (ms) | Second call (ms) |
|---|---|---|---|
| 2, 4, 6, 8 s | 578 MB (resident) | 44 to 108 | 38 to 84 |
| 10 to 60 s | **0 MB; dropped at 9.3 to 11.4 s (median ~11.0 s)** | 66 to 149 | 37 to 96 |

So the ANE driver unmaps an idle model's program about 11 s after its last use, and the next call pays a reload (+20 to 60 ms here, on a busy machine). This is the mechanism behind the topology report's "no penalty up to 5 s, +20 to 35 ms after 10 to 30 s" and it confirms that report's key-down encoder prewarm. Two consequences for the budget [H for M4 Max, M for other chips]:

- **ANE memory is only "resident" while in use.** A fallback model (v2) that is loaded but unused costs its ~30 MB process footprint, not 438 MB. Keeping v2 loaded as a fallback is cheap on every tier; what costs memory is *using* Ultra, v2 and the CTC spotter within the same ~11 s.
- **A live-caption cadence slower than ~11 s per model would thrash.** FluidAudio's 11 s sliding-window chunk sits right at the threshold for one track; with two tracks (or 2 s previews) the shared Ultra program stays resident. Halo's ANE scheduler should treat "last use < 10 s" as resident and prewarm otherwise.
- Process footprint never changed when the ANE dropped the program; Core ML keeps the `MLModel` and its CPU-side programs, so no recompile happens (consistent with the topology report's e5-cache findings).

### 2.4 Everything else Halo keeps loaded

| Component | Measured or derived size | Method | Conf. |
|---|---|---|---|
| **s1-mini v1 Q4_K_M** cleanup on llama.cpp b12887 CPU (`-ngl 0 --no-op-offload -nkvo -t 4`) | **608 MB at ctx 1024; 705 MB at ctx 2048** (lifetime 886 MB); 555 to 596 MB with `-fa on -ctk q8_0 -ctv q8_0` | `ri_phys_footprint` of `llama-server` after one request | H (q8 KV fidelity untested) |
| Halo.app UI stand-in (`NavigationSplitView` with 300 meetings x 400 lines, `MenuBarExtra`, non-activating `.screenSaver` HUD panel with material and a 30 fps level meter) | **48 to 61 MB** (lifetime 70 MB) | `footprint`, rusage | H for the stand-in; a real app with GRDB and more views will be higher, budget 150 MB |
| HUD meter animating at 30 fps | 0.088 CPU cores, about 19 mW of CPU energy (plus WindowServer, not measured) | rusage over 10 s | M |
| SQLCipher page caches | 64 to 128 MB agent reader + 2 to 3 readers x 8 MB + writer | design numbers from `gap-local-data-protection` (cache size is configuration, not measured here) | M |
| In-memory 256-d vector index | ~51 MB per 100k chunks (report 06) | arithmetic | H |
| **EmbeddingGemma 2** (`mlx-community/embeddinggemma-2-bf16`, created 2026-10-06) | **text path 542 MB bf16** (embed_tokens 268 + layers 260 + PLE 13); audio tower 610 MB and vision tower 335 MB; whole file 1,489 MB | safetensors header read over HTTP range requests (no download) | H for sizes; loading only the text tower depends on MLXEmbedders honouring "selectively loadable" towers (untested) |
| **Qwen3.5-4B 4-bit** (16 GB tier LLM), one pass over a 36.8k-token, about 2-hour meeting (prefill step 512, MLX cache limit 1 GB) | **MLX peak 5.44 GB; process footprint 4.4 GB after, 6.65 GB lifetime peak** (Python process incl. tokenizer and XGrammar) | `strategies.py` | H |
| Same model, windowed (3k-token windows, rolling or extract) | **MLX peak 3.47 to 3.52 GB; footprint 3.3 to 3.4 GB** | same | H |
| Qwen3.5-9B 4-bit (32 GB tier) | 9.4 GB MLX peak at 29.6k (step 2048), 7.1 GB at 21.7k (step 512) in the eval report; about 8 to 9.5 GB at 37k with step 512, about 6.6 GB windowed | eval report + KV arithmetic (8 full-attention layers x 4 KV heads x 256 x 2 x 2 B = 32 KiB/token, 1.2 GB at 37k) | M |
| Qwen3.6-35B-A3B 4-bit (48 GB tier) | 23.6 GB MLX peak at 29.6k (eval report); about 24.5 GB at 37k | eval report + KV arithmetic (20 KiB/token) | M |

### 2.5 MLX wiring makes LLM memory unswappable

`mx.set_wired_limit(recommendedMaxWorkingSetSize)` (what mlx-lm's `generate`/`stream_generate` do through `wired_limit()` in `mlx_lm/generate.py` and `maybe_set_recommended_wired_limit()` in `mlx_lm/utils.py`, mlx-lm 0.32.2) moved **1.55 to 2.30 GB** of the 2.37 GB of active Qwen3.5-4B memory into the system's wired pages in four toggles; `set_wired_limit(0)` released it (noisy: other agents changed wired memory by up to ±1 GB). The process footprint did not change (2.86 to 2.90 GB either way). [M] (`results/wired_probe.jsonl`)

MLX's own "memory limit" is not a simulator for a smaller Mac: in mlx v0.32.5 `MetalAllocator::malloc` only frees its buffer cache when `active + cache + size >= gc_limit_` and otherwise allocates whatever Metal gives it; `set_memory_limit` only moves `block_limit_` and `gc_limit_` (`mlx/backend/metal/allocator.cpp` at v0.32.5). It throws only on Metal's resource-count limit or a failed `newBuffer`. So an MLX model on an 8 GB Mac does not fail cleanly when memory runs out; it pushes the rest of the system into compression and swap, and wired pages cannot be swapped at all. [H for the source]

### 2.6 Metal's per-machine GPU ceiling

`recommendedMaxWorkingSetSize` (what MLX and llama.cpp size against):

| RAM | Reported value | Fraction | Source |
|---|---|---|---|
| 8 GB (MacBook Neo, A18 Pro) | 5,726.63 MB | 0.70 | llama.cpp log in geerlingguy/ai-benchmarks #55 (2026-10-08) |
| 8 GB (M1/M2, 2023 logs) | 5,461.34 MB | 0.67 | ollama #1231, #1508 (2023) |
| 16 GB | 11,453.25 MB (inferred) | 0.70 | a common value in llama.cpp logs (for example llama.cpp #21708, 2026-04-10); exactly 0.699 x 16,384 MiB, the same fraction as the 8 GB and 32 GB entries, but the logs I found do not state the RAM [M] |
| 32 GB | 22,906.50 MB (M1 Max, macOS 13); 25,558 MiB (M1 Pro, 2026) | 0.70 / 0.78 | llama.cpp #22800 (2026-05-07); llama.cpp PR #32801 (2026-11-22) |
| 48 GB (this Mac) | 40,201 MB = 38,339 MiB | 0.78 | measured `mx.device_info()` |

On an 8 GB Mac the GPU ceiling is about 5.7 GB *before* macOS, the meeting app and Halo's own speech stack take their share. Note also llama.cpp PR #32801 (open, 2026-11-22): an M1 Pro 32 GB **kernel-panicked** when a router loaded an 18 GB model while Docker held 24 GB, because Metal's working-set number ignores other processes' memory. Halo's coordinator must budget against free plus reclaimable memory from `host_statistics64`, not against `recommendedMaxWorkingSetSize`. [H for the values; M for the panic, one report]

---

## 3. Budgets for 8, 16, 32 and 48 GB

### 3.1 What Halo needs in each situation (sum of section 2's measured parts)

Footprint plus ANE (neural) memory, in GB. "Speech" is the HaloSpeech.xpc process; "ANE" is its neural footprint while the models are in use (it drops to 0 after ~11 s idle).

| Situation | UI + DB caches | Speech process | ANE | s1-mini | LLM | Total |
|---|---|---|---|---|---|---|
| A. Idle, dictation ready | 0.15 + 0.15 | 0.20 | 0 (released) | 0.55 to 0.70 | none | **1.05 to 1.2** |
| B. Dictating (Ultra + CTC dictionary) | 0.3 | 0.20 | 0.68 | 0.55 to 0.70 | none | **1.7 to 1.9** |
| C. Live two-track meeting + dictation, no LLM | 0.3 | 0.20 to 0.30 (+~1.2 transient during the end-of-meeting re-pass and diarization of a 60-minute track, see 5.2) | 0.58 to 0.82 (measured during the 60-min run) | 0.55 to 0.70 | none | **1.65 to 2.1** (peak ~3.3 at the end of the meeting) |
| D. C + Qwen3.5-4B prefilling the transcript during the meeting (section 7, "incremental") | | | | | 3.0 weights + 1.2 KV at 2 h; MLX peak 5.0 to 5.5 GB, process 5.1 to 5.6 GB (measured; held for the whole meeting) | **~6.8 to 7.7** |
| E. C + 4B one pass at stop (36.8k tokens) | | | | | 5.4 MLX peak, 6.65 GB process peak | **7.1 to 8.8** |
| F. C + 4B windowed (rolling or extract) | | | | | 3.5 | **5.2 to 5.6** |
| G. C + Qwen3.5-9B incremental / one pass | | | | | ~8 / 9 to 10.5 | **~10 / 11 to 12.5** |
| H. C + Qwen3.6-35B-A3B one pass | | | | | ~24.5 | **~26.5** |
| + EmbeddingGemma 2 text path while indexing | | | | | +0.54 (bf16) | run after the summary, not alongside it |

### 3.2 What the rest of the Mac leaves for Halo

The rest of the system is an assumption, not a measurement: macOS 26 kernel, WindowServer and daemons about 2.5 to 3.5 GB (users report 8 GB Macs paging on Tahoe even at light load, [Apple Community 256175897](https://discussions.apple.com/thread/256175897)); a meeting client 0.5 to 1.5 GB (Zoom reported at ~0.8 GB just after sign-in, [Zoom community](https://community.zoom.com/t5/Zoom-Meetings/Zoom-high-RAM-usage-just-after-startup-not-in-meeting/m-p/219267); Teams scales with available memory, [Microsoft](https://learn.microsoft.com/ro-RO/microsoftteams/teams-memory-usage-perf)); a browser and other apps 1 to 3 GB. [L]

| RAM | Left for Halo without swapping (assumption above) | Metal GPU ceiling (2.6) | Fits | Does not fit |
|---|---|---|---|---|
| **8 GB** | ~1 to 4 GB (call it 2.5) | 5.7 GB | A, B, C (C only with a light browser) | D, E, F, G, H while a meeting app runs. E does not fit even alone: 5.4 GB MLX peak + speech + UI is over the 5.7 GB GPU ceiling. F fits only after the meeting app quits. |
| **16 GB** | ~9 to 12 GB | ~11.5 GB | A to F | G, H |
| **32 GB** | ~25 to 28 GB | 22.4 to 25 GB | A to G | H |
| **48 GB** | ~41 to 44 GB | 37.4 GiB | A to H | (H plus the 27B as a second resident model, per the eval report) |

Two rules follow, and both are already true of the measured numbers rather than the assumptions:
- **The speech and dictation stack is about 1 to 2 GB on every tier**, so Halo's core (dictation, live captions, transcripts, diarization) fits an 8 GB Mac. What does not fit 8 GB is any LLM running while a meeting app is open. [H for Halo's side, L for the OS side]
- **On 16 GB the LLM choice is bounded by the meeting, not by the model**: a 4B model windowed (5.2 to 5.6 GB total) or prefilled during the meeting (6.8 to 7.7 GB) leaves room for the meeting client and a browser; a 9B model (10 to 12.5 GB) does not. [M]

---

## 4. Behaviour under memory pressure

### 4.1 What each part does by itself

None of Halo's third-party engines sheds memory on its own when macOS signals pressure: a search of FluidAudio's `Sources/` at 84f3724 finds no memory-pressure source or handler, mlx-swift and mlx-lm free their buffer cache only on their own limits (2.5), and llama.cpp has no pressure hook. Halo has to do it. What each part costs, and what kind of memory it is:

| Part | Kind of memory | What happens under pressure without Halo doing anything | Evidence |
|---|---|---|---|
| ANE programs (Ultra, v2, CTC, diarizer) | DMA memory charged to kernel_task, `ri_neural_footprint` per process | Released by the driver ~11 s after last use; reloaded on next call (+20 to 60 ms on M4 Max, up to ~260 ms re-wake on M1). Behaviour under system pressure while in use: unknown | 2.3 [H]; M1 from ane-guide [M] |
| Core ML `.mlmodelc` weights | clean file-backed mmaps (resident 450 MB, not in footprint) | Reclaimable; re-read from SSD | 2.2 [H] |
| Core ML compiled e5 bundles on disk | purgeable cache files | Deleted under *storage* pressure, then a 14 to 25 s recompile (topology report). The data volume here sat at 98 to 99 % full all night | topology report [H] |
| Speech process heap (diarizer buffers, audio) | anonymous | Compressed, then swapped | [H for kind] |
| s1-mini on llama.cpp, default | anonymous (weights repacked for the CPU kernels): 608 to 705 MB | Compressed, then swapped; the next dictation pages it back in | 2.4 [H] |
| s1-mini with `--no-repack` (`-nr`) | weights stay a file-backed mmap: **228 MB footprint** (411 MB lifetime) | Clean pages reclaimable without swap | measured; cost: about 1.3 to 1.5x slower cleanup on the busy Mac (288 to 560 ms vs 184 to 381 ms, 6 requests each) [M] |
| MLX LLM, unwired | Metal shared buffers in the footprint | Compressible and swappable; a later prefill pays the page-ins | [M] |
| MLX LLM, wired (mlx-lm `generate`, or mlx-swift-lm wired tickets) | wired up to `recommendedMaxWorkingSetSize` | **Cannot be paged.** Everything else (meeting client, browser, Halo's own UI) is squeezed instead | 2.5 [M] |
| MLX buffer cache with no limit | anonymous | Grows to 16 to 28 GB on one 22k prompt and drives swap (eval report) | eval report [H] |

What could not be measured here: the real time course of an 8 GB Mac sliding into swap with a meeting app, Halo and a 4B model, and how the ANE driver behaves when the system needs DMA memory back. Both need a real 8 GB machine (section 9).

### 4.2 The shedding ladder Halo should implement

The `ResourceCoordinator` (topology report) already polls footprints over XPC. Add `ri_neural_footprint` and `host_statistics64` free plus inactive pages (the measure llama.cpp PR #32801 adopts after a kernel panic), listen to `DispatchSource.makeMemoryPressureSource` in every process, and act in this order. The amounts are this report's measurements:

| Step | Trigger | Action | Frees |
|---|---|---|---|
| 0 | Before starting any LLM job | **Admission check**: start only if free + inactive covers the job's peak (3.5 GB for 4B windowed, 5.5 to 6.7 GB for 4B one pass at 2 h, about 10 GB for 9B) plus 1 GB; otherwise queue it and show "Summary will be ready when memory frees up" | prevents the panic and swap storm |
| 1 | `.warning` | `Memory.clearCache()` in HaloLLM.xpc; unload the embedder; pause graph extraction | 0.25 to 1 GB + 0.54 GB |
| 2 | `.warning` persists 10 s, or free + inactive below 1.5 GB | Stop 2 s live-caption previews (keep 11 s confirmed chunks); release the v2 fallback and the CTC spotter from the ANE scheduler's rotation | up to 0.5 GB of ANE |
| 3 | `.critical` | Ask HaloLLM.xpc to `unloadAndExit` (topology report); an in-progress summary resumes from its saved window notes or prefix later | 3 to 25 GB |
| 4 | `.critical` on an 8 GB Mac | Restart s1-mini with `--no-repack` and ctx 1024, or switch cleanup to rules only | 0.4 to 0.7 GB |
| never | | Do not unload Parakeet Ultra or the audio capture path; dictation is the product | |

Also: never wire LLM memory on 8 and 16 GB Macs except for the duration of one generation (mlx-lm's `wired_limit()` context manager pattern), and always set `Memory.cacheLimit` (eval report).

---

## 5. Energy, thermals and battery during a long meeting

### 5.1 The run

`stackbench --mode meet --minutes 60` fed 60 minutes of the AMI two-track audio (Me: the local headset with simulated speaker echo at 10 dB SER; Them: the gated remote track) in real time, 256 ms per frame, 05:15 to 06:20 PST:
- **AEC:** LocalVQE v1.3 (CPU) on every Me frame, with Them as the reference.
- **VAD:** Silero VAD (ANE) on both tracks, every frame.
- **Live captions:** Parakeet Ultra per track, a confirmed 2 + 11 + 2 s window every 11 s, plus a **2 s preview** of the unconfirmed region (the "volatile text" the real-audio gap mentions).
- **Concurrent dictation every 120 s:** a 6 s clip through Ultra, CTC keyword boosting (25-term dictionary, `cbw 1, minSimilarity 0.6`), then s1-mini on llama.cpp CPU over HTTP (27 dictations).
- **End of meeting:** FluidAudio batch Ultra re-pass of both 60-minute tracks, then the community-1 offline diarizer on the Them track.

Energy is the kernel's per-process CPU energy estimate (`ri_energy_nj`) and CPU time from `proc_pid_rusage`, sampled every 10 s. It does **not** include ANE, GPU, DRAM or display energy (no root for `powermetrics`). The two 15-minute variants in 5.2 isolate the previews and the AEC.

### 5.2 Measured

| Item | Result (M4 Max, busy machine) | Conf. |
|---|---|---|
| Real-time keeping | 14,063 frames processed in 3,600.2 s; 469 frames (3.3 %) started late because of other agents' load; the pipeline never fell behind for good | H |
| Speech process CPU (AEC + VAD + ASR CPU side + audio handling) | **612 CPU-s, 690 J: 0.19 W average** (median 10 s window 0.16 W, p90 0.33 W); 93 % of the energy on P-cores because of the machine load | H for the counter, M as a power figure |
| LocalVQE AEC | 408 s of wall time inside `enhance` (11 % of real time, one stream) | M |
| Silero VAD, both tracks | 41 s (1.1 %) for 28,000 calls | M |
| ASR calls | 3,323 Ultra windows: 2,642 previews (p50 123 ms), 654 confirmed (p50 241 ms, p95 4.3 s), 27 dictations | M (latencies inflated by the shared ANE and CPU) |
| s1-mini (27 cleanups) | 139 CPU-s, 144 J (0.04 W); idle between dictations ~0.014 CPU-s per 10 s. Under the load average of 25 to 50 each cleanup took p50 1.6 s (p90 12 s) of spinning threads, so this is a heavy upper bound; at the cleanup report's latencies it would be about 0.5 CPU-s per dictation | M |
| Dictation during the meeting | ASR p50 110 ms, p90 445 ms (one 51 s outlier during another agent's ANE compile); boosting p50 77 ms | M (busy machine, not comparable with quiet-machine numbers) |
| ANE (neural) memory during the meeting | 578 to 819 MB for this process; lifetime peak 805 MB | H |
| Process footprint | 595 MB at start to 1,061 MB at the end; about 980 MB of that is the harness's own in-memory copies of the input files and track buffers (Halo would stream to disk), leaving ~0.1 to 0.3 GB for the pipeline | H |
| End of meeting: batch re-pass, 2 x 60 min | Me 25.5 s, Them 42.4 s (RTFx 141 and 85 on the busy Mac); 89 CPU-s, 43 J | M |
| End of meeting: offline diarization, 60 min remote track | 60.8 s, 364 segments; 33 CPU-s, 28 J | M |
| Transient peak at the end of the meeting | lifetime footprint 2.19 GB, of which ~1.2 GB is re-pass and diarization buffers beyond the harness's audio | M |
| Thermal state | `ProcessInfo.thermalState` nominal in all 360 samples; `pmset -g therm` recorded no thermal or performance warning (AC, High Power) | H for this Mac only |
| Transcript size | Me 4,279 words + Them 5,144 words = 9,423 words per hour | H |
| HUD meter at 30 fps (UI probe, separate) | 0.088 CPU cores, ~19 mW, plus WindowServer compositing (not measured) | M |
| Variant: no previews, AEC on, dictation (aborted after 709 s of audio) | 0.146 J of CPU per second of audio, 0.185 ASR windows per second | L (see note) |
| Variant: previews, no AEC, no dictation (aborted after 850 s of audio) | 0.070 J of CPU per second of audio, 0.78 windows per second | L (see note) |
| Split of the 0.19 W, from the three runs | **LocalVQE AEC ~0.12 W (about 64 %)**, 2 s previews ~0.05 W (24 %), VAD + 11 s captions + audio handling ~0.02 W | L |

Note on the two variants: a virtual machine and other agents pushed the load average to 63 to 231 while they ran, the thermal state went to "fair", and both processed audio at only 0.22 to 0.26x real time, so I stopped them early and normalised CPU energy per second of *audio processed* rather than per second of wall time. Treat the split as an indication of where the energy goes, not as a measurement. It agrees with the busy-time counters of the 60-minute run (LocalVQE 11 % of real time inside `enhance`, VAD 1 %).

### 5.3 Modelled energy per meeting and battery impact

ANE and GPU energy are modelled, not measured: ANE time is the call count times the Ultra encoder's ~28 ms per 15 s window on a quiet M4 Max (topology report), at 2 to 5 W while active (M1/M2 rail readings for convolution and GEMM work, ane-guide); the summary's GPU energy is its time-to-first-token times a guessed 30 to 50 W (M4 Max) or 10 to 15 W (base chips). [L]

| Part, per hour of meeting | M4 Max | Base M1 to M4 (scaled) |
|---|---|---|
| Speech CPU (measured 0.19 W; base chips do the same work on slower cores, assume 0.8 to 1.5x) | 0.19 Wh | 0.15 to 0.3 Wh |
| ANE: 0.92 windows/s with 2 s previews (2.6 % duty on the M4 Max ANE) | 0.05 to 0.13 Wh | 0.1 to 0.3 Wh (slower ANE, longer duty) |
| ANE: 0.19 windows/s without previews | 0.01 to 0.03 Wh | 0.02 to 0.06 Wh |
| s1-mini, 30 dictations | ~0.01 to 0.04 Wh | ~0.01 to 0.05 Wh |
| HUD + UI | ~0.02 Wh + WindowServer | same |
| **Live pipeline subtotal** | **~0.25 to 0.4 Wh** | **~0.3 to 0.7 Wh** |
| End of meeting, per meeting: re-pass + diarization | ~0.03 Wh (CPU) + ~0.02 Wh (ANE) | ~0.05 to 0.1 Wh |
| End of meeting, per 2-hour meeting: 4B summary (27 s at 30 to 50 W; 110 to 225 s at 10 to 15 W) | 0.2 to 0.4 Wh | 0.3 to 0.9 Wh |

For a **2-hour meeting with live captions, a few dictations and a 4B summary**: about **0.8 to 1.3 Wh on the M4 Max and 1 to 2.5 Wh on a base chip**. Against the batteries Apple sells now, that is roughly 2 to 5 % of a 53.8 Wh MacBook Air M5, 3 to 7 % of the 36.5 Wh MacBook Neo, and 1 to 2 % of a 72 Wh MacBook Pro 14. The video call itself costs far more: an M1 Air on Zoom lost 10 to 13 % per hour in a widely reported test (MacRumors, 2020-11-18), i.e. 20 to 26 % over two hours, so **Halo adds roughly 10 to 25 % to the battery drain of a long call**. [L: modelled ANE and GPU, no rail data]

On headphones (no echo canceller) the speech CPU drops to roughly 0.07 W in the split above, and with previews off as well to roughly 0.02 W, so the cheapest battery mode is headphones plus 11 s captions. WebRTC AEC3's energy was not measured; if it is much lighter than LocalVQE, it is the better battery-mode canceller (section 9).

Thermals: Halo's live pipeline averages well under 1 W, far below the 8 W sustained CPU budget Notebookcheck measured for the fanless MacBook Air 13 M4, so it should not throttle anything. The one thermal risk is a one-pass summary at the end of a long meeting: 2 to 4 minutes of full GPU load on base chips is long enough for a fanless Air to drop from its 20 W burst budget. Prefilling during the meeting (section 7) turns that into ~1 % GPU duty spread over the meeting. [L]

---

## 6. Base chips: what is measured, what is estimated

No base-chip Mac was available, so this section combines published measurements with scaling from the M4 Max. Every estimate is [L] unless a row says otherwise.

### 6.1 Published numbers I could verify

| Chip (machine) | What was measured | Result | Source, date | Conf. |
|---|---|---|---|---|
| M1 7 / 8-core GPU, M2 8 / 10-core, M3 10-core, M4 10-core, M4 Max 40-core (llama.cpp, LLaMA 2 7B Q4_0) | pp512 / tg128 t/s | M1-7 107.8 / 14.2; M1-8 118.0 / 14.2; M2-8 145.9 / 21.7; M2-10 179.6 / 21.9; M3-10 186.8 / 21.3; M4-10 221.3 / 24.1; **M4 Max 885.7 / 83.1**; M5-10 722.8 / 31.9 (M5 on a newer commit) | [llama.cpp discussion 4167](https://github.com/ggml-org/llama.cpp/discussions/4167) (M1 to M4 rows at build 1550, Nov 2023) | H for the table; M for applying 2023 kernels to 2026 |
| Same table as ratios to M4 Max | prefill / decode slowdown | M1-7 **8.2x / 5.9x**; M1-8 7.5x / 5.9x; M2-8 6.1x / 3.8x; M2-10 4.9x / 3.8x; M3-10 4.7x / 3.9x; M4-10 **4.0x / 3.4x**; M5-10 1.2x / 2.6x | arithmetic on the row above | H |
| M4 10-core GPU, 24 GB (oMLX 0.2.9, macOS 26.3.1) | Qwen3-4B-Instruct-2507 4-bit | PP 385 t/s at 1k, 346 t/s at 4k; TG 37 / 31.5 t/s; peak 2.8 to 3.2 GB | [oMLX community benchmark](https://omlx.ai/benchmarks/xc99x999), 2026-03-12 | M (one run) |
| M5 vs M4 (MLX, Neural Accelerators in the GPU) | TTFT on a 4,096-token prompt | **3.3x to 4x faster TTFT** than M4 (Qwen3-8B 4-bit 4x), decode +19 to 27 %; needs **macOS 26.2 or later** | [Apple ML research](https://machinelearning.apple.com/research/exploring-llms-mlx-m5) (Nov 2025), [9to5Mac](https://9to5mac.com/2025/11/20/apple-shows-how-much-faster-the-m5-runs-local-llms-compared-to-the-m4/), [heise](https://heise.de/-11089916) | H (vendor) |
| MacBook Neo, A18 Pro (2 P + 4 E CPU, 5-core GPU, 16-core NE, **8 GB only, 60 GB/s**, 36.5 Wh) | llama.cpp b11508, Llama 3.2 3B Q4_K_M | pp512 235, pp4096 170, tg128 22 t/s; `recommendedMaxWorkingSetSize` 5,726.63 MB | [geerlingguy/ai-benchmarks #55](https://github.com/geerlingguy/ai-benchmarks/issues/55) (2026-10-08); specs [apple.com/macbook-neo/specs](https://www.apple.com/macbook-neo/specs/) | H for specs, M for the run |
| MacBook Air M2, 16 GB (FluidAudio, LibriSpeech test-clean, 100 files) | Parakeet v3 / v2 batch RTFx | **77.6 to 85.7x / 73.9 to 81.7x** (vs 145 to 155x per-file on the M4 Max in report 09's verification) | FluidAudio `Documentation/ASR/benchmarks100.md`, 2026-03-28 | H (vendor repo) |
| MacBook Air M1 (FluidAudio, macOS 26.5.1) | Silero VAD v6.2.1 | 1,078x real time | FluidAudio `Documentation/Benchmarks.md` | H (vendor repo) |
| M1 Max ANE (tiny ~2 ms workload) | first call after 5 s idle | ~260 ms (~123x steady) | [ane-guide ch. 10](https://ane-guide.readthedocs.io/en/latest/part-3-performance/10-power-efficiency.html) / arXiv 2606.22283 (via report 12) | M |
| M1 / M2 ANE power | active power by workload | 0.75 to 1.5 W (dispatch-bound loops), 1.8 to 2.3 W (convolutions), 3.8 to 6 W (compute-bound GEMM); ~0 mW idle (rail off) | [ane-guide ch. 10](https://ane-guide.readthedocs.io/en/latest/part-3-performance/10-power-efficiency.html) | M (uncalibrated rails, per the guide) |
| MacBook Air 13 M4 | power limits | 20 W short burst, **8 W sustained** CPU; GPU 15.5 W | [Notebookcheck MacBook Air 13 M4 review](https://www.notebookcheck.net/The-passively-cooled-M4-SoC-makes-the-competition-look-old-Apple-MacBook-Air-13-M4-base-model-review.1002534.0.html) | M |

The Neural Engine is the same block across a generation (M4, M4 Pro and M4 Max all have the 16-core, 38 TOPS engine; M1 11 TOPS, M2 15.8, M3 18), so **ANE-side ASR on an M4 base is close to the M4 Max**, while CPU-side decode, the cleanup model and GPU prefill scale with the cores and bandwidth. FluidAudio's M2 Air run at ~0.55x of the M4 Max's RTFx fits that picture. [M]

### 6.2 Estimates per chip for Halo's three hot spots

Assumptions: ASR from FluidAudio's ratios and the topology report's M4 Max numbers; s1-mini CPU from the cleanup report's M4 Max 4-thread p50 of 130 ms scaled by single-core speed and memory bandwidth; LLM from the llama.cpp ratios applied to Qwen3.5-4B on the M4 Max (clean: about 1,350 tok/s prefill at 22 to 30k context and 111 tok/s decode after a long prompt, eval report), and Apple's 3.3 to 4x for M5. Fanless Airs throttle on multi-minute GPU bursts (8 W sustained CPU budget above), so add 20 to 50 % to multi-minute prefills on Airs and the Neo. All [L].

| Chip (typical RAM) | Release-to-ASR text, 6 s dictation, hot | Same after more than 11 s idle, no prewarm | s1-mini cleanup p50, 25 words, CPU | Qwen3.5-4B TTFT on a 36.8k-token (2 h) meeting | Decode speed after a long prompt |
|---|---|---|---|---|---|
| M4 Max (this Mac, measured) | 45 to 65 ms | 94 ms median (64 with key-down prewarm) | 85 ms (8 thr) / 130 ms (4 thr) | **27 s clean** (114 s measured on the busy Mac) | 111 tok/s |
| M5 base (Air M5, 16 GB) | 50 to 70 ms | +20 to 60 ms | 120 to 180 ms | 30 to 45 s (needs macOS 26.2+) | ~45 tok/s |
| M4 base (Air/mini, 16 to 32 GB) | 50 to 75 ms | +20 to 60 ms | 140 to 200 ms | ~110 s | ~33 tok/s |
| M3 base (8 to 24 GB) | 80 to 110 ms | +50 to 150 ms | 180 to 260 ms | ~130 s | ~28 tok/s |
| M2 base (8 to 24 GB) | 90 to 120 ms | +50 to 200 ms | 200 to 300 ms | 135 to 165 s | ~29 tok/s |
| M1 base (8 to 16 GB) | 120 to 170 ms | +200 to 300 ms (M1 re-wake) | 250 to 400 ms | ~225 s | ~19 tok/s |
| A18 Pro (MacBook Neo, 8 GB) | 55 to 80 ms (35 TOPS NE) | unknown | 250 to 400 ms (only 2 P-cores) | ~250 s, and does not fit in 8 GB alongside a meeting (section 3) | ~15 tok/s |

What follows for the budgets in earlier reports:

- **Dictation (ASR plus s1-mini cleanup, before insertion) sums to about 170 to 275 ms p50 on M4 and M5 base, 260 to 420 ms on M2 and M3, and 370 to 570 ms on M1 and the Neo**, with the key-down prewarm hiding the ANE reload. Only M4 and later meet report 10's 300 ms p50 goal with cleanup on. The topology report's "300 ms p95 for release-to-ASR" is plausible for the ASR slice on every chip with the prewarm, but not for ASR plus cleanup on M1 to M3. Give the cleanup pass a deadline (about 250 ms on M1 to M3 and the Neo) and insert the rule-based result when it would be exceeded; Wispr's own end-to-end target is 700 ms (report 01). [L]
- **The 4-thread s1-mini default does not fit the MacBook Neo**: it has 2 performance cores. Use `min(4, hw.perflevel0.physicalcpu)` threads, not a fixed 4. [H for the core count; L for the latency]
- **A one-pass 2-hour summary on base M1 to M4 takes about 2 to 4 minutes before the first token** (and longer on fanless Airs), which is why section 7 recommends prefilling during the meeting. [L]

---

## 7. Summarizing long meetings: one pass at stop versus incremental

### 7.1 Method

- **Transcripts** (all real ICSI meeting speech with commitment language removed, plus planted action items, decoys and facts, from the eval report's builder): T2 (22.1k prompt tokens, about 1.2 h), T3 (30.0k, about 1.6 h) and **T4, built here: T3's 12 planted segments and gold spread over 36.4k transcript tokens (36.8k with the prompt), a 2-hour meeting** (`scripts/build_t4.py`, 78 % of Bmr018 instead of 42 %).
- **Model:** Qwen3.5-4B 4-bit (the 16 GB default), greedy, JSON-schema constrained, prefill step 512, MLX cache limit 1 GB. Qwen3.5-2B 4-bit was also run to see whether it could serve 8 GB Macs.
- **Strategies** (3,000-token windows, about 10 minutes of meeting each):
  - **One pass at stop**: the whole transcript plus the eval report's notes prompt.
  - **Rolling notes**: after each window, the model rewrites the full notes JSON from "notes so far" plus the new window.
  - **Extract + merge**: per-window notes during the meeting, then one merge call over all window notes at stop.
  - **Incremental prefill**: the one-pass prompt, but the transcript is prefilled into the KV cache window by window during the meeting (extend-only), so at stop only the last ~1,000 tokens (about 3 minutes of transcript plus the instruction) are prefilled before decoding.
  - A **strict** variant of extract + merge adds: "An action item needs an explicit commitment... Ideas, options and plans that are only being discussed are not action items. Never list the same task twice."
- **Scoring:** the eval report's `summ_score.py` (strict precision: any unmatched item counts as wrong; duplicates count as wrong), extended to T4. With 7 planted items per transcript, one item is 0.14 of recall: treat differences of one or two items as noise.
- **Time-to-summary** is measured on the busy Mac and also modelled for a clean M4 Max from the token counts (Qwen3.5-4B: about 1,350 tok/s prefill at long context and 1,800 at 4k, 111 to 150 tok/s decode, from the eval report's clean runs), then scaled to base chips with section 6.1's llama.cpp ratios.

### 7.2 Quality

| Strategy (Qwen3.5-4B) | T2 recall / precision | T3 recall / precision | T4 (2 h) recall / precision | Mean recall / precision | Decoys leaked |
|---|---|---|---|---|---|
| One pass at stop | 0.71 / 1.00 (5/5) | 1.00 / 0.88 (7/8) | 0.71 / 1.00 (5/5) | **0.81 / 0.96** | 0 |
| Incremental prefill (same prompt as one pass) | not run | 0.86 / 1.00 (6/6) | 0.86 / 0.50 (6/12) | 0.86 / 0.75 | 0 |
| Rolling notes | 1.00 / 0.54 (7/13) | 0.86 / 0.43 (6/14) | 0.86 / 0.40 (6/15) | **0.90 / 0.46** | 0 |
| Extract + merge | 1.00 / 0.58 (7/12) | 1.00 / 0.58 (7/12) | 0.86 / 0.38 (6/16) | **0.95 / 0.51** | 0 |
| Extract + merge, strict prompt | n/a | not run (machine overloaded) | 0.86 / 0.40 (6/15) | n/a | 0 |
| **Qwen3.5-2B**, one pass | n/a | 0.29 / 0.10 (2/20) | 0.29 / 0.10 (2/20) | **0.29 / 0.10** | X1 seventeen times |
| Qwen3.5-2B, extract + merge | n/a | merge output was not valid JSON | merge output was not valid JSON | fails | |

Readings:
- **The windowed strategies find more of the planted items but add many false ones.** The extra items are real topics of discussion turned into tasks ("Burn and distribute CDs to participants after transcript screening", "Build a Markov model..."), plus duplicates of planted items; with only a 10-minute window in view, the model cannot see that nothing was committed. One pass over the whole meeting was the most precise. [H for these runs; M in general, small sample]
- **Incremental prefill is mathematically the same prompt as one pass**, but its output differed (T4: 12 items instead of 5) because chunk boundaries change the floating-point path and greedy decoding then diverges. That spread (precision 0.50 to 1.00 for the same prompt) is the run-to-run noise to expect at this sample size; it does not make incremental worse than one pass. [M]
- **A stricter extraction prompt did not fix the windowed precision** (T4: 0.40 versus 0.38); the problem is the narrow view, not the wording. [M, one transcript]
- **Qwen3.5-2B is not usable for meeting notes**: on 30k to 37k tokens it looped ("Update the taxonomy document." 19 times on T4; the rejected "hire a second transcription agency" decoy 17 times on T3). So an 8 GB Mac cannot fall back to a 2B model for notes, matching the cleanup gap's finding for 0.8B and 2B. [H]

### 7.3 Time to summary and memory

"At stop" is the time from pressing stop to the complete notes JSON. "Clean" is modelled for a quiet M4 Max; base chips are scaled from it (section 6.1 ratios, before Air throttling).

| Strategy (Qwen3.5-4B, T4 = 2-hour meeting) | Measured at stop, busy Mac | Clean M4 Max at stop | M5 base | M4 base | M3 base | M2 base | M1 base | GPU work spread over the meeting (clean M4 Max) | Peak MLX memory |
|---|---|---|---|---|---|---|---|---|---|
| One pass at stop | 154 s | **32 s** | 40 s | 126 s | 148 s | 186 s | **253 s** | none | 5.44 GB |
| Incremental prefill | 55 s (TTFT 3.1 s) | **8 s** | 21 s | 29 s | 33 s | 34 s | **51 s** | ~27 s (12 chunks of 2 to 3 s) | 5.5 GB, held all meeting |
| Rolling notes | 48 s | **7 s** | 16 s | 24 s | 28 s | 29 s | **43 s** | ~75 s | 3.52 GB |
| Extract + merge | 76 s | **11 s** | 24 s | 38 s | 44 s | 47 s | **70 s** | ~43 s | 3.52 GB |

T3 (1.6 h) and T2 (1.2 h) scale the same way (one pass at stop: 28 s and 21 s clean on the M4 Max, 218 s and 164 s on M1; incremental: 6 s clean, 36 s on M1). The 9B and 35B were not run here; from the eval report's rates, one pass at stop on a 2-hour meeting is about 59 s for the 9B and 30 s for the 35B-A3B on the M4 Max, and about 230 s for the 9B on a 32 GB M4 base. [L]

**"Catch me up" mid-meeting** with the transcript already in the KV cache: copying the cache took 1 to 12 ms (MLX copies lazily), the first token came 0.36 to 0.84 s later and a 148-token answer finished in 9.4 to 10.8 s on the busy Mac at an 18k-token prefix (`results/catchup_4b.jsonl`); clean, about 0.2 s to first token and 1.5 s total on the M4 Max, and roughly 1 to 2 s to first token and 6 to 8 s total on M1. [M measured, L modelled]

### 7.4 Recommendation

- **16 GB and up: incremental prefill of the one-pass prompt.** Keep the meeting's tier LLM loaded from the start of a meeting, append each confirmed transcript segment to its KV cache in 512-token prefill steps at `.utility` priority (sharing the GPU politely with any cleanup or agent work, per the cleanup report's chunking rules), and at stop prefill only the tail plus the instruction. One-pass quality, notes in about 8 s on the M4 Max and 20 to 50 s on base chips instead of 2 to 4 minutes, and "catch me up" answers start in under a second. Costs: the model and up to 1.2 GB of KV stay resident through the meeting (section 3, situation D), and the transcript in the cache is the live text (sliding-window Ultra matched the batch pass on accuracy in the real-audio gap, so this is acceptable), with live speaker labels. Re-run notes from the final transcript in the background if the batch pass or diarization changes the text materially. [M]
- **8 GB: no LLM while the meeting app runs.** After the meeting, if the admission check passes (about 4 GB free), run extract + merge with the 4B model (peak 3.5 GB); label the result "draft notes" because of the lower precision, and show action items as suggestions to confirm. On M1 that takes about 1 to 2 minutes per hour of meeting plus a minute to merge. Do not use a 2B model. Apple's Foundation Models (system-managed memory, 4k context on macOS 26) is the untested alternative worth a spike. [M]
- **Do not use rolling notes as the stored summary** on any tier: it re-emits the whole notes JSON every window (8,018 generated tokens for one 2-hour meeting versus 560 for one pass) and had the worst precision. Rolling *summaries without action items* are still a good cheap "catch me up" on 8 GB if a spike shows the 4B fits during a call on that machine. [M]
- Whatever the strategy, keep the eval report's fixes: verbatim `due_phrase` resolved in Swift, `owner: null` allowed, decisions capped and quoted.

---

## 8. Conflicts between earlier reports that this touches

| Conflict (from the task list) | What this report adds | Resolution proposed |
|---|---|---|
| **Which process hosts the s1-mini cleanup model** (cleanup gap: in-app llama.cpp CPU; topology: "cleanup LLM" in HaloLLM.xpc, which the app may kill to reclaim GPU memory) | HaloLLM.xpc is exactly what the shedding ladder kills first (section 4.2, step 3), and s1-mini on the CPU needs no GPU memory at all (0.55 to 0.7 GB anonymous, or 0.23 GB with `--no-repack`). | **Not in HaloLLM.xpc.** Put s1-mini in **HaloSpeech.xpc** next to ASR, so the whole dictation path lives in one service that is never shed, and Halo.app (UI, hotkeys, capture) stays small and survives a llama.cpp crash. Build that llama.cpp without Metal (`GGML_METAL=OFF`), so it can never touch the GPU queue; size threads as `min(4, hw.perflevel0.physicalcpu)`. [M] |
| ASR fallback (09 and 04: v3; real-audio gap: v2) | Keeping v2 loaded costs 25 to 35 MB of footprint; its 438 MB of ANE memory exists only while it is being used, because the driver drops idle programs after ~11 s (2.3). | Keep v2 loaded on every tier, as the real-audio gap recommends. [H] |
| "Keep models resident" (topology report, 09) | True at the process level (no recompile), but the ANE itself releases an idle program after ~11 s; that release is the measured idle penalty. | Keep the process-level residency rule and the key-down prewarm; do not add an idle keep-alive timer just to hold ANE memory (it costs power and memory; topology report agrees). [H] |
| Live captions (04: Nemotron; 09: Unified; real-audio gap: sliding-window Ultra, 11 s chunks) and the open "live text in the bar" decision | Confirmed 11 s windows cost ~0.19 ANE windows per second for two tracks; 2 s previews add ~0.74 per second (4x the ANE calls) and about 0.05 W of CPU, roughly a quarter of the live pipeline's CPU energy. FluidAudio 0.18.5 declares `hypothesisChunkSeconds` but `SlidingWindowAsrManager` never uses it (it only processes full chunks), so previews have to come from Halo's own scheduler. The 11 s chunk also sits at the ANE's ~11 s release threshold. | Keep sliding-window Ultra (real-audio gap). Run previews from HaloSpeech.xpc's ANE scheduler every 2 s on AC and 16 GB+, every 4 s or off on battery, in Low Power Mode and on 8 GB. If the product adds live text to the floating bar, it can reuse the same preview passes at no extra cost; whether to show it remains a product decision. [M] |
| Latency budget "300 ms p95 until measured" (topology) | Section 6.2 estimates per chip. | Keep 300 ms p95 for the ASR slice with the prewarm; give cleanup a per-chip deadline and fall back to rules on M1 to M3 and the Neo. [L] |
| "Every M-series chip has at least 4 P-cores" (cleanup gap, used to fix 4 threads) | The 2026 MacBook Neo (A18 Pro) has 2 P-cores and 8 GB. | Size by `hw.perflevel0.physicalcpu`. [H] |
| 05's "2-hour meeting is about 24k tokens" | The 2-hour test transcript built here (T4) is 36.8k tokens with the chat template (36.4k raw), in line with the eval report's 33k to 37k. | Size KV, admission checks and timeouts for at least 40k tokens. [H] |
| 05's tier table (16 GB 4B, 32 GB 9B, 48 GB 35B-A3B) | Section 3 confirms the tiers fit, with the meeting client as the binding constraint on 16 GB, and adds an 8 GB tier with no LLM during meetings. | Keep 05's tiers; add the 8 GB "Essentials" tier (section 1). [M] |
| Toolchain and minimum OS (05, 06, 07, 08; DESIGN.md says macOS 26+) | MLX uses the M5 GPU's neural accelerators only on **macOS 26.2 or later** (Apple), worth 3.3 to 4x on summary time-to-first-token on the M5 base Air that Apple sells now. `ri_neural_footprint` exists in the macOS 26 SDK. | Treat **macOS 26.2** as the practical floor for the LLM features (Halo can still launch on 26.0 for dictation). This does not settle 26 versus 27. [M] |
| Repo hygiene: CLAUDE.md and README.md | Section 10 gives lines built only from superseding reports. | As section 10. |

---

## 9. What is still unmeasured, and how to close it

| Not measured | Why | How to close it (about 3 hours on loaner hardware) |
|---|---|---|
| Anything on an M1/M2/M3/M4 base Mac or the MacBook Neo | no hardware | On an M1 Air 8 GB, a MacBook Neo, and an M2 or M3 Air 16 GB: run `stackbench --mode census`, `--mode evict` and `--mode meet --minutes 120` (section 11), `strategies.py` and `incremental.py` with Qwen3.5-4B, and `llama-bench -m s1-mini-q4_k_m.gguf -ngl 0 -nopo 1 -t 2,4` |
| SoC power rails, ANE and GPU energy, temperatures | no root; private-API monitor not permitted in this session | On the same machines, on battery, Low Power Mode off and on: `sudo powermetrics --samplers cpu_power,gpu_power,ane_power,thermal -i 1000 -o pm.txt` for the whole 120-min `meet` run plus the end-of-meeting summary; also read `pmset -g batt` every minute for the real drain |
| Real memory pressure | a balloon on this shared Mac risked other agents and a 99 %-full disk | On a dedicated 8 GB Mac: start a Zoom call, then `stackbench meet`, then load the 4B model; record `memory_pressure` level, swap (`sysctl vm.swapusage`), dictation latency and whether the ANE neural footprint shrinks under pressure; repeat with `memory_pressure -l warn` as the balloon |
| ANE behaviour under system pressure | as above | Same run; sample `ri_neural_footprint` and kernel_task's `ANEInterface.DMA` category |
| 9B and 35B incremental prefill, and windowed quality for them | 9B download stalled on a 99 %-full disk; 35B not attempted | Re-run `incremental.py` and `strategies.py` with `mlx-community/Qwen3.5-9B-4bit` and `Qwen3.6-35B-A3B-4bit` |
| Apple Foundation Models as the 8 GB summarizer | macOS 26 FM context is 4,096 tokens, so it needs the windowed path; not tested for summaries | Run `strategies.py`'s extract path through `fmbench` (cleanup report) with 2.5k-token windows; score with `summ_score_t4.py` |
| s1-mini with q8 KV cache and with `--no-repack`: fidelity and latency on base chips | time | Re-run the cleanup report's 83-case eval with those flags |
| A clean energy split of the live pipeline (AEC, previews, VAD) and WebRTC AEC3's energy versus LocalVQE | the variants ran under a load average of 63 to 231 and were stopped | Re-run `stackbench --mode meet` with `--aec 0/1` and `--preview 0/2` for 15 minutes each on an idle Mac with `powermetrics` |
| The Swift path (mlx-swift-lm) for incremental prefill with Qwen3.5's hybrid cache, and `ri_neural_footprint` on macOS 27 | Python proxy only; no macOS 27 machine | Port `incremental.py` to `swiftbench`; read rusage on a 27.x VM |

---

## 10. Lines for CLAUDE.md and README.md

The user asked for a CLAUDE.md and a README.md that are always current. This research step may only write this report, so it does not create them. These lines are built only from this report and the superseding gap reports; do not mirror the older lines the task list flags (07's AX-first order and LSUIElement, 05's 0.8B cleanup default and 24k-token meetings, 09's v3 fallback, 06's structural tags). Whoever creates the two files should also add the `make docs-check` CI guard from report 08 §14.

**CLAUDE.md (engineering rules):**
- Tiers come from `hw.memsize`: 8 GB "Essentials" (no LLM while a meeting app runs; notes after the call), 16 GB Qwen3.5-4B, 32 GB Qwen3.5-9B, 48 GB+ Qwen3.6-35B-A3B. Never ship a 2B model as a notes fallback (recall 0.29, precision 0.10 on 2-hour meetings). Evidence: `docs/research/gap-whole-stack-budget-min-hardware.md`.
- Memory accounting on macOS 26 reads `ri_phys_footprint` **and** `ri_neural_footprint` (`proc_pid_rusage`, `RUSAGE_INFO_V6`) for every Halo process; on macOS 27 the neural part is inside the footprint, so do not add it twice.
- Before any LLM job, admit it only if `host_statistics64` free + inactive covers its peak plus 1 GB (4B windowed 3.5 GB; 4B one pass on a 2-hour meeting 6.7 GB; 9B about 10 GB). Never budget against `recommendedMaxWorkingSetSize` alone.
- Never wire MLX memory outside one generation on 8 and 16 GB Macs; always set `Memory.cacheLimit`.
- Every process registers a memory-pressure source; the shedding order is: MLX cache, embedder, live-caption previews, HaloLLM.xpc, then s1-mini to rules. Parakeet Ultra and audio capture are never shed.
- The ANE drops an idle model after ~11 s. Keep the key-down encoder prewarm; never add an idle keep-alive timer.
- s1-mini runs in HaloSpeech.xpc on a CPU-only llama.cpp build (`GGML_METAL=OFF`), threads `min(4, hw.perflevel0.physicalcpu)`, ctx 1024; it never runs in HaloLLM.xpc.
- Meeting notes on 16 GB+ use incremental prefill: append confirmed transcript to the tier model's KV cache during the meeting (512-token steps, `.utility`), prefill only the tail at stop. Size every meeting prompt for at least 40k tokens.
- Stream meeting audio to disk and run the offline diarizer from the file source; do not hold whole tracks in RAM (a 60-minute track's re-pass and diarization already add ~1.2 GB).
- The HUD animates only while recording (a 30 fps meter costs ~0.09 CPU cores).
- Every performance number in the repo states chip, RAM, macOS build, AC or battery, and machine load.

**README.md (user-facing):**
- "Requirements: a Mac with Apple silicon (M1 or later) and macOS 26 or later (26.2 or later recommended). 8 GB of memory runs dictation, live captions, transcripts and speaker labels; AI meeting notes are written after the call. 16 GB or more is recommended for notes that are ready seconds after a meeting and for the assistant."
- "Recording a meeting with live captions adds roughly 2 to 5 % to a MacBook Air's battery use over a 2-hour call, on top of the call itself."
- "Halo frees memory automatically when your Mac runs low: it pauses AI features first and never stops dictation."

---

## 11. Reproduce

**Status at resume (2026-12-01 15:04 PST): the Mac rebooted and the scratch folder below is now empty, so the harnesses and result files listed here are lost.** The numbers in this report come from those files as read before the reboot; rebuilding the harnesses from the descriptions below is the way to reproduce them. `sudo -n` still needed a password at resume, so the `powermetrics` gap in section 9 stays open. Citations for PR #32801 (open, 2026-11-22), geerlingguy/ai-benchmarks #55 (2026-10-08) and the MacBook Neo specs (A18 Pro, 8 GB, 60 GB/s, 36.5 Wh) were re-checked at resume.

Everything was in `/private/tmp/claude-501/-Users-cameronkeith--paradev-projects-notwsprflow/a7855bd6-8353-4468-90d0-3370ca59e796/scratchpad/bench/gap-whole-stack-budget-min-hardware/` (scratch, cleared by the reboot). Nothing was committed and nothing outside that folder was changed, apart from Core ML's own caches under the folder's redirected home (`CFFIXED_USER_HOME=<folder>/home`) and ANE compiles in `aned`'s system cache.

- `stackbench/` (Swift package on FluidAudio 0.18.5, commit 84f3724, `Diarizer` trait on):
  - `--mode census`: loads Ultra, v2, CTC 110m, Silero VAD, the offline diarizer, LocalVQE, a sliding-window manager and a second manager, logging footprint, kernel_task ANE DMA (`footprint -p 0`) and `vm_stat` per step;
  - `--mode evict`: ANE release timing and reload cost;
  - `--mode toggle`: repeated load and release (abandoned as too noisy for system-wide counters on the shared Mac);
  - `--mode meet`: the real-time two-track meeting (256 ms frames, LocalVQE AEC on the mic with the remote track as reference, Silero VAD on both tracks, Ultra windows of 2 + 11 + 2 s per track plus optional previews, a 6 s dictation every 120 s through Ultra, CTC boosting at `cbw 1, minSimilarity 0.6` and s1-mini over HTTP), then the batch re-pass and offline diarization, with per-process `ri_energy_nj` every 10 s.
- `scripts/ru.py`: `proc_pid_rusage(RUSAGE_INFO_V6)` for any same-user pid (footprint, `ri_neural_footprint`, CPU energy).
- `scripts/strategies.py`, `scripts/strategies_prompts.py`, `scripts/incremental.py`, `scripts/summ_score_t4.py`, `scripts/build_t4.py`: meeting-notes strategies (reusing `gap-local-llm-agent-summary-eval/scripts/engine.py`), the 2-hour T4 transcript, scoring.
- `scripts/wired_probe.py`: MLX wired-limit test. `uiprobe/`: the SwiftUI footprint stand-in.
- Inputs: `data/me_mic_67min.wav` and `data/them_67min.wav` (AMI ES2004a + IS1009a + EN2002a, the real-audio gap's Me track with simulated speaker echo at 10 dB SER and the gated remote track; AMI is CC BY 4.0), `data/clips/d*.wav` (20 six-second remote-track excerpts used as dictations), `data/vocab25.txt`, `data/meetings/T2,T3,T4`.
- Results: `results/census_run*.jsonl`, `results/evict.jsonl`, `results/meet60.jsonl` (+ `meet60_transcript.txt`), `results/meet15_nopreview.jsonl` and `results/meet15_noaec.jsonl` (aborted variants), `results/catchup_4b.jsonl`, `results/strat_*.jsonl`, `results/incr_4b.jsonl`, `results/summ_scored_t4.json`, `results/wired_probe.jsonl`, `results/s1_llamabench_threads.md` (taken at load average ~50; not used for conclusions).
- Tools and versions: llama.cpp b12887 (commit e89795bf7) prebuilt macOS arm64; Python mlx 0.32.5, mlx-lm 0.32.2, xgrammar 0.2.9; models `mlx-community/Qwen3.5-4B-MLX-4bit` @32f3e8ec (HF createdAt 2026-03-02), `mlx-community/Qwen3.5-2B-MLX-4bit` @93760be4 (2026-03-02), `superwhisper/s1-mini-GGUF` @34add00a48 `s1-mini-q4_k_m.gguf` (2026-08-12); FluidAudio models from the earlier reports' downloads (Ultra, v2) and fresh FluidAudio downloads (CTC 110m, Silero VAD 6.2.1, offline diarizer, LocalVQE v1.3).

## Sources

Apple and SDK:
- macOS 26 SDK `usr/include/sys/resource.h` (`rusage_info_v6`: `ri_energy_nj`, `ri_neural_footprint`, `ri_lifetime_max_neural_footprint`), read 2026-12-01.
- MacBook Neo specs (A18 Pro, 2 P + 4 E, 5-core GPU, 8 GB, 60 GB/s, 36.5 Wh): https://www.apple.com/macbook-neo/specs/ and https://support.apple.com/126322
- MacBook Air M5 specs (16 GB base, 153 GB/s, 53.8 Wh / 66.5 Wh): https://www.apple.com/macbook-air/specs/
- MLX and the M5 Neural Accelerators (3.3 to 4x TTFT vs M4; macOS 26.2+): https://machinelearning.apple.com/research/exploring-llms-mlx-m5 (Nov 2025); coverage https://9to5mac.com/2025/11/20/apple-shows-how-much-faster-the-m5-runs-local-llms-compared-to-the-m4/ and https://heise.de/-11089916
- macOS 27 release notes (Neural Engine memory attributed to the app process, 174796039), via `gap-runtime-process-topology.md`.

Code read at a pinned version:
- MLX v0.32.5 `mlx/backend/metal/allocator.cpp` (memory, cache and wired limits; `make_buffer` not wired): https://github.com/ml-explore/mlx/blob/v0.32.5/mlx/backend/metal/allocator.cpp ; `mlx/io/safetensors.cpp` (weights read with `ParallelFileReader`, not mmapped).
- mlx-lm 0.32.2 `mlx_lm/generate.py` (`wired_limit`) and `mlx_lm/utils.py` (`maybe_set_recommended_wired_limit`), installed wheel.
- FluidAudio 84f3724 (0.18.5): `SlidingWindowAsrManager.swift` (11 s chunks, `hypothesisChunkSeconds` unused), `LocalVqeTypes.swift` (`.cpuOnly` default), `OfflineDiarizerModels.swift`, `VadTypes.swift`; `Documentation/Benchmarks.md` (M1 Air VAD; IOSurface exhaustion note), `Documentation/ASR/benchmarks100.md` (M2 Air 16 GB RTFx, 2026-03-28), `Documentation/ASR/CustomVocabulary.md`: https://github.com/FluidInference/FluidAudio
- llama.cpp b12887 (`llama-server --help`: `--repack/--no-repack`, `--op-offload`): https://github.com/ggml-org/llama.cpp

Measurements by others:
- llama.cpp Apple Silicon table: https://github.com/ggml-org/llama.cpp/discussions/4167
- llama.cpp PR #32801 (Metal free-memory cap; M1 Pro 32 GB kernel panic), 2026-11-22: https://github.com/ggml-org/llama.cpp/pull/32801 ; issue #22800 (M1 Max 32 GB working set 22,906.50 MB), 2026-05-07: https://github.com/ggml-org/llama.cpp/issues/22800
- MacBook Neo llama-bench and working set: https://github.com/geerlingguy/ai-benchmarks/issues/55 (2026-10-08)
- 8 GB working-set logs (5,461.34 MB): https://github.com/ollama/ollama/issues/1231 , https://github.com/ollama/ollama/issues/1508
- oMLX M4 Qwen3-4B benchmark (2026-03-12): https://omlx.ai/benchmarks/xc99x999
- ANE power and re-wake: https://ane-guide.readthedocs.io/en/latest/part-3-performance/10-power-efficiency.html (uncalibrated rail readings, per its own caveat)
- Notebookcheck MacBook Air 13 M4 (20 W burst, 8 W sustained): https://www.notebookcheck.net/The-passively-cooled-M4-SoC-makes-the-competition-look-old-Apple-MacBook-Air-13-M4-base-model-review.1002534.0.html
- M1 Air Zoom drain 10 to 13 % per hour (forum measurement reported by MacRumors, 2020-11-18): https://www.macrumors.com/2020/11/18/zoom-battery-life-apple-m1-macs/
- Tahoe on 8 GB Macs (user reports): https://discussions.apple.com/thread/256175897
- Zoom memory after sign-in (user report): https://community.zoom.com/t5/Zoom-Meetings/Zoom-high-RAM-usage-just-after-startup-not-in-meeting/m-p/219267 ; Teams memory model: https://learn.microsoft.com/ro-RO/microsoftteams/teams-memory-usage-perf
- macmon (sudoless SoC power monitor, MIT, v0.12.1 2026-11-23), considered but not run: https://github.com/vladkens/macmon

Halo reports built on: `gap-runtime-process-topology.md`, `gap-cleanup-model-hot-path.md`, `gap-local-llm-agent-summary-eval.md`, `gap-real-audio-meeting-quality.md`, `gap-local-data-protection.md`, `05-local-llm-hf.md`, `06-agent-graph.md`, `09-benchmark.md` in `docs/research/`.
