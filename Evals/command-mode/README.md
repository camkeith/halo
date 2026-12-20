# Voice command cases

Every case is invented. One JSON object per line.

- `edit.jsonl`: 12 changes to selected text. `write.jsonl`: 12 new texts from a note, six of them tables.
- `router.jsonl`: 28 commands that either change text (`EDIT`) or ask something (`ASK`). Nothing reads the routes yet; they are for the part of `add-voice-commands` that works in other apps.

`required` must be in the result in any case, `verbatim` exactly as written, `forbidden` not at all. `table` means that the result must hold a Markdown table.

`CommandRealModelTests` (`HaloLLMEngineTests`) runs the 24 edits and texts on each installed default model that fits this Mac now:

```
TEST_RUNNER_HALO_LLM_MODEL_TESTS=1 make test
```

It needs an idle Mac and writes `build/command-mode/<model>.md`, with each raw reply and the result beside what the panel would warn about, so a later guard can rescore the replies without a model. At least 23 of 24 must be usable. The test can't see a made-up name or a wrong meaning, so a person reads the 24 results and checks that every made-up number, date and link was listed.
