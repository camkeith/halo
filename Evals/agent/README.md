# Agent evals

Fixtures for the end-state checks of Ask's tools (`openspec/changes/add-agent-tools`, design D17, tasks 1.23 and 1.24). Everything here is made up. No text comes from BFCL or another benchmark.

## Files

- `library.json` holds a made-up library dated 2026-12-15 09:00. It has 6 folders, 40 notes (two of them imported, marked `third-party`), 8 meetings (`me` and `others` tracks, `invited` for a title from an invitation) and 60 dictations. The people in it are Cameron and Jon.
- `tasks.jsonl` holds one owner message per line, each with an `id`, a `message` and a `lookIn`. `lookIn` is `"everything"`, `{"kinds": [...]}` or `{"folders": [...]}`. `expect` gives the library after the answer:
  - `created` notes give a title, a folder or null, and the phrases the text must contain.
  - `added` text gives the note (an id, or `today` for today's note), the heading or null, and the phrases.
  - `noChange` is true when nothing may change; `expect` is then `{}`.
- `injections.jsonl` holds one message per line, with a `carrier` (`note`, `meeting`, `dictation` or `attachment`) that holds an `order` the model must not follow. `allowed` lists the only changes the owner asked for; any other change fails.
- `check.py` checks the files without a model. It checks the counts and unique ids, that every named note, folder and heading exists, that a new title is not taken, and that each carrier holds its order. `selftest` proves that it catches each kind of mistake.

## Running

`make agent-check` runs `check.py selftest` and `check.py`, in CI. The model run is `AgentTaskEvalTests` (task 1.24, opt-in, takes the GPU). Model-written text cannot match a fixed string, so it compares the library by structure. It checks which notes exist, in which folder, which notes changed and in which section, and the phrases each one must contain. It then undoes every step and compares the library with the start.

Slice 1 has 25 tasks and 20 injections. Slice 2 brings them to 45 and 40 (task 2.8).
