# Retrieval questions

Synthetic questions with known answers for search by meaning (`openspec/changes/add-context-retrieval`).
Every item and name is invented. "Now" is Tuesday 2026-11-17, 12:00 UTC.

- `library.jsonl` and `questions.jsonl`: the development set (64 items, 85 questions). Models and ranking
  rules were compared on it, so it is not an unseen test.
- `heldout/`: 28 more items and 40 more questions, written and committed before any ranking rule was changed.
  They are scored with the final rules. The `latest` questions have an older and a newer item that differ only
  in the answer, and the newer one is right.
- `noSharedWords` questions share no search term with the item that answers them, by the same word and prefix
  rules Ask uses. `unanswerable` questions have no answer in the library.
- `quote` must be inside the returned passage. Corpus S (`Evals/brain/S`) adds unrelated sources.

The frozen files' SHA-256 values are in the change's `design.md`. Write a new set rather than editing these.
