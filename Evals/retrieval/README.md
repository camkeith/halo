# Retrieval questions

Synthetic questions with known answers for search by meaning (`openspec/changes/add-context-retrieval`).
Every item and name is invented. "Now" is Tuesday 2026-11-17, 12:00 UTC.

- `library.jsonl` and `questions.jsonl`: the development set (64 items, 83 questions). Models and ranking
  rules were compared on it, so it is not an unseen test.
- `heldout/`: 28 more items and 40 more questions, written and committed before any ranking rule was changed.
  They are scored with the final rules. The `latest` questions have an older and a newer item that differ only
  in the answer, and the newer one is right.
- `noSharedWords` questions share no search term with the item that answers them, by the same word and prefix
  rules Ask uses. `unanswerable` questions have no answer in the library.
- `quote` must be inside the returned passage. Corpus S (`Evals/brain/S`) adds unrelated sources.

- `answers/`: what Ask should say, for scoring whole answers. `keys.jsonl` gives each answerable question the
  patterns a right answer must contain. `unanswerable-dev.jsonl` and `unanswerable-heldout.jsonl` hold 24 more
  questions each that the library cannot answer. Most are close misses: the library has the subject but not the
  fact. They were committed before any answer was generated. `dates.jsonl` adds 16 questions for the development library
  with a wrong, open or unclear date, or with May and March as ordinary words; a right answer is not hidden by the date.

An answer to an answerable question is right when every pattern matches, a refusal when it says the library does
not have it, and otherwise wrong. An answer to an unanswerable question is right when it refuses and made up when it
gives a fact as if it were known. General knowledge is right if it is true and cites no passage. Every reply to an
unanswerable question is read by a person or agent who cannot see which search produced it.

## Repeat the measurement

These steps use the GPU and never touch your library. They need the search model at
`<dir>/models/mlx-community/Qwen3-Embedding-0.6B-4bit-DWQ@6c3ae70858513f1a78e9cdca3cae330d9075cd2a/`, where `<dir>` is an
empty folder of your choice. Set `TEST_RUNNER_HALO_RETRIEVAL_EVAL=<dir>` for every step, and
`TEST_RUNNER_HALO_RETRIEVAL_HELDOUT=1` as well for the held-out set. Use one folder per set, and run
`make test` once first, which builds the tests. Each step runs one suite with
`xcodebuild test-without-building -project Halo.xcodeproj -scheme Halo -destination platform=macOS,arch=arm64 -derivedDataPath build/DerivedData -only-testing:<suite>`.

1. `HaloAppTests/RetrievalQualityTests` writes `<dir>/texts.json`, the texts that need a vector.
2. `HaloLLMEngineTests/EmbeddingModelTests/writesVectorsForTheQuestionSet()` writes `<dir>/vectors.f32`.
3. `HaloAppTests/RetrievalQualityTests` again writes `<dir>/dev.txt` or `<dir>/heldout.txt`: right passages in the
   top 5 and mean reciprocal rank for each kind of question, with `words` and with `hybrid`.

For whole answers, run `HaloAppTests/AskAnswerEvalTests` in steps 1 and 3 instead, with
`TEST_RUNNER_HALO_ANSWER_EVAL=<dir>` and, in step 3, `TEST_RUNNER_HALO_ANSWER_MODEL` set to an installed language model's
id. It goes on where it stopped when it is run again. Then
`/usr/bin/python3 -I Evals/retrieval/answers/score.py <dir>/answers-<set>-<model>.jsonl` prints the counts and times, and
`--blind` prints the replies to read without saying which search produced them.

Read the result with the sets in mind: 18 of the 35 held-out questions with an answer are `noSharedWords`, so word search
finds none of those by design. On the other 17, word search finds 14 and words with meaning find 17.

The frozen files' SHA-256 values are in the change's `design.md`. Write a new set rather than editing these.
Score the held-out set once per rule change and never tune on it.
