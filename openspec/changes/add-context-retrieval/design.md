# Design

## Context

At `b6ecad252`, `App/Ask/AskRetriever.swift` parses terms and dates, selects scoped full-text evidence and orders prompt passages with source records. Its existing tests exercise date-only queries, nested folders, chat exclusions, transcripts and attachments. HaloData's `SectionManifest.swift` records first-written dates in `section_seen`. Row 13 supplies the model scheduler and dictation guard. The row 17 meeting-note producer, including stable cited blocks and Redact, remains a prerequisite for integrated acceptance. See [proposal](proposal.md).

## Goals / Non-Goals

Share dated, scope-aware evidence across local consumers while keeping toolbar operators and direct lexical access intact. Row 18a owns aliases, event resolution and accepted state cards. Row 19a owns graph rendering. A future heard producer requires a separate G1-heard pass. Exclude suggested facts, graph expansion and PageRank from automatic retrieval.

## Decisions

1. **Reconstruct a deterministic baseline first.** The original scratch harness is unavailable. Start from [the published world and scoring contracts](../../../docs/research/gap-context-graph-value-eval.md), with a fixed seed, clock (2026-11-23), time zone, stable IDs and versioned manifest of input hashes. Recreate 19 people including two Priyas and two Rajs, six organizations, seven projects, time-varying facts and 14 actions. Render 48 timestamped meetings, 14 notes and 32 dictations across 2026-10-12 through 2026-11-20, then extend with 60 Obsidian-style notes, recurring events and planted changes. Document fixture differences. Historical benchmark scores cannot certify this reconstruction.

   Commit only synthetic Corpus S. Run it nightly using the production retrieval path on a qualified model host. Keep Corpus R questions, sources, labels and per-question results encrypted in the owner's local store with local-only invocation, no exports and aggregate-only output. Lint workflow calls, aliases and corpus selectors, constrain CI to synthetic inputs and refuse real mode in CI before accessing the store. Default tests use synthetic fixtures and require zero downloads.

2. **Index source spans in SQLCipher.** Whole-note creation dates misclassify later additions. Track note sections by manifest and retained validity interval, with dated bounded transcript-turn windows, stable block IDs and source ranges from row 17. Carry version, owner, provenance runs, scope and citation anchor. Index by source/version, interval and pending work. Current chunks get secure-delete FTS5 and eligible vectors. Close superseded text retained solely in history as lexical-only intervals. Reuse identical spans where valid, preserving disjoint intervals. Keep existing Ask kinds and date-only paths available throughout.

   Follow [report 14 §§2.2 and 8.3](../../../docs/research/14-second-brain.md). Preserve span provenance through chunking, fusion, prompt packing and citation reads. Each derived passage inherits the highest input taint, including through summaries and retained versions. Pass third-party text as quoted evidence. It cannot authorize actions, supply trusted destinations or control arguments, or lower the review required for a later write.

   Commit eligibility changes alongside source writes. Read bounded pages, release the reader before inference, then compare source revision, retention and model identity at commit and delivery. Drop stale work. Register chunks, vectors, pending work, caches and citations for deletion. Trash hides results, restore rechecks sources, and purge, Redact, Forget, history removal, expiry and thinning invalidate affected derivatives even across Undo pins. Replace removed quotes with "[deleted]", clear in-memory indexes, and use the existing secure-delete and WAL checkpoint procedure. No source content or query text in logs.

3. **Qualify local models.** Use existing HaloModels download consent, revision, size and SHA-256 verification for weights and tokenizer, license review and bundled notices. Exercise the shared Offline admission path. Use EmbeddingGemma 2 text via MLXEmbedders in HaloLLM with task prefixes (`title: none | text: `, `task: search result | query: `). Test against the existing mlx-swift-lm 3.31.4 pin. If 3.33 is required, coordinate the toolchain upgrade in synthesis row 3. Qualify Qwen3-Embedding-0.6B 4-bit separately as fallback with its native dimensions and prefix scheme. Keep generation tiers including Qwen3.6-35B-A3B-4bit at 48 GB and up. Persist model ID, revision, library version, dimensions and prefix scheme per vector. A change rebuilds the affected index to prevent mixing spaces. Use lexical evidence if model admission, compatibility or verification fails.

