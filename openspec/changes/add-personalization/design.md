# Design: add-personalization

## Context

What exists on develop (8ef2f67) that this change builds on:

- `HaloPlatform`: `DictationController` (key-down `beginSession` starts the capture, the speech session and `session.targetRead`, one `InsertionTarget.capture` per session; `deliver` inserts the trimmed transcript through `TextInserter`, which runs `TerminalText.shape` for terminals; `DictationController.doneLine(...)` is the pure builder of the `dictation done` line), `AccessibilityClient` (one AX queue, a global messaging timeout of 0.25 s set on the system-wide element, `ElementToken`s in a map of at most 32 entries that evicts the oldest, `focusedTarget`, `write`, `readBack`, `readRole`), `DictationShortcuts` and `ShortcutAction` (KeyboardShortcuts 3.1.0, confined to this package by guard 11), `DictationHistorySink` (`transcribed(id, DictationHistoryText)`), `LastTranscript` and `replaceLastTranscript(id:text:)`.
- `HaloCore`: the speech contract (`SpeechSessionRequest`, `Transcript`, `SpeechServiceStatus`, `HaloSpeechServiceXPC` with JSON payloads, implemented by `SpeechServiceResponder` in HaloML and by `RecordingSpeechResponder` in the HaloCore tests), `SpeechServiceClient`, `ModelRegistry` (`all` is Ultra, s1-mini and Parakeet v2; `onboarding` is Ultra and s1-mini), `ModelVerifier`.
- `HaloML` (`HaloSpeechEngine`): `ParakeetBackend` (`FluidAudioRunner.transcribe` returns text only; `makeSlidingSession(language:)` creates the `SlidingWindowAsrManager`, loads models and starts streaming), `DictationSession` (batch up to 240,000 samples, then a sliding session), `AneScheduler` (`dictationFinal` first), `SpeechLibraryLogging` (FluidAudio at `.warning`, unified log only).
- `HaloData`: schema v1 to v3, `ChangeJournal` (note-only `undo`, `change_field.object_kind`, `change_set.author` `owner` or `agent` with a `turnID`, message templates), dictation history (`dictation` row with `raw_text`, `cleaned_text`, `previous_text`; `setAIEditUndone`, `retryDictation` keeps the current raw text as the previous one, `restorePreviousTranscript` swaps them).
- `HaloUI` and `App/`: `HaloUI` has no package dependencies (its CLAUDE.md); the App maps store and model data into HaloUI states (`App/Settings/SettingsPanes.swift`). The Settings window (`NSTabViewController`, 600 by 620, not resizable, toolbar tabs: General, Dictation, Always-on, Models, Privacy, Advanced, About; each pane a grouped form that owns its scroll view), the Dictations list and detail (`DictationDetailView`, `DictationsViewState`, `DictationsActions`; `DictationsModel` with Retry, first transcription of a recovered dictation, Restore previous and Undo AI edit), `FloatingBarNotice`, the onboarding plate's ledger and `DownloadChoice` (both iterate `ModelRegistry.all`), `App/WindowSnapshot.swift` (102 entries, 204 PNGs).

What is in flight and matters here: `feature/add-dictation-cleanup` (row 11) adds `HaloCore/Cleanup/` (`CleanupPipeline.run`, a nonisolated `async` function; `CleanupGuard`, `CasingPass`, `CaretContext` of 16 UTF-16 units before and 8 after), `HaloPlatform/Cleanup/` (`DictationCleanup.run`, `CleanedTranscript.historyFields`), the `session.caretRead` task beside `session.targetRead`, the Retry path calling `DictationCleanup.run`, and its D1 says row 12 adds snap and the glossary lock inside `CleanupPipeline` (app side). Its D11 hands per-app Styles to row 12 (see Open question 1). Its HaloCore CLAUDE.md says "No glossary, screen text or caret context crosses XPC".

Sources: synthesis D3, D8, D17, D18, D31, sections 2.2 (step 1 and 3), 2.8 (context), 2.9 (Settings), 3 (conflict rows "Auto-learn by AX observer" and "Dictionary to cleanup LLM"), 4.5, 4.7, 7, 8, section 10 rows 12 and 19; gap-dictation-personalization-context TL;DR and sections 3.3 to 9, 11 and 12; gap-multilingual-v1-scope TL;DR item 4, matrix and Q3; gap-cleanup-model-hot-path sections 8 and 9 (why no glossary to s1-mini); gap-real-audio-meeting-quality A1 and A2 (boosting over-firing); gap-whole-stack-budget-min-hardware line for the CTC spotter (97 MB, only with a dictionary); gap-macos-27-3-permission-model sections 4, 7 and 12.2 (per-target trust, no background AX); 01-wispr-flow sections 3.9, 3.10, 7 and 11; 02-dictation-competitors (competitor import, VoiceInk auto-learn studied only, GPL); DESIGN.md Settings and the decision log; the lead brief for this change and the wave notes (binding).

## Goals and non-goals

Goals: names and terms the user cares about come out right more often than with Wispr Flow, measurably (at least 64% spoken-name recall with snap on the Earnings-22 contextual dev split, against 48.6% without); nothing the user did not say is inserted more often than today (snap adds no change to ordinary speech; boosting at `cbw 1` only); every replacement is visible and undoable, by mouse, keyboard and VoiceOver; learning needs no background observer and never happens silently; the dictionary and snippets are fully editable in Settings with Undo, and import from other tools works; nothing is read off the screen that is not used in that same dictation, and nothing read is kept unless it ends up in the dictated text.

Non-goals: see proposal "Out of scope".

## Decisions

### D1. Where each pass runs, and the order

| Pass | Process | Why |
|---|---|---|
| CTC rescoring with the per-dictation vocabulary | `HaloSpeech.xpc` (`HaloSpeechEngine`) | Needs the audio and the token timings, which live in the service; synthesis 2.2 step 3 |
| Revert of tombstoned CTC replacements | `Halo.app` | Tombstones live in `HaloData`, opened only by the app |
| Common-word answers (D5), snap 1, snippet trigger detection, snap 2 and the glossary lock (model route), snippet expansion | `Halo.app` (`HaloCore` passes, called from `HaloPlatform`) | Pure Swift; the glossary and screen names stay in the app; the only personalization payload that crosses XPC is the boost vocabulary (D6, D21) |
| Context read (screen names, auto-learn B) | `Halo.app` | The app owns AX (CLAUDE.md section 3 macOS integration) |

One dictation, in order (synthesis 2.2 step 3; gap-dictation-personalization-context section 8.1):

1. Key-down: the existing target read, then (in the same AX queue job) the context read (D8). After the capture has started, on the main actor, screen names are extracted (D9) and the session glossary (D3) is the app glossary plus these names; the boost vocabulary (D6) goes to the service with `setVocabulary` while the user speaks.
2. Key-up: Ultra batch or sliding finish, then CTC rescoring when a vocabulary arrived and boosting is ready (D6). The transcript carries `boostReplacements`.
3. App, on the main actor: revert any CTC replacement whose (span, term) pair is tombstoned (D10); look up the common-word answers for the transcript's distinct words (D5); snap 1.
4. Snippet trigger detection on the snapped text (D14). When the whole dictation is one trigger, steps 5 and 6 are skipped and the expansion is the final text.
5. Cleanup. On develop today this is the identity. After row 11 merges it is `DictationCleanup.run` on the snapped text; on the model route, snap 2 and the glossary lock run inside `CleanupPipeline` before the guard returns (D7, D21). There is no snap 2 outside the model route: the research runs it only to restore canonical forms that the model rewrote (gap section 4), and the rule route and casing never change a term's spelling except casing, which step 6 protects.
6. Casing and spacing (row 11, after the merge) with the glossary's words protected (D7).
7. Snippet expansion on the final text (D14), then insertion through `TextInserter` as today.
8. History receives the raw text (the snapped text before cleanup, with its snippets expanded; D23), the final text and the replacement log (D10); the session's last-insertion record for B is kept in memory (D12); counts are logged (D18).

Snap runs whether cleanup is on or off: the dictionary is the user's spelling, not an AI edit. With an empty dictionary, no screen names and no snippets, every step from 3 to 7 returns its input unchanged, no common-word lookup is made and the service gets no vocabulary.

### D2. Data model: `Migrations/v4-personalization.sql`

The next migration after develop's `v3` (wave notes: a parallel change may also take the next number; the lead renumbers at merge). Registered as `v4`, file named by feature, SHA-256 pinned in `LocalStore` and `MigrationTests` like v1 to v3. Earlier files are not edited.

```sql
-- personalization
CREATE TABLE dictionary_entry (
  id TEXT PRIMARY KEY NOT NULL,
  term TEXT NOT NULL CHECK (length(term) BETWEEN 1 AND 60),
  folded TEXT NOT NULL UNIQUE CHECK (length(folded) > 0),
  source TEXT NOT NULL CHECK (source IN ('manual', 'learned', 'imported')),
  starred INTEGER NOT NULL DEFAULT 0,
  created_at TEXT NOT NULL,
  last_used_at TEXT,
  hit_count INTEGER NOT NULL DEFAULT 0
);

CREATE TABLE dictionary_alias (
  id TEXT PRIMARY KEY NOT NULL,
  entry_id TEXT NOT NULL REFERENCES dictionary_entry(id) ON DELETE CASCADE,
  text TEXT NOT NULL CHECK (length(text) BETWEEN 1 AND 60),
  folded TEXT NOT NULL CHECK (length(folded) > 0),
  source TEXT NOT NULL CHECK (source IN ('manual', 'learned', 'imported')),
  learned_via TEXT CHECK (learned_via IN ('correction', 'field', 'teach')),
  count INTEGER NOT NULL DEFAULT 1,
  last_seen_at TEXT NOT NULL
);
CREATE UNIQUE INDEX dictionary_alias_entry_folded ON dictionary_alias (entry_id, folded);

CREATE TABLE vocabulary_tombstone (
  id TEXT PRIMARY KEY NOT NULL,
  span_folded TEXT NOT NULL,
  term_folded TEXT NOT NULL,
  created_at TEXT NOT NULL
);
CREATE UNIQUE INDEX vocabulary_tombstone_pair ON vocabulary_tombstone (span_folded, term_folded);

CREATE TABLE learn_candidate (
  id TEXT PRIMARY KEY NOT NULL,
  wrong_folded TEXT NOT NULL,
  wrong_text TEXT NOT NULL,
  right_text TEXT NOT NULL,
  count INTEGER NOT NULL DEFAULT 1,
  first_seen_at TEXT NOT NULL,
  last_seen_at TEXT NOT NULL,
  dismissed INTEGER NOT NULL DEFAULT 0
);
CREATE UNIQUE INDEX learn_candidate_pair ON learn_candidate (wrong_folded, right_text);

CREATE TABLE snippet (
  id TEXT PRIMARY KEY NOT NULL,
  trigger_phrase TEXT NOT NULL CHECK (length(trigger_phrase) BETWEEN 1 AND 60),
  folded TEXT NOT NULL UNIQUE CHECK (length(folded) > 0),
  expansion TEXT NOT NULL CHECK (length(expansion) BETWEEN 1 AND 4000),
  created_at TEXT NOT NULL,
  updated_at TEXT NOT NULL,
  use_count INTEGER NOT NULL DEFAULT 0
);

CREATE TABLE dictation_replacement (
  dictation_id TEXT NOT NULL REFERENCES dictation(id) ON DELETE CASCADE,
  ordinal INTEGER NOT NULL,
  original TEXT NOT NULL,
  replacement TEXT NOT NULL,
  occurrence INTEGER NOT NULL,
  kind TEXT NOT NULL CHECK (kind IN ('ctc', 'exact', 'alias', 'fuzzy', 'snippet')),
  source TEXT NOT NULL CHECK (source IN ('dictionary', 'screen', 'learned', 'snippet')),
  note TEXT CHECK (note IN ('clipboardMissing')),
  undone INTEGER NOT NULL DEFAULT 0,
  PRIMARY KEY (dictation_id, ordinal)
);

ALTER TABLE dictation ADD COLUMN corrected_text TEXT;
```

