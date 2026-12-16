# Gap: does the adaptive context graph earn its cost?

Date: 2026-12-01. Machine: M4 Max (shared with other benchmark agents during every run). Author: benchmark agent, single annotator.

Question: does report 06 §B's context graph (bi-temporal entities and facts, co-occurrence edges, 2-hop Personalized PageRank fused by RRF with FTS5 BM25 and EmbeddingGemma 2 vectors) improve local-agent answers measurably over plain hybrid retrieval on a realistic personal corpus? Can each RAM tier afford it?

Confidence marks: **H** means measured here and robust to the obvious caveats. **M** means measured here but sensitive to the corpus, the single annotator or machine contention. **L** means estimated or extrapolated.

## 1. Answer in one paragraph

No, not with the extraction quality that the tier default LLMs deliver today.

With the 16 GB default (Qwen3.5-4B), the full 06 §B7 graph pipeline answered 73.8% of 80 questions, against 71.3% for plain hybrid retrieval. That difference is not significant: 8 questions won and 6 lost, exact McNemar p = 0.79. On the meetings-only corpus the two tied exactly (61.3% each, 11 won and 11 lost). Restricting the graph to auto-accepted facts made answers *worse* (66.3% and 51.3%).

The same retrieval code fed **gold** facts reached 86.3% and 80.0% (p = 0.017 and 0.011). It lifted multi-hop questions from 0.53 to 0.94. So the graph *design* has real headroom, and the bottleneck is extraction and entity resolution. Both fail report 06's S4 bars by a wide margin:

- the duplicate-entity rate is 35% (4B) and 44% (9B) against a bar of under 5%;
- 25% of a 40-fact audit sample of auto-accepted 4B facts were correct, and about 10% of the 9B sample;
- LLM time is about 300 s (4B) and about 990 s (9B) per meeting hour against a bar of 90 s.

The 9B default did not improve the graph. With its own graph, `full` scored 66.3% vs hyb's 68.8% (p = 0.79), while gold facts reached 81.3% (p = 0.052). The vector-search spike S3 passes easily at both 50k and 200k vectors.

**Recommendation:** ship hybrid retrieval with an entity/alias index and a review inbox in v1. Keep the bi-temporal fact graph behind a flag until a re-run of this harness shows a significant gain with the shipping extractor.

## 2. What was built (reproducible harness)

Everything lives in the scratch directory `/private/tmp/claude-501/-Users-cameronkeith--paradev-projects-notwsprflow/a7855bd6-8353-4468-90d0-3370ca59e796/scratchpad/bench/gap-context-graph-value-eval/` (called BENCH below). It is a temp directory, so copy it out before cleanup if you want to keep it.

| Piece | File | What it does |
|---|---|---|
| Ground-truth world | `scripts/world.py` | 19 people (including two Priyas and two Rajs), 6 orgs, 7 projects, about 25 time-varying facts with validity intervals, 14 action items. "Now" is 2026-11-23. |
| Corpus renderer | `scripts/corpus.py` | 94 documents dated 2026-10-12 to 2026-11-20 (about 6 weeks): 48 meeting transcripts with timestamps and speakers, 14 notes, 32 dictations. 30.9k words in total; meetings average 632 words. The noise model is filler chatter (about 70% of meeting turns), 7% ASR-style name misspellings ("Beakon", "Raj Mehra", "Way Zhang", "Kobalt"), disfluencies, honorifics and first-name-only mentions. |
| Questions | `scripts/questions.py` | 80 questions: 16 current, 13 history, 14 change, 17 multi-hop, 14 aggregate, 6 disambiguation. Each has regex answer groups, forbidden stale answers (`not_`) and evidence documents. |
| Stage 1 index | `scripts/index.py` | About 200-word meeting chunks with one turn of overlap; 225 chunks. FTS5 (porter, unicode61). EmbeddingGemma 2 768-d. |
| Graph stages 2 to 5 | `scripts/graph.py` | Report 06 verbatim: the 06 extraction schema under XGrammar JSON-schema constrained decoding, the stage-4 resolver (0.35 string + 0.35 cosine + 0.20 context + 0.10 type; merge at 0.85 or more, LLM adjudication from 0.60 to 0.85, first-name rule), and stage 5 (single-valued invalidation, near-duplicate merge at cosine above 0.92, LLM contradiction check against the top 3 similar facts). It also applies the reduced auto-accept predicate set from the summary-eval report. |
| Retrieval variants | `scripts/retrieval.py` | See §3. |
| QA and grading | `scripts/qa.py`, `scripts/analyze.py` | Each tier's LLM answers in JSON using only the context. Grading is by regex, with exact two-sided McNemar tests against `hyb`. |
| S3 benchmark | `swift/s3bench` | Swift 6, SQLCipher.swift 4.20.0 (SQLite 3.54.1, `cipher_version` 4.20.0 community), Accelerate. |

