# Spec Delta: asr-benchmarks

## ADDED Requirements

### Requirement: Dictionary recall with 1,000 saved terms
The term-recall harness SHALL score the 100 prepared dev-split clips of `argmaxinc/contextual-earnings22` against one dictionary of exactly 1,000 terms, through CTC boosting at `cbw 1, minSimilarity 0.6` with the terms `BoostVocabulary.make` selects and then snap with the whole dictionary, for a cold and a warm use history.

#### Scenario: Dictionary size
- **WHEN** the harness builds the dictionary
- **THEN** it holds exactly 1,000 terms: every name of the split's keyword lists, the clip's own call keywords among them, and then drawn distractor terms, because the split holds no further real names

#### Scenario: Drawn distractors
- **WHEN** the drawing needs more terms than the split has names
- **THEN** each drawn term joins words of two different names, folds to no name and to no other term, and appears in no clip's reference text

#### Scenario: No dataset text in the repository
- **WHEN** the drawing is committed
- **THEN** it holds only indexes into pools that the prepared clips rebuild, with a digest that refuses prepared clips which rebuild other terms

#### Scenario: Boost cap
- **WHEN** a clip is boosted with its 1,000-term dictionary
- **THEN** the boost vocabulary holds at most 50 terms, in the order `BoostVocabulary.make` gives for that row's use history

### Requirement: Hard and easy term metrics
The harness SHALL split each clip's spoken names into hard terms (not written by Parakeet Ultra alone) and easy terms (written by Ultra alone), and SHALL report hard-term recall, easy-term retention and distractor false alarms per 1,000 reference words for each row.

#### Scenario: Split from the plain hypothesis
- **WHEN** Ultra alone writes a spoken name's fold
- **THEN** that name counts as an easy term, and otherwise as a hard term

### Requirement: Published term figures
`bench.py publish --terms <report>` SHALL add a `terms` block to `docs/benchmarks/results.json` with the metrics, counts, model revisions, date, Mac and load, and SHALL refuse a report whose dictionary is not the committed 1,000-term drawing or whose clip count is not 100.

#### Scenario: Wrong dictionary size refused
- **WHEN** `bench.py publish --terms` reads a report with a dictionary size of 500
- **THEN** it exits 1 and leaves the results file unchanged

#### Scenario: Real and drawn terms are named
- **WHEN** the `terms` block is published
- **THEN** it holds the dictionary's name count beside its drawn count, and the page states both, so the figure is never read as a thousand real names

#### Scenario: The table carries its own run
- **WHEN** the `terms` block is published beside a word error run of another date or Mac
- **THEN** the page shows the terms run's date, Mac and both model revisions, and `site-check` fails a build that does not

#### Scenario: Nothing is shown before it is measured
- **WHEN** the results file holds no `terms` block
- **THEN** How Halo is measured draws no dictionary table and states no term figure