4. **Rank eligible evidence.** Parse with Swift rules, NSDataDetector, injected clock/calendar and explicit query scope. Intersect time filters before ranking. Resolve As of against retained state at that instant. An unresolved event reference requires clarification. Fuse BM25 and normalized vectors using reciprocal rank fusion (k = 60), a small recency prior outside windows, and maximal marginal relevance with a stable ID tie-break. Use Accelerate `cblas_sgemv` over 256-dimensional Float32 open vectors and rescore the top 200 at 768 dimensions for EmbeddingGemma. This bounded scan avoids an extra ANN dependency. Admit closed chunks only on history cues, As of or Include earlier versions. Exclude stale, duplicate, trashed and out-of-scope results across pages. Preserve owner-only chat evidence, current-thread exclusion and attachment budgets. Pack at most 1,500 tokens (1,000 on 16 GB, further constrained by available context). Revalidate turn-bound citations on open. The related panel uses the same source checks and cancels stale selections.

5. **Resume and yield.** Persist a resumable source/revision cursor with idempotent commits for preexisting content and reconcile concurrent edits. Ordinary background embeddings follow P5 on AC or idle with ≥40% battery. Bulk imports follow P6 on AC and idle outside capture. On 8 GB use lexical retrieval during meetings and embed on charger and idle. Release bulk work and caches under pressure before shedding the embedder. Use row 13's shared guard, warm-up-discarded per-chip calibration, per-job EWMA targeting 80 ms (16–512 tokens), halving after >120 ms or a thermal rise. Emit duration signposts only. CPU work yields between ≤10 ms items with width capped at efficiency cores.

Decisions 6 to 12 record what was built for search by meaning in December 2026. Where they differ from decisions 2 to 5, they replace them.

6. **Rank words and meaning together.** Both searches run over the same scope and dates, and reciprocal rank fusion (k = 60) joins them. The word part counts in proportion to how much of the question its words cover, so one shared common word cannot outrank a close meaning, and an exact name comes first or close to it. A full word match and the closest meaning score the same before recency, so a newer weak match can pass it: on the held-out set "air jet" is second, which is the whole drop from 1.000 to 0.900 for exact words. The rule was not changed for it, because that would tune on the held-out set. Recency multiplies the score by at most 1.02 with a 30-day half-weight and is off inside a date window. The planned 0.3 recency weight with plain fusion found 47 of 73 development answers against 71 for this rule, so it was dropped. At most two passages per item replace maximal marginal relevance, which needs the vectors in the app. As of and Include earlier versions stay word search only, because closed text has no vectors. A question waits at most 1.5 s for its vector and then uses words alone. Ask drops a meaning match whose similarity is more than 0.15 below the closest one. Every passage carries the highest label of the text and title it shows, whichever search found it: an imported title is as foreign as its text, a meeting with other voices, in a room or from a calendar event is at least mixed, and a label that cannot be read counts as third party.

7. **One vector table inside the encrypted library.** Migration `v41-semantic-index` adds it. One embedding space is current at a time (model, revision, dimensions, prefix scheme); a change of space deletes every vector. Vectors are 512 dimensions, one byte each, and are scanned in SQLCipher with Accelerate. The planned 256-dimension copy in memory with a 768-dimension rescore is not needed at this size and would keep derived text outside the encrypted file. What still needs a vector is computed from the sources instead of stored in a queue, so a crash cannot lose work. Triggers delete vectors with their source. v37 to v40 belong to changes in progress; GRDB applies migrations in the order they are registered, so the gap is safe, and v41 must stay registered after them. People, companies, other names, workplaces and Inbox answers are never indexed, so Forget and Separate have nothing to remove here; Forget keeps the words of notes and meetings, as its confirmation says, so a name written in a note is still found until the note goes.

8. **Qwen3-Embedding 0.6B, 4-bit, optional.** `mlx-community/Qwen3-Embedding-0.6B-4bit-DWQ` at `6c3ae70858513f1a78e9cdca3cae330d9075cd2a`, Apache-2.0, 347 MB, pinned by SHA-256. On the development set (73 questions, 520 passages) it found 71 answers in the top 5 with a mean reciprocal rank of 0.791. IBM granite-embedding-97m-multilingual found 65 (0.705) and granite-embedding-small found 63 (0.696), so the smaller models miss the design's bars of 0.90 and 0.75. EmbeddingGemma 2 was not measured: it did not run in the comparison environment, its download is 1.49 GB and it needs a newer mlx-swift-lm. Qwen3 loads through Halo's own loader on the pinned mlx-swift-lm 3.31.4, so nothing waits for the engine upgrade. Passages carry no prefix and questions carry the model's instruction. A passage below a similarity of 0.45 is not returned. The model is in Settings › Models under Search, never in setup, and nothing uses vectors until it is downloaded.

