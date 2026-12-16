# Gap: long hands-free dictation pipeline (toggle, hands-free, always-on)

Date: 2026-12-01. Machine: M4 Max (Xcode 26 toolchain), shared and busy during every run (load average 7 to 12 from other agents), so all latencies here are upper-leaning. Base-chip numbers are estimates, not measurements.

Scope: what Halo should do when a dictation runs from 30 s to 20+ minutes in toggle, hands-free (locked) and always-on modes: (a) how FluidAudio Parakeet Ultra segments and commits text, and release-to-text latency at 30 s, 2 min, 10 min and 20 min; (b) whether s1-mini can clean long inputs, and what incremental cleanup with cross-sentence "scratch that" costs; (c) when to insert and what happens on a focus change; (d) pause semantics; (e) crash-safe audio journaling and recovery; (f) always-on VAD false triggers and where that text goes.

Confidence tags: **[H]** measured here or read in source at a pinned commit; **[M]** measured under limits stated next to it, or a primary doc; **[L]** estimate or inference.

## TL;DR

1. **Use `SlidingWindowAsrManager` (11 s chunks, 2 s left and right context) for any dictation that may run past about 15 s.** On three full TED talks (18 to 25 min, 10,485 reference words) it had the lowest WER, 2.58%, against 2.87% for FluidAudio's batch `ChunkProcessor` (paired diff +0.29 points for batch, 95% CI +0.00 to +0.57, borderline). Fixed 15 s cuts cost +1.40 points (CI +1.07 to +1.76) and Silero VAD segments +0.42 (CI +0.12 to +0.70) against sliding window. A pause-aware cutter (cut at the least speech-like frame 8 to 14.5 s after the last cut) tied it (2.61%). [H]
2. **Release-to-ASR-text is flat with the sliding window and linear with batch.** Sliding window release (the `finish()` call): 54 to 62 ms at 30 s, 57 to 61 ms at 2 min, 60 to 71 ms at 10 min, 121 to 135 ms at 20 min (fed at 10x real time; 56 to 83 ms at 30 s and 2 min fed in real time). Batch at release: 126 ms, 310 ms, 1.26 to 1.38 s, 2.46 to 2.66 s (concurrency 4) and twice that at concurrency 1. [H]
3. **FluidAudio's `BatchWindowReuseContext` does not help long dictations.** Its LRU holds 32 windows (about 7 min). At 10 min (47 to 50 windows) the final pass got 0 cache hits and took 2.8 to 3.0 s; at 20 min, 0 of 93 hits, 5.8 s release and 5.2 s of compute per audio minute for the rolling previews. [H]
4. **s1-mini must not clean a long dictation in one pass.** The card does not state a trained input length; it recommends "up to ~1,000 tokens" and says to chunk long transcripts at sentence boundaries. Measured, one-pass fidelity breaks far below that: at about 300 words (370 tokens) 1 of 6 cases silently dropped 70 words; at about 600 words 1 of 6 looped to the token cap and 2 dropped spans; at 2,000 words 3 of 3 degenerated (output 1.4x the input, WER 76 to 108%). 400-token chunks failed the same way. Whole-pass release also grows to 8 to 12 s at 600 words, 16.5 s at 1,000 and 60 to 64 s at 2,000. [H]
5. **Incremental cleanup works and is flat at release.** Cleaning units of one to three sentences while the user speaks (unit p50 17 tokens, max 74) gave 0 dropped spans over 24 cases (100 to 2,000 words), length ratio 0.97 to 1.00, no token-cap hits. Release cost p50 186 ms, p90 390 ms, max 493 ms at 4 threads, at every length. Capture-time CPU cost was about 0.9 s per 100 words, about 1.4 s of 4-thread CPU per minute of speech. [H]
6. **Cross-sentence "scratch that" needs cue linking, not a re-clean of the last two sentences.** s1-mini treats a trailing "Scratch that." with nothing after it as a no-op, so the cue sentence must be cleaned together with the sentence it retracts and the replacement that follows. With linking: scratch-that across sentences passed 43 of 44 (joined form) and 47 of 47 (separate-sentence form) after a manual check of the automatic scorer's misses (see section 3.4). Without linking (each sentence alone): 0 of 44 and 0 of 47. Re-cleaning the last two units at release (report gap-cleanup-model-hot-path's hypothesis) added no fidelity and doubled release cost (p50 355 vs 186 ms). [H for these synthetic cases, M for real speech]
7. **Insert once, at stop, never while speaking.** If the frontmost app and focused element are unchanged, insert. If they changed during a toggle or hands-free session, do not paste into the new focus: show the HUD with "Insert into <original app>" (default), "Insert here" and "Copy". Every result lands in History before any insertion, so nothing is lost. [M; a design decision backed by Wispr's iOS rule]
8. **Pause stops the microphone and joins the stream on resume.** Pausing stops the audio unit (the orange indicator goes off) and keeps the ASR session open. Joining the parts into one session matched no-pause accuracy exactly (identical text at zero gap), while finishing a separate session at each pause (a hard flush) cost +0.17 points (not significant) and added 2 to 14 spurious sentence breaks per talk. [H for the accuracy, M for the UX]
9. **Journal audio as appendable 1 s frames, fsync each second, F_FULLFSYNC off the audio thread.** A CAF file with data size -1 survived SIGKILL with all 6.2 s readable. Per-second sync cost on a 120 s stream: fsync p50 0.05 ms, max 2 ms; F_FULLFSYNC p50 4.6 ms, p99 16 ms, max 42 ms. In the product use report gap-local-data-protection's chunked AES-GCM container, which has the same append-only property; plaintext must not touch disk. [H]
10. **Always-on: Silero VAD fired on 18 of 155 MUSAN noise clips (12%), 24 segments and 13 words of ASR output per hour of pure noise** ("Uh", "Mm.", "Ha ha ha", one Swedish hallucination). The bigger always-on risk is real speech from other people and media, which VAD passes by design. Always-on output goes to Halo notes only, never into other apps. [H for the noise numbers, M for the rest]

## 1. Method and test conditions

- **ASR:** FluidAudio v0.18.5 (Apache-2.0, tag 2026-11-29, commit `84f3724`), Parakeet Ultra int8 encoder from `FluidInference/parakeet-ultra-coreml` at `95eaa59a`, Silero VAD v6.2.1 as bundled by FluidAudio. A Swift harness (`longbench`) linked against the package source, built in release mode, models warmed before timing. [H]
- **Audio:** three TED talks from the TED-LIUM long-form test set as packaged by `distil-whisper/tedlium-long-form` (CC BY-NC-ND; used only for local measurement): Aimee Mullins (20.8 min), Bill Gates (25.1 min), Daniel Kahneman (18.3 min), 16 kHz mono, about 160 words per minute. Prefix runs cut the first 30, 120, 600 and 1,200 s. Noise: 155 MUSAN noise clips (110 free-sound, 46 sound-bible; 67.1 min). I did not use any of the user's own recordings.
- **Scoring:** WER with Whisper's English normalizer (`whisper-normalizer`), pooled over talks; paired block bootstrap (50-word reference blocks, 2,000 resamples) for differences between strategies.
- **Cleanup:** s1-mini v1 Q4_K_M GGUF (`superwhisper/s1-mini-GGUF` at `34add00a`, SHA-256 checked), llama-cpp-python 0.3.38, CPU only (`n_gpu_layers=0`, no op offload), greedy, the card's exact system prompt and control line `[Styling: semi-formal] [Structure: prose] [Context: general]`, `max_new_tokens = 1.3 x input + 32` as the card says.
- **Cleanup cases:** 24 cases built from the batch ASR output of the three talks (2 each at about 100, 300 and 600 words, 1 each at about 1,000 and 2,000 words), with fillers ("um", "uh", repeated words) in 35% of sentences and one self-correction event about every 100 words, rotating three kinds: inline ("Let's move the X review to Tuesday, no wait, Monday."), scratch-sep ("The X budget is eighty thousand dollars. Scratch that. It's sixty thousand dollars."), scratch-join ("... Scratch that, it's sixty thousand dollars."). The reference is the same text with fillers removed and corrections resolved. This is synthetic: real self-corrections are messier.
- **Busy machine:** other agents kept the load average at 7 to 12 throughout. The cleanup per-call median (about 120 to 140 ms for 15 to 25 words at 4 threads) matches report gap-cleanup-model-hot-path's 132 ms, so the CPU numbers look representative; ANE numbers may be inflated by contention.

## 2. (a) ASR segmentation and commit during long capture

### 2.1 How FluidAudio's paths work at v0.18.5 [H, source read]

- **Batch (`AsrManager.transcribe`, `ChunkProcessor`):** about 14.96 s visible windows with 2 s overlap, windows decoded in parallel (`parallelChunkConcurrency` default 4), seams repaired by token-timestamp merge. All compute happens after release, so release time is proportional to length.
- **`BatchWindowReuseContext`:** caches encoder output per window so a "preview" pass during capture can be reused by the final pass. It is an LRU of at most 32 windows.
- **`SlidingWindowAsrManager`:** default config `chunkSeconds 11.0`, `leftContextSeconds 2.0`, `rightContextSeconds 2.0` (`SlidingWindowAsrManager.swift` lines 1053 to 1056). A chunk is decoded once its right context has arrived, so confirmed text trails speech by about 2 to 13 s. `finish()` decodes the remaining tail with one end-aligned window. Memory and per-window cost are constant in session length.
- **VAD segmentation (`VadManager.segmentSpeech`):** 256 ms chunks, defaults `minSilenceDuration 0.75 s`, `maxSpeechDuration 14 s`; each segment is decoded alone, losing cross-segment context.

### 2.2 Accuracy on full talks [H]

| Strategy | Pooled WER | Paired diff vs sliding window (95% CI) | Sentence ends (Mullins / Gates / Kahneman) |
|---|---|---|---|
| Sliding window (11 s + 2 + 2) | 2.58% | reference | 175 / 279 / 187 |
| Pause join, 0 gap (one session across pauses) | 2.58% | 0.00 (identical text) | same as sliding |
| Pause-aware cut (8 to 14.5 s, least speech-like frame) | 2.61% | +0.03 (-0.23 to +0.26) | not counted |
| Pause join, 0.3 s near-silence inserted | 2.67% | +0.09 (-0.19 to +0.33) | 172 / 289 / 191 |
| Pause hard flush (separate session per part) | 2.76% | +0.17 (-0.11 to +0.46) | 177 / 293 / 198 |
| Batch `ChunkProcessor` | 2.87% | +0.29 (+0.00 to +0.57) | not counted |
| VAD segments (Silero defaults) | 3.00% | +0.42 (+0.12 to +0.70) | about 202 / 290 / 205 |
| Fixed 14.9 s cuts | 3.99% | +1.40 (+1.07 to +1.76) | about 202 / 290 / 205 |

Pauses in the pause rows were placed every 60 s plus 0 to 20 s, snapped to the most speech-like VAD frame nearby (a worst case: the user pauses mid-phrase); 18 to 24 per talk.

### 2.3 Release latency by length [H]

Release = time from "stop" to final ASR text. Batch rows are full transcription at stop. Sliding-window rows were fed in 160 ms buffers at 10x real time (`--pace 10`), and release is the `finish()` call; two talks were also fed in real time at 30 s and 2 min.

| Strategy | 30 s | 2 min | 10 min | 20 min | Capture-time ANE compute |
|---|---|---|---|---|---|
| Sliding window | 54 to 62 ms (real time 76 ms) | 57 to 61 ms (real time 56 to 83 ms) | 60 to 71 ms | 121 to 135 ms | about 1 window per 11 s of audio |
| Pause-aware cut | 42 to 50 ms | 42 to 55 ms | 43 to 53 ms | 49 ms | 0.33 to 0.35 s per audio minute |
| VAD segments | 47 to 52 ms | 37 to 47 ms | 51 to 85 ms | 41 to 52 ms | 0.37 to 0.46 s per audio minute (VAD alone about 0.04) |
| Batch, concurrency 4 | 126 to 129 ms | 305 to 312 ms | 1.26 to 1.38 s | 2.46 to 2.66 s | none |
| Batch, concurrency 1 | 176 to 199 ms | 593 to 609 ms | 2.77 to 2.85 s | 5.38 to 5.42 s | none |
| Batch + reuse cache (preview every 30 s) | 178 to 206 ms | 183 to 285 ms | 2.83 to 3.05 s (0 hits) | 5.83 to 5.87 s (0 hits) | 0.4 s per min at 2 min, 1.9 at 10 min, 5.2 at 20 min |

Notes:
- The 20-minute sliding-window release doubled relative to 10 min (121 to 135 ms vs 60 to 71 ms). I did not find the cause; it may be the 10x feed building a small backlog, or merge cost growing with transcript length. Worth a real-time 20 to 60 minute run in the Swift app. [M]
- The pause-aware cutter has the lowest release (one window) and ties sliding window on WER, but it is my own code on top of FluidAudio's single-window API. Sliding window is upstream code with the same result. Prefer sliding window; keep the cutter as the fallback if `SlidingWindowAsrManager` misbehaves.
- Report gap-runtime-process-topology's advice holds: run the final window at `.userInitiated` and re-warm the encoder every 3 to 5 s during capture. With sliding window the encoder runs every 11 s anyway, so only the first 11 s needs the explicit re-warm.

### 2.4 Recommendation for (a)

- **Short push-to-talk (released under about 15 s):** keep batch on release (one window, 40 to 110 ms; report 09).
- **Toggle and hands-free:** start a `SlidingWindowAsrManager` session at key-down. Its confirmed text is the commit stream: show it in the HUD as preview and hand each confirmed sentence to cleanup (section 3). Its unconfirmed tail is preview only. On stop, call `finish()`. Do not also run a batch pass at the end: it is slower and was not more accurate here.
- **Promote push-to-talk to sliding window** if a hold passes 10 s, by starting the sliding session from the ring buffer. That avoids a second code path for "long PTT". [L, design]

## 3. (b) s1-mini on long input, and incremental cleanup

### 3.1 What the card says [H, primary source]

From the s1-mini model card at `88f6b158` (https://huggingface.co/superwhisper/s1-mini, read 2026-12-01):
- Base: Qwen3-0.6B fine-tune; `max_position_embeddings` 40,960 in `config.json`. Context is not the limit.
- "Recommended input: Up to ~1,000 tokens; chunk longer transcripts", and "Chunk long transcripts at sentence boundaries ... keep single passes under roughly 1,000 tokens".
- Trained on "raw ASR transcript, which will usually arrive lowercase and unpunctuated". The trained input length distribution is **not stated**. [H that it is absent]
- `max_new_tokens = 1.3 x input + 32`.

### 3.2 Long-input fidelity and latency (4 threads, CPU) [H]

| Mode | ~100 words | ~300 words | ~600 words | ~1,000 words | ~2,000 words |
|---|---|---|---|---|---|
| **Whole pass**: WER vs resolved reference | 1.9% | 8.0% | 14.1% | 3.6% | 92.2% |
| Whole: dropped spans (>= 5 words) / token-cap hits | 0 / 0 | 3 spans, 70 words / 0 | 2 spans, 10 words / 1 of 6 | 0 / 0 | 0 / 3 of 3 |
| Whole: release p50 | 0.96 s | 3.3 s | 8.5 s | 16.5 s | 62 s |
| **400-token chunks**: WER | 1.9% | 8.0% | 10.6% | 3.1% | 12.3% |
| Chunks: dropped spans / cap hits | 0 / 0 | 3 spans, 70 words / 0 | 2 spans, 88 words / 1 of 6 | 0 / 0 | 1 span / 1 of 3 |
| Chunks: release p50 | 0.74 s | 2.5 s | 6.0 s | 10.4 s | 21.7 s |
| **Incremental (recommended, `incr1`)**: WER | 3.2% | 4.3% | 3.8% | 3.0% | 3.6% |
| Incremental: dropped spans / cap hits | 0 / 0 | 0 / 0 | 0 / 0 | 0 / 0 | 0 / 0 |
| Incremental: release p50 | 198 ms | 239 ms | 166 ms | 129 ms | 259 ms |
| Incremental: CPU during capture (mean) | 0.9 s | 2.7 s | 5.6 s | 9.1 s | 18.6 s |

What the failures look like:
- **Silent drop:** a 317-word Kahneman case lost 70 words in one place ("also true of the stories that we make up ... it is"), both whole and chunked (the chunk was the whole case). Output length ratio 0.75, no warning.
- **Loop:** a 605-word Mullins case hit the token cap with output 1.43x the input: after finishing, the model started over from the first sentence. At 2,000 words all three cases did this.
- WER for incremental is slightly above whole-pass at 100 words (3.2 vs 1.9%) because sentence-level calls make small formatting choices (number style, merged short sentences) differently; it is not lost content (ratio 0.97 to 1.00, no spans).

So the card's "~1,000 tokens" is a ceiling for not crashing, not a fidelity threshold. For Halo, a single s1-mini call should carry at most a few sentences. [H on these 24 cases; M as a general claim]

### 3.3 Incremental design and its measured cost [H]

Sentences arrive from the sliding window's confirmed text. Each sentence becomes a **unit**; a sentence joins the previous unit when it begins with a correction cue (`scratch that`, `never mind`, `no wait`, `sorry`, `actually no/wait`) or when the previous sentence contains a strong cue (`scratch that`, `no wait`, `never mind`). A unit is **closed** when the next sentence arrives and does not link to it; closed units are cleaned in the background. At stop, only the open last unit is cleaned (`incr1`).

| Variant | Release p50 / p90 / max | During-capture call p50 / p95 / max | CPU per 100 words | Scratch-join pass | Scratch-sep pass | Inline "no wait" |
|---|---|---|---|---|---|---|
| `incr1`: link cues, clean only the open unit at stop | 186 / 390 / 493 ms | 138 / 350 / 562 ms | 0.91 s | 42 of 44 auto, 43 of 44 checked | 46 of 47 auto, 47 of 47 checked | 54 of 54 |
| `incr`: link cues, re-clean last two units jointly at stop | 355 / 640 / 881 ms | 139 / 350 / 500 ms | 0.88 s | 42 of 44 auto | 46 of 47 auto | 54 of 54 |
| `incr_naive`: every sentence alone | 254 ms p50 | similar | 0.95 s | 0 of 44 | 0 of 47 | 54 of 54 |

- Per-call model on this machine (1,966 calls): `ms = 21.6 + 1.88 x input tokens + 5.07 x output tokens`; output dominates. Time to first token p50 46 ms.
- Unit sizes: input p50 17 tokens, p95 49, max 74.
- At 160 words per minute, `incr1` costs about 1.4 s of 4-thread CPU per minute of speech on M4 Max, about 2% of four cores. [H]
- The 8-thread run is in section 3.5.

### 3.4 Scoring check

The automatic scorer flagged three `incr1` scratch-that misses. By hand: two were scorer artifacts (two events in the same 2,000-word case reused the same budget name, and both outputs were correct). One was a real error: "The design budget is eighty thousand dollars. Scratch that, it's twenty thousand dollars." became "The design budget is $20 million." The retraction worked; the number was wrong. The same artifact may affect the other modes' 2,000-word scratch counts, which I did not hand-check, so read the non-`incr1` scratch numbers as lower bounds. [H]

### 3.5 Thread count

See the 8-thread results below. Report gap-whole-stack-budget-min-hardware says to use `min(4, P-cores)` threads; on base chips with 4 P-cores, 4 threads is the right default.

At 8 threads on the M4 Max (12 P-cores), with the machine still at load 9 to 12, outputs were identical to 4 threads (greedy decoding; same WER, spans and event results) and faster:

| Variant | Threads | Release p50 / p90 / max | During-capture call p50 / p95 | Capture-time call wall time per 100 words |
|---|---|---|---|---|
| `incr1` | 4 | 186 / 390 / 493 ms | 138 / 350 ms | 0.91 s |
| `incr1` | 8 | 128 / 242 / 354 ms | 95 / 235 ms | 0.62 s |
| `incr` | 4 | 355 / 640 / 881 ms | 139 / 350 ms | 0.88 s |
| `incr` | 8 | 245 / 439 / 611 ms | 95 / 238 ms | 0.63 s |

8 threads cuts release by about a third on a Max-class chip. Use 8 only where the chip has at least 8 P-cores; the 4-thread numbers are the planning basis. [H]

### 3.6 Recommendation for (b)

- Replace the "re-run the last one or two sentences at release" hypothesis in gap-cleanup-model-hot-path section 8.1 item 7 with **cue-linked units, cleaned when closed, and only the open unit cleaned at stop**.
- Run the deterministic pre-pass (fillers, spoken punctuation) per unit before s1-mini, as the cleanup report already says.
- Run the length guard from gap-cleanup-model-hot-path section 3.2 per unit (output/input ratio outside about 0.6 to 1.5, or cap hit, means use the pre-pass text for that unit). With units this small, a guard trip costs one sentence, not the dictation.
- Keep each unit's raw text, so "Undo AI edit" works on the whole dictation.
- Known gap: corrections that reach back more than one sentence ("scratch the last paragraph", "change Monday to Tuesday" referring to two sentences back) are not handled. That belongs to command mode (gap-command-mode-and-transforms), or a second, explicitly requested pass.

## 4. (c) When to insert, and focus changes

### 4.1 Evidence

- Wispr Flow desktop: hands-free "Your transcript pastes into the active text field" at stop; iOS: if the keyboard reappears in another app, "the dictation stops and the text is saved to History only, so it never lands in the wrong field" (Wispr Help Center, "Use Flow hands-free", https://docs.wisprflow.ai/articles/6391241694-use-flow-hands-free, page "last updated 5 days ago" on 2026-12-01). Vendor docs, behavior only. [M]
- Wispr: "warns at 19 minutes and stops at 20, transcribing rather than discarding the audio", with a hard stop around 21 min (same page; also https://docs.wisprflow.ai/articles/4841123325-longer-dictation-sessions-now-up-to-20-minutes). A long dictation "can finish in several parts, each with its own processing time" (https://docs.wisprflow.ai/articles/4048537120-what-to-expect-from-flow-accuracy-and-known-limitations). [M]
- Apple Dictation on macOS: Apple says dictation has no length limit but stops after about 30 s without speech (https://support.apple.com/guide/mac-help/mchlc480652b); user threads report it stops when you switch apps (for example https://discussions.apple.com/thread/256220781, https://discussions.apple.com/thread/256225431). Forum reports, not documentation. [L to M]
- Halo's insertion engine (gap-text-insertion-app-conformance step 1) re-activates the recorded window and element if focus moved since key-down; report 07 says insert into the new focus (Wispr) or hold in the HUD, as a setting.

### 4.2 Recommendation

1. **Never stream text into the target app during capture.** Cleanup rewrites earlier units, the user may be typing elsewhere, and undo would be per-sentence. Show live text only in the HUD.
2. **At stop, write the result to History first**, then insert.
3. **Target check:** record the frontmost PID, bundle ID and focused AX element at start. At stop:
   - Unchanged: insert with the normal insertion engine.
   - Changed, and the session was push-to-talk under 15 s: keep the insertion report's rule (re-activate the recorded element, then insert).
   - Changed, and the session was toggle, hands-free or longer than 15 s: do **not** paste anywhere automatically. Show the HUD with **Insert into <original app>** (Return; re-activates the recorded window and element, then inserts), **Insert here**, **Copy**. Esc dismisses; the text stays in History.
   - The original element is gone (window closed): offer only Insert here and Copy.
4. **Long-session guard:** soft warning at 30 min and automatic stop at 60 min for hands-free and toggle, transcribing rather than discarding (Wispr's precedent, with a longer cap since Halo has no server cost). The pipeline itself has no length limit (constant memory ASR, 1.92 MB per minute of journal). [L, product decision]

## 5. (d) Pause button

- **Stop the audio unit on pause** so the orange indicator turns off and AirPods leave the HFP profile (report 07). Keep the ASR session, the cleanup queue and the journal open. Restarting capture costs about 80 ms with a prepared engine (report 02); the resume chime or bar animation covers it.
- **Join, do not flush.** On resume, keep feeding the same `SlidingWindowAsrManager` session with no inserted silence. Measured: joined parts gave the same text as never pausing; a separate session per part was worse (+0.17 points, not significant) and added 2 to 14 spurious sentence breaks per talk. Inserting 0.3 s of near-silence at the joint was in between (+0.09, not significant). [H]
- **While paused,** the last 2 to 13 s of speech are unconfirmed. Show them as preview text in the HUD (one batch window on the tail, about 50 ms, display only). Do not close the open cleanup unit, so a "scratch that" right after resume still reaches the sentence before the pause.
- **Journal** a pause marker (sample offset and wall-clock time) in the session sidecar, so recovery and the audio player know where the gaps were.
- Paused time does not count toward the 60-minute cap. A pause longer than 30 min ends the session and saves it to History without inserting. [L, product decision]
- The `DictationController` sketch in report 07 already has `.paused`; `setPaused(true)` should mean "stop the audio unit, keep the session", not "drop buffers".

## 6. (e) Crash-safe journaling and recovery

### 6.1 Measurements [H]

- Apple's CAF spec allows a data chunk size of -1, meaning "the data section size is not known", only when the data chunk is last (https://developer.apple.com/library/archive/documentation/MusicAudio/Reference/CAFSpec/CAF_spec/CAF_spec.html). A writer that appends 100 ms blocks to such a file and is killed with SIGKILL left a file that `afinfo` reads directly: 6.2 s, all 62 blocks.
- A process crash loses nothing that has been passed to `write()`: the data is in the kernel page cache. Power loss or a kernel panic loses what has not been flushed to the drive; on macOS `fsync` does not flush the drive cache, `F_FULLFSYNC` does (fsync(2) man page on macOS).
- Cost of the once-per-second sync on a 120 s stream (120 syncs):

| Mode | p50 | p99 | max |
|---|---|---|---|
| none (write only) | 0.006 ms | 0.08 ms | 0.08 ms |
| fsync | 0.05 ms | 0.25 ms | 1.97 ms |
| F_FULLFSYNC | 4.6 ms | 16.2 ms | 41.7 ms |

At 16 kHz Int16 the journal grows 1.92 MB per minute (38 MB for 20 min).

### 6.2 Recommendation

- **Format:** the chunked AES-256-GCM container from gap-local-data-protection section 6.3 with 1 s frames, not a plaintext CAF. It has the same property the CAF test showed (append-only, readable up to the last full frame; that report's spike S4 recovered audio equal to the input up to the last full frame) and keeps plaintext off disk.
- **Threads:** the real-time audio callback only copies into a lock-free ring buffer. A writer queue seals and writes one frame per second and calls `fsync`. A utility-QoS queue calls `F_FULLFSYNC` every 10 s. That bounds loss to about 1 s on an app crash and about 10 s on power loss.
- **Text journal:** append each confirmed ASR sentence and each cleaned unit to SQLite (WAL) as it is produced. Recovery can then show text at once and re-transcribe audio only past the last confirmed sentence.
- **Recovery:** on launch, any session without a "finished" record is recovered: decode the frames, run sliding-window or batch ASR on the part past the last confirmed sentence, run cleanup, and put it in History as "Recovered dictation, <time>, <length>" with a notification. Never insert recovered text automatically.
- **Retention:** delete a dictation's journal after successful insertion unless the user keeps audio (gap-local-data-protection section 6.4 defaults).

## 7. (f) Always-on VAD false triggers and where text goes

### 7.1 Measurements [H]

FluidAudio `segmentSpeech` (Silero v6.2.1, defaults), then Ultra on each segment, over 155 MUSAN noise clips (67.1 min, no speech by construction):

| Measure | Value |
|---|---|
| Clips with at least one speech segment | 18 of 155 (12%) |
| Segments per hour of noise | 24 |
| Time flagged as speech | 0.6 min (1%) |
| Clips that produced ASR words | 7 of 155 (5%) |
| ASR words per hour of noise | 13 |
| What it produced | "Här gick det här som är." (Swedish, from a 7 s sound-bible clip), "Ha ha ha", "Uh", "Yeah.", "Shhh.", "Mm.", "Bo" |

FluidAudio's own benchmark reports Silero misclassifying 30.2% of the full 774-clip MUSAN noise set as speech, against 18.1% for its FSMN-VAD backend, on an M5 Pro (https://github.com/FluidInference/FluidAudio/blob/v0.18.5/Documentation/Benchmarks.md; vendor numbers). My 12% is lower because I used a 155-clip subset and FluidAudio's segmentation (hysteresis and minimum durations) rather than a per-clip decision. Both say the same thing: on noise, Silero opens often, and Ultra mostly emits nothing or a filler. [H for mine, M for the vendor]

Not measured: music, TV and other people's speech. VAD passes those by design, so in an office or with media playing, always-on will transcribe them. That, not noise, is the dominant always-on error.

### 7.2 Recommendation

- **Output goes to Halo notes only** (report 07), never into other apps.
- **VAD gates, the sliding window transcribes.** Open a `SlidingWindowAsrManager` session at VAD onset with 0.5 s of pre-roll from the ring buffer, and finish it after 3 s of silence. Do not decode Silero segments one by one: that cost +0.42 points here and +1.3 in gap-real-audio-meeting-quality.
- **Drop junk segments:** discard a segment shorter than 1 s of speech, or whose text is only fillers, laughter or backchannels, or whose detected language differs from the user's languages. On this noise set that would have removed every false output.
- **Evaluate FSMN-VAD** (vendor: 18.1% vs 30.2% false positives at 571x real time) before shipping always-on.
- Speaker filtering (enrolled-voice check) would address other people's speech; out of scope here.

## 8. Latency and fidelity table (recommended pipeline)

Stop-to-inserted-text = ASR release + cleanup release + insertion. Insertion adds tens of ms for the paste plus up to 150 ms of read-back verification (gap-text-insertion-app-conformance), not included below. Words at about 150 per minute.

| Length | Words | ASR release, sliding window | Cleanup release, `incr1` | Total stop to text, M4 Max | Same with batch ASR + whole-pass s1 | Fidelity, recommended |
|---|---|---|---|---|---|---|
| 30 s | ~75 | 54 to 76 ms | ~200 ms (p90 ~400) | ~0.3 s | ~1.1 s | no dropped spans; retractions linked |
| 2 min | ~300 | 56 to 83 ms | ~240 ms | ~0.35 s | ~3.6 s; 1 in 6 dropped 70 words | same |
| 10 min | ~1,500 | 60 to 71 ms | ~130 to 260 ms | ~0.35 s | ~25 to 60 s, degenerate | same |
| 20 min | ~3,000 | 121 to 135 ms | ~260 ms | ~0.45 s | > 60 s, degenerate | same (2,000-word cases tested; 3,000 not) |

Capture-time cost of the recommended pipeline on M4 Max: one ANE window per 11 s of audio and about 1.4 s of 4-thread CPU per minute of speech.

### 8.1 Base-chip estimates [L]

Scaled from gap-whole-stack-budget-min-hardware section 6.2 (release-to-ASR for 6 s hot: M4 Max 45 to 65 ms, M4 50 to 75, M3 80 to 110, M2 90 to 120, M1 120 to 170 plus 200 to 300 after an ANE re-wake; s1-mini 25 words at 4 threads: M4 Max 130 ms, M4 140 to 200, M3 180 to 260, M2 200 to 300, M1 250 to 400).

| Chip | ASR release, sliding window | Cleanup release p50 / p90 | Total p50 | Capture CPU per minute of speech | 20 min batch release (avoid) |
|---|---|---|---|---|---|
| M4 Max | 55 to 135 ms | 190 / 390 ms | 0.3 to 0.45 s | ~1.4 s | 2.5 s |
| M4 | 60 to 150 ms | 200 to 290 / 420 to 600 ms | 0.3 to 0.5 s | 1.5 to 2.2 s | ~3 s |
| M3 | 100 to 250 ms | 260 to 370 / 540 to 780 ms | 0.4 to 0.65 s | 2 to 3 s | ~4.5 s |
| M2 | 110 to 270 ms | 290 to 430 / 600 to 900 ms | 0.45 to 0.75 s | 2.2 to 3.2 s | ~5 s |
| M1 | 150 to 380 ms (keep the encoder warm) | 360 to 570 / 750 to 1,200 ms | 0.55 to 1.0 s | 2.7 to 4.3 s | ~7 s |

On every chip the incremental design keeps capture-time load under about 10% of four cores and the release under 1 s.

## 9. Conflicts with earlier reports, resolved

| Conflict | Resolution |
|---|---|
| Report 04: "Parakeet: up to 24 min in one pass with full attention" and batch on release for dictation; report 09 verification: FluidAudio loses accuracy above 15 s. | Both stand. FluidAudio does not run long audio in one pass; it windows at 15 s. For long dictation the sliding window is both faster at release and at least as accurate as the batch windowing (+0.29 for batch, borderline). Batch on release stays for push-to-talk under about 15 s. |
| gap-cleanup-model-hot-path 8.1 item 7: "re-run only the last one or two sentences at release" (untested hypothesis). | Tested. Re-cleaning the last two adds no fidelity and doubles release cost. What makes cross-sentence "scratch that" work is linking the cue sentence to its neighbours before cleaning. |
| s1-mini card: single passes up to ~1,000 tokens. | Measured fidelity failures at 370 and 750 tokens. Use units of one to three sentences. |
| Report 07 target drift: insert into the new focus (Wispr) or hold, as a setting; gap-text-insertion-app-conformance step 1: re-activate the recorded element. | Push-to-talk under 15 s: re-activate (insertion report). Toggle, hands-free or longer: never paste automatically after a focus change; HUD with Insert into original (default), Insert here, Copy. Wispr's iOS History-only rule is the precedent. |
| Report 04 section on always-on: Silero with about 0.4 s minimum silence; gap-real-audio-meeting-quality: VAD segmentation costs +1.3. | VAD only gates; transcription uses a sliding-window session closed after 3 s of silence. Short minimum silences are fine for gating, not for cutting ASR. |
| Report 07 `setPaused`: unspecified. | Stop the audio unit, keep the ASR session, join on resume. |
| gap-local-data-protection: plaintext audio never touches disk; this report's CAF test writes plaintext. | The CAF test only demonstrates the append-only recovery property. Ship the AEAD frame container. |
| gap-runtime-process-topology: re-warm every 3 to 5 s during long utterances. | Still right for the first 11 s; after that the sliding window's own windows keep the ANE warm. |

## 10. Open questions

1. Why the sliding-window release doubled from 10 to 20 min (60 to 71 vs 121 to 135 ms), and whether it keeps growing at 60 min. Needs a real-time run inside the app.
2. Cleanup on real dictation speech: self-corrections here were synthetic and inserted into TED text. Collect 20 to 30 real long dictations (with consent) before tuning the cue list.
3. Corrections that reach back more than one sentence: how often do users do it, and should command mode own it?
4. Always-on with media and other speakers playing: false-transcription rate, and whether FSMN-VAD or speaker enrollment cuts it.
5. Base-chip numbers are scaled, not measured; one M1 8 GB run of the `longbench` and `s1long.py` harnesses would settle them.
6. Whether `SlidingWindowAsrManager` keeps vocabulary boosting (CTC rescoring) parity with the batch path; not tested here.

## 11. Proposed CLAUDE.md and README lines (not applied)

CLAUDE.md:
- "Long dictation (toggle, hands-free, PTT past 15 s) uses FluidAudio `SlidingWindowAsrManager` (11 s + 2 s + 2 s); batch `transcribe` only for PTT under 15 s. Never run a batch pass at the end of a long session."
- "s1-mini cleans cue-linked units of one to three sentences as they are confirmed; only the open unit is cleaned at stop. Never send a long transcript to s1-mini in one call."
- "Text is inserted once, at stop. After a focus change in toggle or hands-free mode, never paste automatically; show the Insert into original / Insert here / Copy HUD. Results always go to History first."
- "Pause stops the audio unit and keeps the ASR session; resume joins the stream without a flush."
- "Audio journal: AEAD 1 s frames, fsync per frame on a writer queue, F_FULLFSYNC every 10 s on a utility queue; never I/O on the audio thread."

README:
- "Dictate for as long as you like: Halo transcribes as you speak, so a 20 minute dictation is ready about as fast as a 20 second one."
- "If you switch apps while dictating hands-free, Halo asks where the text should go instead of guessing."

## 12. Reproduce

Bench directory: `/private/tmp/claude-501/-Users-cameronkeith--paradev-projects-notwsprflow/a7855bd6-8353-4468-90d0-3370ca59e796/scratchpad/bench/gap-long-hands-free-dictation-pipeline` (scratch; may be cleared).

- Swift harness: `swift/longbench` (FluidAudio from source at `84f3724`, `swift build -c release`). Run with `CFFIXED_USER_HOME=<bench>/home` so models load from the bench folder:
  - Accuracy: `longbench --list data/ted3.txt --out results/full.jsonl --prefixes 0 --strategies batch,slide,vadseg,pausecut,fixed15,pause_hard,pause_join0,pause_join300`
  - Latency: `longbench --list data/ted3.txt --out results/latency.jsonl --prefixes 30,120,600,1200 --strategies batch,batch1,reuse,slide,vadseg,pausecut --pace 10`; real time: `--list data/ted2.txt --prefixes 120,30 --strategies slide --pace 1`
  - Noise: `longbench --list data/musan.txt --out results/vadnoise.jsonl --prefixes 0 --strategies vadseg`
- Scoring: `venv/bin/python scripts/score_asr.py results/full.jsonl slide`
- Cleanup: `scripts/mkcases.py results/asr_batch.jsonl data/s1cases.jsonl`; `scripts/s1long.py models/s1/s1-mini-q4_k_m.gguf data/s1cases.jsonl results/s1_t4.jsonl --threads 4 --modes whole,chunk400,incr,incr_naive` (and `--modes incr1`, and `--threads 8 --modes incr1,incr`); `scripts/score_s1.py data/s1cases.jsonl results/<file>.jsonl`
- Journal: `scripts/journal.py write OUT.caf 120 none|fsync|fullfsync`, SIGKILL test with `kill -9` mid-write, then `afinfo`.

## 13. Sources (accessed 2026-12-01 unless noted)

- FluidAudio v0.18.5 source, commit `84f3724` (2026-11-28): https://github.com/FluidInference/FluidAudio (`SlidingWindowAsrManager.swift`, `ChunkProcessor`, `BatchWindowReuseContext`, `VadTypes.swift`); benchmarks doc (vendor): https://github.com/FluidInference/FluidAudio/blob/v0.18.5/Documentation/Benchmarks.md
- Parakeet Ultra Core ML: https://huggingface.co/FluidInference/parakeet-ultra-coreml (revision `95eaa59a`)
- s1-mini card and config, revision `88f6b158`: https://huggingface.co/superwhisper/s1-mini ; GGUF revision `34add00a`: https://huggingface.co/superwhisper/s1-mini-GGUF
- TED-LIUM long-form test (CC BY-NC-ND): https://huggingface.co/datasets/distil-whisper/tedlium-long-form
- MUSAN noise (FluidInference mirror): https://huggingface.co/datasets/FluidInference/musan
- Apple CAF spec: https://developer.apple.com/library/archive/documentation/MusicAudio/Reference/CAFSpec/CAF_spec/CAF_spec.html
- Apple Dictation help: https://support.apple.com/guide/mac-help/mchlc480652b ; forum reports: https://discussions.apple.com/thread/256220781 , https://discussions.apple.com/thread/256225431
- Wispr Flow Help Center (vendor): https://docs.wisprflow.ai/articles/6391241694-use-flow-hands-free , https://docs.wisprflow.ai/articles/4841123325-longer-dictation-sessions-now-up-to-20-minutes , https://docs.wisprflow.ai/articles/4048537120-what-to-expect-from-flow-accuracy-and-known-limitations
- Halo reports: 02, 04, 07, 09 (and its verification section), gap-cleanup-model-hot-path, gap-runtime-process-topology, gap-whole-stack-budget-min-hardware, gap-real-audio-meeting-quality, gap-text-insertion-app-conformance, gap-local-data-protection, gap-command-mode-and-transforms (all in `docs/research/`).
