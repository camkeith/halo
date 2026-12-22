# Design: add-item-titles

Decision numbers D12 to D20 are those of the `add-notes-ai` plan (short titles), which this change builds for dictations.

- D12: `item_title` (`kind`, `item_id`, `title`, `removed`, `model_id`, `created_at`), outside the change journal. A row without a title is a refusal or a removal.
- D13: display only.
- D14: the check in `ItemTitleCheck`; one try.
- D15: dictations with more than 40 characters of shown text.
- D16: newest first, one request at a time, role `.notes` (private diagnostics in the service already).
- D17: list (title, then app and words) and detail (title over "Title written on this Mac"). `writtenTitle` sits beside the item's own fields; `DictationsModel` fills it from `writtenTitles(kind:ids:)`.
- D19: Settings › General, on by default; off deletes written titles.
- D20: triggers erase a dictation's title; the save reads the words again in its transaction.

## Lead decisions 2026-12-21

1. **Halo never loads a model for titles.** D16 also loads one when the Mac is plugged in and idle, and gives the memory back with `LLMServiceClient.unloadIfUnused()`. That call does not exist, and `LLMServiceClient.swift` belonged to other tracks tonight. Loading without it would keep up to about 20 GB resident for a label. So titles are written only while the main model is already resident. Cost: on a Mac that never uses Ask or summaries, no title is written. Change it when `unloadIfUnused()` exists.
2. **Dictations only.** Meetings, chats, notes, and titles in Home, the library views, search and Trash belong to files other tracks held. The table accepts `meeting` and `chat`, but their triggers come with the change that titles them.
3. **Migration `v50-item-titles`,** the number the lead assigned.
4. **On by default,** as D19: it needs a model the person downloaded, and nothing leaves the Mac. Title quality is unmeasured; if the release gate below fails on a model, turn the default off before shipping.
5. **The terms version is not bumped.** The added sentence says the titles can be wrong, under the existing output clause.
6. **A title whose request fails** is skipped until the next launch; a cancelled or memory-refused request waits 30 seconds.

## Release gates (lead, idle Mac)

- `Evals/item-titles/README.md`: pass rate, truthfulness and the paired dictation latency.
- An independent auditor approves the Privacy Policy and Terms text before the merge.

## Risks

- Small models may write refused or dull titles; the row then shows the words as before.
- The service could unload the model between the status read and the request (critical pressure), and the request would load it again. The window is one await.
