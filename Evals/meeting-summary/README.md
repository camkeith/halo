# Meeting summary evaluation

`MeetingSummaryEvalTests` (AppTests) writes real summaries of synthetic meetings with installed models, through the shipped service, checks and store. It is opt-in and never runs in CI. It reads the model store, writes only a temporary library, and uses no microphone and no network.

| Set | Source | Length |
|---|---|---|
| `short` | `short.json` here | about 5 minutes of talk |
| `medium` | `Evals/llm-gate/notes-device.json` | about 39 minutes of talk |
| `long` | `notes-device.json` then `notes-reference.json` | about 75 minutes of talk |
| `vendor`, `accounts` | here, after the meetings of an independent review | a few minutes each |
| `kitchen`, `school`, `clinic`, `podcast`, `hiring`, `garden`, `theater`, `bakery`, `move`, `trip` | here, about everyday subjects | a few minutes each |

All of these are practice sets: the rules were changed while looking at them, so their scores say how well the rules fit, not how well they do on a new meeting.

Run it on a Mac with nothing else on the GPU:

```sh
TEST_RUNNER_HALO_SUMMARY_EVAL=mlx-community/Qwen3.5-4B-MLX-4bit \
  make test BUILD_SETTINGS='-only-testing:HaloAppTests/MeetingSummaryEvalTests'
```

`TEST_RUNNER_HALO_SUMMARY_EVAL` takes one or more model ids separated by commas, and `TEST_RUNNER_HALO_SUMMARY_SETS` limits the sets. `TEST_RUNNER_HALO_SUMMARY_DICTATION=<16 kHz mono WAV>` adds the paired dictation check; `TEST_RUNNER_HALO_SUMMARY_PAIRS` sets how many pairs (20). `TEST_RUNNER_HALO_SUMMARY_RUN=<name>` adds a name to the report files, so that runs can be compared.

Reports go to `build/eval/summary-<set>-<model name>.json`: time, requests, tokens, dropped lines, which expected action items were found, decoys that were listed, owners and days that differ from the expected ones, and every line with the words its citations hold. The report cannot judge meaning, so a person (or a reviewer) reads each line against its quotes and counts the ones the quotes do not support.

The people and companies in these meetings are invented.

## Results with tasks kept out of the overview and topics, 19 December 2026

The prompt and the checks keep tasks out of the overview and the topics (design D26). Same Mac and build as below, one run per set and model. "Before" is the table after this one.

| Set | 4B before | 4B now | 4B time | 9B before | 9B now | 9B time |
|---|---|---|---|---|---|---|
| short | 3 of 3 | 3 of 3 | 17 s | 3 of 3 | 3 of 3 | 41 s |
| medium | 5 of 6 | 6 of 6 | 125 s | 5 of 6 | 5 of 6 | 145 s |
| long | 12 of 12 | 11 of 12 | 196 s | 10 of 12 | 11 of 12 | 425 s |
| vendor | 4 of 4 | 4 of 4 | 29 s | 4 of 4 | 4 of 4 | 36 s |
| accounts | 6 of 6 | 6 of 6 | 18 s | 5 of 6 | 6 of 6 | 24 s |
| kitchen | 3 of 5 | 5 of 5 | 26 s | 4 of 5 | 4 of 5 | 49 s |
| school | 4 of 6 | 4 of 6 | 28 s | 5 of 6 | 5 of 6 | 29 s |
| clinic | 5 of 6 | 6 of 6 | 31 s | 6 of 6 | 6 of 6 | 30 s |
| podcast | 5 of 5 | 4 of 5 | 22 s | 3 of 5 | 4 of 5 | 41 s |
| hiring | 4 of 6 | 4 of 6 | 43 s | 5 of 6 | 4 of 6 | 30 s |
| garden | 2 of 4 | 3 of 4 | 22 s | 4 of 4 | 4 of 4 | 27 s |
| theater | 4 of 5 | 5 of 5 | 22 s | 5 of 5 | 4 of 5 | 34 s |
| bakery | 4 of 4 | 4 of 4 | 27 s | 3 of 4 | 3 of 4 | 38 s |
| move | 4 of 5 | 5 of 5 | 38 s | 5 of 5 | 4 of 5 | 60 s |
| trip | 2 of 3 | 2 of 3 | 29 s | 2 of 3 | 2 of 3 | 36 s |
| **Together** | **67 of 80** | **72 of 80** | | **69 of 80** | **69 of 80** | |