Software and models:

| Item | Version | Date | License |
|---|---|---|---|
| mlx / mlx-lm | 0.32.5 / 0.32.2 | | MIT |
| xgrammar | 0.2.9 | | Apache-2.0 |
| mlx-vlm (embedding loader) | git 3d87e88 | | MIT |
| 16 GB default | `mlx-community/Qwen3.5-4B-MLX-4bit` | 2026-03-02 | Apache-2.0 |
| 32 GB default | `mlx-community/Qwen3.5-9B-4bit` | 2026-03-02 | Apache-2.0 |
| 48 GB default | `mlx-community/Qwen3.6-35B-A3B-4bit` | 2026-04-16 | Apache-2.0 |
| Embedder | `mlx-community/embeddinggemma-2-bf16` | 2026-10-06 | Apache-2.0 |
| SQLCipher.swift | 4.20.0 (4.21.0 and 5.0.0-rc both appeared 2026-12-01, not tested) | | BSD-style |

- **16 GB default:** used as is.
- **32 GB default:** sha256 of both safetensors shards verified against the HF index.
- **48 GB default (20.4 GB): NOT run.** The download was not feasible on this connection; estimates are in §7.
- **Embedder:** 1,488,914,930 bytes, sha256 verified. Prompts are "title: none | text: " and "task: search result | query: ".

All LLM calls use temperature 0, `enable_thinking=False` and `prefill_step_size=512`.

## 3. Retrieval variants compared

All variants pack about 2,000 tokens of context. Each pack carries the episode date and title, so the LLM can reason about time.

| Variant | Meaning |
|---|---|
| `bm25` | FTS5 only |
| `vec` | EmbeddingGemma 2: 256-d MRL first stage, 768-d rescore |
| `hyb` | **Baseline.** RRF (k = 60) of bm25 and vec, plus a small recency prior |
| `hyb_ent` | hyb plus an entity boost: chunks mentioning resolved query entities, mem0 v2 style |
| `hyb_ppr` | hyb fused with 2-hop PPR over co-occurrence edges only (alpha 0.3, 20 iterations, subgraph cap 300 nodes) |
| `full` | Report 06 §B7. Query entities are seeded, then the pipeline builds currently-valid facts, entity cards, PPR over fact and co-occurrence edges, and a temporal filter: history-style questions also get invalidated facts with their validity intervals. Packs combine facts, cards and chunks. |
| `full_acc` | Like `full`, but using only facts that pass the reduced auto-accept rule: predicate in {WORKS_AT, HAS_ROLE, REPORTS_TO, ASSIGNED_TO, DUE_ON, LOCATED_IN}, with subject and object both resolving to pre-existing entities. This is what Halo would show without user review. |
| `full_gold` | Oracle: `full` built from the ground-truth facts and entities (60 facts, 32 entities). It is an upper bound on what a perfect extractor plus this retrieval design could do. |

Two corpus conditions were run: **all** (meetings, notes and dictations) and **meetings** (meeting transcripts only). The meetings condition is the harder, more realistic case for users who do not write notes.

## 4. Retrieval-only results (4B graph; no answering LLM)

These numbers come from `ev_hit` (whether an evidence document is in the pack) and `ans_in_ctx` (whether a loose answer regex matches the pack text). Latency is per query in Python, measured on the shared machine.

| Variant | all: ans_in_ctx | all: ev_hit | meetings: ans_in_ctx | meetings: ev_hit | Latency |
|---|---|---|---|---|---|
| bm25 | 0.875 | 0.90 | 0.863 | 0.875 | 9 ms |
| vec | 0.875 | 0.925 | 0.825 | 0.875 | 9 ms |
| **hyb** | **0.90** | 0.925 | **0.887** | 0.90 | 9 ms |
| hyb_ent | 0.90 | 0.85 | 0.863 | 0.825 | 10 ms |
| hyb_ppr | 0.875 | 0.963 | 0.812 | 0.863 | 15 ms |
| full | 0.863 | **1.00** | 0.838 | **0.975** | 16 ms |
| full_acc | 0.838 | 0.975 | 0.787 | 0.95 | 15 ms |
| full_gold | 0.963 | 0.887 | 0.963 | 0.812 | 11 ms |

Takeaways:

- **The graph finds the right documents but crowds out the answer text (M).** `full` reaches a 100% evidence-document hit rate, yet slightly fewer packs contain the answer string than with `hyb`. Noisy fact lines and entity cards take budget away from the transcript chunks that actually state the answer.
- **Gold facts carry the answer directly (H).** With `full_gold`, 96% of packs contain the answer even though fewer evidence *documents* are retrieved.
- **All variants are fast enough (H).** Every variant stays under about 16 ms in Python, which is negligible next to LLM prefill.

## 5. End-to-end answer accuracy

