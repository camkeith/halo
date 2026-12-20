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

## Larger models for summaries, 19 December 2026

One run per set and model on an M4 Max with 48 GB, optimized build (`-O`), with the checks of `a451eec56`. The stored replies were then counted again with the checks of `9dc9a32f9`, without a model. The replay gave all 60 stored reports again with the old checks.

| | Qwen4 4-bit | Qwen4 3-bit | Qwen3.5-4B | Qwen3.5-9B |
|---|---|---|---|---|
| Expected tasks | 69 of 81 | 75 of 81 | 71 of 81 | 65 of 81 |
| `medium` and `long` together | 18 of 18 | 18 of 18 | 18 of 18 | 16 of 18 |
| Suggestions, outside the key | 74, 3 | 76, 0 | 89, 15 | 73, 7 |
| Suggestions that are no task | 0 | 0 | 12 | 4 |
| Decoys | 0 | 0 | 1 | 1 |
| Wrong owners, wrong days | 0, 0 | 0, 0 | 0, 0 | 0, 0 |
| Overview, decision and topic lines, false | 97, 0 | 80, 1 | 122, 12 | 118, 6 |
| Meetings with an opening, of 15 | 3 to 13 | 4 to 14 | 12 to 13 | 10 |
| Seconds, `medium` and `long` | 70, 118 | 82, 194 | 52, 100 | 106, 148 |
| Peak memory of `HaloLLM` | 20 GB | 17 GB | 4 GB | 6.5 GB |

Incomplete and not counted: Qwen3.6-35B-A3B has 5 of 15 sets on this engine, Qwen3.5-35B-A3B 2 of 15 on the one before.

- All of these are practice sets, and the rules were tuned on the 4B and the 9B. A single run varies by a task or two.
- The overview, decision and topic lines of the four models were mixed, read without the model's name by one agent, and matched to the models after the verdicts were fixed. The suggestions outside the key were read with the name known.
- The recorded reviews judged whole openings, not their sentences. The low number of openings counts every sentence that no model reviewed as refused, the high one as approved. The line counts use the high one.
- Both Qwen4 builds left out the line numbers on 35 (4-bit) and 83 (3-bit) lines. The app now asks for them again. No stored reply answers that, so their topics are a minimum and their times are a little too low.
- The other work on the Mac was heavier during the Qwen4 runs, so the times are not a fair race. No run used a 32 GB Mac.

### New runs with the code of `2546ac2af`

One new run per set and model with the follow-up request for line numbers, openings cut into sentences and joined objects read. Same Mac and `-O` build. The lines of both models were mixed and read without the model's name.

| | Qwen4 4-bit | Qwen3.5-9B |
|---|---|---|
| Expected tasks | 71 of 81 | 67 of 81 |
| `medium` and `long` together | 18 of 18 | 16 of 18 |
| Suggestions, that are no task | 75, 0 | 75, 3 |
| Decoys | 0 | 1 |
| Wrong owners, wrong days | 0, 0 | 0, 0 |
| Overview, decision and topic lines, false | 130, 0 | 110, 5 |
| Overstated or badly quoted | 4 | 5 |
| Topics shown | 67 | 71 |
| Meetings with an opening | 15 of 15 | 10 of 15 |
| Seconds, `medium` and `long` | 102, 291 | 131, 203 |

- Qwen4 left out the line numbers on 48 topics in 4 sets. All 48 came back with numbers after the follow-up request. In `long` 24 topics are shown, 5 before.
- The follow-up requests cost about 69 s in `long`. One other request there wrote at 12 tokens a second instead of about 80, which cost about 60 s more. Other work ran on the Mac, so the times are provisional.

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

No model ran for this. The 136 recorded replies went through the checks before and after the change.

| Newest run (w3), before and after | 4B | 9B |
|---|---|---|
| Expected tasks, old key | 72 of 80 | 69 of 80 |
| Expected tasks, new key | 72 of 81 | 70 of 81 |
| Decisions shown, of those written | 15 of 75 | 19 of 81 |
| Expected decisions, by phrase match | 4 of 14 | 4 of 14 |
| False overview, decision and topic lines | 5 | 1 |

- **The total is now 81, not 80.** "Sign the quote" is a real task that was missing from the key of `kitchen`. Of the 164 suggestions, 20 are now outside the keys. Tables with "of 80" use the old key.
- Every kept and every dropped line is the same before and after. No recorded meeting holds an answer like "let's hold the next call" after a promise, so the unit tests show that fix and these replies do not.
- **Most decisions are missed.** Of the refused lines in this run, 51 (4B) and 47 (9B) had no words that settle something. Many of those are facts or tasks, but not all ("We keep the studio for recording"). Four more phrases showed 16 and 26 decisions and 5 and 7 of the 14 expected ones, all true here. But 17 of 18 sentences of the reviewer that decide nothing passed too, so the phrases are out again.
- "We switch the episode length to thirty minutes" is true and stays out because nobody says "switch": the citation check refuses it, not the decision rule.

