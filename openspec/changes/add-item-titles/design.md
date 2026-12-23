# Design: add-item-titles

Decision numbers D12 to D20 are those of the `add-notes-ai` plan (short titles), which this change builds for dictations.

- D12: `item_title` (`kind`, `item_id`, `title`, `removed`, `model_id`, `created_at`), outside the change journal. A row without a title is a refusal or a removal.
- D13: display only.
- D14: the check in `ItemTitleCheck`; one try.
- D15: dictations with more than 40 characters of shown text.
- D16: newest first, one request at a time, role `.notes` (private diagnostics in the service already).
- D17: list (title, then app and words) and detail (title over "Title written on this Mac"). `writtenTitle` sits beside the item's own fields; `DictationsModel` fills it from `writtenTitles(kind:ids:)`.
- D19: Settings › General; off deletes written titles. The plan has it on by default; decision 4 below turns that around.
- D20: triggers erase a dictation's title; the save reads the words again in its transaction.

## Lead decisions 2026-12-21

1. **Halo never loads a model for titles.** D16 also loads one when the Mac is plugged in and idle, and gives the memory back with `LLMServiceClient.unloadIfUnused()`. That call does not exist, and `LLMServiceClient.swift` belonged to other tracks tonight. Loading without it would keep up to about 20 GB resident for a label. So titles are written only while the main model is already resident. Cost: on a Mac that never uses Ask or summaries, no title is written. Change it when `unloadIfUnused()` exists.
2. **Dictations only.** Meetings, chats, notes, and titles in Home, the library views, search and Trash belong to files other tracks held. The table accepts `meeting` and `chat`, but their triggers come with the change that titles them.
3. **Migration `v50-item-titles`,** the number the lead assigned.
4. **Off by default** (lead, 2026-12-22), against D19: title quality has not been measured on any model. Reset Settings goes back to that default, so it also turns the setting off and removes the written titles. The lead turns it on after the measurement below: `TitleSettings.standard`, the Privacy Policy (Short titles and Reset Settings), the reset question, README, `docs/features.md`, CLAUDE.md, the spec and the tests named in task 5 change together. A person who chose on or off keeps that choice.
5. **The terms version is not bumped.** The added sentence says the titles can be wrong, under the existing output clause.
6. **A title whose request fails** is skipped until the next launch; a cancelled or memory-refused request waits 30 seconds.
7. **Undo of Remove Halo's Title does nothing while Write short titles is off.** D19 lets no written title show then. The removal stands, so turning the setting on again writes no new title for that dictation. Change it if the owner wants such an item titled again.
8. **Every word counts, not only the content words of D14.** A name can be as short as "Jo" or look like a function word ("Will", "May"), so each word of a title is in the dictation or is one of a few connecting words (`ItemTitleCheck.connecting`). A "no" that denies something ("no dentist appointment") counts as opposed, in the title and in the dictation. Every sentence that holds the title's content words must agree with it, not only the first, because people change their minds as they speak. List marks and hidden direction marks are refused. A good title may be refused by this; the row then shows the words, as before.
9. **While a gate is closed or no model is loaded, the library is not read.** The coordinator reads it once to see that something waits, then looks only at the gates and the model every 30 seconds. With a model loaded and only dictations older than a day waiting, it still reads the library every 30 seconds. Waking when a model loads, instead of on a timer, needs an event from files other tracks hold.

## Release gates (lead, idle Mac)

- `Evals/item-titles/README.md`: pass rate, truthfulness and the paired dictation latency.
- An independent auditor approves the Privacy Policy and Terms text before the merge.

## Risks

- Small models may write refused or dull titles; the row then shows the words as before.
- The service could unload the model between the status read and the request (critical pressure), and the request would load it again. The window is one await.