`TRIGGER` is an SQL keyword, so the snippet's trigger column is `trigger_phrase`; `RIGHT` is one too, so a candidate's sides are `wrong_text` and `right_text`. Limits follow Wispr's documented ones (01-wispr-flow 3.9, 3.10): 60 characters per term, alias and trigger; 4,000 characters per expansion. There is no total cap on entries; the per-dictation boost vocabulary is capped (D6) and snap uses an index (D5).

**Keys.** `dictionary_entry.folded` and `dictionary_alias.folded` hold `TermFold.key` (D4), which is never empty: the match fold for a Latin term, and a Unicode case fold for any other script. So "pgvector" and "PG Vector" are one entry, two different Cyrillic names are two entries, and "Иван" and "иван" are one. `snippet.folded` holds `SnippetFold.key` (D14), which keeps every script. A term or trigger whose key would be empty (punctuation only) is refused before it reaches the store ("A word needs at least one letter or digit."). There is no language column: no UI, import or learn path would set it, and a later multilingual change can add one with a migration.

`vocabulary_tombstone` and `learn_candidate` have an `id` so the journal can restore them like any other row (D16, Clear Learned Words and Delete All Words). `dictionary_alias.learned_via` records how a learned alias was learned, for the Learned filter (D12, D16). `dictation_replacement.note` marks a snippet whose `{clipboard}` had no text (D14). `dictation_replacement` and `corrected_text` go with their dictation on delete, retention and crypto-shred (the cascade and the existing sweep; the standing purge and derived-data tests list the new tables, add-change-journal).

The shown text of a dictation becomes `corrected_text ?? (ai_edit_undone ? raw_text : cleaned_text)` in `DictationRecord.shownText` (D23 says how Retry, Restore and Undo AI edit treat it). v1's `dictation_fts` is an external-content FTS5 table over `raw_text` and `cleaned_text`, and FTS5 cannot add a column, so the same migration drops its three triggers and the table, recreates it with `raw_text`, `cleaned_text` and `corrected_text` (same `content='dictation'`, `content_rowid='rowid'`, `tokenize='unicode61'`), turns `secure-delete` on again, recreates the insert, delete and update triggers with the third column, and runs `INSERT INTO dictation_fts(dictation_fts) VALUES('rebuild')`. Search therefore finds the corrected words. `add-library-views` searches through this table too; the lead checks the merged query still names only existing columns (D21).

Use names on screen and the context read never write to any table themselves; a screen name reaches the store only as words in a dictation's text and its replacement row, or when the user adds it (D9, D10, D13).

`learn_candidate` and `vocabulary_tombstone` hold words the user typed or removed; they are user data in the encrypted store, never logged, removed (undoably) by Clear Learned Words and by Delete All Words (D16).

### D3. The glossary snapshot and the hot path

`Glossary` (`HaloCore/Personalization/Glossary.swift`) is an immutable `Sendable` struct: entries (canonical term, key, match fold, ASCII fold, source `dictionary` or `screen`, starred, last use, aliases with their folds, sources and `learned_via`), the tombstone set and a candidate index (D5). The app keeps one `AppGlossary` value built from the store: `PersonalizationStore` (App, an actor over `LocalStore`) rebuilds it after every committed dictionary, alias or tombstone change and at open, off the main actor, and publishes it to the controller through a `@MainActor` setter, which also looks up the common-word answers for the glossary's own term words (D5) so no dictation pays for them. A session copies the current value at key-down and merges this session's screen names (`Glossary.adding(screenNames:)`, source `screen`). The controller never locks or awaits the store on the hot path (lead brief pitfall: "keep an immutable snapshot handed to the speech service per session rather than a lock"). Screen names live only in the session's glossary and are dropped with the session (D8).

The hit counts and `last_used_at` of entries that matched (exact, alias, fuzzy or CTC) are written by `PersonalizationStore` after `settled`, off the hot path, without a change set (usage is not an edit).

### D4. Folding

`TermFold` (`HaloCore`), three functions, all pure and tested:

- `match(_:)`: Unicode NFKD, strip combining marks, lowercase (`en_US_POSIX`), keep Latin letters (`a` to `z` after decomposition, plus `ß` to `ss`, `æ` to `ae`, `ø` to `o`, `ł` to `l`, `đ` to `d`, `þ` to `th`) and digits, drop everything else including spaces and hyphens. "Joaquín", "joaquin" and "Joa quin" all fold to `joaquin`; "PG vector" and "pgvector" to `pgvector`; "tRPC" and "T R P C" to `trpc`. A term with a letter outside the Latin script (Cyrillic, CJK) has no match fold: it is stored and listed but never snapped or boosted (gap-dictation-personalization-context section 4 "Scripts"; multilingual Q3).
- `key(_:)`: the uniqueness key. `match(term)` when every letter of the term is Latin; otherwise NFKC, Unicode lowercase, combining marks stripped, whitespace and hyphens removed. Empty only for a term with no letter or digit, which is refused.
- `ascii(_:)`: the same decomposition and mappings as `match`, but keeping case, spaces and the characters the CTC tokenizer has (ASCII letters, digits, space, apostrophe, hyphen). "Joaquín Núñez" becomes "Joaquin Nunez". Used only for the boost vocabulary (D6): the spotter has 0 non-ASCII tokens (multilingual TL;DR item 4).

Folding is for matching and uniqueness only. The text Halo inserts always carries the canonical spelling with its accents (lead brief pitfall: "ASCII folding must not damage French or German terms in output").

### D5. Snap

`SnapPass.apply(_ text: String, glossary: Glossary, commonWords: CommonWords) -> SnapResult` (`HaloCore/Personalization/SnapPass.swift`), the research's rules (gap-dictation-personalization-context section 4), reimplemented in Swift; the Python prototype is gone and only its written rules and measured results survive.

1. **Tokens.** Words are maximal runs of letters, digits, apostrophes and inner hyphens; a run of two or more single letters separated by spaces is one token ("T R P C"). Candidate spans are 1 to 3 consecutive tokens joined only by spaces or hyphens. A trailing possessive `'s` (or `’s`) is set aside and carried over to the replacement.
2. **Score** each span against the entries the index proposes:
   - `exact`: `TermFold.match(span) == entry.matchFold`;
   - `alias`: the span's match fold equals a stored alias fold of the entry;
   - `fuzzy`: `max(ortho, 0.9 * phon)` where `ortho` is the normalized Levenshtein ratio of the folds (`1 - distance / max(length)`) and `phon` is the Jaro-Winkler similarity of the two Metaphone keys, counted only when `ortho >= 0.5`; a length ratio of the folds outside 0.6 to 1.6 rejects the pair.