The scoring is strict: every must-group matches and no stale answer appears. Lenient scoring (must-groups only) differed from strict in only one cell: full_gold in the 4B meetings run, 0.812 vs 0.800. The 4B all-corpus table therefore omits it.

Grader check: in a random sample of 30 graded answers, 29 grades agreed with my manual judgment. The one false positive was AG10 under `full`: the answer dumped every open action item, including Marcus's TestFlight item, and that passed the regex. List-dumping answers can therefore inflate aggregate scores slightly (M).

### 5.1 16 GB default, Qwen3.5-4B, all-corpus condition (n = 80 per variant)

| Variant | Strict | Current | History | Change | Multi-hop | Aggregate | Disambig | Won / lost vs hyb | McNemar p |
|---|---|---|---|---|---|---|---|---|---|
| bm25 | 0.650 | 0.81 | 0.77 | 0.71 | 0.53 | 0.36 | 0.83 | 4 / 9 | 0.27 |
| vec | 0.650 | 0.75 | 0.92 | 0.43 | 0.53 | 0.57 | 0.83 | 3 / 8 | 0.23 |
| **hyb** | **0.713** | 0.81 | 0.92 | 0.71 | 0.53 | 0.57 | 0.83 | n/a | n/a |
| hyb_ent | 0.675 | 0.81 | 0.77 | 0.64 | 0.53 | 0.57 | 0.83 | 2 / 5 | 0.45 |
| hyb_ppr | 0.688 | 0.81 | 0.85 | 0.71 | 0.41 | 0.64 | 0.83 | 4 / 6 | 0.75 |
| full | 0.738 | 0.75 | 1.00 | 0.71 | 0.59 | 0.64 | 0.83 | 8 / 6 | 0.79 |
| full_acc | 0.663 | 0.75 | 0.77 | 0.64 | 0.47 | 0.64 | 0.83 | 5 / 9 | 0.42 |
| **full_gold** | **0.863** | 0.94 | 1.00 | 0.71 | **0.94** | 0.71 | 0.83 | 17 / 5 | **0.017** |

Answer latency was 1.9 to 4.6 s per question including prefill of about 2.5k tokens. It was inflated by concurrent jobs on the machine.

### 5.2 16 GB default, Qwen3.5-4B, meetings-only condition

| Variant | Strict | Lenient | Current | History | Change | Multihop | Aggregate | Disambig | Won / lost vs hyb | McNemar p |
|---|---|---|---|---|---|---|---|---|---|---|
| hyb | 0.613 | 0.613 | 0.62 | 0.85 | 0.57 | 0.53 | 0.43 | 0.83 | n/a | n/a |
| hyb_ent | 0.525 | 0.525 | 0.75 | 0.46 | 0.50 | 0.53 | 0.29 | 0.67 | 6 / 13 | 0.167 |
| hyb_ppr | 0.537 | 0.537 | 0.62 | 0.69 | 0.57 | 0.41 | 0.36 | 0.67 | 6 / 12 | 0.238 |
| full | 0.613 | 0.613 | 0.75 | 0.77 | 0.64 | 0.47 | 0.29 | 1.00 | 11 / 11 | 1.000 |
| full_acc | 0.512 | 0.512 | 0.56 | 0.77 | 0.29 | 0.53 | 0.29 | 0.83 | 8 / 16 | 0.152 |
| full_gold | 0.800 | 0.812 | 0.94 | 0.77 | 0.64 | 0.94 | 0.64 | 0.83 | 23 / 8 | 0.011 |

bm25 and vec were not re-answered in this condition, to save time; their retrieval-only numbers are in §4.

In this condition:

- **Every graph-derived variant except the oracle tied or lost (M).** `full` tied hyb at 0.613, while hyb_ent, hyb_ppr and full_acc each lost 8 to 10 points (all non-significant at n = 80).
- **The oracle won by 18.7 points (H; p = 0.011).** The gain is almost entirely on current (+32 points), multi-hop (+41) and aggregate (+21) questions.
- **Without notes and dictations, extracted structure hurt history questions (M).** history fell from 0.85 to 0.46 with hyb_ent, and to 0.77 with full. Entity boosting pulled recent mentions in place of the original-state chunks.

### 5.3 32 GB default, Qwen3.5-9B, using its own 9B-extracted graph, all-corpus condition

