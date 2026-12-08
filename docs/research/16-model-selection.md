# 16. Choosing and testing local models

**Research proposal, December 2026.** The existing model store downloads and verifies pinned artifacts. The proposed picker answers a further question before someone switches models. Can this installed revision perform this job on this Mac?

## Settings and Ask

Settings › Models would show installed revisions, the jobs they serve and alternatives the Mac can run. Show the most limiting fact on each row. Details distinguish engine support, memory fit at the requested context, and qualification for the selected job. A model may load successfully and still fail to call a tool correctly.

Get Models would open a sheet with qualified local recommendations, explicit Hugging Face search and import from a repository identifier or folder. Opening Settings requires no network. Search and Show Popular contact Hugging Face on request. Offline mode blocks those requests. Test inputs are bundled examples, and device details, user transcripts and results stay on the Mac.

Settings chooses the main model and the starting model for new Ask conversations. The composer chip changes the current conversation. Check admission before changing the live selection, preserve the prior selection if loading fails and restore the main model after a borrowed slot is released. A meeting or dictation must retain its priority.

## Qualification and discovery

| Stage | Question |
|---|---|
| A, metadata | Does the pinned revision describe a supported architecture and artifact format? |
| B, static checks | Do configuration, tokenizer and file layout pass the engine and resource checks before a large download? |
| B0, local load | Can the shipping engine actually load the verified revision within the available budget? |
| C, protocol | Does it follow the required prompt or tool protocol? |
| D, role probes | Does it pass built-in examples for each requested role? |

Store the model revision, engine and test version with each result. An engine change can invalidate an earlier pass. An observed local failure takes precedence over a catalog result. Use comparable, role-specific lab results for recommendations. Small local probes establish eligibility and leave ties unresolved. Download popularity is useful for discovery and provides no evidence of task quality.

## Delivery and verification

Build the Settings pane first, then implement admission, switching and rollback in the LLM service. Add the browser, qualification and explicit discovery actions next. Connect the conversation chip when Ask exists. Exercise offline browsing, failing imports, memory pressure during a switch, priority preemption, restoring a borrowed slot, and a model that loads but fails tool use. Validate on the shipping Swift runtime and supported memory tiers before publishing rankings. Retain the synthesis defaults (executive point 5, D10 and section 2.5): 8 GB Essentials, 16 GB Qwen3.5-4B, 32 GB Qwen3.5-9B, and 48 GB and up Qwen3.6-35B-A3B, pending measurements on those tiers. Broad external rankings, automatic catalog refresh and custom-model policy on the smallest Macs remain open.

## Delivery: add-llm-service

The first change on this proposal (synthesis section 10, row 13; `openspec/changes/add-llm-service`) ships these parts:

- The Language models rows in Settings › Models, with the speech rows' anatomy. This build shows the budget line and the rows of installed language models. The Download row, the Best for this Mac block and Use as Main Model... are built and reviewed but stay gated off until the first feature that sends text to a model turns the offer on.
- The switch transaction in `HaloLLM.xpc`: admission against free memory, the previous selection kept and reloaded when a switch fails, and beside or borrow for a second model with the main model restored after a borrow.
- Halo's own loader: safetensors headers parsed in Swift, tensors read in bounded chunks that pause while you dictate, and no vision tensors read for the text path.
- The headless Swift gate runner inside the Debug `HaloLLM` service and the maintainer target `make catalog`, which builds with `-O` and runs stages B, B0, C and D (Ask and notes probes from `Evals/llm-gate/`, `gateVersion` 1) on the installed tier defaults.
- The bundled catalog (`App/Resources/ModelCatalog.json`) with the three tier defaults and their lab results, the ranking that names the best main model for this Mac (ties within overlapping 90% Wilson intervals keep the tier default), and the Best block that shows it.
- Catalog downloads through the existing store: one at a time, queued, paused and resumed, with a disk check first.
- The quick check (stages B, B0 and C) and the speed check after each download, kept per model, revision and engine on this Mac with no text.
- Verified stamps, so a launch or a load checks a model's files by size, inode and modification time and hashes again only on a mismatch.

The gate: the three tier defaults (Qwen3.5-4B, Qwen3.5-9B, Qwen3.6-35B-A3B) passed stages B, B0 and C on an M4 Max, and the committed lab run passed stage D for the 9B and the 35B-A3B. The 4B missed the notes precision bar on its device meeting by one extra item and stays the 16 GB main model by the synthesis tiers. The ranking names the D10 default on 32, 48 and 64 GB. Owner-added models, Hugging Face search, the details popover and stages A to D for owner-added models stay in row 14 (`add-model-browser`).

The design builds on the [model qualification research](gap-hf-model-swap-qualification.md) and [whole-stack resource budgets](gap-whole-stack-budget-min-hardware.md).
