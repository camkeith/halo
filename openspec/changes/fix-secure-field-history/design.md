# Design: fix-secure-field-history

## Context

The rule this change enforces (lead, 2026-12-07): words dictated toward a password field must never be kept anywhere. "Anywhere" means the encrypted library (the `dictation` row, its FTS entry, its `recording` row and the audio file, including the `Staging/` journal), `LastTranscript` (Paste Last, Copy Last, the "as Spoken" alternates, the island's last-dictation row), the cleanup model's request, any learning, and the logs.

Sources:

- Synthesis section 2.8 item 2: refuse if the focused element's subrole is `AXSecureTextField`. Section 4.7: "Exclusions: password fields, banking apps, Halo's own windows | must". Section 2.8 item 9 ("Recovery: text in History and on the clipboard, paste-last available") is the general rule for a dictation that was not typed; this change makes the secure field the one exception (Conflict C1 below).
- `docs/research/gap-text-insertion-app-conformance.md` section 7.3: synthetic paste and Unicode typing land in an `NSSecureTextField` with Secure Event Input on (8/8); only the AX write is refused, so "the OS will not stop Halo; the subrole check must." The same report's table (section 5, "Password fields (any)") says "must not read" and "Refuse by policy".
- `docs/research/07-macos-integration.md` section 5.2 (password fields: "Do not insert") and its context table ("Never read values of `AXSecureTextField`").
- `docs/research/01-wispr-flow.md` section 3.11: Wispr Flow excludes standard password fields from its context reads, but "custom web password fields on Mac may still be read", and its history is in the cloud. Halo's bar: the words never reach any store, local or remote.
- `docs/research/gap-dictation-personalization-context.md` (the context read excludes password fields; learning never runs in secure fields).
- `openspec/changes/add-dictation-history/design.md` D3 (the controller's sink only enqueues; one terminal event per session), D4 (recovery), D12 (logging).
- `openspec/changes/add-dictation-cleanup/design.md` D11 (history gets the raw and cleaned words after cleanup, before insertion; that ordering is what created this hole).

### The code today (`develop`, f5c4f01)

- Key-down: `DictationController.targetRead` feeds `secureFieldDetected` when `read.isSecure`; `DictationMachine` answers `.cancel` plus `settled(failed(notInserted(.secureField, appName: nil)))`; `cancel` calls `historyEnded(session, keepingAudio: false)`, which sends `discarded`; `DictationHistory.discard` calls `LocalStore.discardDictation`, which closes the journal and shreds (`deleteDictationNow`). No cleanup, no `LastTranscript`. Correct.
- Release (`deliver`): `now` is captured for an uncancelled, unheld session; cleanup runs with `now`'s bundle id; after a model request the target is re-read (`fresh`) and may replace `now`; then `historyTranscribed` and `keep` run; then the hands-free focus rule; then `inserter.insert`, whose route is a pure function of `now.plannerTarget` (`InsertionPlanner.route` returns `.refused` for `.focused(_, secure: true)`). So every insertion-time refusal is already knowable from `now` before cleanup.
- `DictationHistory.outcomeCode` maps every `.failed(.notInserted)` to `held`; `settle` writes it with `setDictationOutcome`.
- The island (`IslandHost.driveFailure`) sends `pasteFailed(appName:)` for every `notInserted` reason: title "Couldn't type into <app>.", action Paste (Paste Last), announcement "Couldn't type into <app>, copied instead".

## Goals and non-goals

Goals: no trace of a secure-field dictation's words or audio in the library, in memory for Paste Last or Copy Last, in a cleanup request when Halo knew in time, or in a log; a plain, true notice; tests for each path, including crash recovery.

Non-goals: see the proposal's Out of scope (older rows, Secure Event Input refusal, island copy for other reasons, a banking exclusion list, custom web password fields).

## Decisions

### D1. Refuse at release before cleanup, with one check after each target read

In `deliver`, right after `now` is captured, and again right after the post-model re-read (on `fresh`, whether or not it replaces `now`, because a field that turns secure in place keeps its element token), the controller tests `isSecure` (`InsertionTarget.isSecure`, the same subrole the planner uses). The first check also tests the key-down read `start`: when `start?.isSecure == true || now?.isSecure == true`, the session is refused, whether or not Esc has set `session.cancelled` (an Esc can arrive while the release read is in flight, and the refusal must still win; implementation note, 2026-12-07). `start` matters in one narrow case: the key-down AX read can return after release (the system-wide AX timeout is 0.25 s, `AccessibilityClient.swift`, the minimum hold is 300 ms, and reads are serialized on the AX queue), and `DictationMachine` drops `secureFieldDetected` once the session is no longer active and unpaused (`DictationMachine.swift`, the `active.session.id == id && !isPaused` guard). Without the `start` test, words dictated into a password field would then be cleaned, kept and typed into whatever ordinary field has focus at release. The `start` test also covers a held session (`holding != nil`, where `now` is nil) that began in a password field. When the check is true:

- `outcome = .failed(.notInserted(.secureField, appName: (now ?? start)?.app.name))`;
- `historyEnded(session, keepingAudio: false)`, so history gets `discarded`, never `transcribed`;
- no `caretContext` lookup, no `clean` (on the first check), no `keep`, no `inserter.insert`;
- the session still ends through the normal tail of `deliver` (`snapshot?.cancel()`, `feed(.settled)`, `logDone`), so the machine, the bar and the island see one settle.

Implementation shape: a small private helper `refuseSecure(_ session:, _ target:) -> DictationOutcome` that sets `session.refusedSecure = true`, does the history hand-off and returns the outcome, called from both points, keeps `deliver` readable.

Release read for the check (review fix, 2026-12-07). The release target is read whenever an app is frontmost (or the key-down app is known), even when Esc has already set `session.cancelled` or the machine finished the session with a hold reason. An Esc can arrive while the words are still being transcribed, before the release read would start; gating the read on `!session.cancelled` then left `now` nil, so a dictation released into a password field was cleaned and kept as a cancelled transcript. Only the insertion still depends on `cancelled` and `holding`: the read becomes the insertion target `now` only when neither was set before it started. The post-model re-read likewise runs its `isSecure` test whatever `session.cancelled` is; only the focus-move handling needs an uncancelled session with an insertion target (test `anEscBeforeTheReleaseReadStillRefusesAPasswordField`).

Failure paths (review fix, 2026-12-07). When transcription fails (`noSpeechEngine`, `transcriptionFailed`, `microphoneUnavailable`), `deliver` awaits the key-down read and reads the release target too; when either is a password field, the session is refused through `refuseSecure` (history gets `discarded`, so no untranscribed audio is kept for Transcribe in Dictations), otherwise history gets `untranscribed` as before. `cancelKeepingTranscript`'s background failure awaits the key-down read and keeps no audio when it found a password field (tests `aSecureKeyDownReadWithAFailedTranscriptionKeepsNoAudio` and `aSecureKeyDownReadWithAFailedTranscriptionAfterEscKeepsNoAudio`).

The same `start` test guards `cancelKeepingTranscript`'s background path (Esc after 300 ms while listening): when the key-down read answers a password field only after Esc, the words are discarded, not cleaned and kept as a cancelled transcript (implementation note, 2026-12-07; test `aSecureKeyDownReadThatReturnsAfterEscKeepsNothing`).

The late-Esc block at the end of `deliver` (`if session.cancelled, !insertedWords`) rewrites whatever `lastTranscript` holds as `cancelled: true`, with no session id check, and then sets `outcome = .cancelled`. For a refused session `lastTranscript` is the previous, legitimate dictation (D4), so the block would mark it cancelled (and the status item would then say "Cancelled. Use Paste Last Transcript to insert it anyway."), and it would relabel the refusal. The check runs only when `!session.cancelled`, but an Esc can arrive while the release read or a model request is in flight. Rule: a secure refusal wins over a late Esc, and the late-Esc block is skipped as a whole (the `lastTranscript` rewrite and the outcome) when `session.refusedSecure` is set, so the history, the notice and the previous transcript all agree. An Esc while the session is finalizing has already made `DictationMachine` settle it as `cancelled` (it emits `cancelKeepingTranscript` with that settle and drops the session from `finalizing`), so the machine ignores `deliver`'s later `settled`. For a refused session that Esc cancelled, `deliver` therefore calls `settledSignal` itself with the secure outcome (second code review, 2026-12-07): `lastOutcome`, the published `settled` signal and the shown notice become `notInserted(.secureField)`, after the `cancelled` settle the Esc published (tests `aLateEscDuringARefusalKeepsThePreviousTranscript` and `anEscBeforeTheReleaseReadStillRefusesAPasswordField` check both settles and `lastOutcome`).

Second model request (second code review, 2026-12-07). When push-to-talk cleans again for a target that moved during the first model request, the second request can take the deadline and its grace too, so when it asked the model the target is read once more after it and a password field refuses the words through `refuseSecure` before `historyTranscribed`, `keep` and the insertion (test `aPasswordFieldDuringTheSecondCleanupIsRefused`).

Why here and not in `TextInserter`: the inserter runs after history and `LastTranscript` already have the words, and `deliver` sends history the text before insertion on purpose (add-dictation-cleanup D11: history must have the words even when insertion hangs). Moving the hand-off after insertion would change that decision for every dictation. Checking the target the inserter will use is exact (the route is a pure function of it) and costs nothing: `now` is already read.

The `fresh` re-read happens only after a model request, so in that one case the cleanup model in `HaloSpeech.xpc` has seen the words (in memory, for one request, never logged or stored, add-dictation-cleanup D12). Nothing is kept afterwards. This is the residual exposure R1.

Alternative rejected: re-reading the focused element right before `inserter.insert` as a third check. The inserter does not re-read either, so a field that turns secure after the last read is typed into today as an ordinary field; that is an insertion-layer race (the element changed under the paste), not a history leak, and is out of scope.

### D2. Hands-free: a password field at the end wins over the focus-change rule

The D1 check runs before `focusChanged(from:to:)`. Today a hands-free (toggle or locked) session that started in an ordinary field and ends with the focus in a password field is held as `focusChanged`, kept in history and in `LastTranscript`. After this change it is refused and discarded.

Halo cannot tell whether words spoken after focus moved were intended for the password field. On 2026-12-08 the integration lead confirmed that a detected password field takes precedence over the hands-free focus-change rule. Halo discards the current dictation and preserves the previous Paste Last entry. The same rule applies when transcription returns only whitespace.

### D3. History boundary backstop

`DictationHistory.settle` discards (through the existing `discard(id, reason:)`, reason code `secureField`) when the outcome is `.failed(.notInserted(.secureField, _))`, instead of writing an outcome. After D1 the controller never sends `transcribed` for such a session, so this branch is reached only by a caller that does (a future meeting or command path, or a regression). It is three lines and makes "no row with a secure-field outcome" a property of the sink, which tests can check directly. `outcomeCode` keeps mapping the other `notInserted` reasons to `held`; the existing test row `(.failed(.notInserted(.secureField, appName: nil)), .held)` changes to "no row".

The log line is the existing form `history discard reason=secureField` (matches `^history discard reason=\w+$`, add-dictation-history D12).

Alternative rejected: a backstop that also clears `LastTranscript` after the fact. After D1, `keep` is never called for a refused session, so `LastTranscript` cannot hold its words; a clear-after-the-fact branch would be dead code (CLAUDE.md: no error handling for impossible scenarios).

### D4. `LastTranscript`: never set for the session; the previous one stays

The refused session never calls `keep`, so `LastTranscript` keeps whatever it held before (the previous dictation, or nil). Paste Last and Copy Last therefore do nothing for the refused dictation: they act on the previous transcript exactly as they did before the refused dictation started. Pasting into the password field itself is refused by the inserter as before. The island's last-dictation row keeps showing the previous dictation.

Alternative rejected: clearing `LastTranscript` to nil. It would also drop the previous, legitimate dictation, which the user could paste a moment earlier, and gains nothing for privacy.

### D5. One sentence, everywhere

Copy (plain, past tense, no blame, no jargon): **"Not typed into a password field, and not kept."**

- `FloatingBarNotice.secureField.message` (the bar; its VoiceOver label is the message, add-floating-bar).
- `StatusItemController` notice for `.failed(.notInserted(.secureField, _))`.
- The island: new `IslandFault.secureField`, `NoticeKind.secureField` (title as above, action "OK", effect dismiss, symbol `lock.fill`, `warning` tint like the other attention notices, no gold), new `IslandEvent.secureFieldRefused`, and `IslandAnnouncer.secureField()` returning the same sentence with `highPriority: true` (it replaces the false "copied instead" announcement for this reason). `IslandHost.driveFailure` maps `.notInserted(.secureField, _)` to it before the generic `notInserted` case.
- Onboarding's Any app step (`AnywhereMessage.secureField`): "That's a password field, so Halo didn't type your words there or keep them." (the step's messages are sentences addressed to the user, so it keeps that voice).

The island notice's `need` is measured, not guessed: the existing notices list a measured width (add-notch-island design 9.5). The sentence is long: at SF Pro 13 medium (the label style) "Not typed into a password field, and not kept." measures about 282 pt, and `couldNotType`'s need (266.8 pt for a 156.2 pt title and a 29.1 pt "Paste") implies about 81.5 pt of glyph, padding and spacing, so `secureField`'s need is about 380 pt, above the 320 pt notice floor. Three consequences:

- **Measuring.** `IslandNoticeView.body` frames itself to `kind.need`, so measuring the framed view only reads back the number it was given. The notice's unframed content (the `HStack` with the glyph, the one-line title, `Spacer(minLength: sm)` and the button, with `.padding(md)`) moves into an internal `IslandNoticeContent` view that `IslandNoticeView` frames; the HaloUI test hosts `IslandNoticeContent(kind: .secureField, actionTitle: "OK").fixedSize()` and asserts `NoticeKind.secureField.need >= fittingSize.width`. The need is recorded as a literal (rounded up to 0.1 pt, like the other six), and the test keeps only that lower bound with no exact-width assertion, because CI's macOS image can differ from the dev Mac in font metrics; a larger need costs a few points of width, a smaller one truncates.
- **The live island.** `IslandHost.bodySize(for:)` returns `BodyWidth.noticeFloor` (320 pt) for every fault, and passes the same width to the hull (`LiveShape`), so a 380 pt notice would be clipped (the end of the sentence and the OK button). The fault width becomes `BodyWidth.noticeBody(kind:) = max(noticeFloor, kind.need)`, a pure HaloUI function used for both the panel frame and `LiveShape`. Every existing need is below 320 (the largest is `microphone`, 311.1), so the six existing notices keep their 320 pt body exactly. A HaloUI test asserts `noticeBody(.secureField) >= need` and `noticeBody(k) == 320` for the six others. The pure `BodyWidth.width` flare rules are not wired into the host by this change.
- **The width table.** `NoticeTests.sixNoticesMatchTheWidthTable` loops over `NoticeKind.allCases` expecting 320 and 331; with a need near 380 that fails for the new case, so the loop iterates the six existing kinds explicitly and `.secureField` gets its own literal rows from `BodyWidth.width`.

The island host's two mappings (failure to event in `driveFailure`, fault to notice in `currentNotice`) become pure static functions (`IslandHost.event(for: DictationFailure, app: String?) -> IslandEvent` and `IslandHost.notice(for: IslandFault, appName:, noFieldSaved:, session:) -> Notice?`, with `Notice` internal rather than private), so an AppTests case can check that `.notInserted(.secureField, "Safari")` maps to `.secureFieldRefused`, that `.notInserted(.focusChanged, ...)` still maps to `.pasteFailed`, and that the secure notice's action is "OK" with effect `.dismiss`. A grep could not catch a case placed after the generic `notInserted` case.

Motion: no new motion. The notice uses the island's existing fault entry and the bar's existing notice state; state is shown by the mark as before (owner directive: motion, not words; the words are the secondary label and the VoiceOver line).

### D6. Key-down path unchanged; proven end to end

No code change on the key-down path itself (the one key-down case it misses, a read that returns after release, is closed by D1's `start` check). A new AppTests case drives the sink in the key-down order (`began`, less than one second of `audio`, `discarded`) through a `TemporaryStore` and checks that no `dictation` row, `recording` row, `Staging/` file or `Audio/` file remains. The existing `secureFieldAtKeyDownCancelsWithoutWaitingForCapture` already checks `lastTranscript == nil` and the settle.

### D7. Recovery after a crash

The journal is durable from `began` (add-dictation-history D2), so the question is what a crash can leave behind.

- **Secure at key-down.** `discarded` is enqueued when the AX read returns (milliseconds after key-down). The first audio frame is sealed only when a full second (16,000 samples) has arrived, and recovery deletes a journal with no complete frame (`recoverJournal`, existing test `aJournalWithNoCompleteFrameIsDeleted`). A crash before the discard commits therefore leaves nothing that recovery keeps, unless the discard is delayed by more than one second behind the history queue.
- **Secure at release.** Halo learns the field is secure only at release. A crash before release cannot be told from any other interrupted dictation, and recovery keeps it (it never types it). `deliver` runs only after any earlier session's delivery and after this session's transcription (a sliding window beyond 15 s, or a cold model load, can take seconds), so `finish` starts the password field check at key release instead (second code review, 2026-12-07): a `releaseCheck` task awaits the key-down read, reads the release target and, when either is a password field, calls `historyEnded(session, keepingAudio: false)` at once, so `discarded` is enqueued one AX read after release (test `aPasswordFieldAtReleaseIsDiscardedBeforeTranscriptionEnds`). `deliver` refuses when that check found a password field, as well as on its own reads. The capture tee journals nothing after the discard (it checks `journal == .recording`). The check adds one AX read per dictation at release; it runs on the AX queue while the words are transcribed, so it normally finishes before `deliver`'s own read starts (the end-to-end latency was not re-measured on this branch). The speech session is not cancelled early: its words stay in `HaloSpeech.xpc`'s memory until the refusal, as for any dictation. A crash or Quit between release and the discard's commit (one AX read plus one store transaction behind the already-queued audio events) leaves a `recording` row that recovery would transcribe and keep. This window is the residual risk R2.
- **After the discard commits,** nothing remains: `deleteDictationNow` deletes the `recording` row (the wrapped file key) and the `dictation` row in one write, truncates the WAL and unlinks the file (`shred`). A new HaloData test discards a multi-frame journal, closes the store, reopens it and checks `lastRecoveryCounts == (0, 0)`, no rows and no files in `Staging/` or `Audio/`.

Alternative considered: a durable "refused" mark written before the discard so recovery can skip the row. It would be written through the same queue and the same kind of transaction, so it has the same window, and it adds a schema field. Rejected.

### D8. Rows stored before this change cannot be told apart

`dictation.outcome` stores `held` for every `notInserted` reason; no reason column exists (add-dictation-history D1, schema v3). A `held` row may come from a focus change, a long pause, sleep or a secure field. This change does not guess (for example from the app name or the text), does not migrate and does not delete. It is documented in `Packages/HaloData/CLAUDE.md` and here. Halo has not been released (Release builds are ad hoc until `add-release-pipeline`), so the only affected library is the owner's development Mac; the owner can delete such rows in Dictations.

### D9. Logs

Nothing new logs text, its length or the app name. The `dictation done` line for a release-time refusal reads `mode=pushToTalk outcome=notInserted reason=secureField route=none ... cleanup=none` (the inserter never ran; no transcript was cleaned when the first check refused). History logs `history discard reason=ended` for the D1 path and `history discard reason=secureField` for the D3 backstop. A HaloPlatform test dictates a random marker word toward a password field and reads the process's unified log (`OSLogStore(scope: .currentProcessIdentifier)`, the pattern in `AppTests/DictationHistoryTests.noTextReachesTheLog`). Swift Testing runs HaloPlatform tests in parallel and the key-down secure test logs a similar done line, so the primary assertions are the ones only this test can fail: no entry contains the marker, and no entry contains the app name "Notes". The done line is then matched by its shape for this session (`mode=pushToTalk`, `reason=secureField`, `route=none`, `cleanup=none` and the `audioMs` value of this test's fake audio), not by the presence of a phrase.

### D10. Learning and style memory

Nothing on `develop` learns from dictations (no dictionary, no style memory; Privacy Policy: "This build does not keep a dictionary of learned words"). The refused session has no history row and no `LastTranscript`, and the inserter never ran, so any later learner that reads kept dictations or landed insertions cannot see it. The spec states this as a requirement so `add-personalization` (in flight) keeps it: that change records learning pairs only after an insertion lands (its D12 insertion record), and its snap pass runs inside `deliver` after cleanup; at the merge, the D1 check must stay before the personalization call so refused words never reach the snap pass or a learning record. Listed under Integration.

### D11. Offscreen review

Two new `App/WindowSnapshot.swift` entries, rendered by `make snapshots`:

- `floating-bar-secure-field`: `FloatingBarFixtures.Sample.secureField` (`FloatingBarModel(kind: .notice(.secureField))`).
- `island-notice-secure-field`: a window from a new `App/Island/IslandFixtures.swift`, wrapped in `#if DEBUG` like the other fixture files, hosting `IslandBodyView(content: .notice(.secureField, NoticeKind.secureField.title, "OK"))` at `BodyWidth.noticeBody(kind: .secureField)` (the same function the live host uses, not a hand-picked width), with `HaloTokens.Color.islandHull` painted behind it and the hosting view's appearance forced to `.darkAqua`, as `IslandHost` does. The live island is always dark over a black hull, so the light and dark PNGs of this entry are identical by design; without the forced appearance the light pass would show dark ink on the hull, a state that never ships.

The reviewer checks both PNGs for truncation (the whole sentence on one line, the OK button whole), no gold, and the lock glyph's tint.

### D12. Privacy Policy

`docs/legal/privacy.md`, **Context read** paragraph, after the sentence "It does not keep what it read." (so no existing sentence is split): add "When Halo can see that the field you dictate toward is a password field, your words are not typed and not kept: Halo deletes that dictation and its audio from the library, does not keep it as the last transcript and does not learn from it. Halo can see this only in an app it may type into. If you have not allowed Halo to type, or you allowed it only in chosen apps and this app is not one of them, Halo cannot tell a password field from any other field, so it copies your words and keeps that dictation like any other it could not type. If Halo quits unexpectedly before it finishes that dictation, it may be recovered like any other cut-off dictation, and you can delete it in Dictations." The learning clause came with the add-personalization merge, the limit to fields Halo can see is R6 (second code review), and the last sentence is the honest bound from D7 and R2, and it matches the Dictations paragraph, which promises that a cut-off dictation is recovered. The app copy `App/Resources/Legal/privacy.md` is the same bytes (lint guard 12, smoke check 16). The effective date stays unless the lead's legal change sets a new one at merge (see Integration). The Terms are unchanged.

### D13. The toast port happens at the merge, not on this branch

Lead default (2026-12-13): #71 (notch toasts) merges into develop before this change, so this branch does not merge the unmerged #71 branch (that would put all of #71 in this pull request). When develop has #71, the merge train merges develop and applies task 10.2: the D5 sentence in `NoticeCatalog` and `DialCatalog`, and D4 in the dial's last-dictation row. Rationale: the privacy fix stays reviewable on its own, and the wording follows D5 wherever the notice lives.

### D14. How the port landed (2026-12-14, with #71 on develop)

This replaces D5's island parts and D11's island entry, whose code (`NoticeKind`, `IslandFault`, `BodyWidth`, `DialView`, `IslandDial`, `IslandFixtures`) #71 removed.

- **One notice.** `NoticeCatalog.d9()` carries D5's sentence as its title, with no detail and no action. `NoticeMapping` already maps `notInserted(.secureField)` to it before the other reasons, so the bar, the notch, the toast and the status menu line show the same words once, announced by `NoticeCenter`. The title is below the 308 pt notch column and takes two lines on the bar card (`NoticeCopyFitTests`).
- **The dial.** `DialCatalog.Prefix.passwordField` says "Not typed into a password field, not kept", which fits the 296 pt meta row. #71 hid the words of `LastTranscript` whenever the last outcome was a refusal, because the words it held could be the refused ones. After D4 they are always the previous dictation's, so `IslandHost` shows them with their own time, Paste and Copy; with no previous dictation the dial is short and its meta row shows the refusal. `DictationController.lastTranscriptDisposition == .passwordField` (#71) stays as the display backstop: it needs a refused session that is also the last transcript, which D1 no longer lets happen.
- **Halo's own window.** #172 (dictation QA F1) writes into Halo's own fields through `OwnWindowText`, which inserts at the focus of that moment, not at the target `deliver` read. A password field focused in Halo between the two was refused by the inserter only after history and `LastTranscript` had the words. `deliver` now reads that focus once more just before history gets them; the check, `historyTranscribed`, `keep` and the write run in one main-actor turn, so the inserter cannot refuse later. D1's rejected third check was about other apps, whose target is not re-read by the inserter; this one is. The three `InsertionTarget.capture` calls this change added also pass `inserter.ownWindow`, so Halo's own focus is never read through AX.
- **Snapshots.** `floating-bar-secure-field` stays; `island-notice-secure-field` becomes `notch-notice-d9`.
- The synthesis row is 22b, because `improve-notch-island` took 22a.

### D15. An Esc while listening reads the focus too (review of 2026-12-14)

`cancelKeepingTranscript` tested only the key-down read. A dictation that started in an ordinary field, moved into a password field and ended with Esc before release or stop was cleaned, kept in history and offered by Paste Last, while the same Esc a moment after release was refused. `passwordFieldCheck` is now the one check (the D7 task, moved out of `finish`): it awaits the key-down read, reads the focus and discards the journal at once when either is a password field. `cancelKeepingTranscript` starts it at the Esc, unless the session is already delivering, whose own check covers it.

When it finds a password field, the refusal is published after the Esc's `cancelled` settle, as D1 does for a late Esc: `lastOutcome`, the signal, the state and the notice become `notInserted(.secureField)`. Without that the notch dial would read the `cancelled` outcome against the previous dictation and call it deleted, and the user would not learn why Paste Last has nothing new. The done line was already logged at the Esc, with `outcome=cancelled`; no second line is logged. The speech session still finishes in the background and its words are dropped (D7). The focus is read once, at the Esc: where it goes afterwards says nothing about words already spoken.

Two settles for one session is an exception to add-dictation D10. `DictationGuard` ignores a settle for a session that is not open, and the notch link and the Any app step show the latest outcome, so the second replaces the first. The contract comments (`signals()`, `DictationSignal`, `DictationGuard`, `Packages/HaloPlatform/CLAUDE.md`) now name it. `DictationMachine` itself still settles each session once.

### D16. The selection follows the context read's limits (issue #196)

`ContextReadWalker` read from `selection.lowerBound - before` to `selection.upperBound + after`, so a selected document was read whole, against the Privacy Policy's "up to about 2,000 characters around your cursor". Both limits now count from the selection's start: at most 1,500 units before it and 500 after it for `around`, 4,000 and 4,000 for `fieldRegion`. With no selection nothing changes. Text after a selection is read only while it fits the second limit.

Alternative rejected: skipping the middle of a long selection with two range reads. It costs a second AX message in a 60 ms budget for text the dictation is about to replace.

## Conflicts resolved

- **C1.** Synthesis 2.8 item 9 says text that was not typed stays in History and is pasteable. Resolution: the lead's 2026-12-07 security fix wins for secure-field refusals only; every other `notInserted` reason keeps the item 9 behaviour.
- **C2.** add-dictation-cleanup D11 says history gets the words before insertion and every check. Resolution: unchanged for every dictation except a secure target, which is decided before history gets anything.

The synthesis is the source of truth (CLAUDE.md section 1), so `tasks.md` 6.0 amends it in the same change: a section 10 row `22b fix-secure-field-history` in the style of 2a, and one clause on section 2.8 item 9 carving out the secure-field refusal (and D2's hands-free case). Without it, a later change that follows item 9 would bring the hole back.

## Supersedes

`openspec/specs/` is empty and the earlier changes are not archived yet, so this change cannot write MODIFIED deltas against them. Its spec states each exception as its own requirement ("Earlier requirements yield to a password field"), and `tasks.md` 6.4 records the reconciliation the archive step must make. The superseded requirements:

1. add-dictation, `dictation-session`, "Focus-change rule": a hands-free session whose focus changed keeps its text for Paste Last as `notInserted(focusChanged)`. Exception: when the focus ends in a password field, it is refused as `notInserted(secureField)` and nothing is kept (D2).
2. add-dictation-history, `dictation-history`, scenario "Held or focus changed": such a dictation is kept as `held`. Exception: never for a password field (D1, D3).
3. add-dictation-history, `dictation-history`, "History never delays insertion": "The transcribed text SHALL be handed to history before insertion starts." Exception: a dictation whose target is a password field hands history no text, only `discarded` (D1).
4. add-dictation-cleanup, `dictation-cleanup`, scenario "Focus moves during cleanup": a toggle or hands-free dictation follows the focus-change rule. Exception: when the target read again after the model request is a password field, it is refused as `secureField` (D1).

5. improve-notch-island, `notch-presentation`, "Words that must not show", scenario "Password field": the short dial with no words and no Paste after a refusal. It applies only when no earlier dictation exists; otherwise the dial keeps the previous dictation (D4, D14).
6. add-dictation, `dictation-session`, the `signals()` requirement: exactly one `settled` per session. Exception: a dictation cancelled with Esc and then refused at a password field settles as `cancelled` and then as `notInserted(.secureField)` (D1, D15).

## Dependency pins

None added, changed or removed. This change uses only code already in the repository (HaloPlatform, HaloData, HaloUI, the App target) and the pins in `Package.resolved` as they are on `develop` (f5c4f01). Nothing to verify upstream.

## Integration with in-flight changes

- **add-personalization** (`DictationController.deliver`, `keep`, `historyTranscribed` signatures change to `personalized`): merged into this branch from `develop` (8094181, then c67bcb4 with add-llm-service) on 2026-12-07. The D1 checks sit right after each target read and before `personalize` (CTC revert, snap, snippets, cleanup) in `deliver` and in `cancelKeepingTranscript`; a refused session never reaches `remember`, so it creates no insertion record for learning B, and its words reach no `learned` callback (test `anEscBeforeTheReleaseReadStillRefusesAPasswordField` checks `learnedPairs`). The add/add `App/Island/IslandFixtures.swift` is one enum with both fixtures over one window helper, and `IslandHost.notice(for:)` takes the personal notice as a parameter.
- **improve-notch-island** and **add-personalization** both add `IslandFault` and `IslandEvent` cases (`personal`); additive enum merges.
- **update-legal-terms** rewrites `docs/legal/privacy.md`. The D12 sentence is one addition to the Context read paragraph; whichever lands second re-applies it and keeps `App/Resources/Legal/` a byte copy.
- **add-meeting-capture** touches `FloatingBarModel` and adds notices; additive.
- **add-notch-toasts** (#71, `codex/notch-toasts-integration`, lands before this change): it replaces the island notices with `NoticeCatalog` and `DialCatalog`, and its D9 notice and `DialCatalog.Prefix.passwordField` still say "Not typed into a password field" without "and not kept". Its last-dictation mapping marks the current `LastTranscript` as `.passwordField` whenever the last outcome is a secure-field refusal; after this change a refused session never becomes `LastTranscript`, so that mapping would hide the previous, kept dictation. The port is task 10.2 at the merge, after #71 is on develop.
- Superseded on this branch: b47193a8 (floating bar glass legibility) was dropped at the 2026-12-13 develop merge because develop's #130 fixed the same thing.
- Snapshot counts in README.md and CLAUDE.md: `develop` at c67bcb4 (after add-llm-service) states 210 entries and 420 PNGs; with this change's two entries the figure is 212 entries and 424 PNGs (set in the merge). After the 2026-12-13 merge, develop states 213 entries and 426 PNGs, so the figure is 215 entries and 430 PNGs. The CLAUDE.md status lines are a union (this change's line after develop's personalization line), and the D12 sentences are re-applied to develop's Context read paragraph.

## Risks and mitigations

- **R1. The cleanup model sees the words when the field turns secure during a model request.** Only on the `fresh` re-read path. Mitigation: the request is in-memory in `HaloSpeech.xpc` and never logged or stored (add-dictation-cleanup D12); after the refusal nothing is kept. Stated in design and docs, not hidden.
- **R2. A crash or Quit between key release and the discard's commit.** The window is one AX read at release (at most the system-wide 0.25 s timeout, after a key-down read still in flight) plus one store transaction. Before the second code review the check ran only in `deliver`, so the window lasted until any earlier delivery and this session's transcription had finished; the release-time `releaseCheck` (D7) closes that. A field that turns secure only after release is refused later by `deliver`'s own reads, so for that case the window still lasts until transcription ends. The app has no termination handler, so a normal Quit in the window counts as a crash here. The `recording` row survives and recovery keeps it. Mitigation: D7 analysis (the key-down case is covered by the one-second frame rule); documented in the Privacy Policy. A durable mark would not shrink it.
- **R3. A field that turns secure after the last target read** (no re-read before the paste). Unchanged insertion behaviour; out of scope (D1 alternative). A held or cancelled session is read once at release (or at the Esc) for the check and kept when that read is ordinary; a field that turns secure after it is not seen.
- **R4. Hands-free behaviour change (D2)** may surprise a user who moved focus to a password field on purpose and expected Paste Last. Mitigation: the notice says the words were not kept, so the user knows to dictate again.
- **R6. A password field Halo cannot read.** Under typing not granted, or Chosen apps only with an app that is not chosen, `InsertionTarget.capture(readFocus: false)` returns an unreadable focus, so `isSecure` is false and no D1 check can fire; `InsertionPlanner` routes such a dictation to the clipboard (`typingOff`, `appNotAllowed`), and it is kept in Dictations and for Paste Last like any other copied dictation. Secure Event Input (`IsSecureEventInputEnabled`) needs no AX trust but is system-wide and is held by apps for reasons other than a focused password field (a terminal's Secure Keyboard Entry, for example), so it would refuse ordinary dictations; it stays out of scope with the insertion-layer refusal (proposal). Mitigation: the Privacy Policy, README.md and the synthesis promise the refusal only where Halo can see the field and say what happens otherwise (second code review, 2026-12-07).
- **R7. A paused dictation is judged by the focus when it ends (accepted).** A paused session that is held (the 30 minute expiry, or the Mac going to sleep) or cancelled with Esc while a password field has focus is refused and discarded, although its words were all spoken before the pause, perhaps into an ordinary field. D2's confirmed rule covers it: a password field at the end wins, and the private side is the default when Halo cannot tell. Judging it by the focus at the pause would need one more read at each pause and an exception in all of `deliver`'s checks. The notice says the words were not kept. Whether the lock screen's own password field can be read as the focus when a pause expires was not tested.
- **R5. The island notice is wider than the others.** Mitigation: measured need with a lower-bound test, the live body sized by `BodyWidth.noticeBody` (D5), and a snapshot rendered through the same function.

## Open questions

- Whether a later change should store the `notInserted` reason (a new outcome code such as `heldFocus`) so future rows can be told apart. Not needed for this fix, because secure-field rows are no longer stored at all.

## Review decisions

Plan review (2026-12-07), all findings verified against `develop` (f5c4f01) and applied:

- Synthesis not amended: applied (Conflicts resolved, task 6.0).
- Earlier change specs still require the removed behaviour: applied as option (b), a Supersedes list, a spec requirement stating each exception and archive note 6.4; D2 is gated on the lead's confirmation (D2, Open questions). Option (a), editing the four unarchived specs now, was not chosen: those changes belong to merged work the lead archives, and one exception list here is easier to reconcile than four edits.
- `start` secure but ignored by the machine: applied (D1, task 1.1, test 1.9).
- Late-Esc block marks the previous transcript cancelled (raised three times): applied; the whole block is skipped for a refused session, D1's description corrected, test 1.8 added.
- Privacy Policy insertion point and absolute claim (raised twice): applied (D12, task 5.1).
- Island fixture file unnamed, appearance and ground: applied (D11, task 4.5).
- Live island body fixed at 320 pt: applied with `max(noticeFloor, need)`, which leaves the six existing notices at 320 pt (D5, task 4.6).
- Circular width test and CI flakiness: applied; the unframed content is measured and only a lower bound is asserted (D5, task 4.3).
- Release-path tests race the key-down read: applied (tasks 1.2, 1.4, 1.6 wait for the read and assert `appName: "Notes"`).
- No in-place secure test: applied (task 1.5 has both variants).
- Island host mapping checked only by grep: applied (pure static functions and an AppTests case, D5, task 4.2).
- Log assertions that cannot fail: applied (D9, tasks 1.2, 1.6, 2.4); the caret-read assertion in 1.2 is dropped because `deliver` never issues an AX caret read.
- No search index check: applied (task 2.2).

No finding was rejected.

Code review (2026-12-07), fixed on this branch:

- Stale base, 12 conflicting files, deliver rewritten by add-personalization (raised four times): `develop` merged in; the D1 checks placed before `personalize` and `remember` (Integration); the secure controller tests pass against the personalized deliver.
- Esc before the release read skipped the check: the release read runs for the check whatever `cancelled` and `holding` say, and so does the post-model check (D1 "Release read for the check").
- Failure paths kept a password-field dictation's audio as untranscribed (raised three times): refused or discarded (D1 "Failure paths").
- D2 recorded as confirmed in the proposal but open in the design and synthesis: no confirmation is recorded, so the proposal now says it is pending, matching the design, the gate in `tasks.md` and synthesis row 22a.
- Nit, `IslandHost.Notice` Equatable unused: removed (its `Effect` stays Equatable for the mapping tests).
- Nit, crash-after-discard test closes the store: kept. `LocalStore` has no way to drop the connection without closing it, and the discard's commit is what the test proves durable; `close` adds no write that the commit had not already made.
- Nit, `Session.refusedSecure` duplicates the outcome: kept. The late-Esc block must tell this change's refusal from an inserter outcome with the same reason, after `keep` ran.

Second code review (2026-12-07), fixed on this branch:

- A late Esc left `lastOutcome`, the published settle and the notice at `cancelled`: `deliver` publishes the secure settle itself when Esc had already settled the session (D1); both Esc tests assert `lastOutcome` and the settled sequence.
- The release-time refusal reached history only after transcription and any earlier delivery: `finish` starts the check at key release and discards at once (D7, R2 corrected).
- The policy, README.md and synthesis promised more than Halo can detect when it may not type: the wording now covers only fields Halo can see and says what happens otherwise (R6, D12, spec "A field Halo cannot read"). The Secure Event Input alternative was rejected (R6).
- Push-to-talk's second model request had no password field check after it: one more target read after it (D1 "Second model request").
- D2's gate: still open. Recording the lead's decision is the lead's step; nothing on this branch records a confirmation.
- Nits fixed: a secure key-down read during a hands-free pause now ends the session (`DictationMachine` no longer ignores it while paused; test `secureFieldWhilePausedCancels`); the island notice's long-title fallback uses `BodyWidth.noticeBody(kind:)`, never less than the kind's need; tasks.md's extra blank line; the CLAUDE.md status line on where the post-model re-read sits; D12 and task 5.1 now quote the shipped sentence; task 1.1's call-site count noted.

Independent review (2026-12-14), each finding checked against the code:

- Esc while listening kept a password field's words: confirmed (the new test fails on the old code) and fixed (D15).
- Two settled signals where the contract says one: confirmed; the contract statements and the Supersedes list name the exception (D15).
- A held, paused session is judged by the focus when it ends: confirmed; recorded as accepted under D2's confirmed rule (R7).
- Issue #196, no cap on selected text in the context read: confirmed and fixed (D16).