| Variant | Strict | Lenient | Current | History | Change | Multihop | Aggregate | Disambig | Won / lost vs hyb | McNemar p |
|---|---|---|---|---|---|---|---|---|---|---|
| bm25 | 0.713 | 0.713 | 0.88 | 0.77 | 0.79 | 0.53 | 0.57 | 0.83 | 8 / 6 | 0.791 |
| vec | 0.662 | 0.662 | 0.88 | 0.85 | 0.43 | 0.53 | 0.57 | 0.83 | 5 / 7 | 0.774 |
| hyb | 0.688 | 0.688 | 0.81 | 0.92 | 0.64 | 0.53 | 0.50 | 0.83 | n/a | n/a |
| hyb_ent | 0.625 | 0.625 | 0.81 | 0.77 | 0.57 | 0.47 | 0.43 | 0.83 | 3 / 8 | 0.227 |
| hyb_ppr | 0.650 | 0.650 | 0.81 | 0.77 | 0.71 | 0.47 | 0.50 | 0.67 | 4 / 7 | 0.549 |
| full | 0.662 | 0.662 | 0.75 | 0.85 | 0.71 | 0.65 | 0.36 | 0.67 | 6 / 8 | 0.791 |
| full_acc | 0.637 | 0.637 | 0.69 | 0.85 | 0.57 | 0.53 | 0.50 | 0.83 | 7 / 11 | 0.481 |
| full_gold | 0.812 | 0.812 | 0.94 | 1.00 | 0.64 | 0.88 | 0.57 | 0.83 | 16 / 6 | 0.052 |

Answer latency was 3.5 to 5.6 s per question.

What the 9B results show:

- **A bigger model did not change the picture (M).** `full` lost 2.5 points to hyb (6 won, 8 lost, p = 0.79), and full_acc lost 5 points.
- **The oracle still won by 12.5 points (p = 0.052).** Its gains were again on multi-hop (+35) and current (+13) questions.
- **The 9B answerer was no better than the 4B on identical-quality context (M).** hyb scored 0.688 vs 0.713, and gold 0.812 vs 0.863. For this short-answer task, the answering model is not the bottleneck.
- **The oracle packs barely differ between tiers.** 73 of 80 are byte-identical, because they do not depend on the extracted graph; the other 7 differ through small query-embedding nondeterminism in chunk ranking. So 0.863 vs 0.812 is almost entirely answerer variance.

### 5.4 What the per-question diffs show (4B, all corpus) (M)

**Where `full` beat `hyb`:**

