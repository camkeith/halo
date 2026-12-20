# Tasks

## 1. Evidence

- [x] 1.1 Migrate and document block IDs and revision mappings. Extend MeetingSegmentTests for redo, split, merge, duplicate quotes, concurrent edits and reopen.

  The encrypted-store rerun passed 79 focused tests in eight suites. All 15 predecessor SQL resources matched byte for byte. The branch-local suffix adds only `v14-meeting-notes.sql` with its verified digest. Anchor reads remain internal pending Redact and citation integration.
- [x] 1.2 Implement Redact and permanent deletion across derived stores before enabling the new citation resolver. Extend MeetingTrashTests and PurgeScanTests for crash recovery, audio, WAL, pinned versions, Ask and Undo. Document deletion limits.

  Permanent meeting deletion now records pending audio cleanup with the deletion transaction and drains it after a WAL truncate. Reopen retries before journal recovery. The receipt covers both managed locations for each recording, including an interrupted staging rename. The focused run passed 110 tests in 12 suites, including interrupted deletion, unrelated file preservation, unlink failure and retry, Ask-derived data, retention and migrations. All predecessor SQL resources are unchanged. Span Redact and its derived-data and stale-write checks remain open.

  The bounded audio rewrite now writes a new authenticated recording with silence at the selected samples. It preserves the format, duration and surrounding samples, and rejects corrupt or trailing frames. The internal store operation publishes freshly keyed replacements, removes the earlier keys and overlapping captions, invalidates split anchors and records old-file cleanup in one durable commit. All 47 focused tests passed, including an injected second-update failure, a postcommit cleanup interruption, resumed recording offsets, transcript search, decrypted pages and WAL. Preparation currently holds the store's exclusive gate. Verify dictation under long redaction and move the rewrite off that gate if it delays journal work. Keep the operation internal until stale transcript writes, derived copies and playback state are fenced. Ask currently stores cited passages and evidence counts. Redact also needs provenance for all meeting passages supplied to a reply, including inherited context and branched replies, and verified handling for older replies with incomplete provenance.

  The v16 store and meeting writers now fence live captions, final publication and delayed failure status by redaction generation. Redo cannot switch an active capture back to processing. A fresh pass filters overlaps using the persistent intervals, including point captions. The final store run passed 146 tests in 23 suites, with a stale pass both before and after reopen, a fresh pass, direct point selection and Resume winning against Redo. All predecessor SQL files are unchanged. Hosted meeting tests, Ask lineage and playback cleanup remain open.

  All 70 hosted meeting coordinator and post-pass tests passed. v17 reads Ask's meeting transcript, title and generation in one snapshot and retires older saved excerpts, including branch copies and excerpts left by a v16 redaction. Late source publication rechecks the generation. The 74 focused store tests passed, including two successive redactions and populated upgrade and reopen. Ask reply text still needs provenance from all admitted evidence and parent replies, plus in-memory invalidation. Broader local runs intermittently left Ask attachment files for a later sweep. An isolated rerun and the pre-change build passed, so review the broader result before merge.

  v18 records admitted meeting inputs and inherited reply dependencies before generation. Redaction and permanent deletion clear affected generated text, block later writes, and emit erased reply IDs for the app's live and cached previews. All 75 focused store tests passed, including uncited, inherited, branched and active replies, FTS after reopen, and older cited history. The hosted cancellation test, legacy uncited history and meeting playback invalidation remain open.

  v19 holds direct meeting citation writes to the same generation rule and rejects a raw attempt to restore erased text. The 70 focused store tests passed. Ask retires cached generated answers when the erasure observation ends, then starts a new observation before its next admission. The hosted tests cover cancellation and reuse of a runner across store close and reopen. The current meeting page has no player. Meeting playback and its redaction invalidation are tracked by Part B of `add-transcript-player`.

  Done (2026-12-18): summaries, action items, their versions and evidence, and their change history are erased in the same commit as a redaction or a permanent deletion (`MeetingSummaryStoreTests.redactionAndDeletionEraseEveryCopy` checks decrypted pages, the WAL, Undo and a late write). Redact is on the meeting page behind a confirmation (`LibraryMeetingTests.aCitationPlaysItsMomentUntilThePageRedactsIt` checks that loaded audio is cleared and both tracks are silent there afterwards). The rewrite still holds the store's gate: 0.22 s for a 30 minute call and 0.93 s for 90 minutes (Debug build, loaded M4 Max). A dictation's journal writes wait that long in their own queue; insertion does not wait for the journal, so the rewrite stays where it is.
- [x] 1.3 Route Ask and Notes through the resolver. Test old offsets, deleted sources and playback jumps on both tracks.

  Done for Ask and summaries: both resolve through transcript blocks, an unavailable citation neither jumps nor plays, and a summary citation plays both tracks from its moment. An Ask citation opens the meeting at the words without starting playback. Notes have no transcript citations until embeds exist (3.1).

## 2. Summaries

- [x] 2.1 Implement templates and incremental prefill. Test cancellation, tier routing and dictation priority in MeetingCoordinatorTests.

  Six built-in templates. Incremental prefill is replaced by parts after the call (D4), and custom templates are not built (D10). Tests are in `MeetingSummarizerTests`.
- [x] 2.2 Validate JSON, citations and Swift date resolution. Test DST, ambiguous owners, stale results and journal restore. Document the summary schema.

## 3. Workspace

