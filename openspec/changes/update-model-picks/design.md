# Design: update-model-picks

## Context

Scores, gate results, measurements and rejected models are in [report 16](../../../docs/research/16-model-selection.md#picks-of-2026-12-18). This file records the decisions.

## Decisions

### D1. Picks by tier

8 and 16 GB keep Qwen3.5-4B, 24 and 32 GB keep Qwen3.5-9B, and 48 GB and up moves to the 4-bit build of Qwen4-35B-A3B.

- 32 GB first moved to the 3-bit DWQ build. That was taken back on 2026-12-19: the build needs 19.2 GB of free memory to load (the 9B needs 7.9 GB), and nobody has run it on a 32 GB Mac. A run there can change the pick.
- On a 32 GB Mac the 3-bit build stays a choice by hand: it is in See All with its Download button, and it counts in "more fit this Mac". No 35B build is named there as Best or as an alternative. Without this rule the ranking listed the 3-bit build as an alternative at 32 GB, and named the 4-bit build as Best for a 36 GB Mac with the speed of a base M5, where it fits the budget.
- The two Qwen4 builds are shown as "Qwen4-35B-A3B (3-bit)" and "Qwen4-35B-A3B (4-bit)". Ids and repositories are unchanged.

- Both Qwen4 builds keep their 11.5 GB of lookup tables in the file (upgrade-llm-engine D3). At 40,000 tokens the 3-bit build peaked at 18.56 GB against a 32 GB Mac's budget of 20.76 GB. The 4-bit build peaked at 21.83 GB, so it needs 48 GB.
- "No worse on the Ask and Notes sets" is read over both sets together. Qwen4 4-bit has 41 of 42 in every run; Qwen3.6 has 40 or 41, and 35 once. On Ask alone Qwen4 is one task worse (29 against 30, C07, every run). A strict reading per set would keep Qwen3.6 on 48 GB.
- The 3-bit build would also qualify on 48 GB, with the same totals and 3.3 GB less memory. The 4-bit build was preferred for its publisher and its older commit.
- Elsewhere the ranking is unchanged. On chips where the larger picks miss the 6 s target (M1 to M4 at every size, M5 below 48 GB), Settings names Qwen3.5-4B as Best. Every Pro, Max and Ultra but the M4 Max counts as its base chip (`LanguageModelCoordinator.chipProfile`).

### D2. Table rows are read before the GPU step

A cold table made one prefill step wait for the disk inside the work a key press waits for. `StepRunner.prepare` now builds the step's graph and reads its rows, then the generator checks the guard, cancellation and preemption again before the GPU work. Lookups of more than one row fault their pages in from several threads.

Measured on the 3-bit build with the file cache dropped, four runs each in the order old, new, new, old, old, new, new, old:

| Longest step | Old | New |
|---|---|---|
| 2,000 tokens | 608 ms (494 to 671) | 380 ms (361 to 470) |
| 8,000 tokens | 609 ms (492 to 677) | 386 ms (374 to 441) |

With a warm cache the new build's longest steps are 359 and 385 ms, so a cold table no longer lengthens the step. The old figure includes the disk read and the new one does not, because the read now happens while the GPU is free and before the extra check. A key press during the read waits for no GPU work. First token times overlap (2,000 tokens: 2.31 s against 2.06 s), so no speed gain is claimed. Greedy output was identical in all nine scenarios.

Models without lookup tables have nothing to prepare and keep one check per step.

### D3. No MiniCPM5 port

The port ran and passed 29 of 30 Ask tasks, but the model adds action items that are not in the meeting and sometimes returns invalid JSON (report 16), so the port was removed and no code for it ships.

### D4. The catalog can be built from another folder

`make catalog MODELS=<folder>` reads models from that folder, so a maintainer can measure a model without installing it in Halo's store. Entries of models not found there are kept.

### D5. An engine update keeps the chosen model

Quick checks are kept per engine, so the update makes every installed model due for its check again. Two things went wrong then on a Mac with Qwen3.6 in use: the checks ran in list order, so Ask answered with the 4B until Qwen3.6 was checked (each model also has a speed check), and in Low Power Mode no check ran, so Ask waited for good.

- The model a question waits for is checked first, then Ask's chosen model, then the main model, then the others.
- Ask waits for the chosen model's check. It does not answer with another model that was checked sooner.
- A check that a question waits for also runs in Low Power Mode and on a hot Mac.
- With no model loaded, a check waits 15 s for memory and then ends with `notEnoughMemory`. The question ends with Ask's usual sentence instead of waiting without end, after at most two such waits (another model's check, then its own). The other models get their checks in the same pass, so the owner can choose one.
- Too little memory is never a failed check. The refused check runs again by itself after a full 30 s pause, as often as needed, so a summary that waits for it is written once there is memory. Other errors still hold until the next question or launch.
- A question waits at most 2 minutes for an installed model's check, whatever holds it: loading a 35B build took up to 28 s on a busy M4 Max, another model's check can be ahead, and a check that the service ended runs again after 30 s, inside the same wait. It then says "Halo is still checking (name). Try again in a moment." The time of a download does not count.
- When the memory is the known cause, the question ends sooner and says so: at once when its check was refused for memory, and after 30 s while memory pressure keeps its check from being sent, also when the pressure begins later. A check already sent goes on under pressure, and its question waits on. In every case the check goes on or runs again.
- A memory warning does not pause a check that has loaded its own model. It finishes and gives the memory back; paused, it would keep up the warning that paused it. Critical pressure still ends it.
- A check never shares the memory with another load. Whoever loads a main or second model ends the check, waits until its model is gone, and only then decides whether the new model fits. If it does not, the request is queued and nothing was unloaded for it. The app runs the check again later.
- A check that waits uses its model when something else loads it meanwhile.
- Not changed: while another model is loaded, a check that does not fit beside it waits until that model has been idle for 5 minutes, and the other checks wait behind it.

Nothing is deleted and nothing is selected for the owner. Qwen4 becomes the main model only through Use as Main Model.

## Risks

- **New publisher and a young pin.** `Thuul/Qwen4-35B-A3B-mlx-3bit-dwq` comes from an individual account, and its commit is from 2026-12-13. It is 7 days old on 2026-12-20; do not release before then. Its tokenizer and chat template match mlx-community's build, and every file is pinned by SHA-256.
- **Small gate.** 42 checks cannot separate models that differ by one or two.
- **Scores are for full precision.** Artificial Analysis did not test either quantized build.
- **One Mac.** Everything was measured on a busy M4 Max. No 35B build has run on a 32 GB Mac, nor beside the dictation models there.
- **Memory pressure.** macOS may drop the table pages, and decode then waits for the disk.
- **A slow first request.** One request right after a load, while the Mac was swapping, had a 2.9 s step with the 3-bit build, and one had a 3.3 s step with the 4-bit build. The cause is unknown.
- **Larger downloads.** 28.8 and 31.3 GB, against 6.0 and 20.4 GB.

## Dependencies

No new package. Both models are Apache-2.0 (LICENSING.md).