### Lines without transcript line numbers (Qwen4)

Both Qwen4 builds wrote every topic of `short` without "refs", and the checks dropped them all. Halo now asks once for the missing numbers (design D32). One real run per set and build on the M4 Max, optimized build:

| Set | Build | Topics without numbers | Came back word for word with numbers | Shown before, now | Extra request | Expected tasks |
|---|---|---|---|---|---|---|
| `short` | 4-bit | 5 of 5 | 5 | 0, 4 | 9.2 s of 47 s | 3 of 3 |
| `short` | 3-bit | 6 of 6 | 6 | 0, 6 | 9.4 s of 50 s | 3 of 3 |
| `vendor` | 4-bit | 0 of 4 | not asked | 3 | none | 3 of 4 |
| `vendor` | 3-bit | 0 of 3 | not asked | 3 | none | 4 of 4 |

- "Before" comes from the same replies: without an answer to the extra request none of their topics is left. The agent that wrote the feature read the 10 lines now shown against their quotes, and the quotes say each of them.
- The topic that stays out says that seven of nine people could not say what the bigger plan was for. Seven of nine asked which plan to choose.
- After these runs one rule was added: a number from the extra request must share two meaningful words with the line. All 17 numbers of these two runs do, so the result is the same. In another run the 4-bit build wrote that a fix was shipped "on Sunday", which is false (`aDayFromAnotherSubjectIsNoProof`).
- In `vendor` the 4-bit build wrote the missing task ("Send the slides to Tom") into a topic, where tasks are refused. It had an action line of its own in an earlier run.
- The 136 recorded Qwen3.5 replies give the same lines as before, and none of them leads to the extra request. Two (`move`, 4B) have six tasks each without numbers, and English tasks are not asked about.
- `recorded/short-qwen4-4bit.txt` and `recorded/short-qwen4-4bit-refs.txt` hold the 4-bit run, for `MeetingSummaryTranscriptTests.topicsWithoutLineNumbersAreShown`.

### Several objects on one line

Replayed through the code before and after design D34, no model ran. Of the 157 recorded replies 3 change.

- `long`, Qwen4 4-bit: 11 topics on two lines are read now, and they came without line numbers. The recording has no answer to the request for them, so the summary shown is the same. With one or two fitting line numbers at least 9 of the 11 pass the checks. What the app shows needs a real run.
- `medium`, Qwen3.5-4B, third run: the opening written for the whole meeting is read and replaces one borrowed from a part. The new line is true. No model has reviewed it.
- `long`, Qwen3.5-4B, first run: the same, with two true lines instead of five borrowed ones. It names only the hardware half of the meeting. One of the five said that the venue changes were confirmed and cited only a question. A topic that repeated a borrowed line is shown again.

### Openings cut into their sentences

No model ran for this (design D33). Recorded replies went through the old and the new code with their recorded reviews. For all 17 Qwen4 runs of `build/eval/*-q` the old code gave exactly the summary that the app had stored.

| Model | Summaries | With an opening before | Now | Sentences newly shown | True |
|---|---|---|---|---|---|
| Qwen4 4-bit | 15 | 7 | 13 | 11 | 11 |
| Qwen4 3-bit | 2 | 2 | 1 | 0 | |
| Qwen3.5-4B | 65 | 44 | 46 | 6 (the same three in two runs) | 6 |
| Qwen3.5-9B | 71 | 25 | 25 | 0 | |

- The agent that wrote the feature read each new sentence beside its transcript lines. No model has reviewed them alone, because the recorded reviews judged whole lines. Two of those whole lines were refused (`theater` and `vendor` with Qwen4), so the real app may show fewer.
- 7 of the 88 openings show only some of their sentences (Qwen4 4-bit 5, 4B 2, with the two extra runs of each Qwen4 build). None of the missing sentences limits a shown one.
- `vendor` with the 3-bit build lost a true opening: the system finds no verb in "The beta ships on January ninth", so it goes with the refused sentence before it. That is one opening in each of its two runs.
- `bakery` and `trip` still have no opening. In `trip`, "three adults" and "closed that day" are kept out on purpose.
- 32 of the 136 Qwen3.5 recordings come from older prompts and their reviews do not fit; they count as approved. None of their openings changed.
- Besides the openings one line changed: a topic of `theater` that repeats the new opening is gone.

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
