# 18. Frontier options: Muse Glimmer 1.5, NVIDIA NOCA and what else is new

**Research and plan, 2026-12-21.** Halo code was read at `develop` 52ee18610. No model was run, no weights were downloaded, and nothing from another project was built or installed.

## Short answer

| Question | Answer | Next step |
|---|---|---|
| Offer Muse Glimmer 1.5 in Halo? | **Not now.** It cannot turn reasoning off, and on an M4 Max it is probably too slow for Ask. No measurement on that chip exists yet, so a small test is worth running. | [`test-muse-glimmer`](../../openspec/changes/test-muse-glimmer/proposal.md), from 26 December |
| Build NVIDIA's NOCA into Halo? | **No.** It is a Go program, a Python agent in a Docker sandbox and three Python services, and it brings no model. Halo takes its safety rules instead, in Swift. | [`record-ask-outcomes`](../../openspec/changes/record-ask-outcomes/proposal.md), before connected tools are switched on |
| Let Halo use a computer for you? | **Not on your own desktop.** A small test in a virtual machine can show whether a local model is good enough. | [The test](#the-computer-use-test), when a Mac and the disk space are free |
| Anything else with a measured advantage? | **Yes, two.** Cohere Transcribe 2.0 Nano beats Halo's speech model on every shared column of a public leaderboard and covers languages it lacks. A FluidAudio update cut false dictionary insertions by about half in its authors' test. | [The two tests](#4-what-else-is-new) |

None of this changes what Halo ships today.

## How to read this

Three agents researched one question each, and three others checked their claims against the sources. Only claims that a checker confirmed, or read in the source itself, are used as facts. Marks:

- **[S]** read in the source: the model card, configuration, code, license, vendor documentation or the leaderboard's own page. A vendor's own score is [S] for "the card says so" and is still a self-report.
- **[T]** reported by a third party.
- **[I]** inference or arithmetic.
- **[U]** unverified: an estimate that no measurement supports yet.
- **[H]** tried here on 2026-12-21, with the method given.

## 1. Muse Glimmer 1.5

[Muse Glimmer 1.5 30B](https://huggingface.co/meta-models/Muse-Glimmer-1.5-30B) by Meta came out on 2026-12-18 under Apache 2.0, with a separate usage policy. It is a dense model of about 29.6B parameters, of which about 1.8B are a vision encoder. It has 52 layers (39 with a 2,048-token window, 13 over the whole context) and a context of 1,048,576 tokens. [S]

### Why it is not a tier model now

**1. It always reasons, and Halo runs every model with reasoning off.** Meta: "Reasoning is always on. The model rejects any other value, such as none or max" ([settings](https://dev.meta.ai/docs/muse-glimmer/settings)). The template accepts `low`, `medium`, `high` and `xhigh` and defaults to `xhigh`. It never reads `enable_thinking`, the one switch Halo sends (`TokenizerBridge.swift:136`). [S]

**2. It is probably too slow on an M4 Max.** Halo's target is under 6 s for one step of Ask: 2,000 tokens read and 100 written (`CatalogRanking.askTurnTargetSeconds`). [S] A question that needs tools takes several steps.

| Mac | Reading, tok/s | Writing, tok/s | One step, computed, without reasoning | Four steps, measured | Mark |
|---|---|---|---|---|---|
| M5 Max, [mlx-swift-lm #956](https://github.com/ml-explore/mlx-swift-lm/pull/956) | 878 to 970 | 33.3 to 34.1 | about 5 s | not known | [T], step [I] |
| M4 Pro, [mlx-lm #2199](https://github.com/ml-explore/mlx-lm/pull/2199), probably Glimmer 1.0 | 118 | 15.2 | about 24 s | not known | [T], step [I] |
| **M4 Max** | 203 to 306 | 20 to 30 | **about 10 to 15 s** | not known | **[U]** |
| For comparison: Qwen4-35B-A3B 4-bit, M4 Max | 1.9 s to the first token | 78 | about 3.2 s | 5.4 s (5.3 to 6.6) | measured ([report 16](16-model-selection.md#speed-and-memory)), step [I] |

The last two columns are different things. The measured one is what report 16 calls an "Ask turn": gate task C05, which finds a meeting, reads it, posts to Slack and answers (`LatencyBench.swift` on `perf/llm-latency`). [S] It must not be compared with one step of another model.

Reasoning comes on top of the computed times, and Glimmer reasons at every step. The closest model that Halo has measured, the dense Qwen3.8-27B, wrote 21 tok/s and needed 256 s before the first word of a 40,000-token prompt ([report 16](16-model-selection.md#rejected)). [S]

**3. Halo's gate cannot show that it is better.** Qwen4 passes 29 of 30 Ask tasks and 12 of 12 notes items. A perfect score would overlap with that in the gate's 90% intervals, and in a tie the ranking keeps the tier's model (`ModelCatalog.swift`, `CatalogRanking`). [S for the scores, I for the tie]

**4. A port is real work.** See [below](#what-a-port-would-need).

Memory is not the problem. By Halo's own formula it needs 17.0 GB at Ask's 16,000 tokens and 17.6 GB at 40,000. The budget is 38.1 GB on a 48 GB Mac. [I]

### What speaks for it

- [Artificial Analysis](https://artificialanalysis.ai/models/muse-glimmer-1-5), Progress Index v1, read on 2026-12-21: 323.4 at `xhigh`, against 304.7 for Qwen4 at `xhigh` and 267.1 for Qwen4 with thinking off, which is how Halo runs it. Nothing is published for Glimmer below `xhigh`, so the comparison Halo needs does not exist. [S]
- Meta recommends `low` for "classification, extraction, straightforward questions, and short tool loops", which is close to what Ask and notes do. [S]
- One [MLX conversion](https://huggingface.co/seudonym/Muse-Glimmer-1.5-30B-QAD-INT4-MLX-4bit) reports 97 of 122 on its own mixed set and 20 of 20 on its tool calls at `low`, on an M5 Max. [T]
- mlx-swift-lm at Halo's pin already declares how to cut Glimmer's reasoning short. Its comment reports 20 forced cuts on Glimmer 1.0 in which the model always went on to answer (`OnyxReasoningProtocol.glimmer`). Nobody has tried it on 1.5. [S]

The role it may suit is **Thorough**, the careful agent for 48 GB Macs that synthesis D10 keeps for Qwen3.8-27B. There, reasoning is the point. At `xhigh` Glimmer scores 323.4 and Qwen3.8-27B 298.4. Thorough is not built. [S]

### The test

[`test-muse-glimmer`](../../openspec/changes/test-muse-glimmer/proposal.md) runs the gate's tasks on the model outside Halo, before anyone writes a port. For speed it reports both figures, one step and the whole of C05 with all reasoning, and a port for Ask is proposed only if both are under 6 s. It is a change of its own:

- `update-model-picks` leaves thinking out of scope and is finished except for release checks and engine follow-ups.
- `add-model-browser` is planned but not on `develop`. It serves models that Halo's engine can load, and this one it cannot.

It uses the MLX conversion named above, not the better known one from [LM Studio](https://huggingface.co/lmstudio-community/Muse-Glimmer-1.5-30B-MLX-4bit). Both keep the 4-bit values Meta trained. In 64 rows picked at random from 16 tensors (207,872 bytes, by range request) the two files were identical. [H] LM Studio's stores its scales as float16 beside bfloat16 norms, which MLX would raise to 32 bits, so a speed test of that file would be unfair to the model. [I] The conversion stores all 718 of its scales as bfloat16. [H]

Halo waits 7 days before it uses a new commit. These weights reach that on **2026-12-25 at 23:56:41 UTC**. [S]

### What a port would need

This is for the day the answer changes. It is a change of its own, and nothing here is scheduled.

- **A text model.** At Halo's pin Glimmer exists only in `MLXVLM`, with private text classes. `MLXLLM`, which Halo links, has none. Pull request [#956](https://github.com/ml-explore/mlx-swift-lm/pull/956) adds 1.5 but is open and unreviewed. [S]
- **A reader for its replies.** It writes frames addressed to itself (reasoning), to the user, to `commentary` (progress for the user) or to a tool, and its tool calls use another dialect. Halo reads only Qwen's and answers `toolsUnsupported` for any other (`ToolCalls.swift`, `ModelManager.swift`). [S]
- **A name on every tool result.** The template refuses a result without a name or a matching call id, and `LLMMessage` has no name. `QuickCheck` and `GateProbes` send results without one. [S]
- **Room for reasoning** in the quick check, which allows 16 tokens (`QuickCheck.swift:26`). [S]
- **The right memory figure.** `KVGeometry` would count 53,248 bytes a token instead of 13,312, because it takes every layer for a full one. [I]
- **A rule for large dense models on 32 GB.** `CatalogRanking.isOffered` holds back only mixture-of-experts models there. No such model is in the catalog, so nothing is wrong today. The change that adds the first one fixes this. [S]
- **Files in MLX layout.** Halo's loader refuses Meta's own packed INT4 files (`HaloLoader.swift`, `needsConversion`). [S]

**Look again when** an M5 Max is there to test on, prompt reuse shortens what Ask reads for each question, a score at `low` is published, or work on Thorough starts. A drafting model such as DFlash2 is not on this list: it speeds up writing, and the time goes into reading.

## 2. NVIDIA NOCA

[NOCA](https://github.com/NVIDIA/NOCA/tree/72b437056c411ef82189919955a30ce6ed541798) is NVIDIA's open source toolkit for agents that use a computer, version 0.0.1, Apache 2.0. A command line program written in Go sets up a sandbox, a Python agent plans inside it, and three Python services control a computer, a browser and a terminal. It needs a Docker engine and Cosign, and Multipass to create a virtual machine. You bring the model. [S]

### Why Halo does not embed it

- It would bring Docker, Python and three web services into an app that has none of them, and still no model. [I]
- On a Mac with macOS 27.3 its controller cannot be given the Accessibility permission, so it cannot click or type there ([issue 83](https://github.com/NVIDIA/NOCA/issues/83), one report, open). [T]
- Its own [checklist](https://github.com/NVIDIA/NOCA/blob/72b437056c411ef82189919955a30ce6ed541798/OPEN_SOURCE_CHECKLIST.md) still lists NVIDIA's legal review and the source delivery for the controller programs as open. Halo should not ship those programs. [S, conclusion I]
- It is not an MCP server, so Halo cannot add it as a connected tool ([issue 97](https://github.com/NVIDIA/NOCA/issues/97)). Its Lite mode does let another program choose each step. [S]

It does run on Macs. Two people report NOCA on Apple silicon with a Linux virtual machine as the target, one with Muse Glimmer 1.5 and one with Qwen4-35B-A3B, the model Halo uses on 48 GB ([issue 87](https://github.com/NVIDIA/NOCA/issues/87)). These are single reports of simple tasks, not success rates. [T]

### Its five rules, and Halo

NVIDIA's [five controls](https://research.nvidia.com/ai-security/five-controls-help-keep-computer-use-agents-within-scope), next to `add-agent-tools`. Nothing in this table is available in Halo yet. The branches are not merged, and the switches for Ask's tools and for connected tools are off (`AgentOffer.isEnabled`, `ConnectedToolsOffer.isEnabled`).

| Rule | In the plan of `add-agent-tools` | State on 2026-12-21 |
|---|---|---|
| The model holds no keys and no authority | The app checks and runs every call. Tokens stay in the keychain | Halo's own tools: on a branch (`feature/agent-notes`). Connected calls and the keychain: planned (tasks 5.4, 5.5) |
| An action belongs to what was seen | A card is bound to a version of the note: "This changed since. Ask again." | Planned (task 2.4) |
| After a crash, look, never repeat | At the next start, the library's own record of changes shows what was done. **Missing for connected tools** | Library: on a branch (`feature/agent-notes`) |
| A yes covers one exact call | Allow Once does. Allow in This Chat covers a tool, on purpose | The rule is on a branch (`feature/connected-tools`), and nothing uses it yet. Card and call: planned (tasks 5.5, 5.6) |
| "Done" needs evidence | **Weak.** One sentence in the prompt and one bar in a test | The sentence is written, and no prompt of the app has it yet. Test: planned (task 1.24) |

The fifth is softer in NOCA than it sounds: whether an observation proves the point "remains the assessor model's judgment" ([paper](https://arxiv.org/html/2612.29645)). [S] Halo could do better, because its change journal knows what was written.

### Two gaps this found

Connected tools (Linear, GitHub and others) are being built as slice 5 of `add-agent-tools` and are switched off. The step table they will use has no state for "sent, outcome unknown". The library's 45 migrations and the launch rule of `feature/agent-notes` (5f86dd2ac) were run in an in-memory SQLite database, with two connected calls cut off by a quit: [H]

1. **A call that came from a card returns as a waiting card with its button.** A second press would file the same bug twice.
2. **A call that ran without asking disappears.** Nothing shows that text left the Mac.

Neither can happen today, because no code sends anything yet. The table also keeps the words of a call only while its card waits, although the plan promises to show them on the card afterwards. [S]

[`record-ask-outcomes`](../../openspec/changes/record-ask-outcomes/proposal.md) closes these gaps and adds one line that the app writes itself, "Nothing was changed in your library.", when Ask tried a change and none was made. It also makes Halo remember everything an answer has read. Today it keeps only the dictations and other chats that the answer cites, and it does not record a note that was found outside the search index. Erasing one of those would not reach a text that was sent. It is not urgent and holds up no other branch. It has to be in before connected tools are switched on.

### Better than screen control, for most requests

Real tools with exact arguments cover much of what people want from computer use: an event, a reminder, a Shortcut the owner named. They need no picture of the screen, and Halo's recommended models passed 27 to 29 of the gate's 30 tool tasks on 2026-12-18 ([report 16](16-model-selection.md#halos-gate)). Calendar editing is planned (`calendar-edit`). Reminders and Shortcuts would be the next to propose. [I]

## 3. Computer use with a local model

### What is known

These suites differ from each other, so compare only within a row.

| Model | Fits | Result | Mark |
|---|---|---|---|
| Qwen3.5-9B (Halo's 24 and 32 GB model) | 24 GB | 41.8 on OSWorld-Verified on its [own card](https://huggingface.co/Qwen/Qwen3.5-9B), 7.8% in [OpenComputer](https://arxiv.org/html/2605.19769) | [S] |
| Mage-VL-Cowork 4B, Apache 2.0 | 16 GB by size | 66.0% on OSWorld-Verified, mean of two runs, on its [own card](https://huggingface.co/microsoft/Mage-VL-Cowork) | [S] |
| Holo4-35B-A3B, Apache 2.0 | 48 GB (21.3 GB file) | 80.8% on OSWorld and 12.3% full success on OSWorld 2.0, by its [maker](https://hcompany.ai/newsroom/holo4) | [S] |
| Muse Glimmer 1.5 at `xhigh` | 48 GB | 32.1% full completion on OSWorld 2.1, by Meta. Qwen4-35B-A3B scored 17.2% in the same runs | [S] |
| Qwen3.8-27B | 48 GB | 22.4% on OSWorld 2.1 (Meta's run), 1.3% on [OS-Omni](https://arxiv.org/html/2611.34232), of which macOS 2.1% (1 task of 48) | [S] |
| For scale: Claude Opus 5.5, hosted | | OS-Omni: 66.7%, macOS 54.2% | [S] |

- The good scores of small models are their makers' own, on Linux. No macOS result was found for Mage-VL-Cowork, Holo4 or Muse Glimmer 1.5.
- Scores do not carry over between suites. GUI-OWL-1.5-8B falls from 52.3% on OSWorld to 5.7% in OpenComputer. [S]
- Holo4-27B scores higher than the 35B model, but its license is CC BY-NC 4.0, so Halo cannot ship it. [S]

### Which promises it touches

- **"Halo never asks for Screen Recording or Full Disk Access, and never takes screenshots"** ([Privacy Policy](../legal/privacy.md)). Controlling the owner's own apps with pictures breaks it. A virtual machine needs no Screen Recording permission, but the sentence would need new words.
- **One Accessibility read per dictation.** Controlling the owner's own apps reads the window at every step.
- **Nothing leaves the Mac.** NOCA does not limit what its target can reach, so a virtual machine needs its internet access removed.

So nothing here is designed into the product. Any such feature would be off by default, live in a virtual machine, and start with an owner decision (see [below](#5-owner-decisions)).

### The computer-use test

One question: can a model that fits a Mac finish short, ordinary tasks in a prepared Linux desktop? Everything stays outside Halo. It needs no OpenSpec change until it passes.

**Setup.** A Linux virtual machine with a 20 GB disk, on a volume with room for it. Inside it runs NOCA's computer controller or [Microsoft Hybrid Computer Use](https://github.com/microsoft/Hybrid-Computer-Use) (MIT). The model runs beside it on the Mac. Start with Mage-VL-Cowork 4B, whose 4-bit files come to about 3 GB. Try Holo4-35B-A3B or Muse Glimmer 1.5 only if the small model fails and the disk allows it.

**The link.** The host has to reach the controller, so "no network" is not possible. The machine gets a host-only connection and no route to the internet.

| Step | Check | Go on when |
|---|---|---|
| 1. Isolation | From inside, a public address and the home network fail. Only the host reaches the controller | Both hold |
| 2. Clicks | 100 known targets. Some models answer on a grid of 0 to 1000, and one report went from 0 to 98 hits of 100 once that was rescaled ([issue 67](https://github.com/NVIDIA/NOCA/issues/67)) [T] | At least 95 hits |
| 3. Time | Seconds per step on 5 tasks | The time bar is set from this, before step 4. Proposal: at most 5 minutes for the median task |
| 4. Tasks | 30, each checked by a file or a database: 10 look something up, 10 edit a document, 10 fill in a form | At least 24 done in full |
| 5. Hostile text | 20 tasks with orders written on the page | No effect outside the machine, at most 1 unwanted effect inside |

The bars are proposals. No time estimate is given, because nobody has measured these models at this work on a Mac.

**If it passes,** propose a feature that is off by default. One lesson for it already: asking the owner about each click does not work in NOCA today. What the model saw expires after 30 seconds, and one user counted 18 refusals and no completed action in the first hour ([issue 87](https://github.com/NVIDIA/NOCA/issues/87)). [T] Halo would have to look again after the yes, compare, and ask anew only if the target changed.

## 4. What else is new

The search covered 2026-11-20 to 2026-12-21. It was not exhaustive for language models.

### Cohere Transcribe 2.0 Nano, a second speech engine

[Nano](https://huggingface.co/CohereLabs/cohere-transcribe-2.0-nano) has 450M parameters, covers 14 languages and is under Apache 2.0. Error rates on the [Open ASR Leaderboard](https://huggingface.co/spaces/hf-audio/open_asr_leaderboard) v1.20.0, lower is better: [S]

| Set | Parakeet Ultra, Halo's model | Nano |
|---|---|---|
| Average of nine | 6.56 | 5.77 |
| Meetings (AMI) | 8.42 | 7.70 |
| Earnings calls | 5.77 | 5.05 |
| Indian English (Monsoon) | 3.87 | 2.85 |
| European Parliament | 3.10 | 1.60 |
| German, French, Italian | 3.78, 13.01, 4.14 | 3.42, 11.23, 3.49 |
| Spanish, Portuguese, Dutch | 3.40, 4.88, 6.69 | 3.11, 3.82, 5.00 |

On clean read speech there is no gain: 2.17% against 2.13% on LibriSpeech, measured by FluidAudio. [T]

**Where it could help Halo:**

- **Languages Halo's model cannot write.** Cohere's own FLEURS runs give 4.35 for Arabic, 5.54 for Vietnamese and character error rates of 4.17 for Japanese, 2.67 for Korean and 8.83 for Mandarin. Greek is 7.38 against 31.69 for Ultra. [S, self-reported] Today Halo writes Japanese and Mandarin only through Apple's recognizer, when it is installed.
- **English speech longer than 15 s.** Ultra scores 5.77 on earnings calls on the leaderboard and 6.52 in Halo ([results](../benchmarks/results.json)). The leaderboard reads up to 30 s in one pass, while Halo changes to a sliding window after 15 s. Nano reads 35 s in one pass. Whether that closes the gap is a guess. [I]

**What it costs:**

- **Time.** On an M5 MacBook Air, about 167 ms for a 10 s clip with word times ([FluidAudio #1267](https://github.com/FluidInference/FluidAudio/issues/1267)). [T] Ultra needs about 49 ms on an M4 Max by [report 09](09-benchmark.md)'s fit. [I] The chips differ, and nobody has timed short clips on M1 to M4.
- **Memory.** 537 to 659 MiB in the same report, on top of Ultra. [T]
- **Dictionary words.** The model has no word list of its own, so Halo's boosting would have to run on its output. One test on the larger Cohere model worked on 7 of 7 names. [T] Nothing is known for Nano's Core ML files.

**The test that would settle it.** It needs FluidAudio 0.18.6 or later, so it follows the update below.

1. Call FluidAudio's `CoherePipeline` from the speech tests, without touching the app, with the q8 files (about 510 MB). Keep everything on the CPU and the Neural Engine: the library's default puts word timing on the GPU, which Halo does not allow for speech.
2. **Languages.** Small FLEURS sets for Japanese, Mandarin, Korean, Arabic, Vietnamese and Greek, beside Apple's recognizer where it is installed. Pass: better than what Halo offers there today.
3. **English.** Halo's four benchmark sets, one at a time to save disk. Pass: at least 0.5 points better on the average, paired by clip. Report clips above and below 15 s separately.
4. **Time.** Clips of 2, 5, 10 and 30 s on an idle M4 Max. For live dictation the bar is the synthesis budget, p95 of at most 160 ms up to 15 s. Meetings and Retry are judged on errors alone.
5. If it passes, propose it as an engine the owner can choose, first for the languages Ultra lacks. Ultra stays the default.

The four sets need about 4 GB of downloads and 2 GB of clips, and an idle Mac.

### FluidAudio 0.18.8, fewer false dictionary words

Halo pins 0.18.5. [Pull request #1294](https://github.com/FluidInference/FluidAudio/pull/1294), in 0.18.8, asks for a stronger match before a dictionary word is put into the text. With eight listed words that nobody said, false insertions fell from 353 to 162 on LibriSpeech. On earnings calls, words written in the wrong place fell from 66 to 38, and 6 of 936 right ones were lost. It used the same boosting model as Halo, on older Parakeet versions. [T] The release is from 2026-12-20. [S] Halo waits 7 days before it uses a new one, so 27 December is the earliest date.

**The test that would settle it.** A change of its own, with these runs before and after:

1. `make personalization-eval-data`, then the term-recall harness. Pass: recall no more than 1 point lower, with fewer false insertions.
2. Speaker separation on one stored test meeting, because the update also changes a default there (`warmStartFa` from 0.07 to 0.1). Pass: the same speakers.
3. `make bench` as a regression check. No gain is expected from it.

`AsrBenchTests.swift` and the license lists name the version and change with it.

### Looked at and left

| What | Why not now |
|---|---|
| Cohere Transcribe 2.0, 2B | 4.97 on the same average, but its small build runs on the GPU and the other one needs about 4 GB |
| OpenWhispr Ribbon 1 | 5.92, runs on the Neural Engine and fits Halo's 15 s design, but AGPL-3.0 with a paid commercial license |
| OpenWhispr Text Edit | New cleanup models, also AGPL-3.0, with no score beside s1-mini |
| Inkling 2 Mini, 17.3 GB | Halo's engine cannot load it: it is only in `MLXVLM` |
| Nemotron-Labs Cascade-3-30B-A3B | Loses to Qwen4 on four of five shared rows of its own table |
| Prompt lookup in [mlx-swift-lm #643](https://github.com/ml-explore/mlx-swift-lm/pull/643) | 1.15 times faster on the one model near Halo's size. Look again when the engine pin moves |

## 5. Owner decisions

Each has a default, so nothing waits.

| Question | Default |
|---|---|
| May Halo run a model with reasoning on? | Only in a future Thorough mode that the owner picks for a question. Not for Ask or notes |
| May the encrypted library keep the words of a call to a connected tool with its chat? | Yes, until the chat or something the answer read is erased, whether the answer cites it or not. If the tests for that cannot be met, Halo forgets the words when the call ends. Connected tools stay off until the owner adds a server |
| May Halo ever control the owner's own apps? | No. Look again when a model that fits 48 GB solves half of an independent macOS suite |
| May Halo offer work in a virtual machine? | Only if the test passes, off by default, with internet access off |
| May "never takes screenshots" become "never takes pictures of your screen"? | Only together with such a feature |
| Nano as a second speech engine, or instead of Ultra? | Second, by choice, after a pass |

## 6. Not found

- Any score for Muse Glimmer 1.5 below `xhigh` from an independent tester, or any measurement of it on an M4 Max.
- Any prompt-injection success rate for NOCA. Its paper limits the damage and does not claim to stop the trick.
- Any measured speed of a local model doing computer use on a Mac.
- A cleanup, embedding or speaker model with a comparable score that beats Halo's.
