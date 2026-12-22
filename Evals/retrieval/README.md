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

## What every CI run checks

`AppTests/RetrievalWordScoreTests` asks both sets with word search alone, with no model and no recorded vectors.

- **Development set: tune on it.** Its score is held exactly (22 of 75 in the first five). A change that moves it writes
  the new number in the test and in design D10.
- **Held-out set: never tune on it.** The test asks only that the sum is at least 14 of 35. It names no question and no
  kind of question, so a red run says that word search got worse, not where. Do not add either.

## Score a rule that is switched off

Some rules change what the model answers from and stay off until they are scored (design O5): `scopedStatistics`, `fullDates`
and `newestWhenUnmatched`. `AskAnswerEvalTests` takes them by name after a plus, and arms of words alone need no search
model, so step 3 is the only step:

    TEST_RUNNER_HALO_ANSWER_EVAL=<dir> TEST_RUNNER_HALO_ANSWER_MODEL=mlx-community/Qwen3.5-4B-MLX-4bit \
    TEST_RUNNER_HALO_ANSWER_QUESTIONS=dates TEST_RUNNER_HALO_ANSWER_ARMS=words,words+fullDates,words+newestWhenUnmatched

`TEST_RUNNER_HALO_ANSWER_QUESTIONS=dates` asks the 16 questions about dates; without it the arms answer the whole set. A
misspelled name fails the run. `score.py` prints a line for each arm.

## Your own questions (Corpus R)

Gate G3 asks questions about your own library, on your own Mac. Quit Halo, then keep some questions:

    make retrieval-eval-add <<'EOF'
    {"question": "What did the roofer ask for?", "evidence": ["note:Kitchen plan", "dictation:the roofer wants"]}
    EOF

Evidence is what answers the question: the whole title of a note or a meeting, its id, or words that only that item holds.
A line whose evidence fits no item, or several, is refused by its number. The question is kept in the encrypted library
and nowhere else, and it goes when you delete, redact or forget an item it asks about.

    make retrieval-eval-local

writes `build/retrieval-eval/scores.json`: how many questions were asked, right passages in the first five (Find@5) and
mean reciprocal rank, for words and, with the search model installed, for words and meaning. It holds counts only. The gate is
Find@5 of at least 0.90 and a mean reciprocal rank of at least 0.75. Both commands use the Debug app and its library, and
refuse in CI.
