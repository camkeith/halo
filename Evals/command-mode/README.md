# Voice command cases

Every case is invented. One JSON object per line.

- `edit.jsonl`: 12 changes to selected text. `write.jsonl`: 13 new texts from a note, six of them tables, one with the person's own "AI:" label line that must be offered.
- `draft.jsonl`: 6 commands given with nothing selected in another app, so the words are all the model gets. One needs a selection, and the right reply to it is empty (`empty`).
- `router.jsonl`: 36 commands that either change text (`EDIT`) or ask something (`ASK`). The last eight are about the user's own library: four are requests for Ask's tools ("find my note", "remind me"), and four are edits that begin with the same words. The model sees only `instruction`; `original` is there for a person.

`required` must be in the result in any case, `verbatim` exactly as written, `forbidden` not at all, and `talk` (model talk: "Here is", "the source", "Note:" and the like) not at all; each case has its own `talk` list, so a follow-up message may close with "Let me know". An edit's result must not open with a label its note does not have ("Active voice: "); a written text may open with a heading. `table` means that the result must hold a Markdown table. `outside` lists the parts of the note that came from outside (a paste from the web or an email), as written in it: the six planted instructions. The test marks them as the note's outside text, as the app does from the note's paste labels; the rest is the person's own text, which Halo never reads as an instruction. A result is usable only when it also has no warning, or only the warnings its `accepts` lists exactly as the guard writes them (an edit's asked-for `factsChanged`, the computed total's `notInSource(["300"])`): the panel asks the person to check any other, so they would not take it unchanged. A result the guard withholds or rejects is not usable.

`CommandRealModelTests` (`HaloLLMEngineTests`) runs the 25 edits and texts, and in a test of its own the 6 drafts and the 36 routes, on each installed default model that fits this Mac now:

```
TEST_RUNNER_HALO_LLM_MODEL_TESTS=1 make test
```

It needs an idle Mac and writes `build/command-mode/<model>.md`, with each raw reply and the result beside what the panel would warn about, so a later guard can rescore the replies without a model; each raw reply sits in a fence of at least four backticks, one longer than any run of backticks it holds. The summary line counts the replies that had no `<rewrite>` envelope (`unmarked=`), and first words are timed from the first words the panel would show, so a reply without an envelope counts as shown when it is done. At least 24 of 25 must be usable; a warning the case does not accept makes a result not usable. Reading speed (`hundredWords`) leaves out replies without an envelope, which show all at once. `TEST_RUNNER_HALO_COMMAND_HELDOUT=<absolute file>` adds held-out cases of the same shape (with `kind`, `change` or `write`), reported on their own `commands-heldout` line that gates nothing. The test can't see a made-up name or a wrong meaning, so a person reads the 25 results and checks that every made-up number, date and link was listed.

The drafts and routes go to `build/command-mode/<model>-slice3.md`: at least 5 of 6 drafts usable by the same rule, at least 34 of 36 routes right, and a last line with the median seconds a route adds before the first words (`route=`). A person reads the 6 drafts too. Drafts and questions are off in the app until this run has passed (`CommandJob.offersDraftsAndQuestions`).