3. **Accept:**
   - `exact`: always, except that a span written all lowercase that is a common word is never re-cased into a term ("sentry", "halo"), and a term that is itself a common word (Linear, Notion) is re-cased only when the span already has a capital letter and is not the first word of a sentence.
   - `alias` with source `manual` or `imported`: on any word-bounded match, common word or not. The user typed that pair on purpose; the developer corrections people actually enter ("sequel" to "SQL", "get hub" to "GitHub", 01-wispr-flow 3.9) are common words, and refusing them would silently ignore a row the pane shows. The Dictionary pane says so when such an alias is saved (D16).
   - `alias` with source `learned`: always, unless the span is a lowercase common word (the research's guard against learned false positives).
   - `fuzzy`: score at least 0.86 for dictionary entries and 0.75 for screen names, and never when the span or the term is a common word, never when the span absorbs a neighbouring common word (every word of a multi-word span must match a word of the term in order), never when a one-word span would become a multi-word term ("first name to full name"), and every word of a multi-word match must look like a name part (capitalized in the term, not a common word).
   - Never across a tombstoned pair (`span fold`, `term fold`).
4. **Resolve overlaps** greedily: higher score first, then longer span, then dictionary over screen; one replacement per span.
5. **Output:** the new text and the log, one `Replacement` per change: `original`, `replacement`, `kind` (`exact`, `alias`, `fuzzy`), `source` (`dictionary`, `screen`, `learned` when the alias is learned), `score`. An `exact` match whose text is already byte-equal to the canonical form is not a replacement and is not logged.

**Common words.** `CommonWords` is a `Sendable` value in `HaloCore`, not a protocol: `CommonWords(notCommon: Set<String>)` holds the lowercased words known not to be common, and `isCommon(_:)` is true for every other word, so a word nobody looked up counts as common and snap refuses more, never less. The passes (`SnapPass`, `ScreenNames`, `LearnRules`, and `CleanupPipeline`'s snap 2 after the merge) take this value, so they stay nonisolated and can run anywhere, including inside the nonisolated `CleanupPipeline.run`. A protocol with a `@MainActor` conformance does not compile under Swift 6 (the reviewers type-checked both the plain and the isolated conformance with Swift 6.2), and a nonisolated wrapper around `NSSpellChecker` would rely on thread safety that its header does not state.

The live source is `SpellCheckerCommonWords` (`HaloPlatform`, `@MainActor final class`): `answers(for words: some Sequence<String>, language:) -> CommonWords` asks `NSSpellChecker` whether each lowercased word is correctly spelled in that language (English when the language has no checker), with a memo per language that lives for the app's run. Each call makes at most 64 new lookups; words past the cap stay unknown and so count as common. Calls happen on the main actor at three places, none on the hotkey path: when a glossary is published (its term words, D3), after the context read at key-down once the capture has started (the screen-name candidates, D9), and in `deliver` before snap 1 (the transcript's distinct words). The research measured about 0.15 ms per uncached word, so the cap bounds a dictation's main-actor time to about 10 ms, and the memo makes repeat words free; the opt-in harness records the first-lookup cost and the per-dictation time (D20), and the `snap` signpost covers it. The cleanup model's output words that were not in the transcript count as common for snap 2, which only blocks fuzzy matches on words the model invented.

The research used wordfreq's zipf of 3.3 or more, whose data is CC-BY-SA-4.0 and cannot ship; it named `NSSpellChecker` as the replacement (section 4 "Word lists", section 10). A spell checker's word list is wider than "common", which only makes snap more conservative. The D20 gate is scored in `HaloPlatformTests` with this same `SpellCheckerCommonWords`, so the gate covers the substitution.

**Index.** At glossary build, each entry is put in buckets by folded length (rounded into the 0.6 to 1.6 window) and by the first letter of its fold and of its Metaphone key; a span looks up only the buckets its own length and first letters allow, then scores those entries. Exact and alias lookups are dictionary lookups by fold. The research measured 93 ms per dictation for brute force with 1,000 terms in Python and asked for an index (section 3.5, Open question 3); the opt-in harness (D20) records the Swift p50 with 1,000 terms on the M4 Max, with a target of 1 ms. No wall-clock assertion runs in `swift test` or `make test`.

**Metaphone.** A plain original-Metaphone implementation in Swift (public-domain algorithm, Lawrence Philips 1990; no code copied from jellyfish, which is MIT anyway), with tests on the research's examples ("Shivon" and "Siobhan" keys differ, which is why aliases matter).

### D6. CTC keyword boosting in `HaloSpeech.xpc`

**Model.** `ModelRegistry.parakeetCtc110m` (`FluidInference/parakeet-ctc-110m-coreml`, revision `accdafd8cf8a2ff1cabe3c11e54416b405d409aa`, CC-BY-4.0, 12 files, 102,802,455 bytes; the list is in "Dependency pins"). Only the files `CtcModels.loadDirect(from:)` and the boosting tokenizer read: `MelSpectrogram.mlmodelc/`, `AudioEncoder.mlmodelc/`, `vocab.json`, `tokenizer.json`. It joins `ModelRegistry.all` (so Settings › Models lists it, with its attribution in About) and a new `ModelRegistry.personalization = [parakeetCtc110m]`, and not `onboarding`. It is downloaded through the existing store, when the user downloads it from the Dictionary pane or Models (D16); boosting never downloads by itself.

**Onboarding stays as it is.** The onboarding plate's ledger, its readiness meters and onboarding's `DownloadChoice` iterate `ModelRegistry.all` today, so adding the model to `all` alone would put a "Word boosting" row on a first-run plate for a user with no dictionary. Those three places iterate `all` without `personalization` instead; Settings › Models keeps `all`. `HardwareModelTiers.defaultSelection` never selects it. `OnboardingModelTests` asserts the ledger has no CTC row, and the existing onboarding snapshot entries do not change. The Dictionary pane is the main download path.

**Load policy.** The service loads it with `CtcModels.loadDirect` (encoder `.cpuAndNeuralEngine`, mel `.cpuOnly`, FluidAudio's own defaults, never the GPU; synthesis D3) after `ModelVerifier.verify` against the registry, and only while the app says the user has a dictionary: a new one-way `prepareBoosting(enabled: Bool)` XPC call. The app sends it at launch, after every glossary rebuild that changes "has at least one boostable term", on the service's reconnect, and when the `ResourceCoordinator` readiness of `parakeetCtc110m` becomes ready while a boostable term exists (the user pressed Download in the Dictionary pane: boosting starts without a relaunch). Disabled unloads it (about 98 MB, gap-whole-stack-budget-min-hardware). `SpeechServiceStatus` gains `boosting: SpeechEngineState` (`notInstalled`, `loading`, `ready`, `failed`), decoded with a default of `notInstalled` so an older payload still decodes. The service caches one `CtcTokenizer` (loaded with the models from the same verified directory) to pre-tokenize terms.

**Vocabulary.** `BoostVocabulary.make(glossary:language:) -> [BoostTerm]` (`HaloCore`): empty unless the dictation language is English (the spotter is English only; multilingual Q3 says skip boosting for non-English dictations) and the glossary has at least one dictionary entry (not only screen names) with an ASCII fold of at least 3 characters (FluidAudio's `minTermLength`). The model is loaded only while the user has a dictionary (load policy above, gap-whole-stack-budget-min-hardware), so a session with names on screen and an empty dictionary gets snap only. Order: this session's screen names, then starred entries, then entries by `last_used_at` descending, then the rest; at most 50 terms (section 5 "capped at about 50"). Each `BoostTerm` is `text` (the ASCII fold of the canonical term) and `aliases` (ASCII folds of learned and manual aliases, at most 8). Canonical spellings and accents stay in the app; snap restores them (section 5, recommended composition item 2). An `exact` snap of the CTC output to the canonical term is not logged as a second replacement.

**Contract.** `BoostVocabularyRequest { sessionID, terms: [BoostTerm] }` (`SpeechJSONMessage`) through a new one-way `setVocabulary(_ request: Data)`. The app sends it once both the session glossary is complete (after the context read, typically within 100 ms of key-down) and `beginSession` has replied (so the service knows the session id; one-way messages on one connection arrive in order), and never after the key-up. A vocabulary for an unknown or finishing session is ignored. The service builds `CustomVocabularyContext(terms:)` with pre-tokenized `ctcTokenIds` from the cached tokenizer and a `VocabularyBoostingSession(vocabulary:ctcModels:thresholds: .init(cbw: 1, minSimilarity: 0.6))` in the background, attached to the open session. At FluidAudio 0.18.5, `VocabularyBoostingSession.init` still calls `VocabularyRescorer.create(..., ctcModelDirectory:)`, which loads the 360,106-byte `tokenizer.json` again for every session; the cached tokenizer only saves the session's own term tokenizing. That cost is unmeasured, so the `boost ready terms= ms=` line and the opt-in harness record the session build time. Building it must not delay `finish`: if it is not ready when `finish` starts, `finish` awaits it for at most 30 ms, then transcribes without boosting and logs `boost skipped reason=late`.

**Batch.** `ParakeetRunner.transcribe` returns `ParakeetPass { text, tokenTimings }` (FluidAudio's `ASRResult.tokenTimings`). With a boosting session, `DictationSession.finish` calls `boosting.rescore(text:tokenTimings:audioSamples:)` on the same buffered samples, inside the same `AneScheduler` `dictationFinal` slot as the decode, so nothing else lands on the ANE between them.

**Sliding.** `makeSlidingSession(language:boost:)` gains an optional boost context (the vocabulary, the CTC models and the thresholds); when it is given, the runner calls `SlidingWindowAsrManager.configureVocabularyBoosting(vocabulary:ctcModels:thresholds:)` between `loadModels` and `startStreaming`. At promotion the session passes the boost context when the boosting session is ready; a vocabulary that is not ready at promotion is not applied to that session (it arrives within about 100 ms of key-down and promotion happens after 15 s, so this is rare; logged as `boost skipped reason=late`). FluidAudio 0.18.5's `transcriptionUpdates` yields `SlidingWindowTranscriptionUpdate` values with public `ctcReplacements: [VocabularyRescorer.RescoringResult]?` (only `finish()` returns a bare string), so `FluidAudioSlidingSession` subscribes to the updates, collects the `ctcReplacements` where `shouldReplace` from confirmed updates, and returns them with the final text. Sliding dictations therefore report `boostReplacements` like batch ones.

**Result.** `Transcript` gains `boostReplacements: [BoostReplacement]?` (`original`, `replacement`, taken from the rescoring results where `shouldReplace`), decoded with `decodeIfPresent`. **Failure.** Rescoring failure returns nil inside FluidAudio and the plain transcript is used ("boosting must never break transcription").

**Privacy.** Terms cross XPC app to service; transcript text already crosses service to app (CLAUDE.md section 8). The per-dictation boost vocabulary (ASCII-folded terms only) is the one personalization payload that crosses to `HaloSpeech.xpc`; the cleanup request carries no glossary, screen text or caret text (D7, D21). Neither process logs a term. FluidAudio logs one warning that interpolates a term (`Vocabulary term '…' produced no CTC tokens; dropped`), through `os.Logger` with default (private) interpolation, so the unified log shows `<private>`; the app also drops any term whose ASCII fold is empty before sending, so that line should never fire. The service's own logs are counts only (D18).

**Why not library defaults:** they wrote 15 to 19 unspoken terms on the thread set and changed 7% of ordinary AMI utterances; `cbw 1, minSimilarity 0.6` changed 1.4% (section 5; real-audio A2). Synthesis 2.2 step 3 and 4.5 fix `cbw 1, minSimilarity 0.6`. The `Thresholds` doc at the pinned tag recommends `cbw 0, minSimilarity 0.7` for dictation (FluidAudio #967); the synthesis value stays, and the opt-in harness measures that setting too so the lead can compare (D20).

### D7. The glossary lock and protected casing

`GlossaryLock.check(input: String, output: String, glossary: Glossary) -> Bool` (`HaloCore`): true (trip) when a glossary term whose fold appears as a span in `input` (the snapped text the model received) has no matching span in `output` after snap 2. It is a new `CleanupGuardTrip.glossaryLock`, checked inside `CleanupPipeline` after snap 2 and before the existing guard returns its result, only on the model route (rules never drop words). Snap 2 runs only there, on the model's output. On a trip, the pipeline uses the rule pre-pass output of the snapped text, as for every other trip (row 11 D4). `CasingPass.apply` gains `protected: Set<String>` (the folds of the session's glossary terms) and never lowercases a word whose fold is in the set (gap-dictation-personalization-context section 7, "is in the glossary"). Both are edits to row 11's files and are made when those files are in the tree (D21). The cleanup model's request is unchanged: `CleanupModelRequest` keeps exactly `text`, `control` and `deadlineMilliseconds`, and a `HaloCore` test fails if a field is added (CLAUDE.md section 3: never give the cleanup model a glossary).

### D8. The one context read

`AccessibilityClient` gains `contextRead(token: ElementToken, window: ElementToken?, options: ContextReadOptions) async -> ContextRead`. It runs as one job on the AX queue right after the target read, with `AXUIElementCopyMultipleAttributeValues` where possible, and a total budget of 60 ms for everything beyond the caret window.

**Budget.** AX calls are synchronous IPC, so a budget can only stop between calls; one slow call in an Electron app could otherwise hold the queue for the global 0.25 s timeout. So, on every element the read touches (the target, the window and each element of the thread walk), the client first calls `AXUIElementSetMessagingTimeout(element, max(remaining budget, 10 ms))`, and when the read ends it sets the target and window elements back to 0 (the global timeout) so insertion's later calls are unchanged. A call that times out ends the read; what was read by then is used.

**Walker.** The walk, the budget, the allowlist, the element and character caps and the range clamping live in a pure `ContextReadWalker` (`HaloPlatform`) that works on a small node protocol (children, role, value, title, string for a range) and takes the injected `AXReaderClock`. The live client is a thin adapter from `AXUIElement` to that protocol. The walk holds raw `AXUIElement` values locally and never mints `ElementToken`s, so it cannot evict the session's target or window from the 32-entry token map.

`ContextRead` (memory only, never logged, stored or sent over XPC):
- `caret: CaretContext?`: 16 UTF-16 units before and 8 after the caret (row 11's contract, so row 11's `caretContext(token:)` becomes a projection of this read after the merge, D21);
- `around: String?`: at most 1,500 units before and 500 after the caret (gap section 6.2: about 2,000 characters around it), read with `kAXStringForRangeParameterizedAttribute`, when Use names on screen or Learn from my corrections is on (B's anchors come from it, D12);
- `windowTitle: String?`: the focused window's `kAXTitleAttribute`;
- `thread: [String]`: for the messaging allowlist (`com.apple.mail`, `com.apple.MobileSMS`, `com.tinyspeck.slackmacgap`, `com.microsoft.teams2`), the static texts and titles of a breadth-first walk of the focused window, at most 200 elements and 30 ms (section 6.2);
- `fieldRegion: String?`: only when `options.learn` is set (D12), at most 4,000 units before and 4,000 after the caret, read with `kAXStringForRangeParameterizedAttribute` like `around`. The read never copies `kAXValueAttribute`, which would bring a whole document across processes.

**Gates.** The read is made only when all hold: the target is trusted for this bundle id (the existing `trusted` closure, `kAXTrustedCheckOptionTargetBundleIdentifier`; gap section 6.2 and TL;DR 9: no Ask First prompt mid-dictation), typing is allowed (scope), the element is not secure, the app is not a terminal and not in the rules-only list (row 11's `CleanupRouting`; on develop, the terminal set in `AppClass`), the app is not Halo, and at least one of: Use names on screen (screen fields), Match the text around the cursor (row 11; caret), or learning B (field region) is on. Each field is requested only when its setting is on. Without trust, nothing is read and dictation proceeds as today.

**Counting.** The session records `axReads` = 1 when the job ran and 0 otherwise, and the `dictation done` line logs it. A dictation never makes a second context read: insertion's read-back (row 7, D17) is a verification of Halo's own write and is not a context read; the cleanup branch's re-capture of the insertion target after a model request reads the focused element's identity, not its text. Teach Halo (D13) is its own user-initiated read, outside a dictation.

**Chromium and Electron.** The existing `ChromiumAccessibility` wiring is unchanged; when the tree is not built yet, the read returns what it has (possibly nothing), never retries.

### D9. Screen names

`ScreenNames.extract(windowTitle:around:thread:commonWords:) -> [String]` (`HaloCore`, pure): from the window title, `around`, and `thread` lines: author prefixes (`Name:` at a line start, up to 3 words), recipients and capitalized tokens or runs of up to 3 capitalized tokens that are not at a sentence start, not a common word, not all digits, between 2 and 60 characters; plus inner-capital tokens (`pgVector`, `iOS`). At most 40 names, title first, then thread, then around (section 3.4: the thread supplies most screen-only names). The controller first collects the candidate tokens with `ScreenNames.candidates(...)`, looks up their common-word answers on the main actor after the capture started (D5), then extracts. Names join the session glossary with source `screen` and the looser 0.75 fuzzy threshold (D5), and the boost vocabulary first (D6). They are never written to the store as names, never logged, and gone when the session ends (lead brief pitfall: "Never store screen names beyond the session unless the user adds them"). A screen name that snap wrote into the dictation is kept only as words of that dictation's text and its replacement row, like any dictated word. Teach Halo (D13) or Add to Dictionary from the replacement popover (D10) is how a screen name becomes an entry.

### D10. Replacement log, markers and Undo

`DictationPersonalization.run` returns `PersonalizedText { text, rawText, replacements: [LoggedReplacement] }`, where each logged replacement has `original`, `replacement`, `kind` (`ctc`, `exact`, `alias`, `fuzzy`, `snippet`), `source`, `note` and `occurrence` (which occurrence of `replacement` in the final text it is, counted at the end of the pipeline). Positions are resolved once, on the final text, by searching for the replacement text in order; a replacement that later passes removed (cleanup dropped the word) is not logged. `DictationHistoryText` gains `replacements`, and the app's history writer stores them in `dictation_replacement` in the same transaction as the text.

**Dictations detail.** Markers are drawn when the detail shows the final or corrected text (occurrences are counted there), not in the Undo AI edit view (D23). Each live replacement is drawn in the reading text with a 1 pt dotted underline in `ink-3` (no gold: DESIGN.md reserves gold for listening and provenance spans, and a neutral mark reads as "Halo changed this", not as a citation). Clicking it, or pressing Space on it with VoiceOver, opens a popover: "Halo wrote “Siobhan” for “Shivon”, from your dictionary." (source line by kind: "from your dictionary", "a name on screen", "a word Halo learned", "the snippet “…”", "recognized from your dictionary" for `ctc`; a snippet with the `clipboardMissing` note adds "The clipboard was not available, so “{clipboard}” was left empty."), then "Undo here and stop this replacement. The text you inserted stays as it is; Paste Last Transcript gets your words.", with Undo and, for a screen name, Add to Dictionary. Under the text, a **Changes** disclosure ("2 changes") lists each live replacement as a row ("Shivon → Siobhan, from your dictionary") reachable with Tab and Full Keyboard Access, with the same Undo and Add to Dictionary buttons, and "Undo All" when there are two or more. VoiceOver reads a marked word as "Siobhan, replaced, Shivon".

**Undo.** Undo replaces that occurrence with the original words (case kept as spoken), writes the new shown text to `corrected_text`, sets `undone = 1`, decrements the `occurrence` of later live rows with the same replacement text, records a tombstone (`span fold`, `term fold`) except for snippets, updates `LastTranscript` through `replaceLastTranscript(id:text:)` when it is the last dictation, and does not touch the text already inserted in the other app (it cannot, and the popover says so).

**Tombstones.** Snap skips a tombstoned pair (D5). For CTC, the app reverts any `boostReplacements` pair that is tombstoned before snap 1 (FluidAudio has no per-pair veto). A tombstone also blocks auto-learn from re-learning that pair (section 6.4 "Negatives").

### D11. Auto-learn A: corrections in Halo's own UI

The Dictations detail gains **Correct…** (⌘E): a sheet with the shown text in an editable text view (TextKit 2, SF Pro, the reading style), Cancel and Save. Save writes `corrected_text`, updates `LastTranscript` if it is the last dictation, and runs `LearnRules.pairs(inserted: shownBefore, edited: shownAfter, commonWords:tombstones:)`:

- ignore the edit when fewer than half of the inserted words survive (a rewrite, not a correction);
- keep substitutions of 1 to 3 words per side; split equal-length multi-word substitutions into per-word pairs; skip a one-to-two-name merge;
- casing, accent or spacing fixes are always kept ("Joaquin" to "Joaquín");
- the right side must look like a name or term (not a lowercase common word, not only common words); a lowercase common word on the left is never learned as a name;
- at most 3 pairs per edit; a tombstoned pair is never learned.

(gap-dictation-personalization-context section 6.4.) A correction in Halo's UI is explicit, so each pair is applied at once: the right side becomes (or already is) a dictionary entry with source `learned`, the left side an alias with source `learned` and `learned_via = 'correction'`, in one change set with message key `learned-words`. The sheet closes and the detail shows one line under the text: "Halo will write “Siobhan” for “Shivon”." (two pairs: "Halo learned 2 spellings." with each pair listed in the popover) and Undo, which undoes that change set through the journal. The line goes away when the selection changes. Learn from my corrections off (D16): Save still writes the corrected text and learns nothing.

### D12. Auto-learn B: one read of the same field at the next dictation

After an insertion whose outcome is `inserted` (verified), the controller keeps one in-memory `InsertionRecord`: app pid and bundle id, element token, the inserted text, and anchors (up to 40 UTF-16 units of `around` before the caret and 40 after, from that session's context read). Only the most recent record is kept; it is dropped on app quit or a change of frontmost app's pid, on lock or sleep (`systemWillSleep`), when Learn from my corrections is off, and after 10 minutes. It is never written to disk or logged.

At the next key-down, if the frontmost app has the same pid and the focused element has the same token, the context read sets `options.learn` and returns `fieldRegion`. `LearnRules.locate(record:fieldRegion:)` finds the region between the two anchors (exact match, then the closest anchor pair by `TermFold`), and `LearnRules.pairs` diffs the record's inserted text against that region. Each pair becomes a `learn_candidate` (count incremented); at count 2 it is promoted to a learned entry and alias (`learned_via = 'field'`), one change set (`learned-words`) (section 6.4: an implicit pair needs two sightings or an explicit tap). A promotion is never silent: after that dictation is inserted, the bar (or the island) shows the `.learned` info notice ("Halo learned “Eoin”." or "Halo will write “Eoin” for “Owen”.") with Undo, which undoes the change set, and the Learned filter in the Dictionary pane lists it at the top with its date and "From the same field" (D16). Candidates with count 1 are listed in the Learned filter as suggestions with Add and Dismiss (Dismiss sets `dismissed`; a dismissed pair is never promoted).

B adds no AX call of its own: the field region is one more attribute in the same context-read job, and B is skipped wherever the context read is skipped (secure fields, terminals, rules-only apps, untrusted targets) and in chat apps when the field no longer holds the anchors (a sent message), which is the expected miss (section 6.3). The `dictation done` line logs `learnRead=1` when the field region was read.

### D13. Auto-learn D: Teach Halo

Three entry points, all user-initiated and outside any dictation:

- `ShortcutAction.teachHalo` ("Teach Halo the selected word", no default chord; recorded in Settings › Dictation like the other shortcuts) and a status menu item "Teach Halo the Selected Word" (enabled when Halo can read the frontmost app, or the pasteboard path applies).
- A system Service, **Add to Halo Dictionary** (`NSServices` in `Info.plist`, send type `NSPasteboardTypeString`, no return type). Any Cocoa app with a text selection offers it in its right-click Services menu, it hands Halo the selection without Accessibility or the general pasteboard, and the user can give it a key in System Settings › Keyboard › Keyboard Shortcuts › Services. It goes straight to step 3.
- The Dictionary empty state and the screen-name popover name these paths (D10, D16).

On the shortcut or menu item:

1. If the frontmost app is trusted and the focused element is not secure, one AX read of its `kAXSelectedTextAttribute` (a user-initiated read, section 6.3 option D). An empty selection gives the notice "Select a word, then use Teach Halo." and nothing else.
2. If Halo cannot read that app (not trusted under Choose Apps, or AX answers `kAXErrorAPIDisabled`), Halo reads the plain-text string on the general pasteboard once (`NSPasteboard.general.string(forType: .string)`), which macOS may ask about under pasteboard privacy; the read happens only on this explicit action. An item that carries `org.nspasteboard.ConcealedType` or `org.nspasteboard.TransientType` (password managers mark secrets this way) is never read: Halo treats it as empty. The pasteboard may hold something the user copied long ago, so pasteboard text is never added directly: the notice asks "Add “…” to your dictionary?" with Add and Cancel, and nothing is stored until Add. The Teach Halo shortcut row and menu item say "In apps Halo can't read, copy the word first." An empty pasteboard gives "Copy the word, then use Teach Halo."
3. The text is trimmed; 1 to 60 characters, at most 3 words, not all digits, with at least one letter or digit, else "Teach Halo works on a word or a name, up to three words."
4. Halo adds it as a `manual` entry (or finds the existing one) and, when the last dictation's final text has a span that snap would accept for it at the screen threshold (0.75) and is not already equal, adds that span as a `learned` alias with `learned_via = 'teach'`; one change set (`taught-word`).
5. The floating bar (or the island) shows an info notice: "Added “Siobhan” to your dictionary." or, with an alias, "Halo will write “Siobhan” for “Shivon”.", with Undo (the journal Undo of that set). DESIGN.md forbids success toasts; this is the existing notice surface stating a fact with the action that reverses it, like "Recovered 2 dictations."

### D14. Snippets

`SnippetExpander` (`HaloCore`) has two steps: `detect(_ text: String, snippets: SnippetSet) -> [SnippetMatch]` and `expand(_ text: String, snippets: SnippetSet, variables: SnippetVariables) -> (String, [Replacement])`. Expansions never pass through cleanup, snap or casing.

**Fold and matching.** `SnippetFold.key` (`HaloCore`): NFKC, Unicode case fold, combining marks stripped, every script and emoji kept, punctuation except inner apostrophes dropped, whitespace collapsed. A trigger whose key is empty is refused ("A trigger needs at least one letter or digit."). Triggers match case-insensitively on `SnippetFold.key`-equal word sequences, with the boundaries Wispr documents (01-wispr-flow 3.10): the match cannot touch a letter or digit on either side. For a trigger written only in scripts without spaces between words (Han, Hiragana, Katakana, Thai), a script change, punctuation, whitespace or the text's edge counts as a boundary, and the match may touch other characters of those scripts, so "住所" expands inside a Japanese sentence. Surrounding punctuation that cleanup or casing added is absorbed when the trigger is the whole text and kept otherwise. The longest trigger wins; matches do not overlap.

**Order.** Triggers are detected on the snapped text before cleanup (D1 step 4), because the cleanup model may rewrite an ordinary phrase ("sign off" to "sign-off"), and `SnippetFold` keeps no hyphen. When the whole dictation is one trigger, Halo skips cleanup and casing and inserts the expansion: faster, and nothing can touch it. Otherwise cleanup and casing run, then `expand` runs on the final text; if it finds fewer triggers than `detect` found before cleanup, Halo expands the rule-route output of the snapped text instead (`CleanStep.ruleText`, which is the snapped text itself on develop), so a model rewrite can never swallow a trigger. The done line logs `snippetFallback=1` when that happens.

**Variables** in an expansion: `{date}` (the system's medium date style, current locale), `{time}` (short time style), `{clipboard}` (the general pasteboard's plain-text string, read once before expansion through the same `PasteboardClient` and clipboard policy that insertion's snapshot uses, and only when an expansion that will be inserted contains `{clipboard}`; when the policy skips the read, or the item is concealed or transient, the variable is empty and the replacement row's `note` is `clipboardMissing`). `{{` and `}}` write literal braces; any other `{name}` stays literal. `{cursor}` and `{selection}` are not in v1 (proposal Out of scope).

**Insertion.** The expanded text is inserted by `TextInserter` like any dictation (paste first; in terminals paste only, never typed and never Return, synthesis 4.3). In terminals `TextInserter` still runs `TerminalText.shape`, which joins the lines with spaces: Halo cannot see whether the shell enabled bracketed paste, so a line break could run a command (add-dictation D8). A multi-line snippet therefore arrives in a terminal as one line, and nothing runs. The Snippets pane footnote says so.

Each expansion is a `snippet` replacement in the log (D10), so the detail shows "the snippet “calendar link”" and Undo restores the spoken trigger words in the kept text. `use_count` is incremented after `settled`. Snippets apply in every language and every app, including rules-only apps and terminals (an expansion is text the user wrote).

### D15. Import

`VocabularyImport.parse(data: Data, kind: .dictionary | .snippets) -> ImportResult` (`HaloCore`): UTF-8 (with or without BOM) or UTF-16 with BOM; a file over 3 MB is refused; at most 1,000 rows are imported at a time (Wispr's limits), and a longer file offers its first 1,000 rows with the rest counted as over the limit ("Halo imports up to 1,000 at a time. 500 rows were left out."); one entry per line for plain text; CSV (RFC 4180 quoting) or TSV for two columns. Dictionary: one column is a term; two columns are `wrong, right` (an alias of `right`, Wispr's "Correct a misspelling" shape), with an optional header row recognized by its first cell (`word`, `term`, `phrase`, `from`, `wrong`, `misspelling`, case-insensitive). Snippets: `trigger, expansion` columns with an optional header (`trigger`, `shortcut`, `snippet`, `abbreviation`), and the property list that dragging entries out of System Settings › Keyboard › Text Replacements produces ("Text Substitutions.plist", an array of dictionaries with `shortcut` and `phrase`; read with `PropertyListSerialization`), mapped to trigger and expansion. Rows over the length limits, empty rows and duplicates (by `TermFold.key` or `SnippetFold.key`) are skipped and counted. The result lists the rows to add and the counts by reason; the pane shows a confirmation sheet ("Import 212 words. 3 are already in your dictionary; 1 is longer than 60 characters.") with Import and Cancel. One import is one change set (`imported-words` or `imported-snippets`), so one Undo removes it. Sources: Wispr's dictionary and snippet export is not documented beyond the import limits; plain text and CSV cover the documented import shapes and the common exports (Superwhisper and VoiceInk); any other format is reported as "Halo can import plain text, CSV or TSV files, and Text Replacements from System Settings." for snippets and "Halo can import plain text, CSV or TSV files." for words.

### D16. Settings

Two new tabs after Dictation: **Dictionary** (symbol `character.book.closed`) and **Snippets** (symbol `text.badge.plus`). Nine toolbar items do not fit 600 points, so `settingsWindow.width` in `Design/System/tokens.json` grows to the width the nine items need (measured from the toolbar; expected about 720), regenerated with `make design`; every Settings snapshot is reviewed again at the new width, and no tab may fall into an overflow chevron. Pure states live in `HaloUI` (`DictionarySettingsViewState`, `SnippetsSettingsViewState`), system controls tinted graphite, nothing gold.

**HaloUI stays free of package dependencies.** The App maps store rows into the states (the `SettingsPanes.swift` pattern): each row carries a precomputed search key (`TermFold.key` of the word and its aliases); the snippet sheet takes two closures from the App, `triggerKey: (String) -> String` (`SnippetFold.key`) for the live duplicate check against the existing keys, and `preview: (String) -> String` (`SnippetExpander` with today's date and "(your clipboard)"). So the sheet's duplicate check and the store's unique index use the same function, and an App test shows they agree.

**Dictionary pane.** Not a grouped form: a header, a table and a footer, with the table as the pane's only scroll view and the ground running under the toolbar.
- Header (in every state, including empty): the line "Halo spells these words your way, on this Mac."; a search field; a segmented filter (All, Learned); Add (+); Import…; and a menu (`ellipsis.circle`) with Clear Learned Words… and Delete All Words….
- Table (SwiftUI `Table`, sortable columns, default sort Used descending): star toggle (tooltip and accessibility hint "Starred words are listened for first."), Word, Sounds like (the aliases joined by commas, editable inline), Added (Added by you, Learned, Imported), Used (hit count). Selection, ⌫ to remove, ↩ to edit. Add opens an inline new row. A duplicate is refused inline under the new row ("Already in your dictionary as “pgvector”.") with the existing row selected. A manual alias that is a common word shows an inline note under its row: "Halo will write “SQL” every time you say “sequel”." (D5).
- Search matches the word and its aliases by the precomputed key, so "sio" finds "Siobhan" and the entry whose alias is "Siobhan".
- **Learned** filter: suggestions first (rows "Shivon → Siobhan, seen once" with Add and Dismiss), then learned entries newest first, with the Added column reading the date and the path ("Today, from a correction", "Yesterday, from the same field", "From Teach Halo"). This is where a user sees what Halo learned and removes it (Remove is journaled and undoable).
- Empty state (DESIGN.md empty states), inside the table area under the header: Archivo 24 "Teach Halo your words.", the fact "Halo spells the names and terms you add here, in every app.", one action "Add Word", and a footnote "You can also select a word in any app and choose Services › Add to Halo Dictionary."
- Footer: the **Word boosting** line, one row with its button, from the store's readiness for `parakeetCtc110m` and `SpeechServiceStatus.boosting`, in row 11's profile-line pattern: missing: "Halo can also listen for these words while it transcribes, with a 103 MB model from Hugging Face. Downloading leaves this Mac." with "Download" (the store download; the line says it leaves this Mac, DESIGN.md Settings); downloading: "Downloading, <n>%."; verifying: "Checking the download."; failed: "The download did not pass its check." with Download again; ready and loading: "Starting on this Mac."; ready: "Listens for up to 50 of these words in English dictation."; service failed: "Word boosting could not start. Spelling still applies." (and Diagnostics code `boosting=failed`). With an empty dictionary the footer is hidden.
- Clear Learned Words… and Delete All Words… (destructive, confirmation alert) are one change set each that journals every row they remove: entries, aliases, `learn_candidate` and `vocabulary_tombstone` rows. Undo restores all of them exactly.

**Learning switches** move to Settings › Dictation, in a **Learning** section (the Dictation pane is a grouped form and has room; the Dictionary pane keeps one scroll view). Toggle "Learn from my corrections" (default on), footnote: "Halo learns when you correct a dictation in Dictations, when you use Teach Halo, and when you dictate into the same field again after fixing a word. It never watches you type." Toggle "Use names on screen" (default on), footnote: "When you start dictating, Halo reads the window title, the text around your cursor and, in Mail, Messages, Slack and Teams, the names in the conversation. It uses them to spell names in that dictation. Nothing it reads is kept unless it ends up in your dictated text." Both are `UserDefaults` keys in `PersonalizationSettings` (`personalization.learn`, `personalization.screenNames`), reset by Reset Settings.

**Snippets pane.** The same header, table and footer layout. Header "Say a phrase, and Halo types the text you saved.", search, Add (+), Import…. Table: Trigger, Expansion (first line, ink-2), Used. Add and editing open a sheet attached to the Settings window: Trigger field (60 characters, live duplicate check "Another snippet uses this phrase."), Expansion text view (4,000 characters, count shown in Martian Mono at 11 pt, which shows the overflow past 4,000 and disables Save), an Insert Variable menu (Date, Time, Clipboard) and a live preview line ("Today it would type: …", `{clipboard}` previewed as "(your clipboard)"). Empty state: "Say it once, type it always." / "Save text you type often, like an address or a link, and say a short phrase to insert it." / "Add Snippet". Footer footnote: "Snippets work in every app and language. In terminals they're pasted on one line and never run."

**Undo.** Each pane passes the window's `UndoManager` (`@Environment(\.undoManager)`) an action per committed change set that calls `LocalStore.undoChangeSet(_:)`, named by an undo name per message key, separate from the journal's past-tense template: `added-word` "Add Word", `edited-word` "Edit Word", `starred-word` "Star Word", `removed-word` "Remove Word", `imported-words` "Import Words", `cleared-learned-words` "Clear Learned Words", `deleted-all-words` "Delete All Words", `learned-words` "Learn Words", `added-snippet` "Add Snippet", `edited-snippet` "Edit Snippet", `removed-snippet` "Remove Snippet", `imported-snippets` "Import Snippets". So ⌘Z and Edit › Undo read "Undo Add Word".

**Other panes.** Dictation: the shortcut list gains "Teach Halo the selected word", and the Learning section above. Privacy: the "On this Mac" list gains "Dictionary, snippets and learned spellings are kept in your encrypted library. Names and text Halo reads on screen are used for that dictation only; nothing read is kept unless it ends up in your dictated text." Models: the boosting model row from `ModelRegistry.all` with its size, revision and hallmark like the others, labelled "Word boosting (Parakeet CTC 110M)"; while it is not downloaded its checkbox row starts unchecked (it is not part of "Recommended for this Mac"), and the Dictionary pane's Download is the primary path. About: its CC-BY-4.0 attribution from the registry.

**Reset.** `AppDelegate`'s reset closure calls `personalizationSettings.reset()` too. Reset Settings does not delete the dictionary or snippets (they are library data, not settings).

### D17. Notices

`FloatingBarNotice` gains `.learned(term: String, alias: String?)` (D12, D13) with an Undo action, `.teachHaloConfirm(text: String)` with Add and Cancel (D13 step 2), `.teachHaloNeedsSelection`, `.teachHaloNeedsCopy` and `.teachHaloTooLong`, all info level; the island maps them like the existing info notices. Strings include the user's word on screen only (never in the log, never in VoiceOver announcements beyond the notice itself, which VoiceOver reads as displayed).

### D18. Logging and privacy

- Never logged: terms, aliases, snippets, triggers, expansions, screen names, field text, selections, pasteboard text, replacement texts, their lengths. Allowed: counts and codes.
- Every new log line is built by a pure static builder in `PersonalizationLogLine` (`HaloCore`), in the pattern of `DictationController.doneLine`, and the callers log the builder's string. Tests assert the builders' output (for example, a line contains `axReads=0` and none of the fixture terms) and controller and store tests assert the counts passed to them; there is no log capture to assert on. The `rg` review of `privacy: .public` (tasks 15.8) is the backstop.
- `dictation done` gains `boosted=<terms sent> ctcHits=<n> snapHits=<n> snippets=<n> snippetFallback=<0|1> axReads=<0|1> learnRead=<0|1>`.
- Service: `boost ready terms= ms=`, `boost result replacements= ms=`, `boost skipped reason=late|notReady|language`.
- Store: `personalization rebuild entries= aliases= ms=`, `personalization learned pairs=`, `personalization import added= skipped=`.
- Signposts on `HaloLog.signposter` (category `latency`): `boost` (service rescoring), `snap` (common-word lookups and snap 1), `contextRead`.
- The Privacy Policy (`docs/legal/privacy.md` and its byte copy) states what personalization reads (window title, text around the cursor and conversation names at dictation start; the same field at the next dictation for learning; a selection or, after a copy, the clipboard on Teach Halo; the clipboard when a snippet uses `{clipboard}`), that nothing read is kept unless it ends up in the dictated text or the user adds it or Halo learns it, that the boosting model is downloaded from Hugging Face on request, and that nothing leaves the Mac.

### D19. Snapshots and fixtures

`SettingsFixtures`, `DictationsFixtures`, `FloatingBarFixtures` and an island notice fixture (the island's notice body in a fixture panel, as `FloatingBarFixtures.window` does for the bar) gain states; `App/WindowSnapshot.swift` registers whole-window entries, light and dark. Sheets and alerts are captured attached to their parent window, so reviewers see the real placement.

Settings, Dictionary (17): `settings-dictionary` (40 entries, mixed sources, a starred row, boosting ready), `settings-dictionary-empty`, `settings-dictionary-learned` (the Learned filter with two suggestions and recently learned rows), `settings-dictionary-search`, `settings-dictionary-duplicate`, `settings-dictionary-common-alias` (the inline note), `settings-dictionary-boost-missing`, `settings-dictionary-boost-downloading`, `settings-dictionary-boost-checking`, `settings-dictionary-boost-failed`, `settings-dictionary-boost-starting`, `settings-dictionary-boost-service-failed`, `settings-dictionary-import` (the confirmation sheet), `settings-dictionary-import-over-limit` (1,500 rows), `settings-dictionary-import-refused`, `settings-dictionary-clear-learned` (the alert), `settings-dictionary-delete-all` (the alert).

Settings, Snippets (5): `settings-snippets`, `settings-snippets-empty`, `settings-snippets-edit` (the sheet with a variable and the preview), `settings-snippets-duplicate`, `settings-snippets-too-long` (4,001 characters).

Settings, other panes (6): `settings-dictation-learning`, `settings-dictation-teach-shortcut`, `settings-privacy-personalization`, `settings-models-boosting` (the unchecked checkbox row), `settings-models-boosting-installed` (size, revision and hallmark), `settings-about-attribution`.

Dictations (7): `dictations-replacements` (three kinds marked, Changes collapsed), `dictations-changes` (the Changes list open with Undo All), `dictations-replacement-popover`, `dictations-clipboard-missing` (a snippet popover with the clipboard line), `dictations-correct` (the sheet), `dictations-learned` (the line with Undo), `dictations-corrected` (corrected text shown, Undo AI edit disabled with its explanation).

Notices (10): `floating-bar-learned`, `floating-bar-teach-confirm`, `floating-bar-teach-needs-selection`, `floating-bar-teach-needs-copy`, `floating-bar-teach-too-long`, and the same five on the island: `island-learned`, `island-teach-confirm`, `island-teach-needs-selection`, `island-teach-needs-copy`, `island-teach-too-long`.

That is 45 entries (90 PNGs); develop's count rises from 102 to 147 entries (294 PNGs), and CLAUDE.md section 8 is updated to the count that `make snapshots` reports after the merge with row 11. Each PNG is reviewed as a whole window: ground under the toolbar with no band, 24 pt side insets, nothing gold except a verified hallmark in Models, every toolbar item visible.

### D20. Term-recall harness

`Evals/personalization/` holds `prep.py` and `README.md` (which names uv as a prerequisite: `brew install uv`; `make bootstrap` does not install it). `make personalization-eval-data` (opt-in, network) runs `uv run --isolated --no-project --python 3.12 --with pyarrow==26.0.1 --with huggingface_hub==2.5.0 python -I Evals/personalization/prep.py` (pyarrow 26.0.1 needs Python 3.11 or later, and uv could otherwise pick the system 3.9): it downloads the dev split of `argmaxinc/contextual-earnings22` at revision `59d7f94771cc197984d8038e494c83abeff87282` (`data/dev-00000-of-00001.parquet`, 46,449,980 bytes, SHA-256 `be9ebc9a8516a574b2abac7f977322670226a524e5cd5872edc6ce686a09a87a`) into the shared Hugging Face cache (`HF_HOME` unset), checks the SHA-256, and writes `build/eval/earnings22-dev/<n>.wav` (16 kHz mono) plus `cases.json` (per clip: reference text, `dictionary` = names spoken, `keywords` = the call's list). It is the one place this change runs Python outside `/usr/bin/python3`: pyarrow is needed to read Parquet and is not in the system Python; the prep never runs in CI or `make test`.

The harness has two opt-in stages, so snap is scored with the live common-word source (HaloML may not import HaloPlatform, lint guard 8):

1. `PersonalizationRecallTests` (`HaloSpeechEngineTests`, `.enabled(if: HALO_MODEL_TESTS == "1")`, `.serialized`, run with `TEST_RUNNER_HALO_MODEL_TESTS=1 make test`; skips with a message when the cases or the CTC model are missing) transcribes each clip with the installed Ultra, and with CTC boosting using the call's `keywords` as the vocabulary at `cbw 1, minSimilarity 0.6` and at `cbw 0, minSimilarity 0.7`, and writes `build/eval/personalization-hypotheses.json` (per clip: the three hypotheses and the boosting session build time).
2. `PersonalizationRecallScoreTests` (`HaloPlatformTests`, `.enabled(if: HALO_MODEL_TESTS == "1")`, run with `HALO_MODEL_TESTS=1 swift test --package-path Packages/HaloPlatform --filter PersonalizationRecallScoreTests`; skips with a message when the hypotheses are missing) uses each call's `keywords` as the dictionary, `SpellCheckerCommonWords` for common words, and computes spoken-name recall (a name in `dictionary` counts when its fold appears in the hypothesis), exact-casing recall, and distractor false alarms (a `keywords` name that is not spoken but appears in the output) for: Ultra; Ultra plus snap; CTC `cbw 1`; CTC `cbw 1` plus snap; CTC `cbw 0, 0.7`; CTC `cbw 0, 0.7` plus snap. It writes `build/eval/personalization-report.json` with all six rows, snap's p50 per clip with the call lists and with a 1,000-term dictionary (the call lists padded with fixture terms), and the common-word first-lookup cost and per-clip lookup time. Gates (asserted only here): Ultra plus snap recall at least 64.0%, and its distractor false alarms no more than Ultra's plus 2 (section 3.3: 9 against 10); CTC `cbw 1` plus snap recall at least Ultra plus snap's. The `cbw 0` rows are recorded, not gated.

Both stages resolve the repository root from `#filePath` (under `xcodebuild test` the working directory is not the repository). The numbers are recorded in this file's Records section with the chip, RAM, macOS build and power state (synthesis section 7).

The research measured the test split (266 clips). The dev split (100 clips) is used to keep the download at 46 MB instead of 357 MB (hard rule: keep downloads small); R6 covers a miss.

### D21. Integration with in-flight changes

- **`add-dictation-cleanup` (row 11).** This branch is cut from develop without row 11. It builds `DictationPersonalization.run(transcript:glossary:commonWords:snippets:variables:bundleID:clean:)` with a `clean: (String) async -> CleanStep` closure (the identity on develop, where `CleanStep.ruleText` is the input) so the order of D1 holds today. When `Packages/HaloCore/Sources/HaloCore/Cleanup/CleanupPipeline.swift` exists in the tree, task group 12 does exactly this: (1) `CleanupPipeline.run` gains `glossary: Glossary?` and `commonWords: CommonWords?`; on the model route it runs `SnapPass` on the model output (snap 2) and then `GlossaryLock.check` with the existing guard; (2) `CasingPass.apply` gains `protected:`; (3) `CleanupGuardTrip` gains `glossaryLock`; (4) row 11's `session.caretRead` is replaced by `session.contextRead`, and `CaretContext` comes from `ContextRead.caret`, so there is still one read; (5) `CleanedTranscript.historyFields` and this change's `replacements` and `rawText` are passed together in `DictationHistoryText`; (6) row 11's Retry path (`DictationCleanup.run` on retried text) runs through `DictationPersonalization` with the current app glossary, no screen names and no boost vocabulary (D23); (7) row 11's HaloCore CLAUDE.md line "No glossary, screen text or caret context crosses XPC" becomes "The cleanup request carries no glossary, screen text or caret context; the per-dictation boost vocabulary (terms only, never logged) is the one personalization payload that crosses to HaloSpeech.xpc". Otherwise the group is left for the lead with that note, as row 11 D11 did for history.
- **`add-library-views`.** No overlap: Dictionary and Snippets are Settings panes; the Dictations detail is row 10's view, which this change extends (markers, Changes, Correct, learned line).
- **`add-llm-service`.** No overlap.
- **`add-agent` (row 19).** Synthesis D31 gives the agent control-plane writes to the dictionary, aliases and snippets with author `agent`. The journaled personalization writes take the same defaulted `author: ChangeAuthor = .owner, turnID: String? = nil` parameters as the note API, so row 19 adds no signature.
- **Schema.** `v4-personalization` is the next file on develop; library views uses `v3-library-views`; the lead renumbers both at merge (wave notes).
- **Written rules.** Root CLAUDE.md section 8 ("PCM and results cross XPC") gains "and the per-dictation boost vocabulary (terms only, never logged)". DESIGN.md Settings gains the Dictionary and Snippets panes and the Learning section, with a decision-log row citing this change (DESIGN.md line 629 and the 2026-12-04 row list the panes exactly).

### D22. Styles stay with a follow-up

Per-app Styles are not in the synthesis row and are "should" (4.5, and conflict row "Styles: P0 or P1"). Row 11 shipped the global style. Doing per-app Styles correctly needs the 83-case eval per Styling value (gap section 8.3), which is cleanup's harness. This change does not add them (Open question 1).

### D23. Corrections, Retry, Restore and Undo AI edit

Develop's Dictations detail already has Retry with another engine, first transcription of a recovered dictation, Restore previous transcript and Undo AI edit. With `corrected_text` and the replacement log they work like this:

- **Raw text keeps the user's spelling.** History's `raw_text` is the snapped text before cleanup, with its snippets expanded (`PersonalizedText.rawText`): the dictionary and snippets are the user's words, not an AI edit (D1). The words the recognizer heard are still in the replacement log. So Undo AI edit shows the dictionary spellings and the expansions, and fineness ("96% your words") compares `raw_text` with `cleaned_text` as today, which leaves dictionary and snippet replacements out of Halo's share.
- **Markers follow the text they were counted on.** Markers and the Changes list are drawn when the detail shows `cleaned_text` or `corrected_text`; in the Undo AI edit view they are hidden. After Correct…, each live row is found again in the corrected text by its occurrence; a row whose words are gone is not drawn.
- **A correction wins over Undo AI edit.** While `corrected_text` exists, the Undo AI edit control is disabled with the help text "Shows your corrected text. Use Correct… to change it." (`dictations-corrected` snapshot), so no control does nothing.
- **Retry and first transcription.** They run `DictationPersonalization` with the current app glossary, no screen names, no context read and no boost vocabulary (the service's retry path takes no vocabulary). In the same transaction as the new text they clear `corrected_text` and replace the dictation's replacement rows with the new log. When `corrected_text` exists, Retry first asks "Retry replaces your corrected text." with Retry and Cancel.
- **Restore previous transcript** swaps the texts as today, clears `corrected_text` and deletes the replacement rows (the previous text has no log).
- Tombstones written by replacement Undo stay; they describe future dictations, not this one.

## Dependency pins

Checked against upstream on 2026-12-07.

| Item | Pin | License | Source and check |
|---|---|---|---|
| FluidAudio | 0.18.5 (`84f3724aa6fd7b53cb90360270acdf0276665fb4`), unchanged | Apache-2.0 | GitHub `releases/latest` is still v0.18.5 (published 2026-11-29); issues #1151, #1193, #1180 still open (updated 2026-11-28, 2026-11-26, 2026-11-20). Boosting API read at the tag: `VocabularyBoostingSession`, `Thresholds(cbw:minSimilarity:)`, `CtcModels.loadDirect`, `CtcTokenizer.load`, `SlidingWindowAsrManager.configureVocabularyBoosting`, `SlidingWindowTranscriptionUpdate.ctcReplacements` |
| parakeet-ctc-110m Core ML | `FluidInference/parakeet-ctc-110m-coreml` @ `accdafd8cf8a2ff1cabe3c11e54416b405d409aa` (last modified 2026-03-28) | CC-BY-4.0 (model card; base `nvidia/parakeet-tdt_ctc-110m`) | HF API `tree/<rev>?recursive=true` for sizes and LFS SHA-256; the six non-LFS files downloaded and hashed here |
| Earnings-22 contextual (eval only, never committed or shipped) | `argmaxinc/contextual-earnings22` @ `59d7f94771cc197984d8038e494c83abeff87282`, `data/dev-00000-of-00001.parquet` | the card declares none; Earnings-22 is CC-BY-SA-4.0 (Rev), per gap-real-audio-meeting-quality | HF API; dev split 100 rows (datasets-server info) |
| pyarrow (eval prep only) | 26.0.1 (PyPI, 2026-11-03), Python 3.12 through uv | Apache-2.0 | PyPI JSON (`requires_python >=3.11`); more than 7 days old |
| huggingface_hub (eval prep only) | 2.5.0 (PyPI, 2026-11-26) | Apache-2.0 | PyPI JSON; 2.6.0 (2026-12-04) is under 7 days old, so not chosen |
| NSSpellChecker, Metaphone | system framework; public-domain algorithm | n/a | no new package |

The CTC model's files (path, bytes, SHA-256), exactly as `ModelRegistry.parakeetCtc110m` lists them:

| Path | Bytes | SHA-256 |
|---|---|---|
| `AudioEncoder.mlmodelc/analytics/coremldata.bin` | 243 | `8906c823e9bb3bf6b16d9f0308f98cd70573526333ad85dd767dc3f9ae6b25fa` |
| `AudioEncoder.mlmodelc/coremldata.bin` | 505 | `a88b002b58193b4c31211754cdfdf220a85f9651dc61caf336ab84400cbc191a` |
| `AudioEncoder.mlmodelc/metadata.json` | 3,456 | `4f288bfe5cbe867ef1e592cdae33578b2fe59ada69182fc12209879558f985c2` |
| `AudioEncoder.mlmodelc/model.mil` | 1,060,924 | `2f84ef93a69115e55f3b5d8ce695b3c937de1833d4d229620634fae967cd587e` |
| `AudioEncoder.mlmodelc/weights/weight.bin` | 100,778,304 | `af0734b4a5d7465ad9e8bb170f0c53c5e6b91ebb75a9bdf88d3f59ae4ad6aebd` |
| `MelSpectrogram.mlmodelc/analytics/coremldata.bin` | 243 | `22f2a8cba1de25c984050566b534a1d8caf22a82f9fe6c1c6f3149a0dd7e8ae3` |
| `MelSpectrogram.mlmodelc/coremldata.bin` | 330 | `3a32ec67c76aa0aa2faef518413c311493e89aeb7fa11289fa4b8653ab8a160c` |
| `MelSpectrogram.mlmodelc/metadata.json` | 1,962 | `5e11d21a65c02bcfc37db43e941978e5d60d59e0efeadfda08e41f33b4f835d3` |
| `MelSpectrogram.mlmodelc/model.mil` | 12,584 | `0a7cb5693b39667295218bac5c7c09053f6bcd4b32699a83d06ac35d14ac6b79` |
| `MelSpectrogram.mlmodelc/weights/weight.bin` | 567,712 | `0a89c055bfde9022029d3cc59a23e949385e063974460d8eaec3a7614c3eaaa8` |
| `tokenizer.json` | 360,106 | `9f7c517c0bf644b1b690ab037bab4d4c53aecd38e047e7154d011013ab9160db` |
| `vocab.json` | 16,086 | `319d386eead79aadc80df9c3ecc8340d1a727efb7c02a8847eb940380dd61e1f` |

The repository also holds `CtcHead.mlmodelc` and `CtcHead.mlpackage`; they are not listed and not downloaded (the store downloads only listed files). The speech service's existing refusal of an unlisted `CtcHead.mlmodelc` (add-speech-service) applies to Parakeet installs; the CTC install directory never has one because the store writes only listed files.

Attribution (About and the registry): "Parakeet CTC 110M by NVIDIA (nvidia/parakeet-tdt_ctc-110m), Core ML conversion by FluidInference. CC BY 4.0."

## Risks and mitigations

| # | Risk | Mitigation |
|---|---|---|
| R1 | Boosting writes unspoken terms ("Bellwether" for "Neve whether") | `cbw 1, minSimilarity 0.6` (1.4% of ordinary utterances changed against 7%); English only; cap 50; every CTC replacement is in history with Undo, and Undo tombstones the pair so the app reverts it next time; the harness also measures upstream's `cbw 0, 0.7` so the lead can switch on evidence |
| R2 | Snap's common-word test via `NSSpellChecker` differs from wordfreq's zipf | it only refuses more (unknown and capped words count as common); the D20 gate is scored with `SpellCheckerCommonWords` itself; tests pin the research's examples ("at Barclays", "sentry", "check with Neve whether") |
| R3 | CTC and common-word lookups add latency on the hot path | CTC: measured 20 to 33 ms median for 25 to 50 terms (sections 3.5, A1), runs in the same ANE slot, the vocabulary is built while the user speaks, `boost` signpost, session build time recorded. Lookups: at most 64 new words per call (about 10 ms), memoized for the run, glossary words looked up at publish; `snap` signpost. The headline p50 300 ms budget keeps margin (synthesis section 7); `make g0` paired run is in tasks (deferred to idle Mac) |
| R4 | A sliding-window dictation's CTC replacements are lost if FluidAudio's update stream changes shape | collected from `transcriptionUpdates`' `ctcReplacements` at the pinned tag; a `SlidingSession` fake test pins the collection; a FluidAudio bump re-checks it (tasks 1.1) |
| R5 | B learns a wrong pair from an unrelated edit | two sightings or an explicit Add; the rewrite cutoff (half the words); name-like right side; tombstones; the learned notice with Undo; the Learned filter; Clear Learned Words |
| R6 | The dev split misses the 64% gate that the test split met | record the numbers; if it misses, check the snap implementation against section 4 on the failing clips first; the lead may run the test split (357 MB) with the same harness (`HALO_EARNINGS_SPLIT=test`) |
| R7 | A thread walk on a large window is slow or prompts | bounded to 200 elements and 30 ms, allowlisted apps only, only after the per-target trust check, per-element messaging timeouts from the remaining 60 ms budget |
| R8 | The CTC model crashes Core ML on a corrupt cache (FluidAudio #1147, gap-runtime-process-topology) | loaded only after `ModelVerifier`; a crash takes the service, not the app; `boosting=failed` is shown and dictation continues without it |
| R9 | The XPC contract change breaks an older service during development | every new field decodes with a default; new calls are additive on the `@objc` protocol, and the responders get no-op stubs in the same task (tasks 3.2) |
| R10 | Row 11 merges with a different seam than planned | D21 names the exact edits; the group runs only when the files exist; otherwise it is the lead's, with the note |
| R11 | The Add to Halo Dictionary Service does not appear in other apps' menus for a Debug build outside `/Applications` | it is registered with `NSUpdateDynamicServices()` at launch; the real-app check is deferred with the other real-app runs (tasks 13.2); the shortcut and menu item are unaffected |

## Open questions

1. Per-app Styles (row 11 D11 handed them here; the synthesis row does not list them). Default: a follow-up change after this one, `add-dictation-styles`, using the cleanup harness per Styling value. The lead decides.
2. Should Use names on screen default to on? Default: on, as Wispr's context awareness and the research's README line assume; the read is local and nothing read is kept unless it is dictated. Reviewers may flip it.
3. `NLTagger` `.nameType` as an extra screen-name signal (section 3.4 found it helps on some names). Default: not in this change.
4. The common-word source: `NSSpellChecker` (default) or a permissive frequency list (SCOWL 2026.02.25 is permissive, but its size levels need generating). Revisit only if D20 misses.
5. A per-entry "Always capitalize" switch for common-word brands (Linear, Notion; research Open question 6). Default: not in v1.

## Review decisions

Plan review of 2026-12-07 (scope, platform, verification and product lenses). Every blocking and important finding was applied; the decisions it changed are D1, D2, D4 to D6, D8 to D10, D12 to D21, the new D23, R2 to R5, R9 and R11, and the matching spec requirements and tasks. Recorded here are the parts not taken, or taken in a different form, with the reason.

- **CommonWords shape (blocking).** Took option (b), a `Sendable` value built on the main actor, not option (a), a nonisolated class with a locked memo around `NSSpellChecker`: the header states no thread safety, and a TSan run cannot prove that the spell server connection has no main-thread assumption. Snap 2 inside the nonisolated `CleanupPipeline.run` treats words the model added as common, which only refuses more. The "same implementation" claim is kept by moving the snap scoring of the harness into `HaloPlatformTests` (D20) instead of a parity test.
- **Retry and the boost vocabulary.** Retry runs snap and snippets with the current glossary but sends no boost vocabulary: the retry path re-transcribes stored audio through a call that has no session to attach one to, and adding one would widen the speech contract for a rare action.
- **Learning visibility.** The count badge on the Dictionary tab is not adopted: `NSTabViewController`'s toolbar items have no badge, and a hand-drawn one would be a custom seam in the toolbar. The learned notice after a promotion plus the newest-first Learned filter (D12, D16) tell the user instead. Per-row Undo in the Learned filter is Remove (journaled, with ⌘Z), because undoing an older change set out of order is not what the journal offers.
- **Count-only "Used 2 names on screen" line** in the dictation detail: not adopted. It needs a new per-dictation column for an optional line; the corrected footnote, Privacy line and policy already state what is read.
- **Reusing the last built boosting session when the term list is unchanged:** not adopted (speculative until the harness and the `boost ready ms=` line show the build cost matters).
- **Teach Halo pasteboard recency.** "Read the pasteboard only when its changeCount advanced within the last few seconds" is not possible without polling the pasteboard; the confirming notice and the concealed and transient type check cover the same risk.
- **Settings window resizable on two tabs only:** not chosen; one wider fixed window keeps every tab's frame the same and is a token change.
- **Island notice entries.** Taken: the island has no whole-window notice entries today, so this change adds the island notice fixture panel it needs (D19).

## Records

(Filled in during implementation: decisions taken while applying, measured numbers with chip, RAM, macOS build and power state, review findings and their resolution.)

- **2026-12-07, pins re-checked (tasks 1.1).** FluidAudio: GitHub `releases/latest` is still v0.18.5 (published 2026-11-29T02:35:50Z), tag `v0.18.5` is commit `84f3724aa6fd7b53cb90360270acdf0276665fb4`, matching `Package.resolved`. Read at that commit: `SlidingWindowTranscriptionUpdate` (in `SlidingWindowAsrManager.swift`) has `public let ctcReplacements: [VocabularyRescorer.RescoringResult]?` and `RescoringResult.shouldReplace`; `SlidingWindowAsrManager.transcriptionUpdates` and `configureVocabularyBoosting` are public and `finish()` returns a bare `String`; `VocabularyBoostingSession.init(vocabulary:ctcModels:config:thresholds:)` loads `CtcTokenizer.load(from:)` only when a term lacks `ctcTokenIds`, then always calls `VocabularyRescorer.create(..., ctcModelDirectory:)`, which loads `tokenizer.json` again, as D6 says; `Thresholds(cbw:minSimilarity:)`, `CtcModels.loadDirect(from:variant:)`, `CtcTokenizer.load(from:)` and `rescore(text:tokenTimings:audioSamples:)` are as D6 uses them. `FluidInference/parakeet-ctc-110m-coreml` `main` is still `accdafd8cf8a2ff1cabe3c11e54416b405d409aa` (last modified 2026-03-28); the tree at that revision has all 12 listed files with the listed sizes (total 102,802,455 bytes), the six LFS files' SHA-256 match their LFS oids, and the six non-LFS files (about 1.45 MB) were downloaded by commit and hash to the listed SHA-256. `argmaxinc/contextual-earnings22` is still `59d7f94771cc197984d8038e494c83abeff87282`. No pin changes.
- **2026-12-07, CleanupPipeline in this tree (tasks 1.2): absent.** `Packages/HaloCore/Sources/HaloCore/Cleanup/CleanupPipeline.swift` does not exist on `feature/add-personalization` (cut from develop 8ef2f67), so section 12 is left for the lead with the D21 note unless row 11 merges first. Seams read on `feature/add-dictation-cleanup` at `a2305cd` match D21: `CleanupPipeline.run(transcript:language:route:reason:control:terminal:generate:) async -> CleanupOutcome` (static, pure; the model route runs `CleanupRules.removeDashes` then `CleanupGuard.check(input:output:) -> CleanupGuardTrip?`), `CleanupGuardTrip` is a `String` enum in `CleanupContract.swift`, `CasingPass.apply(_:context:language:style:)` takes a `CaretContext?`, `DictationCleanup.run(text:language:bundleID:context:settings:cleaner:lowPower:clock:) -> CleanedTranscript` (`@MainActor`), `CleanedTranscript.historyFields` is a `(cleanedText:cleanupModel:cleanupMilliseconds:)` tuple, and the controller's session holds `caretRead: Task<CaretContext?, Never>?` started from `targetRead`.
- **2026-12-07, pure passes in HaloCore (tasks 2.1 to 2.11).** Decisions taken while applying:
  - **Similarity parity.** `StringSimilarity` follows jellyfish 1.x (the research prototype's library, default Rust implementation): checked offline against it on all 234,456 words of `/usr/share/dict/words` (Metaphone keys identical) and 30,000 random word pairs (Levenshtein ratio and Jaro-Winkler identical to 1e-9). Original Metaphone spells "TH" as `0`, so `metaphone("Thompson")` is `0MPSN`, not `TMSN` (PHP's variant); task 2.2's verify was amended. jellyfish's pure-Python fallback differs from its Rust default on a final "MB" and "GN" (159 dictionary words); Halo follows the Rust default.
  - **Oluwasean.** "Oluwasean" against "Oluwaseun" scores 0.90 under D5 (ortho 0.889, Metaphone keys equal), over both thresholds, so task 2.4's dictionary-entry contrast now uses "Oluwashon" (0.816: over 0.75, under 0.86); "Oluwasean" still snaps from a screen name.
  - **Snap details D5 leaves open.** A multi-word fuzzy span needs the term's word count, and each spoken word a fuzzy score of at least 0.5 against the term's word in the same place (`SnapPass.wordMatchMinimum`). A no-op exact match (already canonical) keeps its span in the overlap resolution, so a longer fuzzy span over it is not made. A run of spelled letters ("T R P C") is never a common word. `CommonWords` answers by the lowercased written word, so the app looks up a term's words as written ("joaquín" and "joaquin" are separate answers).
  - **Folds.** `TermFold.key` and `SnippetFold.key` apply NFC after NFKC: Foundation's NFKC leaves half-width katakana's voiced mark decomposed (`ﾄﾞ` became ト plus U+3099), which mark stripping would turn into ト. Tombstone pairs hold `TermFold.key` values (the match fold for a Latin span).
  - **Screen names.** A word with any digit is never a name ("Q3" would otherwise fuzzy-match "Q4" at 0.9); common words are trimmed from both ends of a capitalized run, which also drops a sentence-initial common word; a run longer than three words after trimming is dropped (a title-case heading).
  - **Learning.** The half-the-words survival test counts a word whose match fold is unchanged as surviving, so a one-word casing or accent fix ("Joaquin" to "Joaquín") is learned. `LearnRecord` (inserted text and anchors) is the HaloCore value HaloPlatform's insertion record carries; `locate` falls back to a case, accent and width insensitive search.
  - **Boost vocabulary.** Imported aliases are sent like manual and learned ones (they are pairs the user chose); starred and remaining entries are each ordered by last use, newest first.
  - **Import.** The size limit is 3 MiB (`3 * 1_024 * 1_024`), refused with "Halo imports files up to 3 MB."; `parse` takes the library's existing keys; blank lines are ignored rather than counted; a two-column row whose sides share a key imports the right side as a term; a property list for the dictionary is refused with the words formats message.
- **2026-12-07, boosting in the speech service (tasks 5.1 to 5.4).** Decisions taken while applying:
  - **Seams.** `BoostBackend` (verified directory to loaded model; live `CtcBoostBackend`), `BoostModel` (one build per vocabulary, given `CtcBoostBackend.thresholds`), `BoostSession` (`rescore` for batch, `configure` for a sliding window). `WordBoosting` (actor) holds the load policy and `SpeechServiceStatus.boosting`; a disabled model reports `notInstalled` (not loaded). `PendingBoost` is each open session's build. `TranscriptionSession.finish` also returns a `BoostOutcome` (`rescored` with the replacements, or `skipped`), which the responder maps to `Transcript.boostReplacements` (nil unless rescoring ran; an empty list means it ran and changed nothing) and to the D18 line.
  - **Request order.** `prepareBoosting` records the wanted value synchronously and reconciles in a task that reads it on the actor, so the last request wins however the tasks interleave; a load that finishes after a later request is dropped by a generation count.
  - **Late timer.** The 30 ms start when `finish` starts and run during the decode; the `dictationFinal` job takes the result after the decode, so a late vocabulary costs at most 30 ms minus the decode time and holds no slot before it.
  - **Sliding replacements come from every update, not only confirmed ones.** At 0.18.5 `updateTranscriptionState` puts every window's text into the final text (an unconfirmed window extends the volatile tail, which `finish()` joins), so collecting only confirmed updates would drop replacements that are in the inserted text and could then not be shown or undone. `finish()` leaves the update stream open; the session calls `cancel()` after it so the collector drains and returns. A `configure` failure leaves the window unboosted (no outcome).
  - **Logs.** A sliding dictation logs no `boost result` line: FluidAudio rescores per window, so there is no rescoring time to report; its replacements still return in the transcript. A build that fails or keeps no term logs `boost skipped reason=notReady`. The `boost model state=` line carries the state and milliseconds only.
  - **Load thread.** `CtcModels.loadDirect` is `async` with synchronous Core ML loads inside and no queue parameter, so it runs on a cooperative thread once per enable; the SHA-256 verification runs on the speech load queue like Parakeet's.
  - **One scheduler job.** There is no fake scheduler: the test's boost session reads `AneScheduler.lastUse(of:)` while rescoring, which is nil until the first job ends, after checking that the decode already ran.
- **2026-12-07, personalization in HaloPlatform (tasks 6.1 to 6.7).** Decisions taken while applying:
  - **Context read options.** `ContextReadOptions` has a fifth field, `around`, besides `caret`, `screenNames`, `thread` and `learn`: the anchors of the learning record come from `around`, which is wanted while Learn from my corrections is on even with Use names on screen off. The controller asks for `around` when either setting is on, for the title with Use names on screen, for the thread only in the four allowlisted apps, and for the field region only when the B record matches. `ContextRead` also carries `aroundCaret` (the caret's offset in `around`) so the anchors split at the caret. The caret window is not `CaretContext` (row 11's HaloCore type is not in this tree) but `ContextCaret` in HaloPlatform; D21 item 4 maps it. The 60 ms budget also covers the caret window (stricter than D8). A range read drops half a surrogate pair at either end, so a read never splits one. The token map is `ElementTokens`; the walker never touches it, and `ContextReadTests` shows the session's target still resolves after a 200-element walk.
  - **Pipeline.** `DictationPersonalization.run` has no `bundleID` parameter: nothing on develop uses it, and row 11's cleanup closure carries its own routing. The clipboard reader is a separate `clipboard:` closure, called at most once. Positions: a snap change's match in the snapped text is carried through cleanup (when cleanup kept the count of that text) and through the expansion's own change log, so a canonical name the speaker already said earlier does not take the replacement's occurrence; CTC changes and changes that lost their anchor take the first free match. `SnapPass.lookupWords` (HaloCore) lists the words snap asks about. With an empty glossary no common-word lookup is made.
  - **Vocabulary order.** The vocabulary is sent from the main actor when both the context read has ended and the begin reply has arrived, as a task that `transcribe` awaits before `finish`, so it reaches the service first; key-up and every cancel close it. A tap released before the context read ends sends none.
  - **Teach Halo alias.** "Shivon" scores 0.29 against "Siobhan" under snap's fuzzy score, so D13's "a span snap would accept at the screen threshold" cannot give the spec's alias. The alias is the span of the last dictation with the term's word count, none of its words common and not already the term, accepted by the fuzzy score at 0.75 or, failing that, by sound: the same first letter of the match folds and a Jaro-Winkler similarity of the Metaphone keys of at least 0.7 ("Shivon" and "Siobhan": `XFN` and `XBHN`, 0.75). "Steve" for "Siobhan" is not aliased. A secure focused element, no focused element or an unreadable one gives `needsSelection`; only `kAXErrorAPIDisabled` or an untrusted app falls back to the clipboard. `ShortcutAction.defaultChord` is the one source of the default chords, which the `KeyboardShortcuts` names now take, so a test can check that Teach Halo has none without touching `UserDefaults.standard`.
  - **Learning record.** Kept only after `.inserted(.verified)` into the element the context read read, with `around` read; dropped at the next key-down in another app, after 10 minutes, with learning off, on sleep, and when used. The test rig's closures capture weakly, because a session's tasks can outlive a test that already has its answer.
  - **App.** `DictationWiring` creates `PersonalizationSettings` over `.standard` and the live `SpellCheckerCommonWords`; the glossary, snippets, snippet clipboard and learned sink keep their empty defaults until section 7.
