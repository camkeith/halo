# Spec Delta: asr-benchmarks

## ADDED Requirements

### Requirement: Dictionary recall with 1,000 saved terms
The term-recall harness SHALL score each of the 100 prepared dev-split clips of `argmaxinc/contextual-earnings22` against a dictionary of exactly 1,000 terms (the clip's call keywords plus distractors drawn with `random.Random(0)` from the other calls' keyword lists), through CTC boosting at `cbw 1, minSimilarity 0.6` with the at most 50 terms `BoostVocabulary.make` selects, then snap with the full dictionary, for a cold and a warm use history.

#### Scenario: Dictionary size
- **WHEN** the harness builds a clip's dictionary
- **THEN** it holds exactly 1,000 terms, every one of the clip's call keywords among them

#### Scenario: Boost cap
- **WHEN** a clip is boosted with its 1,000-term dictionary
- **THEN** the boost vocabulary holds at most 50 terms, in the order `BoostVocabulary.make` gives for that row's use history

### Requirement: Hard and easy term metrics
The harness SHALL split each clip's spoken names into hard terms (not written by Parakeet Ultra alone) and easy terms (written by Ultra alone), and SHALL report hard-term recall, easy-term retention and distractor false alarms per 1,000 reference words for each row.

#### Scenario: Split from the plain hypothesis
- **WHEN** Ultra alone writes a spoken name's fold
- **THEN** that name counts as an easy term, and otherwise as a hard term

### Requirement: Published term figures
`bench.py publish --terms <report>` SHALL add a `terms` block to `docs/benchmarks/results.json` with the metrics, counts, model revisions, date, Mac and load, and SHALL refuse a report whose dictionary size is not 1,000 or whose clip count is not 100.

#### Scenario: Wrong dictionary size refused
- **WHEN** `bench.py publish --terms` reads a report with a dictionary size of 500
- **THEN** it exits 1 and leaves the results file unchanged
