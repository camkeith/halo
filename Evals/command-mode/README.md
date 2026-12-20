# Voice command cases

Every case is invented. One JSON object per line.

- `edit.jsonl`: 12 changes to selected text. `write.jsonl`: 12 new texts from a note, six of them tables.
- `router.jsonl`: 28 commands that either change text (`EDIT`) or ask something (`ASK`). Nothing reads the routes yet; they are for the part of `add-voice-commands` that works in other apps.

`required` must be in the result in any case, `verbatim` exactly as written, `forbidden` not at all. `table` means that the result must hold a Markdown table. Every case forbids model talk ("Let me know", "Here is", "the source", "Note:" and the like) unless its note or command holds the words. A result is usable only when it also has no warning, or only the warnings its `accepts` lists exactly as the guard writes them (an edit's asked-for `factsChanged`, the computed total's `notInSource(["300"])`): the panel asks the person to check any other, so they would not take it unchanged. A result the guard withholds or rejects is not usable.

`CommandRealModelTests` (`HaloLLMEngineTests`) runs the 24 edits and texts on each installed default model that fits this Mac now:

```
TEST_RUNNER_HALO_LLM_MODEL_TESTS=1 make test
```

It needs an idle Mac and writes `build/command-mode/<model>.md`, with each raw reply and the result beside what the panel would warn about, so a later guard can rescore the replies without a model; each raw reply sits in a fence of at least four backticks, one longer than any run of backticks it holds. The summary line counts the replies that had no `<rewrite>` envelope (`unmarked=`), and first words are timed from the first words the panel would show, so a reply without an envelope counts as shown when it is done. At least 23 of 24 must be usable; the verdict ignores warnings. The test can't see a made-up name or a wrong meaning, so a person reads the 24 results and checks that every made-up number, date and link was listed.
