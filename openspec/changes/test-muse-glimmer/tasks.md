# Tasks: test-muse-glimmer

Read `design.md` first. Section 1 needs no model and no idle Mac. Section 2 is for the lead, on the 48 GB M4 Max, from 2026-12-25 23:56:41 UTC. No Swift file changes.

## 1. The screen

- [ ] 1.1 `Evals/model-screen/screen.py`: fixtures, the two prompts, the mock world and the scoring of design D2. Standard library only for this part. Verify: `/usr/bin/python3 -I Evals/model-screen/screen.py selftest` passes with the scripted cases of `GateProbeScoringTests`, and fails after one word of a prompt copy is changed.
- [ ] 1.2 The reader for Glimmer's replies and the plain one for the control (design D5). Verify in `selftest`, with written replies: reasoning then an answer; two tool calls in one turn; an update for the user before a call; a number where the schema wants text; reasoning that reaches its limit; an empty answer; call markup in an answer counts as a leak.
- [ ] 1.3 `download`, `speed` and `tasks`: the pin with sizes and hashes (D3), the four arms and seeds (D4), the limits (D5), the order and the 4 hour rule (D6), the results file (D8). `trust_remote_code` is never set. Verify: `selftest` with a small folder of made-up files: a wrong hash stops before anything is loaded; a folder inside Halo's model store is refused; less than 30 GB left on the Mac's own volume is refused.
- [ ] 1.4 `make model-screen MODELS=<folder>` with the command of design D9, a line that says what it downloads, and the target in `CLAUDE.md`, section 5. Verify: `make docs-check`; without `MODELS` it prints how to use it and downloads nothing.
- [ ] 1.5 `Evals/model-screen/README.md`: what it is for, how to add a pin, how to read a result, and that it never feeds the catalog. Verify: someone who has not read this change can run `selftest` from it.

## 2. The run

- [ ] 2.1 Prepare: the pin is 7 days old; at least 20 GB free on the volume that takes the files, and at least 30 GB on the Mac's own; charger connected, Low Power Mode off, Halo quit, no build, test, agent or dictation. Verify: date, free space, load and macOS build stand in the results file.
- [ ] 2.2 Download and check the files. Verify: ten files match design D3.
- [ ] 2.3 The control, from Halo's store, read only. Verify: at least 29 of 30 tasks and 10 of 12 items. If not, stop and repair section 1.
- [ ] 2.4 Speed (D6). Verify: three runs and the peak memory in the results file. Compare with the estimate in report 18 (203 to 306 tokens per second read, 20 to 30 written).
- [ ] 2.5 The tasks, arms A, B and C. Verify: five complete runs in the results file, or the reason why one is missing. Read every failed reply before calling it the model's fault, and note reader faults apart.
- [ ] 2.6 Delete the model files. Verify: the folder is gone.

## 3. The answer

- [ ] 3.1 Report 16: a row in the gate table and, if it failed a bar, in "Rejected", with date, Mac and revision, marked as run in mlx-lm. Report 18: the estimate gives way to the measurement. Verify: every number matches the results file; `make docs-check`.
- [ ] 3.2 Apply design D7 and write the decision and its reason here. If both questions are yes, open the port as its own proposal from the list in report 18. Verify: the decision stands in this file.
