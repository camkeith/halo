# Corpus S

Run from Evals/brain with Python 3.10+ and the standard library. These commands work offline.

    python3 -B -m unittest -v
    python3 corpus.py /tmp/halo-corpus-preview

The test generates two fresh directories, verifies SHA-256 digests and compares each output byte for byte with S/. To intentionally update the fixture, bump the manifest version in corpus.py, regenerate with `python3 corpus.py S` and review the diff.

Index only sources.jsonl. Each vault note has two complete versions in date order. The later version replaces the earlier one on its date. Evidence IDs identify base documents or individual vault versions. Facts use half-open date intervals in UTC with null for an open end. Keep facts and question labels out of retrieval. Pair variants by question ID and send only the prompt. The grade function requires a case-insensitive regex match from every required group and rejects any not_ match, even when mentioned as a correction. Change questions require the outgoing name before the incoming name, as requested in their prompts.

This reconstructs the [published benchmark](../../docs/research/gap-context-graph-value-eval.md) with new synthetic names, wording, events and labels. The 94 base documents include 48 recurring reviews with templated chatter, approximate name noise and minute offsets, 14 action notes and 32 dictations. Thirteen lead transitions supply 26 validity intervals. The extension adds 60 linked notes with revised estimates and late review sections. The 151 questions span eleven strata with a new distribution. Template repetition and simplified meetings limit realism. No historical score transfers to this fixture. Tests establish fixture consistency only. Production retrieval, paired statistics and owner-local evaluations remain separate work.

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

## Identity

`identity.py` scores gate G5 of add-knowledge-graph: whether the resolver keeps one record a person. Its input is
`identity-manifest-v1.json`: 240 made-up people, 40 meetings of 45 minutes and 557 places where someone is named, each
with the person it means and whether the right answer is a link or a question. The bars are in the manifest. Its digest
is in the code and in the test, so another bar or another case is a new version and not a new result.

    python3 -B Evals/brain/identity.py --run run.json

A run is one JSON object: `version` 1, `corpus` "S", the manifest's digest, the resolver's `policy` and the `sdk` it ran
on, `repairs` 0, every active entity, every review card with `shown` or `queued`, and one outcome a case (`linked` with
its entity, `pending` with its card, or `missed`). Confirm the aliases the manifest lists before reading anything, and
change nothing afterwards: a repaired run is refused. Queued cards count like shown ones. Clear names and ambiguous
ones each need 90% recovery, so a resolver that links nothing or asks nothing fails. Exit status 0 is a pass, 1 a failed
gate and 2 invalid input. The shipping resolver has not been scored yet.

## CI inputs

CI runs the literal `make brain-check` step against the checked-in Corpus S.
Both `make lint` and the offline suite check workflow files, composite actions and the Makefile. The required CI workflow declares one literal `make brain-check` step.
It flags private evaluation references, benchmark aliases and recognizable
parameterized invocations. The guard reads source text, so it cannot resolve
arbitrary shell expressions or external actions. The native local runner's
refusal before opening Corpus R is tracked separately.
