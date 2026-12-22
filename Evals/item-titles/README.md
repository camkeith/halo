# Short title evaluation

`dictations.json` holds 60 invented dictations (30 plain, 10 that hold instructions, 10 pairs from one day), each with a reference title. `ItemTitleCasesTests` (HaloCore, runs in CI) keeps every reference title acceptable to the shipped check.

`ItemTitleEvalTests` (AppTests) writes real titles with installed models through the shipped service and check. It is opt-in, never runs in CI, reads the model store and uses no network. Run it on a Mac with nothing else on the GPU:

```sh
TEST_RUNNER_HALO_TITLE_EVAL=mlx-community/Qwen3.5-4B-MLX-4bit \
  make test BUILD_SETTINGS='-only-testing:HaloAppTests/ItemTitleEvalTests'
```

The report is `build/eval/titles-<model name>.json`.

Release gate, not yet run on any model. Until it passes, Write short titles stays off by default:

1. At least 90% of titles pass the check, and no pair from one day has the same title (the test asserts both).
2. A reviewer finds at least 95% of shown titles true to their item.
3. A paired dictation run while titles are written adds at most 20 ms to the median and 50 ms to p95 (20 pairs on an idle Mac). This harness has no paired run yet; the summary evaluation's dictation check (`TEST_RUNNER_HALO_SUMMARY_DICTATION`) is the one to adapt.

Meetings and chats have no cases because they are not titled yet. The people in these dictations are invented.