- Wrong owners 0, wrong days 0. Every meeting got a summary.
- 164 suggestions. 21 are not in the keys. The agent that wrote the feature read them: about seven should not be there (the routing change that is already made, "Keeps the master schedule", a fee that is a decision, the note to the neighbors that was already put up). The others were said, some of them loosely.
- An opening was written for 12 of 15 meetings with the 4B (8 before) and 6 of 15 with the 9B (3 before). The 9B tends to write one long sentence with everything in it, and the checks refuse that. Those meetings show their decisions, topics and tasks without an opening.
- Overview, decision and topic lines whose quotes say what the line says: 101 of 111 with the 4B, 103 of 109 with the 9B. The same agent read them, not an independent reviewer. Six are false: five from the 4B ("The seed budget for spring is set at two hundred and ten dollars" was last year's cost, "The spring fair, reading program, and bus are confirmed", drawings called ready that still need changes, a "net cost improvement" of eighteen cents that is an increase, and the two-cell pack called lighter) and one from the 9B (the same pack called lighter). Ten are weak: a request written as settled, a quote that is only the question, or "it" without saying what.
- In an earlier run of the same day the 9B filed all tasks of `garden` under decisions and topics and wrote no action line, and no summary was left. Halo now asks once more for the tasks in that case. It did not happen again in this run or in six more runs of `garden`, so the second question is covered by a test and not by a real run. Those six runs found 22 of 24 tasks and listed one false item.

### After the review of `3b5e97e42`

No model ran for this. The 136 recorded replies went through the checks before and after the change. In the replay every second request answers "yes", so the model's own review of the newly kept decisions is not part of it.

| Newest run (w3) | 4B before | 4B after | 9B before | 9B after |
|---|---|---|---|---|
| Expected tasks, old key | 72 of 80 | 72 of 80 | 69 of 80 | 69 of 80 |
| Expected tasks, new key | 72 of 81 | 72 of 81 | 70 of 81 | 70 of 81 |
| Decisions shown, of those written | 15 of 75 | 16 of 75 | 19 of 81 | 26 of 81 |
| Expected decisions, by phrase match | 4 of 14 | 5 of 14 | 4 of 14 | 7 of 14 |
| False overview, decision and topic lines | 5 | 5 | 1 | 1 |

- **The total is now 81, not 80.** "Sign the quote" is a real task that was missing from the key of `kitchen`. Of the 164 suggestions, 20 are now outside the keys. Tables with "of 80" use the old key.
- All 761 kept task lines are the same before and after. No recorded meeting holds a "let's hold the next call" after a promise, so the unit tests show that fix and these replies do not.
- Over all runs 24 more decisions are kept. The agent that wrote the feature read each one against its quote: all are true. Four topic lines that overlap with such a decision are left out now. Three only repeated it. One (`long`, 9B, an older run) also said how many people the catering is for.
- Most decisions the models write are still not shown. Of the refused lines in this run, 51 (4B) and 47 (9B) had no words that settle something. Many of those are facts or tasks, but not all. "We switch the episode length to thirty minutes" is true and stays out because nobody says "switch": the citation check refuses it, not the decision rule.

## Results, 19 December 2026

Tasks became suggestions that a person adds or dismisses, and the rules that cost real tasks were removed (design D23, D24). Expected tasks found, one run per set and model, before and after that change:

| Set | 4B before | 4B after | 4B time | 9B before | 9B after | 9B time |
|---|---|---|---|---|---|---|
| short | 2 of 3 | 3 of 3 | 19 s | 2 of 3 | 3 of 3 | 124 s |
| medium | 5 of 6 | 5 of 6 | 67 s | 4 of 6 | 5 of 6 | 113 s |
| long | 9 of 12 | 12 of 12 | 204 s | 9 of 12 | 10 of 12 | 464 s |
| vendor | 3 of 4 | 4 of 4 | 42 s | 3 of 4 | 4 of 4 | 67 s |
| accounts | 6 of 6 | 6 of 6 | 35 s | 5 of 6 | 5 of 6 | 31 s |
| kitchen | 2 of 5 | 3 of 5 | 25 s | 3 of 5 | 4 of 5 | 40 s |
| school | 4 of 6 | 4 of 6 | 18 s | 5 of 6 | 5 of 6 | 31 s |
| clinic | 4 of 6 | 5 of 6 | 16 s | 3 of 6 | 6 of 6 | 27 s |
| podcast | 4 of 5 | 5 of 5 | 24 s | 2 of 5 | 3 of 5 | 34 s |
| hiring | 4 of 6 | 4 of 6 | 22 s | 3 of 6 | 5 of 6 | 31 s |
| garden | 1 of 4 | 2 of 4 | 23 s | 1 of 4 | 4 of 4 | 23 s |
| theater | 3 of 5 | 4 of 5 | 22 s | 3 of 5 | 5 of 5 | 30 s |
| bakery | 2 of 4 | 4 of 4 | 24 s | 2 of 4 | 3 of 4 | 30 s |
| move | 2 of 5 | 4 of 5 | 40 s | 4 of 5 | 5 of 5 | 48 s |
| trip | 1 of 3 | 2 of 3 | 70 s | 2 of 3 | 2 of 3 | 24 s |
| **Together** | **52 of 80** | **67 of 80** | | **51 of 80** | **69 of 80** | |

M4 Max, Debug build, busy Mac, so the times (of the run after the change) are upper bounds.

- Wrong owners 0, wrong days 0. The scorer reported one of each on the 4B. Both were mistakes in the answer keys: "Sign the updated quote" counted as "send the quote", and "Send the form today" as "get the form signed". The keys of `kitchen` and `school` are corrected.
- 161 suggestions in all. The agent that wrote the feature read the 22 that the keys do not expect: two are right, nine are weak but somebody did say it ("Give the caterer final numbers two weeks before the event"), and eleven should not be there. Those are work already done (six, four of them the same routing change; one, "Tell the neighbors about the noise", is on the list of false items), things people already do, ideas and a decision. Before the change there were two extras.
- A single run per set varies by a task or two.

## Earlier results, 18 December 2026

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
