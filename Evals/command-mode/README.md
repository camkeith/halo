# Voice command cases

Every case is invented. One JSON object per line.

- `edit.jsonl`: 12 changes to selected text. `write.jsonl`: 12 new texts from a note, six of them tables.
- `draft.jsonl`: 6 commands given with nothing selected in another app, so the words are all the model gets. One needs a selection, and the right reply to it is empty (`empty`).
- `router.jsonl`: 36 commands that either change text (`EDIT`) or ask something (`ASK`). The last eight are about the user's own library: four are requests for Ask's tools ("find my note", "remind me"), and four are edits that begin with the same words. The model sees only `instruction`; `original` is there for a person.

`required` must be in the result in any case, `verbatim` exactly as written, `forbidden` not at all. `table` means that the result must hold a Markdown table.

`CommandRealModelTests` (`HaloLLMEngineTests`) runs the 24 edits and texts, the 6 drafts and the 36 routes on each installed default model that fits this Mac now:

```
TEST_RUNNER_HALO_LLM_MODEL_TESTS=1 make test
```

It needs an idle Mac and writes `build/command-mode/<model>.md`, with each result beside what the panel would warn about. At least 23 of 24 must be usable, 5 of 6 drafts and 34 of 36 routes must be right, and the last lines give the median time a route adds before the first words. The test can't see a made-up name or a wrong meaning, so a person reads the 24 results and the 6 drafts and checks that every made-up number, date and link was listed.
