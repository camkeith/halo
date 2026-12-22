# Corpus S

Run from Evals/brain with Python 3.10+ and the standard library. These commands work offline.

    python3 -B -m unittest -v
    python3 corpus.py /tmp/halo-corpus-preview

The test generates two fresh directories, verifies SHA-256 digests and compares each output byte for byte with S/. To intentionally update the fixture, bump the manifest version in corpus.py, regenerate with `python3 corpus.py S` and review the diff.

Index only sources.jsonl. Each vault note has two complete versions in date order. The later version replaces the earlier one on its date. Evidence IDs identify base documents or individual vault versions. Facts use half-open date intervals in UTC with null for an open end. Keep facts and question labels out of retrieval. Pair variants by question ID and send only the prompt. The grade function requires a case-insensitive regex match from every required group and rejects any not_ match, even when mentioned as a correction. Change questions require the outgoing name before the incoming name, as requested in their prompts.

This reconstructs the [published benchmark](../../docs/research/gap-context-graph-value-eval.md) with new synthetic names, wording, events and labels. The 94 base documents include 48 recurring reviews with templated chatter, approximate name noise and minute offsets, 14 action notes and 32 dictations. Thirteen lead transitions supply 26 validity intervals. The extension adds 60 linked notes with revised estimates and late review sections. The 151 questions span eleven strata with a new distribution. Template repetition and simplified meetings limit realism. No historical score transfers to this fixture. Tests establish fixture consistency only. The production run and the owner's own questions are described below.

## Paired evaluation

Run `make brain-check` from the repository root to test the offline scorer and
the corpus. To score complete synthetic observations, run:

    python3 -B Evals/brain/paired.py --baseline baseline.jsonl --candidate candidate.jsonl

Each file needs one JSON object per checked-in question with exactly `id`,
`answer` and `ranked_ids`. The answer is a nonempty string and ranked IDs
are unique evidence IDs in retrieval order. An empty list represents a search
that returned no results. A missing observation, duplicate ID, unknown question
or skipped answer invalidates the comparison. Put both runs on the same tier
and model revision with the same generation settings, seed, context budget,
fixture and prompts. Change the retrieval variant only. Use plain BM25/vector
hybrid with recency for the baseline; `plain-hybrid-ranking-v1.json` freezes its
ranking rule. Record these controls alongside the report.

The JSON report includes the question digest, aggregate strict accuracies,
paired wins and losses, and an exact two-sided McNemar diagnostic. G1 uses the
fifth percentile of 10,000 bootstrap draws with seed 1123, resampling whole
question pairs, and checks every stratum. G2 measures candidate stale answers in
the current stratum and accuracy lift in the time-window stratum. The synthetic
known-item section computes Find@5 and MRR using the first relevant evidence ID.
It exercises the G3 thresholds on Corpus S. Release G3 requires a separate
owner-local Corpus R run. Exit status 0 means the complete synthetic comparison
passed G1 and G2, 1 means a synthetic gate failed, and 2 means invalid input.

## Produce the observations

`make corpus-s-nightly` fills a temporary library with `S/sources.jsonl`, asks all 151 questions twice and scores the pair,
once with the model for 16 GB Macs and once with the one for 32 GB. It needs the search model and both language models
installed, and the GPU for hours. `AppTests/CorpusSEvalTests` writes `build/corpus-s/<model>/baseline.jsonl` and
`candidate.jsonl`; a missing model fails the run, so no score without vectors or answers exists.

- **Candidate:** Ask's own retrieval, prompt and rules.
- **Baseline:** `PlainHybridRanking`, read from `plain-hybrid-ranking-v1.json`: BM25 and vectors over the current text, joined
  by reciprocal rank with the recency boost. It reads no date from the question, so nothing bounds its search and the
  words of a date are words like any other. It fills the same 12 places and 1,000 tokens as Ask does on that tier.

A passage counts as its document's evidence ID, or for a brief the ID of the version it came from. The producer itself runs in
every CI run with a stand-in for the search model and no language model (`CorpusSProducerTests`).

The nightly workflow, `.github/workflows/retrieval-nightly.yml`, runs the same target. It starts nothing until the
repository variable `HALO_RETRIEVAL_NIGHTLY` is `on`.

## CI inputs

CI runs the literal `make brain-check` step against the checked-in Corpus S.
Both `make lint` and the offline suite check workflow files, composite actions and the Makefile. The required CI workflow declares one literal `make brain-check` step.
It flags private evaluation references, benchmark aliases and recognizable
parameterized invocations. The guard reads source text, so it cannot resolve
arbitrary shell expressions or external actions. It also holds
the nightly workflow to one job behind its switch with no input, no expression and no other command, and the three targets a
person starts (`corpus-s-nightly`, `retrieval-eval-local`, `retrieval-eval-add`) to their exact recipes.
The owner's questions are refused in CI three times: by this guard, by Make, and by the app before it opens the library
(`RetrievalEvalRunnerTests`).