9. **Dictation first.** Embedding runs in `HaloLLM.xpc` under the existing scheduler. Each step waits for the dictation guard and is sized to about 80 ms, and a question goes ahead of passages. The index grows only on AC power, outside Low Power Mode, after 10 s without input, and not while a meeting records. No text is embedded until the library holds the row that names the model and dimensions; if that write fails it is retried after 5 s, doubling to 10 minutes, and a publish that finds another row is an error, not progress. A language model that needs the memory unloads the search model first, but only when that makes it fit, and a waiting background summary does so once; otherwise indexing loaded the model again at every one-second check. The passages it was embedding are refused for memory, which counts as a pause of 2 s. Any other end, such as the service leaving under critical memory pressure, is a failure and waits 60 s. A question is refused at once when the search model does not fit beside the loaded model, so it uses words without waiting 1.5 s, and the next question tries again. An 8 GB Mac also embeds no question during a meeting. The model unloads after 120 s without work and on a memory warning. Removing the model in Settings deletes the vectors, also when the library was closed at the time; a model that only reads as missing keeps them. Vectors are deleted 2,000 at a time, so a dictation saved during the removal of 50,000 waited 11 ms instead of 640. The log has one line when the index starts, pauses or finishes, with counts and the reason only.

10. **Evidence.** `Evals/retrieval/` holds two synthetic sets. The ranking rule and the floor were chosen on the development set. The held-out set was written and committed first and scored with the final rules. Both sets were scored again after the date rules changed, and every number stayed the same. SHA-256 of the frozen files:

   | File | SHA-256 |
   |---|---|
   | `library.jsonl` | `adf754fb34ed2d196be598bb4e5c1d3282419be6530180c2ec86a4522ff06258` |
   | `questions.jsonl` | `027a1a6b497b77aa723fe6bf5e81017139ad5e9b95e5b9ea2076962df9a51bac` |
   | `heldout/library.jsonl` | `6efe98af435b8531fa8ed87374a6c83636632e51031fe72e9fbef608fe1890a5` |
   | `heldout/questions.jsonl` | `8e6453325f6c18011452798d858419c0ce7052238ab03e6cbeb236391c46b4ba` |

   Right passage in the top 5 through the app's own retriever, with the shipped model:

   | Set | Word search | Words and meaning | Mean reciprocal rank |
   |---|---|---|---|
   | Development, 75 answerable | 22 | 73 | 0.279 to 0.856 |
   | Held out, 35 answerable | 14 | 31 | 0.408 to 0.785 |
   | Held out, no shared words, 18 | 0 | 14 | 0 to 0.610 |
   | Held out, paraphrase, 8 | 7 | 8 | 0.886 to 1.000 |
   | Held out, exact, 5 | 5 | 5 | 1.000 to 0.900 |
   | Held out, latest of two, 4 | 2 | 4 | 0.546 to 1.000 |

   Two costs show. Find@5 on the held-out set is 0.886, under the 0.90 that G3 asks of the owner's own questions, so G3 stays open. For the 5 held-out questions the library cannot answer, Ask receives 26 passages instead of 4, so its answer depends more on the language model saying that it does not know. Raising the floor enough to stop that loses real answers: unanswerable questions reach 0.635 and real answers start at 0.410.

   **Answers.** `Evals/retrieval/answers/` holds a key for each answerable question, more questions the library cannot answer and 16 about dates. `AskAnswerEvalTests` asks them of the real language models, `score.py` counts the replies, and the replies to unanswerable questions were also read without knowing which search had run.

   | File in `answers/` | SHA-256 |
   |---|---|
   | `keys.jsonl` | `577c911c6d806488b10223da4208a4333a0a87be82ad28429bbf7a68ff2ac87e` |
   | `unanswerable-dev.jsonl` | `f72ec0b13a702169d24d19c952d6967f0209992a6af9411fe292502c77dfa328` |
   | `unanswerable-heldout.jsonl` | `f6bd0fa08e6cf6dc890f62cff66780f7287b5aa012b0067a21c24d1e0de07802` |
   | `dates.jsonl` | `83bfeba055f39106ce900d151adf84bcd1be54cbdb5b5af5fdcd9195cb44b809` |

   Word search, then words and meaning:

   | Questions | Qwen3.5-4B | Qwen3.5-9B |
   |---|---|---|
   | Right, development, 75 | 25, 65 | 18, 54 |
   | Right, held out, 35 | 17, 28 | 11, 22 |
   | Right, about dates, 12 | 6, 4 | 6, 6 |
   | Said it did not know, unanswerable, 65 | 59, 60 | 63, 64 |
   | First word, development, p50 | 246, 473 ms | 436, 839 ms |
   | First word, development, p95 | 1.3, 1.0 s | 2.3, 2.1 s |

   More passages did not make either model invent more. The 9B invented nothing. The 4B made one false claim in each search: a note's date given as the recital's, and a liability cap given as a solicitor's fee. Its other misses repeat something true that does not answer. 65 unanswerable questions show a change of about 9 points and no smaller one, and none wrong in 65 still allows a true rate of about 5%. Most of the 12 date questions name a wrong or unusual date on purpose. When the wrong days hold a word that matches, Ask stays with them and says that it found nothing.

   Speed on the M4 Max development Mac, with other builds running, so these are not certification numbers:

   | Measurement | Result |
   |---|---|
   | Search over 50,000 passages, two runs | p50 14.6 and 24.3 ms, p95 25.8 and 25.2 ms, first search 40 and 53 ms |
   | The same with a date range | p50 42 and 91 ms, p95 92 and 93 ms |
   | Vectors for 50,000 passages | 30.5 MB, beside 67.6 MB of text and word index |
   | Embedding one passage, in the engine alone | 9.7 and 17.8 ms, so about 8 to 15 minutes for 50,000 (an estimate) |
   | Indexing 6,000 short dictations in the app, Mac under load | 43 s, about 140 a second. Before indexing moved from background to utility priority it was 3 to 5 a second |
   | Library work per indexed passage | 0.33 ms |
   | Embedding one question | p50 28 and 50 ms, p95 30 and 104 ms |
   | First question with the model load and a full SHA-256 | 689 ms |
   | Memory | 335 MB loaded, 875 MB peak |
   | Wait for the GPU when dictation starts during indexing, 2 runs of 100 | p50 19 ms, p95 40 and 43 ms, longest 56 ms |

   The 20 ms p95 search budget is missed. The wait for the GPU is under the 300 ms drain limit, but it is not G0: dictation latency during indexing has not been measured and needs an idle Mac.

