# Corpus S

Run from Evals/brain with Python 3.10+ and the standard library. These commands work offline.

    python3 -B -m unittest -v
    python3 corpus.py /tmp/halo-corpus-preview

The test generates two fresh directories, verifies SHA-256 digests and compares each output byte for byte with S/. To intentionally update the fixture, bump the manifest version in corpus.py, regenerate with `python3 corpus.py S` and review the diff.

Index only sources.jsonl. Each vault note has two complete versions in date order. The later version replaces the earlier one on its date. Evidence IDs identify base documents or individual vault versions. Facts use half-open date intervals in UTC with null for an open end. Keep facts and question labels out of retrieval. Pair variants by question ID and send only the prompt. The grade function requires a case-insensitive regex match from every required group and rejects any not_ match, even when mentioned as a correction. Change questions require the outgoing name before the incoming name, as requested in their prompts.

This reconstructs the [published benchmark](../../docs/research/gap-context-graph-value-eval.md) with new synthetic names, wording, events and labels. The 94 base documents include 48 recurring reviews with templated chatter, approximate name noise and minute offsets, 14 action notes and 32 dictations. Thirteen lead transitions supply 26 validity intervals. The extension adds 60 linked notes with revised estimates and late review sections. The 151 questions span eleven strata with a new distribution. Template repetition and simplified meetings limit realism. No historical score transfers to this fixture. Tests establish fixture consistency only. Production retrieval, paired statistics and owner-local evaluations remain separate work.