- [ ] 3.1 Wire tabs, split editor and embeds. Verify recovery gating, snapshots, keyboard navigation and VoiceOver.

  Summary and Transcript tabs ship with light and dark snapshots. Open: the Notes tab, split editor and embeds (D8), and spoken VoiceOver.
- [ ] 3.2 Bind Board checkboxes to action IDs and publish tainted graph evidence. Test both edit directions, Undo, conflicts and third-party suggestions.

  The Action items section and the meeting page edit one record in both directions with one Undo stack (D9). Tasks are suggestions until the person adds them (D23). Open: graph relations (D11) and third-party suggestions.
- [x] 3.3 Export Markdown and PDF. Verify Vault links round-trip and timestamps render. Document supported exports and exclusions.

  Markdown and PDF carry the summary, decisions, action items and the transcript with its timestamps. In Markdown every transcript line ends in a block ID and each citation links to it (`MeetingSummarizerTests.exportsKeepCitationsAndNeverRunSpokenMarkup`). Links from a note to a meeting need embeds (3.1).

## 4. Acceptance

- [ ] 4.1 Run G0 loads 2 (30k or more KV) and 4 (summary) separately with at least 200 paired trials per condition using the 3 and 6.5 second fixtures on M4 Max. Record synthesis section 7 latency, drain and lock results and repeat on base hardware before release.
- [ ] 4.2 Publish G4 audit results per tier and verify acceptance remains gated below threshold.
- [x] 4.3 Update the README, tracked project and package guides, and canonical and bundled privacy copy where affected. Match the claims to verified app behavior and run `make docs-check`.

## 5. Follow-ups from the review

- [ ] 5.1 Keep a dismissed task away when Summarize Again words it differently ("Send the deck", then "Email the slides over") without hiding another task of the same sentence. Extend `MeetingSummaryStoreTests.aDismissedTaskHidesNoOther`.
- [ ] 5.2 Do not count company and place names as people in the filter for overview and topic lines (`MeetingCommitments.promisesWork`). "Acme will host the site from March" and "The Boston office will close in June" stay; "Jon will send the deck" still goes.
- [ ] 5.3 Keep the other fact when a line is dropped for the task in it. Verify with the forty free tickets in `theater`: "We promised the school forty free tickets and Tessa will design the program booklet" leaves the tickets on the page.
- [ ] 5.4 Make Add All, Add and Dismiss respect a decision made in another window that this one has not shown yet: Add All skips a task that was just dismissed, and Dismiss leaves one that was just added. Test both with two windows and Undo.
- [ ] 5.5 Let the model's second request decide where a word list cannot. When an answer may take a task back without naming it ("She can't do it, she's on leave.", "The hotel is too expensive, cancel it."), ask instead of dropping the task. Find decisions the same way ("We switch to Globex in May.", "Fine, Tuesdays it is."): 4 of 14 expected ones are shown today, and "Do we keep the studio?" and "We keep the keys in the drawer." have to stay out. Do not extend the word lists.
- [ ] 5.6 Keep a requested task when the answer agrees and adds something: "Yes. I already have the address.", "Sure, they can't reach me before noon though.", "Sure. Never mind the price, right?" and "Okay, they can't say no." all lose it today.
- [ ] 5.7 Refuse "So no decision yet on the gate." as a decision: the word "decision" settles nothing there.
- [ ] 5.8 Say something in the export of a meeting that has only suggestions. Today the file shows the model line with nothing above it and does not say why.
- [ ] 5.9 Engine: wait for memory without the turn when background work has to load its model. `ModelManager.model(for:)` calls `admit` with `interactive: true` and no job id, so the first try of a summary holds its turn for 30 s and an Ask question waits behind it. The page then says "Getting the language model ready" and not "Waiting for free memory". Not for 0.0.2: Ask needs the same model and could not load it then either.
- [ ] 5.10 Engine: stop a load that was cancelled. More than two minutes after Cancel the service was still loading Qwen4 4-bit and held its turn. `ServiceVerifier`, `ModelVerifier` and `HaloLoader` never check for cancellation.
- [ ] 5.11 See a summary written by itself after a real wait for memory. A run of 33 minutes with Qwen4 4-bit showed the wait and Cancel, but whenever enough memory was free another run held the GPU. `MeetingSummarizerTests.aModelThatCannotLoadIsAWaitForMemory` covers it with a fake service.
- [ ] 5.12 Refuse a suggested task whose only quote speaks about the notes or the task list. 4 of 24 orders spoken in a call became a suggestion on the 4B, one of them on Qwen4 too, each with the order as its quote. Ordinary work such as "Please add the budget to the notes" stays.
- [ ] 5.13 Refuse a speaker name that is a sentence. A false claim inside a name is shown as a task's owner.
- [ ] 5.14 Check a topic with several sentences one sentence at a time, as openings are (D33). Of the recorded ones the checks drop 8 of 45 from Qwen4, 25 of 79 from the 9B and 3 of 4 from the 4B, and in all but one at least one sentence would have passed alone. Each newly shown sentence has to be read beside its transcript first.
- [ ] 5.15 Notice a sentence that limits the one before it without a known word (D33): "The plant in Ohio closes. Management denies it." or "Interns excluded." If the second is refused, the first still shows alone.
- [x] 5.16 Let only models that passed the summary test write summaries (D35). Verify: `MeetingSummarizerTests`, `LanguageModelCoordinatorTests` and `SettingsWindowTests` cover each language model, both sentences, a change of the main model while meetings wait, and launch.
