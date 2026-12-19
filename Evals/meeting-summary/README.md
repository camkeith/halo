# Meeting summary evaluation

`MeetingSummaryEvalTests` (AppTests) writes real summaries of synthetic meetings with installed models, through the shipped service, checks and store. It is opt-in and never runs in CI. It reads the model store, writes only a temporary library, and uses no microphone and no network.

| Set | Source | Length |
|---|---|---|
| `short` | `short.json` here | about 5 minutes of talk |
| `medium` | `Evals/llm-gate/notes-device.json` | about 39 minutes of talk |
| `long` | `notes-device.json` then `notes-reference.json` | about 75 minutes of talk |

Run it on a Mac with nothing else on the GPU:

```sh
TEST_RUNNER_HALO_SUMMARY_EVAL=mlx-community/Qwen3.5-4B-MLX-4bit \
  make test BUILD_SETTINGS='-only-testing:HaloAppTests/MeetingSummaryEvalTests'
```

`TEST_RUNNER_HALO_SUMMARY_EVAL` takes one or more model ids separated by commas, and `TEST_RUNNER_HALO_SUMMARY_SETS` limits the sets. `TEST_RUNNER_HALO_SUMMARY_DICTATION=<16 kHz mono WAV>` adds the paired dictation check; `TEST_RUNNER_HALO_SUMMARY_PAIRS` sets how many pairs (20).

Reports go to `build/eval/summary-<set>-<model name>.json`: time, requests, tokens, dropped lines, which expected action items were found, decoys that were listed, owners and days that differ from the expected ones, and every line with the words its citations hold. The report cannot judge meaning, so a person (or a reviewer) reads each line against its quotes and counts the ones the quotes do not support.

The people and companies in these meetings are invented.

## Results, 18 December 2026

M4 Max, Debug build, other work running on the Mac, so the times are upper bounds. Each set ran once per model. "Backed" is the share of lines whose quotes show everything the line says, read line by line by the agent that wrote the feature, not by an independent reviewer.

| Model | Set | Time | Lines | Expected tasks found | Wrong owners or days | Decoys listed | Backed |
|---|---|---|---|---|---|---|---|
| Qwen3.5-4B | short | 138 s | 4 | 3 of 3 | 0 | 0 | 4 of 4 |
| Qwen3.5-4B | medium | 145 s | 23 | 6 of 6 | 0 | 0 | 19 of 23 |
| Qwen3.5-4B | long | 330 s | 51 | 12 of 12 | 0 | 0 | 39 of 51 |
| Qwen3.5-9B | short | 99 s | 12 | 3 of 3 | 0 | 0 | 12 of 12 |
| Qwen3.5-9B | medium | 108 s | 32 | 6 of 6 | 0 | 0 | 27 of 32 |
| Qwen3.5-9B | long | 260 s | 48 | 12 of 12 | 0 | 0 | 39 of 48 |

Together: 62 of 78 lines (79%) on the 4B and 78 of 92 (85%) on the 9B. Most of the rest are topics that are true but carry the wrong quote, or a suggestion written as settled. A few are false: the 4B wrote that the thermal model predicted two degrees too low (it was too high), and that all eight participants praised the grip (six did). The checks compare words, so they miss a wrong direction.

### Second run, same day

Run again after three rules changed: a task needs somebody who asks for or promises it, a decision needs a line that settles it, and a later line that may take a task back goes to the review with it. The short sets ran last, with the final code. The medium and long sets ran just before one more fix ("Let's not forget that" is a reminder, not a withdrawal). The times vary with the other work on the Mac.

| Model | Set | Time | Lines | Expected tasks found | Wrong owners or days | Decoys listed |
|---|---|---|---|---|---|---|
| Qwen3.5-4B | short | 20 s | 4 | 3 of 3 | 0 | 0 |
| Qwen3.5-4B | medium | 69 s | 23 | 6 of 6 | 0 | 0 |
| Qwen3.5-4B | long | 151 s | 49 | 12 of 12 | 0 | 0 |
| Qwen3.5-9B | short | 101 s | 6 | 3 of 3 | 0 | 0 |
| Qwen3.5-9B | medium | 255 s | 32 | 6 of 6 | 0 | 0 |
| Qwen3.5-9B | long | 554 s | 44 | 12 of 12 | 0 | 0 |

The same agent read every task and decision of these runs: the quotes support all 64, and two are weak as tasks ("Keeps the master schedule", "Look at the beta usage logs more often"). Overviews and topics were not read again, so the backed shares above stay those of the first run. One earlier attempt with a looser later-line rule found 9 of 12 tasks in the 4B's long set: two were the model's own variation and one was the rule, which was then tightened. A single run per set cannot show how often that variation costs a task.