11. **Interface.** Library search shows word results at once. For a query that is only words, "Similar in meaning" follows under them with up to 8 items, one passage each, in the same kinds, folder and dates, without the items already listed. Quotes, minus, OR and filters ask for exact matches and get word search only. The Links tab lists up to 5 Related notes from stored vectors, so it needs no model to be loaded, leaves out notes already linked and is absent in As Of. Its floor is 0.55, chosen by reading the closest development notes; there is no measured accuracy for it. Settings › Models shows how much of the library is indexed and why it is paused. The window's subtitle, which VoiceOver reads, counts both lists ("2 results, 3 similar") and says "No exact matches, 3 similar" when only the second has rows, never "0 results" over rows.

## Acceptance

- Pair at least 150 questions by ID across known-item, current, history, change, multi-hop, aggregate, disambiguation, time-window, link-structure, edited-away-text and late-added-section strata. Fix tier, prompts, seed, context budget and corpus per comparison. Grade required regex groups, veto stale answers and retain evidence IDs. Reject skipped, missing or duplicate observations. Report paired wins/losses and exact two-sided McNemar diagnostics.
- G1 compares each default-on addition, including closed chunks, with plain BM25/vector hybrid plus recency. Require a paired one-sided 95% lower bound on strict accuracy difference ≥ −1 percentage point and no stratum down more than 3 points. Use seeded resampling of whole question pairs. G2 requires ≤2% stale current answers and ≥10 percentage points over hybrid on time-window questions. G3 requires Find@5 ≥0.90 and MRR ≥0.75 on Corpus R. Missing real evidence stays pending.
- Measure cold-cache retrieval overhead p95 ≤20 ms at 50,000 chunks. Separately run [G0](../../../docs/research/14-second-brain.md#92-the-dictationguard-and-gate-g0) before merge on M4 Max and before release on base hardware. Interleave at least 200 matched idle/load pairs per condition with 3 s and 6.5 s holds. Exercise saturated brain work, meeting notes prefill at ≥30k KV, Ask generation and post-pass summary. Require real work, one-sided 95% bootstrap upper bound on insertion p50 ratio ≤1.05, insertion p95 within the synthesis §7 headline budget (500 ms on Max/Pro), cleanup p95 ≤250 ms, background GPU step p99 ≤150 ms, drain ≤300 ms and zero database-lock waits. Record the applicable base-chip budget before certification.

12. **The first prototype.** `feature/add-context-retrieval` holds 30 commits cut from `c67bcb47a`, before the stored index, As of and Ask's use of them were written. Each was read against the current code. What still added something was brought forward with its cases; the rest stays on that branch.

   | Prototype work | Outcome |
   |---|---|
   | Time windows (`29dca540f`, `86822493a`, `96b329e43`, `cec9f82f8`) | The date grammar is in `AskQueryTerms`: a full date after "on", "during" or "from", French month names after "le", and "last month". Its refusal of any question with "when", "since" or "after" is not, because it would block ordinary questions such as when a person was met; those words stay search terms. An uncued or future date is not a window either, since it is more often the subject than the day of writing. |
   | Dates that are more than one day | One rule covers every date phrase, weekdays and "today" included. Since, after, before, until and till open the time from anywhere before the date ("since the meeting on March 8, 2026"); to, through, by, between, not, except, "or later", "onwards", a dash, or "and" with another date do so beside it. "To" and "up" after a verb ("talk to yesterday") do not. An open time names no single day, so with other words in the question every date is searched, the words of a full date stay search terms, and the evidence line says that every date was searched. The cost is a wider search for "after lunch on March 8, 2026". |
   | Questions that are only dates | The dates are the whole question, so the whole time is read: "since", "after" and "or later" run to now, "until", "by" and "up to" run from the beginning through that day, "before" stops the day before. Two dates are a start and an end only when to, until, through, a dash or "between ... and" joins them; "Monday and Friday" runs from the earlier to the later. "Monday to Friday" is the last such span that is over or ends today, and "last Friday" is one certain day. A day, month or year without the rest ("since December 1") is the latest one. If the words do not say, the newest items of every date are read. A busy time holds more than a prompt: half the places stay free for notes, meetings and messages, the line says "the newest 12 passages, not everything", and the model is told the same. |
   | Words that change a date | They never end ("apart from", "no later than", "the 7th", "and the day before"), so Halo does not read them. When one stands right beside a date or joins two, Halo searches every date and says so. Only the words beside the date count, because elsewhere they are the topic: "what did I not finish yesterday" and "how was my day yesterday" keep their day. One year written for two dates, a span of dates without a year that would run backwards, and three dates are not read either. A time that Halo has no date for ("last night", "two days ago", "12/1", "in March" beside other words) also searches every date and says so. A time of day beside a date reads the whole day and is not searched for. |
   | Open questions about a time | "What was I working on this Monday" has nothing to search for. When a date was read and only ordinary words of such questions are left (`openWords` in `AskQueryTerms`), Halo reads the whole time, newest first, with or without the search model. One other word keeps the search, and so does a word that follows "about", "on", "for" or "from" ("notes on work from last week"), or a weekday or calendar date after "for" ("the plan for Friday"). A topic that finds nothing is never answered with the rest of its day. Words that people do write, such as "decide", "task" and "meeting", are searched for. "Lately", "recently", "these days" or no time at all reads the newest of everything, and the line says when that is not everything; without a time the question must also ask about the owner's own doings or for news ("what's new"), so "help", "I think so" and "what can I ask" do not. What may still be ahead is searched for at every date when its own day has no match: a "plan" word, "have to" or "need to" with a time that reaches past now, or with no time ("the plan for today", "what are my plans"). "Bring me up to speed on", "catch me up on", "fill me in on" and "run me through" mean "summarize". |
   | Known limits of dates | "This week and last" and "last week and this one" read one week; with a topic they search every date. Rare wordings still read only the named time, and the line names it: "back to", "around", "outside", "ahead of", "leaving out" or "save for" beside yesterday or last week, "from Monday for three days", "everything except the calls on Monday", "yesterday's call and the one the day before", "last month versus now". "The day before yesterday" reads everything up to that day. Also rare: a date joined to a weekend or a bare day number ("yesterday and on the 2nd") reads the first, and a bare day number elsewhere in the question is not read; other words for leaving a day out, for a bound or for a tolerance beside "yesterday" and "today"; "every single Tuesday"; a short weekday name joined to a full one ("from Monday to Wed"); "from today backwards"; lists and short spans of calendar dates ("March 8, 9 and 10", "8-10 March 2026") can read one day; "since Christmas" searches every date and the line names no date; "either yesterday or today" searches for "either" and can find nothing. |
   | A last month that is not a date | "The last month of", "first and last month" and "our last month" name no window, and a weekday before a full date belongs to it. |
   | A date that finds nothing | Halo may misread a date, and one weak match is enough to look like an answer. A question narrowed by a date Halo read runs again without it when nothing matched. When no word matched in those dates and a passage from another date is more than the Ask margin (0.15) closer in meaning than any of theirs, the model gets both: first the passages from the asked dates, then the closer ones, which always keep at least one place. The line then says "Only weak matches in" those dates, because something always lies a little near and may still be the answer. The evidence line names the days searched and says when the passages are from other dates, and the model is told the same. `ask_reply.evidence_dates` (in v41) keeps this for a reopened chat. As of and dates without words do not widen. |
   | A wrong date that holds a matching word | Follow-up: Ask stays with the dates of the question, and the line names them. |
   | Real ranges | Follow-up: "since Monday" should mean Monday until today. Today a question with other words searches every date and says so. |

   Known limits of indexing: while it runs, a waiting summary can start up to 120 s late, and admission does not count the memory that MLX keeps in its cache (older than this change).
   | Skipped midnight (`0e68b91e7`) | The Lens code it fixed is gone. Ask's relative days had the same fault and are fixed. |
   | French As of (`d7be3591c`, `1c1e7a8be`) | Not brought. As of is read in English only. |
   | Retained passages and lexical evidence (`9e11cbd66`, `2e3da7c4d`, `26a5fdec2`, `0356d311f`, `e9ccad248`) | Replaced by the stored index, which reads the real library; the prototype read a list of fixture notes. Its history cases now run against the index in `RetrievalHistoryTests`. |
   | Ranking (`46aed4e3f`, `9b53f8d5e`) | `plain-hybrid-ranking-v1.json` is kept as the G1 comparator. Its 0.3 recency rule was measured and lost (decision 6). The 256 and 768 dimension ranker is replaced by decision 7. |
   | Embedding engine (`5c84fcc96` to `4ed88049d`) | Written for EmbeddingGemma through MLXEmbedders, which Halo does not link. Qwen3 uses the loader's existing verified, bounded reads (decision 8). |
   | Scheduling (`1c940aba0`, `28645e6fd`, `6202813e8`) | Replaced by `ModelManager.embed`. A vector depends only on its text, so work that waited out a dictation is still right and is not thrown away. Its memory warning case is in `EmbeddingTests`. |
   | Symbol checks (`ac87122b2`, `d496f951e`) | Smoke check 15 now reads the Debug images of both services and rejects the database key functions. `make smoke` runs its fixtures first. |
   | Scoring and synthetic entry (`ea85a6977`, `101d00cc4`, `702c40106`) | Replaced by `paired.py` and `workflow_guard.py`, written later for the same gates. |

   The prototype has no migration, so nothing was renumbered.

## Risks / Trade-offs

- Incomplete backfill → lexical results remain usable, with visible progress and cancellation.
- Missing evidence or semantic regression → keep affected defaults off and record failures by tier.
- Missing historical spans → expose only provable retained dates and versions. Never substitute the note's original date for a later section.

## Migration Plan

Bind the next available migration to the integrated predecessor after row 17. Verify the complete immutable prefix and existing library reopen, then add rebuildable retrieval tables and register purge handling before scheduling work. Keep lexical reads operational, enable qualified features progressively and roll back by disabling retrieval additions, cancelling workers and rebuilding derivatives from eligible sources. Preserve journal history and migration receipts.