- H12 "Who handled QA before Grace?" (Marcus, not Dana).
- MH04 (current Acme contact: Raj Mehta, not the stale Elena).
- MH17 (due date of the current Atlas owner's item).
- AG03 and X02 (counts across reversals).

These are exactly the temporal and "who now" questions the graph is meant for.

**Where `full` lost to `hyb`:**

- C02 "Who owns Cobalt now?" `full` answered "Omar Haddad". The stale fact "Omar Haddad is the owner of Cobalt" (N03) was never invalidated, because Cobalt had been over-merged with Omar's entity and the newer owner fact keyed on a different `(src, predicate)`.
- AG05 and AG12 (counts inflated by duplicate facts).
- DS01 (an entity card displaced the answer chunk).

**Inspection of the 4B graph confirms that temporal invalidation is unreliable when resolution is noisy:**

- **Atlas owner:** three "owns the Atlas project" facts are still active (Tomás, plus two stale "Dana owns" facts extracted from later meetings where Dana is merely mentioned).
- **Summit location:** both "Summit in Lisbon" and "Summit in Porto" are active.
- **Cobalt vendor:** "reject Keyline in favor of in-house" (N11) is still active alongside "proceed with Keyline" (D23).

**Oracle facts fixed the multi-hop chains** ("Echo depends on Atlas; who owns Atlas now; who does that person report to"). That is the strongest evidence that a *correct* graph helps, and that this is where the value would come from.

## 6. Entity resolution, review inbox and fact quality

### 6.1 Duplicate-entity rate after resolution (06 S4 bar: under 5%)

Method: map every active entity's surfaces to gold ids through `alias_gold.json`. "Duplicates" counts the entities beyond the first per gold id. An over-merged entity (two or more gold ids) is counted once, under the gold id its name denotes.

| Metric | 4B graph | 9B graph |
|---|---|---|
| Active entities | 82 | 86 |
| Mapped to gold | 48 | 54 |
| Gold entities covered (of 32) | 31 | 30 |
| Duplicates | 17 | 24 |
| **Duplicate rate** | **35.4%** (36.7% counting the ambiguous "Raj" fragment) | **44.4%** (46.4%) |
| Over-merged entities (two or more real entities fused) | 5 | 14 |
| Unmapped junk entities (meetings, dates, features, "Holidays", "January") | 33 | 30 |

Both tiers fail the bar by about 7 to 9 times (H for "fails"; M for the exact rate, given the synthetic noise model). The causes, in order of impact:

1. **The first-name rule parks every dictation mention.** Dictations say "Kenji", "Tariq", "Lena". 06's rule (never auto-merge a lone first name) sends these to review instead of merging, so each becomes a separate entity until a human clears it. If a user cleared all first-name items correctly, the 4B rate would fall to about 23% (11 of 48). That is still 4 times the bar.
2. **The adjudicator rejects true duplicates.** Pairs scored 0.60 to 0.85 go to the LLM, which said "no" on Acme vs Acme Corp, Beacon vs Beakon, Raj Mehta vs Raj Mehra, Wei vs Wei Zhang, and Globex vs Globex Industries. Small models are conservative here.
3. **Honorific and title variants score below 0.60.** "Dr. Rossi" and "Mr. Mehta" never reach adjudication, so they become new entities.
4. **The LLM's own entity refs link facts without passing through the resolver.** There were 853 (4B) and 799 (9B) such links. They cause most over-merges: Beacon with Grace, Cobalt with Omar, Raj Mehta with Raj Patel. The 9B produced more confident cross-links and almost three times as many over-merges, which is why the larger model's graph is *worse* here.
5. **Non-entities get extracted as entities:** meetings, dates and product features.

### 6.2 Review-inbox load under the reduced auto-accept set

Items per episode = facts not auto-accepted + possible duplicates + unresolved first names.

| Episode type | 4B mean (median, max) | 4B excluding MENTIONED / RELATED_TO / MET_WITH | 9B mean (median, max) | 9B excluding low-value |
|---|---|---|---|---|
| Meeting (n = 48) | **8.5** (9, 20) | 7.5 | **11.1** (12, 20) | 8.8 |
| Note (n = 14) | 10.9 | n/a | 6.1 | 5.2 |
| Dictation (n = 32) | 4.8 | n/a | 1.7 | 1.2 |

How many facts were auto-accepted:

- **4B:** 528 of 1,088 facts (49%): ASSIGNED_TO 263, DUE_ON 144, HAS_ROLE 80, WORKS_AT 20, REPORTS_TO 16, LOCATED_IN 5.
- **9B:** 360 of 924 facts (39%): ASSIGNED_TO 153, HAS_ROLE 137, DUE_ON 46, WORKS_AT 12, REPORTS_TO 10, LOCATED_IN 2.

A synthetic meeting averages about 4 minutes of speech (632 words). At roughly 16 extraction windows per meeting hour, that scales to **about 120 to 180 inbox items per hour of meetings** if the inbox scales linearly with transcript length (L). No user will review that.

### 6.3 Precision of auto-accepted facts (manual audit, 40 random facts per model, single annotator) (M)

| Model | Correct and sensibly typed | Supported by the source but mistyped or with a garbled triple | Wrong (unsupported, wrong subject, chatter turned into a fact) |
|---|---|---|---|
| 4B | 10 / 40 (0.25) | 4 / 40 (0.35 cumulative) | 26 / 40 |
| 9B | about 4 / 40 (0.10) | about 5 / 40 (about 0.23 cumulative) | about 31 / 40 |

Typical errors:

- Chatter becomes ASSIGNED_TO or DUE_ON: "the test coverage on the rate limiter is still low" was stored as `Beacon DUE_ON Beacon`.
- Self-loops: `Omar Haddad WORKS_AT Omar Haddad`.
- Speaker and subject confusion: "Priya: ... the docs are out of date, I'll update them" was stored as "Dana will update audit log docs".
- Ownership invented from a single mention: "Tariq Aziz is the owner of Beacon".

**The reduced predicate set does not deliver precision on chatter-heavy transcripts.** ASSIGNED_TO and DUE_ON are exactly the predicates small models hallucinate from status chatter.

**How this fits the summary-eval report.** That report measured adjusted fact precision of 0.61 to 0.62 (4B) and 0.66 to 0.72 (9B) on 20 cleaner transcripts, counting all facts ([gap-local-llm-agent-summary-eval.md](gap-local-llm-agent-summary-eval.md) §S4). My lower numbers reflect a corpus where about 70% of turns are filler, plus the auto-accepted subset specifically. Both reports agree that auto-accepted small-model facts are below 06's 0.7 bar. There is no real conflict: the corpora differ. Whether real meetings are closer to 30% or 70% filler is an open question, and it changes the precision number but not the recommendation.

## 7. Ingestion cost per hour of meeting, and tier affordability

The cost is measured over the 48 meetings, normalized to meeting hours at 18k Qwen tokens per hour (the summary-eval report's 17k to 19k). The corpus amounts to about 2.7 meeting-hours, with about 1.1k tokens per meeting window.

| Stage (seconds per meeting hour) | 4B (measured) | 9B (measured) | 35B-A3B (estimate, L) |
|---|---|---|---|
| Chunk embedding (EmbeddingGemma 2, 15.6k tok/s) | 1.5 | 1.5 | 1.5 |
| Candidate NER / gazetteer (CPU) | 0.2 | 0.2 | 0.2 |
| LLM extraction | 247 | 845 | about 230 |
| Entity embedding plus resolution (CPU) | 0.3 | 2.7 | about 1 |
| LLM adjudication | 2.5 | 9.9 | about 3 |
| Fact embedding | 2.9 | 7.0 | about 3 |
| LLM contradiction checks (about 13 calls per window) | 52 | 135 | about 50 |
| **Total** | **about 306 s** | **about 1,000 s** | **about 290 s** |
| **LLM-only total vs 06's bar of 90 s or less per hour** | 302 s (3.4x over) | 990 s (11x over) | about 280 s (3x over) |

The 9B embedding rows are higher than the 4B rows mostly because the embedder shared the GPU with the 9B and another agent's 9B job; the embedder work is identical.
| MLX peak memory during ingest | 4.93 GB | 7.50 GB | about 21 to 22 GB |

Per extraction window, the 4B averaged 2.2k prompt tokens and 1.5k generated tokens: 130 tok/s median decode and 1,500 tok/s prefill. The 9B averaged 2.3k and 1.7k: 83 tok/s decode and 880 tok/s prefill. Both rates match the clean single-model numbers in the summary-eval report (150 and 84 tok/s short decode), so contention inflated the 4B by about 15% at most.

The 35B row is computed from that report's measured 127 tok/s decode and about 1,650 tok/s prefill ([gap-local-llm-agent-summary-eval.md](gap-local-llm-agent-summary-eval.md) §3.6), with the same token counts assumed.

**Why 06's estimate of "one minute per hour" was off by 3 to 11 times (H).** Generation dominates. The 06 schema asks for a `statement` sentence plus a typed triple for each of about 20 facts per window, which produces about 1,500 output tokens for a 1,100-token input.

Ways to cut cost:

- drop `statement` and keep it only as a source-span pointer;
- extract at most about 8 high-salience facts per window;
- run contradiction checks only for single-valued predicates (18% of LLM time);
- use larger windows.

**Base-chip tiers.** A 16 GB or 32 GB Mac with a base or Pro chip has a quarter to half the M4 Max bandwidth. Expect roughly 600 to 1,200 s per meeting hour for the 4B on a 16 GB base machine and 2,000 to 4,000 s for the 9B on a 32 GB Pro machine (L). That is 10 to 60 minutes of idle-and-AC time per meeting hour. A heavy user with 3 to 4 meeting-hours a day would fall behind on the 9B tier.

**Memory affordability (M).** Ingest runs as a background job when no interactive LLM work is pending, per 06's scheduling. The weights are the same model already resident for summaries, so the incremental memory is small:

- the embedder, about 1.5 GB bf16;
- vector arrays of 0.1 to 0.3 GB at 200k (§8);
- the graph tables, a few MB.

On 16 GB, 4.9 GB peak plus 1.5 GB plus the app fits alongside the system, but not concurrently with live ASR plus a summary. Ingest must be serialized after the meeting. On 32 GB and 48 GB, memory is not the constraint; time is.

**Growth (L).** About 330 facts and 60 chunks per meeting hour means a 10 meeting-hours-a-week user accumulates about 50k vectors in about 13 weeks and about 200k in about a year. This assumes facts are embedded; if only chunks and entities are embedded, growth is 5 to 6 times slower.

## 8. Spike S3: Accelerate vector search from the SQLCipher store

Setup:

- Random unit vectors, written as Float16 BLOBs into report 06's `embedding` table inside a SQLCipher 4.20.0 database (raw key, HMAC_SHA256, 64 MB cache, WAL).
- The file header was confirmed encrypted (not "SQLite format 3").
- At startup the vectors are loaded into RAM as 256-d MRL (f32 and f16) and 768-d f16 arrays.
- 500 queries per configuration. Stage 1 is top 200 over 256-d; stage 2 rescores against 768-d, either from RAM or by SQLCipher point reads.
- Two runs on a machine with load average 15 to 22 (shared).

| N | Load from SQLCipher | stage1 `cblas_sgemv` f32 p95 | Rescore from SQLCipher p95 | **Total sgemv + SQLCipher rescore p95 (p99)** | Total sgemv + RAM rescore p95 | Hand-written f16 SIMD stage 1, 8 threads, p95 | Process footprint |
|---|---|---|---|---|---|---|---|
| 50,000 | 0.25 to 0.47 s | 0.47 ms | 4.25 to 4.31 ms | **4.7 ms** (4.9) | 0.94 ms | 5.1 ms | 351 to 427 MB |
| 200,000 | 0.97 to 1.79 s | 1.68 ms | 7.5 to 7.8 ms | **9.0 to 9.4 ms** (11.3 to 18.5) | 2.2 ms | 22.6 ms (1 thread: 152 ms) | 1.39 to 1.47 GB |

Array RAM: 256-d f32 is 49 MB (50k) and 195 MB (200k); 256-d f16 is 24 MB and 98 MB; 768-d f16 is 73 MB and 293 MB. Database file: 223 MB (50k) and 893 MB (200k).

Results:

- **S3 passes (H).** p95 is 9.4 ms at 200k against the bar of under 15 ms, with SQLCipher rescoring on a loaded machine.
- **Use f32 plus `cblas_sgemv` for stage 1 (H).** Do not use f16 storage with hand-written SIMD: converting from f16 costs 10 to 13 times more than BLAS does on f32. The 2x RAM cost of f32 (195 MB at 200k) is worth it.
- **Rescore from SQLCipher, not from RAM, above about 50k (M).** Rescoring 200 point reads takes about 7.5 ms and saves about 300 MB of resident 768-d vectors. Below 50k, keeping 768-d in RAM (73 MB) cuts p95 to under 1 ms.
- **MRL-256 then 768 rescore matched exact 768-d recall@10 = 1.0** on 225 real chunk self-queries (L; tiny sample).
- **Startup load is 1 to 1.8 s at 200k (M).** This should be lazy, off the main actor.
- **Not tested:** sqlite-vec (06's alternative), because extension loading and static linking were out of scope here.

## 9. External evidence, and how it compares

| Source | Date | Claim | Type | Relevance |
|---|---|---|---|---|
| Zep / Graphiti paper, [arXiv 2501.13956](https://arxiv.org/abs/2501.13956) | v1 2025-01-20 | DMR 94.8% vs MemGPT 93.4%; LongMemEval "up to 18.5%" accuracy gain and 90% lower latency vs baselines | Vendor-authored paper; the baseline is full-context, not hybrid RAG | Does not answer "graph vs hybrid retrieval". It uses frontier LLMs for extraction. (M) |
| Mem0 paper, [arXiv 2504.19413](https://arxiv.org/abs/2504.19413) | v1 2025-04-28 | The graph variant is "about 2% higher overall" than base Mem0 on LoCoMo; 26% better than OpenAI memory | Vendor-authored | Even the vendor reports a small graph increment over the non-graph memory. That is consistent with this report. (M) |
| mem0 v2.0.0 [release](https://github.com/mem0ai/mem0/releases/tag/v2.0.0) | 2026-04-16 | Removed graph-database dependencies in favor of entity linking in the vector store | Release notes (fact) | Matches the `hyb_ent` direction (H) |
| RAG vs GraphRAG, [arXiv 2502.11371](https://arxiv.org/abs/2502.11371) | v1 2025-02-17, v4 2026-11-07 | Neither approach dominates; selection and integration strategies give consistent gains | Independent academic | Supports hybrid with selective graph use (M) |
| When to use Graphs in RAG, [arXiv 2506.05690](https://arxiv.org/abs/2506.05690) | v1 2025-06-06, v3 2026-02-22 | Abstract: GraphRAG "frequently underperforms vanilla RAG on many real-world tasks". The paper builds GraphRAG-Bench of increasing reasoning difficulty to find when graphs help (the conditions are in the full paper, not verified here) | Independent academic | Consistent with extracted-graph about equal to hybrid here; the gold graph's gain concentrated on multi-hop (+41 points) is this report's own finding (M) |
| graphiti-core 0.32.1 [README](https://github.com/getzep/graphiti) | 2026-11-24 | Warns that small models produce incorrect output schemas and ingestion failures | Vendor docs | Matches §6 (H) |

None of the published results uses a 4B to 9B on-device extractor on noisy meeting transcripts. This harness is the first data point for Halo's actual operating point.

## 10. Recommendations

1. **Ship v1 with plain hybrid retrieval as the default agent context:** FTS5 BM25 plus EmbeddingGemma 2 vectors, RRF k = 60, and a recency prior (H for "no measurable loss"). No extracted-graph variant beat it significantly at either tier or in either corpus condition. The best case was +2.5 points (4B, all corpus, p = 0.79), and most variants were lower.
2. **Keep the entity layer, but as an alias index and not a fact store.** Use it for people, orgs and projects, with user-confirmed merges through the review inbox, to support disambiguation, mentions and "everything about X" views. Do not boost retrieval by extracted entities by default (`hyb_ent` was -3.8, -8.8 and -6.3 points in the three runs, none significant).
3. **Put bi-temporal fact extraction, contradiction invalidation and PPR behind a "Context graph (experimental)" flag.** Do not feed auto-accepted facts into agent context. `full_acc` was the worst graph variant: -5 points (all) and -10 points (meetings).
4. **Fix the resolver before any re-test (each item is a direct cause in §6.1):**
   - route every LLM-emitted ref through stage-4 resolution, never trust it directly;
   - strip honorifics and titles before string similarity;
   - use an ASR-aware phonetic or edit-distance score so "Beakon" and "Raj Mehra" auto-merge above the band;
   - let a first name auto-link when exactly one known person in the episode's participants or the user's frequent contacts has it;
   - reject MEETING, DATE and feature-noun entities by type.
5. **Cut extraction cost and noise together:**
   - extract only from high-signal spans (decisions, ownership and role changes, dates, commitments) chosen by the summarizer, which the summary-eval report found high-precision for action items;
   - cap facts per window;
   - drop the `statement` field;
   - restrict LLM contradiction checks to single-valued predicates.
   
   Target 90 s or less of LLM per meeting hour on the 4B.
6. **Adopt the S3 design as measured:** 256-d f32 MRL in RAM with `cblas_sgemv`, then 768-d rescore of the top 200 via SQLCipher point reads, lazy-loaded off the main actor. No ANN library is needed below about 1M vectors.
7. **Re-enable the graph by default only when this harness, re-run with the shipping extractor and on at least 20 real transcripts (06's S4), shows all of the following:**
   - `full` beats `hyb` by 8 points or more with McNemar p under 0.05;
   - the duplicate rate is under 5%;
   - inbox load is 3 items or fewer per meeting-hour equivalent window.
   
   The gold-fact oracle shows the ceiling is about +15 to +19 points, so the target is reachable in principle.

## 11. Threats to validity

- **Synthetic, template-rendered corpus (biggest caveat).** Real transcripts have less templated chatter but messier syntax, more pronouns and longer meetings. Extraction precision may be higher on real data (the summary-eval report's 0.62 for 4B), and duplicate rates may be higher or lower. The relative ranking (gold much better than extracted, extracted about equal to hybrid) is the robust finding; absolute numbers are M or L.
- **Single author** for the world, the questions, the regex grader and both audits. Grader agreement was 29 of 30 on a spot check.
- **80 questions give low power.** A 5-point true difference would need about 300 or more paired questions to detect reliably. The `full` vs `hyb` result is "no detectable effect", not "proven zero".
- **Shared machine.** Other agents ran a 9B model concurrently. Throughput numbers match the clean references within about 15%, but latency percentiles in §8 are pessimistic.
- **No 48 GB (35B-A3B) measurement.** The summary-eval report found 35B extraction precision (0.69 to 0.71) close to the 9B's, so the qualitative conclusion is unlikely to flip (L).
- **The answering LLM always matches the tier's extractor.** A 9B or 35B answerer over a 4B graph was not tested.
- **One retrieval implementation of 06 §B7.** Other packing policies (for example facts only, or fewer cards) might do better. The `full_gold` result shows the packing is not the main bottleneck.

## 12. Reproduce

```
cd BENCH
.venv/bin/python scripts/world.py && .venv/bin/python scripts/corpus.py && .venv/bin/python scripts/questions.py
.venv/bin/python scripts/index.py
.venv/bin/python scripts/graph.py 4b                       # 20 min on M4 Max
HALO_9B=$PWD/models/Qwen3.5-9B-4bit .venv/bin/python scripts/graph.py 9b   # 55 min
.venv/bin/python scripts/qa.py packs 4b all; .venv/bin/python scripts/qa.py packs 4b meetings
.venv/bin/python scripts/qa.py answer 4b 4b all            # resumes from results/*.jsonl
.venv/bin/python scripts/analyze.py 4b,9b                  # results/summary.json
cd swift/s3bench && swift run -c release s3bench           # S3
```

Outputs:

- `results/ingest_{4b,9b}.json`
- `results/qa_*.jsonl`
- `results/summary.json`
- `results/s3_run{1,2}.txt`
- `data/graph_{4b,9b}.json`, which contains every fact, the review items and the per-episode logs

## 13. Sources

- Report 06, `docs/research/06-agent-graph.md`: §B schema and stages, S3 and S4 bars, vector sizing.
- `docs/research/gap-local-llm-agent-summary-eval.md`: tier defaults, decode and prefill rates, S4 fact precision, the reduced auto-accept set.
- Zep paper: https://arxiv.org/abs/2501.13956 (2025-01-20)
- Mem0 paper: https://arxiv.org/abs/2504.19413 (2025-04-28)
- mem0 v2.0.0: https://github.com/mem0ai/mem0/releases/tag/v2.0.0 (2026-04-16)
- RAG vs GraphRAG: https://arxiv.org/abs/2502.11371 (v4 2026-11-07)
- When to use Graphs in RAG: https://arxiv.org/abs/2506.05690 (v3 2026-02-22)
- Graphiti: https://github.com/getzep/graphiti (graphiti-core 0.32.1, 2026-11-24; Apache-2.0)
- SQLCipher.swift: https://github.com/sqlcipher/SQLCipher.swift (4.20.0 tested)
- EmbeddingGemma 2 MLX: https://huggingface.co/mlx-community/embeddinggemma-2-bf16
- Qwen3.5-9B 4-bit MLX: https://huggingface.co/mlx-community/Qwen3.5-9B-4bit
- Licenses: no GPL or AGPL code was used or copied. Graphiti and mem0 are Apache-2.0 and were studied for technique only.
