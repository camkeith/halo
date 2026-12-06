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

The design builds on the [model qualification research](gap-hf-model-swap-qualification.md) and [whole-stack resource budgets](gap-whole-stack-budget-min-hardware.md).
