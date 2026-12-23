# Tasks

Read `design.md` first. Branch from `develop`, one branch and one pull request per slice, in this order. Slice 1 can start now; rebase when `feature/engine-qwen4` merges (same `Package.swift`, other lines). Copy this folder to `openspec/changes/add-meeting-speakers/` (with an `.openspec.yaml` like the one in `add-meeting-notes`).

Rules for every slice:

- Migration files are named here by their tables. The build order gives the number. Pin each new file by SHA-256 and add its name to the lists in `OpenTests`, `VaultMigrationTests`, `GraphSchemaTests` and `MigrationTests`. Never edit an older migration.
- Sample people are Cameron or Jon. No audio file goes into Git.
- Logs hold counts, milliseconds and codes only. Never a name, a voice summary or text.
- A slice is done when `make lint`, `make build`, `make smoke`, `make test` and `make docs-check` pass, its snapshots were looked at in light and dark, and `CLAUDE.md`, `README.md` and the touched package guides say what exists now.

## 1. Slice 1: who said what (the main request)

- [x] 1.1 **Check the trait first.** In `Packages/HaloML/Package.swift` set `traits: ["Diarizer"]` on FluidAudio and replace the comment "FluidAudio's traits stay off". Change the two lines about the trait in `Packages/HaloML/CLAUDE.md`. Run `make resolve`, then `make build`.
  Verify: the build log has `-DDiarizer` for FluidAudio and neither `-DTTS` nor `-DNemoTextProcessing`; `Package.resolved` gained no package; a test in `HaloSpeechEngineTests` that names `OfflineDiarizerManager.self` compiles; `make smoke` passes. If other traits appear, do the fallback in design D1: `Scripts/vendor-fluidaudio.sh` (tag 0.18.5, commit `84f3724aa6fd7b53cb90360270acdf0276665fb4`, targets `FluidAudio`, `FastClusterWrapper`, `MachTaskSelfWrapper`), a rule in `Scripts/lint-guards.sh` like the LlamaCPU one, and a `LICENSING.md` row. Coordinate with `feature/engine-qwen4`, which edits the same file.

- [x] 1.2 **Model entry.** Add `ModelRegistry.speakerSeparation` in `Packages/HaloCore/Sources/HaloCore/Models/ModelRegistry.swift`: id `speaker-diarization-coreml`, repo `FluidInference/speaker-diarization-coreml`, revision `df2625ac79a7ac6b65ad868fee6d80f320da4232`, the files in the table at the end of this document (21,599,417 bytes), license `CC-BY-4.0`, attribution: "Speaker separation: pyannote community-1 segmentation, WeSpeaker embedding and PLDA by BUT Speech@FIT, converted to Core ML and modified by FluidInference. CC BY 4.0." Append it to `ModelRegistry.meetings`. Add "Speaker separation" to `App/ModelDisplayName.swift`. The download queue, About and the meeting ledger read `meetings` already.
  Verify: update `RegistryTests` (ids, pins, byte totals); `ModelSpecCodingTests` and `ModelDisplayNameTests` pass; the opt-in `RegistryPinTests` confirms the pins against the repository.

- [x] 1.3 **Contract.** In `Speech/SpeechContract.swift`:
  - `SpeechSessionRequest.separateSpeakers: Bool?` (decoded with `decodeIfPresent`).
  - `LiveTranscriptSegment.speaker: Int?`, an index into the list below. Nil when no speaker was placed.
  - `public struct SeparatedSpeaker: Codable, Sendable, Equatable { public var speechMilliseconds: Int }`
  - `MeetingTranscript.speakers: [SeparatedSpeaker]?`, in order of first speech; nil means separation did not run.
  Verify: coding tests decode a payload without the new keys.

- [x] 1.4 **The separator.** New `Packages/HaloML/Sources/HaloSpeechEngine/SpeakerSeparator.swift`:
  - `struct SpeakerTurn { var speaker: Int; var start: Int; var end: Int }` (milliseconds).
  - In `SpeechBackends.swift`: `protocol SpeakerSeparation: Sendable { func turns(in samples: [Int16]) async throws -> [SpeakerTurn] }` and a loader typealias next to the echo one.
  - The actor behind it loads the models (design D2, D3), sets `segmentation.batchSize = 8` and `postProcessing.exclusiveSegments = true`, and maps "S1"... to indexes by first speech. `.noSpeechDetected` returns `[]`.
  - Its `AudioSampleSource` converts Int16 to Float. Before each read it waits, in 50 ms steps, while `blockingSessions > 0` and until one second after it was last above 0. A cancelled flag makes it throw `CancellationError`.
  - The whole run sits inside `withTaskExecutorPreference` with a `TaskExecutor` over a concurrent `DispatchQueue` at `.utility` (design D3), so a waiting read blocks none of Swift's shared threads. Two reads can wait at once.
  - Call only `initialize(models:)` and `process(audioSource:...)`. `load`, `prepareModels` and a manager without models download by themselves.
  - `SpeechEngine.loadedSpeakerSeparator()` copies `loadedVoiceDetector()` (`loadVerified`, nil when not installed). Unload it after the pass.
  Verify: tests of the source with an injected clock: a read waits while a session is open and for the second after it, then returns the right samples; cancel during the wait throws. A test that a waiting read runs on the run's own queue, and that 16 other tasks still finish meanwhile. Not installed, or an empty folder, gives nil. A new rule in `Scripts/lint-guards.sh` rejects `OfflineDiarizerModels.load` and `prepareModels` in `Packages/HaloML/Sources`; check once that it fails on a planted line. Opt-in model test: a dictation session opened in the middle of a run pauses it, and the turns equal those of a run without a pause.

- [x] 1.5 **Words to speakers.** New pure `SpeakerAlignment` in `HaloSpeechEngine` with the rules in design D4 (overlap, 500 ms, single odd word). `MeetingSegmenter.segments` takes an optional speaker per word and also breaks where it changes. It also ends a line at `。`, `？` and `！`, which no other plan owned (`replay` needs it for Japanese and Chinese).
  Verify: table tests: change in mid-sentence, one odd word, "Yes." between two turns, gap over 500 ms, no turns.

- [x] 1.6 **The pass.** `MeetingRepass` takes an optional separator. With one, it keeps the processed samples as `[Int16]` and the placed words of every block; `finish()` runs the separator and cuts segments once, keeping each word's `gated` state. Over 4 hours it drops the buffer. The Apple decoder uses `makeTimedSession` then, and `makeSession` if that throws. `cancel()` clears everything and stops the separator. `SpeechEngine.beginMeetingSession` passes the separator when `separateSpeakers == true`. In `SpeechServiceResponder`, keep a finishing meeting in a table of its own until it has replied, like `timing`, so that `cancelSession` and `deinit` reach it; a cancelled finish still replies. `MeetingPostPass` wraps its `finishMeetingSession` call in `withTaskCancellationHandler` and sends `cancelSession`. Log `meeting speakers count= ms= pausedMs=` or `meeting speakers failed reason=`.
  Verify: `MeetingRepass` tests: without a separator the result is identical to today; with a fake one, segments split; a failing one gives the plain transcript with `speakers == nil`. Responder test: cancel during `finish()` ends the separator and frees the samples. `MeetingPostPassTests`: Resume during separation starts the new recording's pass without waiting for the old one.

- [x] 1.7 **Store.** New migration "meeting speakers":
  ```sql
  CREATE TABLE meeting_speaker (
    id TEXT PRIMARY KEY NOT NULL,
    meeting_id TEXT NOT NULL REFERENCES meeting(id) ON DELETE CASCADE,
    track TEXT NOT NULL CHECK (track IN ('me','others')),
    ordinal INTEGER NOT NULL CHECK (ordinal > 0),
    name TEXT,
    person_id TEXT REFERENCES entity(id) ON DELETE SET NULL,
    is_owner INTEGER NOT NULL DEFAULT 0 CHECK (is_owner IN (0,1)),
    named_by TEXT CHECK (named_by IN ('owner','voice')),
    merged_into TEXT REFERENCES meeting_speaker(id) ON DELETE SET NULL,
    CHECK (name IS NULL OR person_id IS NULL),
    CHECK (is_owner = 0 OR (name IS NULL AND person_id IS NULL)),
    CHECK (merged_into IS NULL OR merged_into <> id)
  ) STRICT;
  CREATE INDEX meeting_speaker_meeting ON meeting_speaker(meeting_id, track, ordinal);
  CREATE INDEX meeting_speaker_person ON meeting_speaker(person_id);
  CREATE INDEX meeting_speaker_merged ON meeting_speaker(merged_into);
  ALTER TABLE transcript_segment ADD COLUMN speaker_id TEXT REFERENCES meeting_speaker(id) ON DELETE SET NULL;
  ALTER TABLE transcript_segment ADD COLUMN speaker_moved INTEGER NOT NULL DEFAULT 0 CHECK (speaker_moved IN (0,1));
  CREATE INDEX transcript_segment_speaker ON transcript_segment(speaker_id);
  ALTER TABLE meeting ADD COLUMN compares_voices INTEGER NOT NULL DEFAULT 0 CHECK (compares_voices IN (0,1));
  -- Forgetting a person also clears names typed for a speaker before it was linked to them.
  CREATE TRIGGER meeting_speaker_person_erased BEFORE DELETE ON entity BEGIN
    UPDATE change_set SET undo_state='tombstone', pin_until=NULL WHERE id IN (
      SELECT change_set_id FROM change_field WHERE object_kind='meetingSpeaker' AND object_id IN (
        SELECT id FROM meeting_speaker WHERE person_id=old.id
        UNION SELECT object_id FROM change_field
          WHERE object_kind='meetingSpeaker' AND (before_value=old.id OR after_value=old.id)));
    UPDATE change_field SET before_value=NULL, after_value=NULL
    WHERE object_kind='meetingSpeaker' AND object_id IN (
      SELECT id FROM meeting_speaker WHERE person_id=old.id
      UNION SELECT object_id FROM change_field
        WHERE object_kind='meetingSpeaker' AND (before_value=old.id OR after_value=old.id));
  END;
  ```
  Plus an `AFTER DELETE ON meeting_speaker` trigger for `object_kind = 'meetingSpeaker'` and an `AFTER DELETE ON transcript_segment` trigger for `object_kind = 'meetingLine'` that null the journal values and set `undo_state = 'tombstone'`, as `meeting_summary_line_journal` does in `v39`.
  In `MeetingRecord.swift`: `MeetingSpeakerRecord` (id, track, ordinal, name, personID, personName, isOwner, namedBy, mergedInto), `MeetingSegment.speakerID`, `MeetingSegmentDraft.speaker: Int?`, `MeetingRecord.comparesVoices`, and `speakers` on `MeetingPlaybackSnapshot`. `createMeeting` gets `comparesVoices: Bool = false`; `prepareFinalTranscript(id:language:comparesVoices:)` sets it for an older meeting in the write that starts its Redo (audit round 2).
  New `MeetingSpeakerMap.swift`: the pure mapping of design D8. `replaceTrackSegments` maps before its `unchanged` check, includes the speaker in that check, writes the rows, applies moved lines again, and then deletes speakers that have no lines and no speaker joined into them. `commitRedaction` runs the same cleanup.
  Verify: store tests for: first pass; Redo with other segment times keeps name and moved line; Redo without speakers keeps them by overlap; a joined speaker's target without lines of its own survives Redo; redacting a speaker's only line removes the speaker; migration from a populated library. `PurgeScanTests`: a token typed as a speaker's name is gone from every table and page after the meeting is deleted for good. `GraphErasureTests`: type the token, link the person of that name, forget the person, and the token is gone from `meeting_speaker` and the journal; the same after the link was removed again, and after the 30 day purge. Check that updating `speaker_id` leaves search results as they were (`transcript_fts_update` runs on every update).

- [x] 1.8 **App pass and setting.** `MeetingSettings.separateSpeakers` (key `meetings.separateSpeakers`, default true). `MeetingCoordinator` passes `comparesVoices` to `createMeeting` when the setting is on and `ModelRegistry.speakerSeparation` is ready in `ResourceCoordinator`. `MeetingPostPass` sets `separateSpeakers` when `record.comparesVoices` is true, on Others, or on Me when the meeting is in person. The service returns no speakers when the model is gone. `commitFinalTranscript` passes the index into the draft.
  Verify: `MeetingPostPassTests`: the right track in a call and in person; none for a meeting recorded before the download, also after Redo. Coordinator test: the flag follows the setting and the model at the start.

- [ ] 1.9 **Measure on an idle Mac** (opt-in, `TEST_RUNNER_HALO_MODEL_TESTS=1` with `TEST_RUNNER_HALO_SPEAKER_EVAL=<folder of wav and rttm>`; four AMI meetings lie in `halo-notes/diarization/probe/data/`, never in Git):
  - on all four meetings: speakers found, and the share of words whose speaker differs from the RTTM at the word's middle, after the best one to one mapping. Gate: at most 6 % on ES2004a and EN2002a (the probe had 2 to 5 % of speech time). Write down IS1009a and TS3003a too, also when they are bad (the probe found 2 of 4 people in TS3003a);
  - seconds, seconds of clustering, and peak memory of `HaloSpeech.xpc` for a 60 minute and a 4 hour track. If 4 hours needs more than 1.5 GB, lower the limit of 4 hours;
  - dictation latency with and without a separation, for a key press in the middle of a run and during clustering, and how often cleanup falls back to rules.
  Verify: numbers with date and Mac are in `design.md`. If dictation's p95 grows by more than 20 ms or cleanup falls back more often, find which batch is in flight at key-down and make it smaller (`embedding.batchSize`, default 32).

- [x] 1.10 **Labels in the page.** New pure `MeetingSpeakerNames` in `HaloCore` (new file `Meetings/MeetingSpeakerNames.swift`): input speakers, the call label and in-person; output the label and the display id for a segment, following merges. One speaker without a name, and a line without a speaker, keep the old label ("Others", "In the room" or the call's name; the call's name only while the call audio has no speakers, audit 2026-12-20). Lines of the Me track read "Me" whenever the meeting is not marked in person, also if it was when it was separated. In `MeetingViewState.swift`: `MeetingSegmentInput.speakerID: String?` and `MeetingViewInput.speakers`; a turn breaks when track or display id changes; labels stay ink-2, never gold. `App/Meetings/MeetingPage.swift` `makeInput` fills them. `MeetingExport.swift` needs no change, it uses the rows.
  Verify: `HaloUITests` for turns, one speaker, in-person, unplaced lines; a copied and exported transcript shows the names.

- [x] 1.11 **Speakers sheet.** New `Packages/HaloUI/Sources/HaloUI/Meetings/MeetingSpeakersSheet.swift` and its state. Title "Speakers". One row per speaker: Play (that speaker's longest line through the page's existing playback; disabled when audio is gone), time spoken, text field with the placeholder "Speaker 2". Buttons Cancel and Save. Opened by **Speakers…** in the meeting menu and by a click on a name in the transcript (focus goes to that row). An empty field goes back to "Speaker 2"; so do "Me", "Others" and "Speaker" with a number, because the summary gives those words a meaning. Without the model: "Halo can tell the people in a meeting apart by their voices. It compares them on this Mac and keeps nothing it compared." and "Download (22 MB)" with the caption "Downloads from huggingface.co"; when it is there, the audio is kept and the meeting was not separated, the sentence "Tell the people in this meeting first." and the button "Tell Speakers Apart", which sets `compares_voices` and runs the pass. Without audio: "The audio of this meeting was deleted." Hide "Rename Call Audio…" when the meeting has speakers.
  Store: `nameMeetingSpeakers(meetingID:names:at:)` writes all changed names as one change set through the new `MeetingSpeakerJournal` (object kind `meetingSpeaker`, message `meeting.nameSpeakers`); hook it into `ChangeSet.swift` next to `MeetingSummaryJournal`. Unlike that journal, one set can hold several speakers of one meeting. The page registers Undo through its `journal(actionName:_:)` helper with "Name Speakers".
  Verify: model tests for Save, Undo, Redo and the older meeting; VoiceOver labels "Speaker 2, 4 minutes" and "Play Speaker 2"; Tab order; Return saves, Escape cancels.

- [x] 1.12 **Settings and notices.**
  - Settings › Meetings › Recording: switch "Tell speakers apart", text "In new meetings, Halo compares the voices on this Mac and keeps nothing it compared." Without the model a line "Needs the speaker model (22 MB)." with Download, like the silence switch.
  - Meeting models row: role "Tells speakers apart", waits for "Speaker names wait for it." Replace the two-way test in `MeetingModelRows.row` with a switch over the three ids.
  - `MeetingNotice.consentReminder` becomes `.consentReminder(tellsSpeakersApart: Bool)`: "Let everyone know you're recording and that Halo tells speakers apart by their voices." The copied message becomes "I'm recording this call on my Mac for my notes. The app tells speakers apart by their voices." Without separation both stay as they are. Update `MeetingToasts`, `MeetingAnnouncer` and the tests.
  - First-use page (`MeetingAudioStepState.consent`) gains: "If you download the speaker model, Halo also tells people apart by their voices. Tell them that too."
  Verify: `FloatingBarTests`, `MeetingAnnouncerTests`, `SettingsWindowTests+Meetings`, `MeetingSettingsTests`.

- [x] 1.13 **Legal text** (the owner approves the wording, task 6.1). Edit `docs/legal/privacy.md` and `docs/legal/terms.md`, copy both to `App/Resources/Legal/`, update the dates:
  - Privacy, summary: "This build can tell the speakers in one meeting apart by their voices, on your Mac, if you download the model for it. It keeps nothing it compared. It does not recognize who a person is and creates no voiceprints."
  - Privacy, Voice and biometric data: replace "To find where people speak in a meeting..." with a paragraph that moves **Telling speakers apart in one meeting** out of the planned section, in the present tense, word for word otherwise, and adds that it runs only with the downloaded model, for meetings recorded while the setting is on and for older ones where you choose Tell Speakers Apart, when the final transcript is written or redone, and that the speaker labels and the names you type are kept with the transcript.
  - Privacy, What Halo stores: speaker labels, names and links with each meeting.
  - Planned section: remove that bullet; its last sentence keeps only voiceprints.
  - Terms, Voice recognition and biometric laws: "This build can tell speakers apart within one recording. It does not recognize who a person is, and it creates no voiceprints." Remove "Models for telling meeting speakers apart" from the list of things not in this build.
  - `LICENSING.md` and `App/Resources/Legal/ThirdPartyNotices.txt`: the model (CC-BY-4.0, link, "modified"), fastcluster (BSD 2-Clause) and the VBx notice (Apache-2.0).
  Verify: `make lint` (guard 12), `make smoke` (check 16), `make site-check`.
  Done: fastcluster and VBx were already in `ThirdPartyNotices.txt` through FluidAudio's `ThirdPartyLicenses/` folder, and downloaded models are not part of that file (as for Parakeet), so `make notices` has nothing to add; `LICENSING.md` has the three rows. The owner approves the wording in 6.1. `make lint` and `make site-check` pass; `make smoke` and `make notices-check` need a full build and run on GitHub.

- [x] 1.14 **Snapshots** in `App/WindowSnapshot.swift` from `MeetingFixtures`: `meeting-speakers` (Speaker 1, Jon, Me), `meeting-speakers-in-room`, `meeting-speakers-sheet`, `meeting-speakers-sheet-no-model`. Re-render `settings-meetings*`, `meeting-setup-consent`, `meeting-setup-models`, `settings-about-attribution`.
  Verify: `make snapshots ONLY=meeting-,settings-meetings,settings-about`; a long name is cut with a tooltip and does not move the text.
  Done: the four entries and the speakers consent toast are registered (five new entries); the lead renders them on GitHub (`meeting-speakers`, `settings-meetings`, `meeting-setup`, `settings-about`, `notification-toast-meeting-consent-reminder`).

- [x] 1.15 **Docs.** Tick 13.1 in `openspec/changes/add-meeting-capture/tasks.md` with a pointer here, without its roster part. Correct the lines about speaker labels in that change's `design.md` (D1, K3), and in `docs/research/00-synthesis.md` the sentences that the trait needs a toolchain upgrade (D6, R2).
  Verify: `make docs-check`.

- [ ] 1.16 **Shared filter.** When `InvisibleText` (`Packages/HaloCore/Sources/HaloCore/Text/InvisibleText.swift`, now on `feature/add-voice-commands`) reaches develop, `MeetingSpeakerNames.storedName` uses it for the invisible and control characters and keeps only its own label rule (audit 2026-12-20; the lookalike rules went in round 3, task 1.19).
  Verify: `MeetingSpeakerNamesTests` and `AuditSpeakerSheetAttackTests` unchanged and passing.

- [x] 1.17 **Labels in citations and Action Items** (audit round 2, moved here from 3.3). `TranscriptCitation.speakerID` is the speaker every cited line shares (nil when they differ or have none), `ActionItemRecord` carries the meeting's speakers and `in_person`, and `MeetingSummaryMapping.Speakers` labels each quote with `MeetingSpeakerNames.label`, as the transcript does: a speaker's name or number, "Others" once the call audio has speakers, the renamed call audio before that, and "Me" or "In the room". Until slice 3 gives the model each speaker's name, the summary writer and Ask's meeting passages read "Others" for the call's lines once the call audio has speakers, not the renamed call audio. The summary writer still reads the Me track as "Me" in an in-person meeting, where the page shows "In the room" or the speakers' names: task 3.2 changes that with the owner rule, since `MeetingCommitments` takes "Me" as the owner (audit round 3).
  Verify: `MeetingSpeakerStoreTests.citationsAndActionItemsCarryTheSpeakers`, `MeetingSummarizerTests.aSeparatedCallUsesTheLabelsTheTranscriptShows`, `AskRetrieverTests.aMeetingFoundByItsTranscriptGroundsAPassage`.

- [x] 1.18 **Forget reads speaker names** (audit round 2). `MemoryMentions.places` reads `meeting_speaker.name` and `meeting.speaker_others`, and `MemoryEarlierText` reads their journal values (`meetingSpeaker`/`name`, `meeting`/`speaker_others`) as the owner's earlier text (`Earlier.speakerNames`, "old speaker names in 1 call"), so Erase earlier text tombstones them and the current name stays.
  Verify: `MemoryPlacesTests.aSpeakerName`, `AuditSpeakerRound2Tests.forgetQuestionAndASpeakerName`, `MemorySectionTests`.

- [x] 1.19 **Audit round 3.** The name rule is simpler (D9): `MeetingSpeakerNames.typedName` drops what draws nothing and refuses only a name whose compatibility form, without case, is exactly "me", "others", "in the room" or "speaker" with a number; accents and other scripts are never folded, so "Mẹ" and "ᎷᎬ" are names. Save never refuses silently: the Speakers sheet stays open with the reason under the field (`MeetingSpeakersSheetState.problem`, snapshot `meeting-speakers-sheet-refused`). The sheet is DESIGN.md's new `sheet` component: a raised `surface` fill with a 1pt `rule` hairline on the window's concentric edge (`border` under Increase Contrast), since a `ground` sheet over a dark page had no edge. The first separation of the call track clears the renamed call audio through the journal under its own history message (`meeting.speakersReplaceCallName`, "Replaced the call audio name with speakers in a meeting"), and Erase earlier text clears one an Undo put back while the call has speakers (`Earlier.hiddenCallLabel`, `meeting.forgetCallName`). Punctuation Apple leaves untimed joins the timed word beside it (`MeetingRepass.joiningUntimed`), so a Japanese or Mandarin block keeps its speakers; an untimed letter still makes the block one span.
  Verify: `MeetingSpeakerNamesTests`, `AuditSpeakerNamesRound2Tests`, `AuditSpeakerNamesRound3Tests`, `MeetingSpeakersSheetTests.aRefusedNameSaysWhy` and `theSheetEdgeFollowsIncreaseContrast`, `MeetingSpeakersSheetWindowTests.aFocusedRefusedFieldKeepsItsReason` (a focused field writes its text back unchanged, which cleared the reason before the snapshot at `5250f27c6` was taken), `make design-contrast-check`, `AuditSpeakerRound3Tests` (`aHiddenCallLabel`, `anUndoneClearOfTheCallLabel`, `aShownCallLabelStays`), `MeetingSpeakerStoreTests.theFirstSeparationReplacesTheCallAudioName`, `MemoryPlacesTests.aSpeakerName`, `MeetingRepassSpeakerTests` (`appleDecodesWithWordTimesWhenSeparating`, `untimedPunctuationJoinsItsNeighbour`), `make snapshots ONLY=meeting-speakers`.
- [x] 1.20 **Audit round 4.** Names keep the scalars typed (no canonical composition, so a CJK compatibility ideograph such as U+FA10 stays), and only text of White_Space clears a name, so a zero-width space alone is refused with the reason. The rule keeps the direction marks and closed isolates, private-use and unassigned characters (which count as drawing), and tags only in a well-formed emoji tag flag (D9, the spec's "What a saved name drops"); the label check ignores the marks. Labels drawn in a line sit inside FSI ... PDI (`MeetingSpeakerNames.isolated`: the transcript gutter and its tag, the sheet's Play tag, citation quotes). Untimed opening marks join the word after (`MeetingRepass.joiningUntimed`). Forget names the hidden call audio name apart from old speaker names (`Earlier.callLabelFields`, `MemoryWords.ownEarlier`). A presented sheet now grows its window when Save adds reason lines (`SheetWindowGrowth`; before, three refused names cut off the last reason), and its size and fill have tests.
  Verify: `MeetingSpeakerNamesTests` (`directionMarksAndClosedIsolatesStay`, `onlyAWellFormedTagFlagKeepsItsTags`, `privateUseAndUnassignedDraw`, `theKhitanFillerIsASpace`), `AuditSpeakerNamesRound3Tests.realNamesStay` (compatibility ideographs, by scalars), `AuditSpeakerNamesRound4Tests`, `MeetingSpeakersSheetPresentedTests`, `AuditSpeakerSheetRound4Tests`, AppTests `MeetingSpeakersSheetPresentationTests` and `MemorySectionTests`, `AuditSpeakerRound3Tests.anUndoneClearOfTheCallLabel`, `AuditSpeakerRound4Tests`, `MeetingRepassSpeakerTests.untimedPunctuationJoinsItsNeighbour`, `MeetingSummarizerTests` (isolated quotes), `make snapshots ONLY=meeting-speakers`.
- [x] 1.21 **Audit round 5.** A run of spaces keeps its first space as typed (U+3000, a no-break space); tabs, line breaks and the blank fillers become U+0020, and the label check collapses spaces after NFKC. A name whose direction mark or isolate draws a label's words in the other order is refused as that label (replaced in round 6, task 1.22). The PDF and Markdown exports and the refused reason isolate the name (`MeetingExport.pdfText`). The spec's "What a saved name drops", D9, the features page and the HaloCore guide say what the code keeps.
  Verify: `MeetingSpeakerNamesTests` (`typedSpacesStay`, `aMarkThatDrawsALabelIsRefused`), `AuditSpeakerNamesRound5Tests`, `AuditSpeakerSheetRound5Tests`, `MeetingSpeakersSheetTests.aRefusedNameSaysWhy`, AppTests `MeetingExportBidiTests`.
- [x] 1.22 **Audit round 6.** A name with no right-to-left letter keeps no direction mark or isolate, so no mark can reorder it into a label; the reversed-word check is gone. A joiner or selector after a typed space separator goes. The exports isolate the action item owner. The spec, D9 and the rule's comment say a kept mark between spaces splits their run and only a space at the very start or end goes.
  Verify: `MeetingSpeakerNamesTests` (`aNameWithoutARightToLeftLetterKeepsNoMarks`, `aModifierAfterATypedSpaceGoes`), `AuditSpeakerNamesRound6Tests` (`labelsDrawnByMarksAreNeverStored`), `AuditSpeakerNamesRound5Tests`, AppTests `MeetingSummarizerTests` (the owner in the Markdown export).
- [x] 1.23 **Audit round 7.** A name holding a right-to-left number is a label when, without its spaces and numbers, it folds to "speaker" ("߂ Speaker" draws "Speaker ߂"). The wording says a name without a right-to-left letter keeps no mark, so no mark can reorder it, and its other right-to-left characters draw ink. `isDirection`'s comment is current, and the label check no longer filters marks it can never meet.
  Verify: `AuditSpeakerNamesRound7Tests` (`rightToLeftNumbersBeforeTheWordAreLabels`, `aRightToLeftLetterInEachRangeKeepsTheMarks`, `marksGoBeforeTheSpacesAreCut`), `MeetingSpeakerNamesTests` (`aNameWithoutARightToLeftLetterKeepsNoMarks`).
- [x] 1.24 **Notes chore** (`chore/speaker-labels-notes`). The non-blocking notes of rounds 4 to 8: a run of gaps keeps its first typed space separator and is not split by a mark or isolate, and a run at either end goes inside an isolate too; the Ogham space mark is a character and noncharacters go; the right-to-left number rule's wording, and its own reason in the sheet; VoiceOver strings without isolates; the gutter and its help tag isolated through `MeetingRow`; the sheet's window fits its content and stops at the screen's bottom, where the rows scroll; Apple's untimed mark runs decided by spacing first. Audit 1: the label check reads a name without its private-use and unassigned characters, U+FFFC and U+1D159 (some draw nothing, so "Me\u{F850}" drew "Me"), and a run's space beside an isolate's edge sits outside it. A name made only of those characters is refused as drawing nothing, unless one is the Apple logo. Audit 2: the label check collapses and trims spaces after dropping them ("Me \u{F850}"), and the isolate-space move stops at an isolate's other edge, so a second save keeps every name.
  Verify: `AuditSpeakerNamesRound8Tests`, `MeetingSpeakerNamesTests` (`aRunKeepsItsFirstTypedSpaceAcrossMarks`, `aRunsSpaceSitsOutsideAnIsolate`, `charactersThatMayDrawNothingDoNotHideALabel`, `privateUseAndUnassignedDraw`, `aSecondSaveKeepsTheName`, `aModifierAfterASpaceAndAMarkGoes`, `theOghamSpaceMarkIsACharacter`), `AuditSpeakerNamesRound5Tests.noncharactersGo`, HaloUI `MeetingSpeakersNotesChoreTests`, `MeetingSpeakersSheetPresentedTests` (opens at the content's height, `rowsScrollOnlyInAWindowTooShortForThem`), `MeetingSpeakersSheetTests.aRefusedNameSaysWhy`, `MeetingRepassSpeakerTests.untimedPunctuationJoinsItsNeighbour`, AppTests `MeetingSpeakersSheetPresentationTests`.

## 2. Slice 2: corrections

- [x] 2.1 **Store.** In `MeetingSpeakerJournal`: `linkMeetingSpeaker(id:person:at:)`, `setMeetingSpeakerIsMe(id:_:at:)`, `mergeMeetingSpeaker(_:into:at:)`, `moveMeetingLines(segmentIDs:to:at:)`, where the target is a speaker or a new one (next `ordinal`); one call is one change set. Each sets `named_by = 'owner'` where it names, refuses a speaker of another meeting or track, and refuses a merge into a speaker that is itself merged (use its target, followed to the end of its chain, so no join loop can form; cleanup already removes a loop without lines, audit 2026-12-20). Values in the journal are ids, so a person's name is never copied there. Reading a linked person follows a merge in People (`GraphIdentityJournal` state `mergedInto`) to the person that was kept. Moving a line uses kind `meetingLine`; after a Redo the line has a new id and the Undo is kept as "no longer possible".
  Undo of a move to a new speaker leaves that speaker without lines; the sheet and the menu do not show such a speaker.
  Verify: store tests for each action with Undo, stale Undo, a new speaker kept after Redo, a merge followed by Redo, two people merged in People (the kept name shows), and a trashed person (label falls back to "Speaker N", and comes back with Restore).
  Built in `MeetingSpeakerJournal` and `LocalStore+MeetingSpeakers.swift`; `MeetingSpeakerCorrectionTests` has every case above, plus an Undo out of order, a name typed over a person in Trash and a person named like a label (design, "Lead decisions 2026-12-21").

- [x] 2.2 **Sheet.** Each row gains a person button that lists people from `ownerGraphDirectory` (search field; "Add Jon to People" when a name was typed and nobody matches, through the existing create call) and a menu "Same Person As" with the other speakers. In an in-person meeting the person menu starts with "Me". A joined speaker shows under its target with "Separate".
  Verify: model tests; keyboard only; VoiceOver reads the choice.
  `MeetingSpeakerCorrectionViewTests` types, moves down and presses Return in the person menu, and reads the sheet's accessibility tree. Spoken VoiceOver is 6.3's.

- [x] 2.3 **Move lines.** Context menu on a transcript line: **Spoken By** with every speaker and **New Speaker**. On the speaker's name it moves the whole turn. Both are also VoiceOver actions ("Spoken By" and "Whole Turn Spoken By"). In a meeting with one speaker found, the menu is there too. Undo name "Change Speaker".
  Verify: hosted test: a line and a turn move, one Command-Z brings them back, Redo Final Transcript keeps them.
  Built, with the store, turn and menu tests passing locally. The hosted test (`MeetingSpeakerCorrectionPageTests`) passed in the real app on 2026-12-22, in the Lead's app check of `bd44e7311`. In CI run 50991088672 the move and its Undo passed and the Redo case failed: its Redo heard every line as before, which writes nothing, so the Undo rightly held. That case and one with other words are now two tests, and `MeetingSpeakerCorrectionTests` has both at the store.

- [x] 2.4 **Person page.** Opening a linked name goes through the existing `.graphIdentity` route: in the sheet, a button "Open Jon". Nothing is added to the graph.
  Verify: hosted test.
  Built; `MeetingSpeakerCorrectionPageTests.aPersonIsAddedAndLinkedInOneStep` checks the route's call and passed in CI run 50991088672.

- [ ] 2.5 **Snapshots:** `meeting-speakers-sheet-person`, `meeting-speakers-sheet-joined`. Privacy Policy: links to People are stored with the meeting.
  Verify: `make snapshots ONLY=meeting-speakers`, guard 12.
  Registered, with `meeting-speakers-people` (the person menu, in a window of its own) and `meeting-speakers-spoken-by`; the Privacy Policy and its copy are written and guard 12 passes. Not rendered or looked at yet.

- [x] 2.6 **Citations across joins** (audit round 3). `TranscriptCitation.speakerID` resolves each cited line's speaker through its joins (`merged_into`, as `MeetingSpeakerNames.resolve` does) before comparing, so a quote whose lines came from two speakers later joined reads the joined speaker's label, not "Others".
  Verify: store test: two speakers, a citation over one line of each, join them, the citation's `speakerID` is the joined speaker.

## 3. Slice 3: names in summaries, tasks and Ask

Start after `feature/engine-qwen4` is merged, because it changes the model the check runs on.

- [x] 3.1 **Summary input.** `MeetingSummaryTurn.speaker: String?` is the known name, and `speakerLabel: String` the shown label ("Jon", "Speaker 2", "Me"). `MeetingSummarizer.write` fills both from `MeetingSpeakerNames`. Add speakers and their labels to `transcriptKey` in `LocalStore+MeetingSummary.swift`, so that naming someone offers a new summary, as renaming the call does today. Read them in the same transaction as the segments.
  Verify: `MeetingSummaryStoreTests`: a rename makes the old input conflict.
  In `MeetingSpeakerNamesInUseTests`, for a name, a link, a join, a move and a rename in People, each with its Undo; a meeting without speakers keeps the key it had, so no stored summary turns stale.

- [x] 3.2 **Prompt and checks.** `MeetingSummaryPrompt.transcript` and `reviewMessages` print `speakerLabel`. The owner rule becomes: never "Others" and never "Speaker" with a number. In `MeetingCommitments`, `Party.others` becomes `.others(id: String?, name: String?)`, so two unnamed speakers are two people. Add one `MeetingSummaryTurn.party` and use it in every place that reads `track` for a person (lines 191, 241, 278, 309, 595, 757 and 781 and `isSpeakerName`; search for `track ==` again). It is `.me` only for the Me track of a call or a speaker marked as Me. In an in-person meeting with speakers, the Me track is not "Me". `subject` and `agent` (lines 695 and 730) also accept the shown labels. `MeetingSummaryCheck` (line 94) takes the owner from it, and `isSpeakerName` compares with the cited turn's own speaker. An owner "Speaker 2" from the model is dropped.
  Verify: unit tests: two others, each takes a task; Jon asks and Speaker 2 accepts (no owner); Speaker 2 asks and Speaker 3 accepts (no owner, and not read as one person); in a room Jon's promise is Jon's and never Me; without speakers every result is as today; same first name twice.
  Audit 3 found a task given to the person who was asked although another voice took it; fixed with both of its calls as tests (design, "The name in a request is no proof of who answered"). Its second round found the same with a known person whose answer opens with "Okay" or is "I'm on it"; fixed, with the answers it ran as tests. Its third round found that one "Sure" took two people's tasks, that a named voice which only agreed got a task asked of a name no speaker has, and that "Okay." and "I'm on it." as two lines were not read together; the Lead then replaced the phrase rules by rules of evidence. Audit 6 found four more wrong owners in those, so the Lead took the reading of other people's answers out: `MeetingCommitments` and `MeetingTalk` are 0.0.2's again, plus one rule for a meeting whose people were told apart (design, "The owner rule"). `MeetingTaskOwnerTests` holds every scenario of the four audits, each with the right person or nobody, and the owners 0.0.2 gives the same talks without speakers. The second round of audit 6 found that somebody who hands out one task and keeps another became the owner of both; fixed, with a yes to something newer, a yes that leaves the work to somebody else and a yes that is taken back.
  `MeetingSummarySpeakerTests` has every case above; the 77 earlier summary tests pass unchanged apart from how they name the call. The run on the installed model moved to 3.5.

- [x] 3.3 **Ask.** (Citations and the task list moved to task 1.17.) `AskMeetingTranscript` carries the speakers, and `AskRetriever.meetingText` breaks and labels turns by display id. Its taint rule stays. `RetrievalMeetingProjection` stays as it is, because its windows hold no label and changing them would rebuild every index.
  Verify: `AskRetriever` tests: "What did Jon say about the budget?" gets a passage with "Jon:"; a joined speaker has one label.
  Built as `AskMeetingTranscript.labelledText`. An indexed passage gets the labels too, when it is read (`RetrievalPassage.labelledText`); the index is unchanged. `MeetingSpeakerNamesInUseTests` passes locally, and `AskRetrieverTests` passed in CI run 50991088672.

- [x] 3.3a **Removed text** (speed-up-answers D6). Once Ask labels turns with a linked person's name, that name is a label: in `HaloData`'s `RemovedText.tables`, put `entity.display_name` in `hides` as well as `words`, as `meeting_speaker.name` is, so a rename that keeps the old name at its beginning ("Jon" to "Jonas") counts too. Add the same for any new column 3.3 puts in a prompt.
  Verify: `RemovedTextTests.meetings` (or a graph case): renaming the linked person "Jon" to "Jonas" raises the count; `everyWatchedColumnCountsAlone` passes.
  Built. The column alone does not see Trash, Restore, a merge and the Undo of each, which write the same name again (audit 3, second round), so every revision of a record after its first counts too (`RemovedText.personEdit`). `RemovedTextTests.thePersonASpeakerIsLinkedTo` reads Ask's label before and after each. The app sends the count since speed-up-answers 2.6a, so each of these edits also drops what Ask kept.

- [ ] 3.4 **Snapshots:** re-render `meeting-summary*` and `meeting-action-items` with a named speaker.
  Verify: looked at in light and dark.
  The fixtures name Jon and Speaker 1. Not rendered or looked at yet.

- [ ] 3.5 **Measure the prompt with speakers.** `MeetingSummaryEvalTests` on the installed model, and the same meetings with their people told apart and named: no score lower than before. A meeting without speakers gets the system prompt it always had, word for word, so its scores stand. Needs the GPU and an idle Mac.

## 4. Slice 4: recognize people in later meetings

- [ ] 4.1 **Service.** Contract: session kind `.voiceprint`, with `SpeechSessionRequest.voiceSpans: [MeetingTimeRange]?` (spans in the sent audio); `finishVoiceprintSession(sessionID:)` returns `VoiceprintOutcome` (`.made(vector: [Float], modelRevision: String)`, `.tooShort`, `.failed`); `SpeechSessionRequest.knownVoices: [KnownVoice]?` (`id: UUID`, `vector: [Float]`); `SeparatedSpeaker.voice: UUID?`. Engine: mean of `embedSpans`, normalized, after the same waiting rule as 1.4. Pure `VoiceMatch` in `HaloCore`: `minimumSimilarity`, `minimumLead`, `minimumSpeechMilliseconds = 10_000`, one voice to at most one speaker. Ignore a vector of another model revision or length.
  Verify: `VoiceMatch` tests (two close voices, one voice and two speakers, short speech); the reply holds no vector of an unknown speaker.

- [ ] 4.2 **Set the numbers; this is a gate.** Opt-in test over meetings with the same people in several recordings: AMI ES2004a to d, IS1009a to d and TS3003a to d (b, c and d need a download by hand, CC-BY-4.0), then the owner's recordings from 6.2. Choose `minimumSimilarity` and `minimumLead` on one half of the recordings. Gate, on the other half: at most 1 in 100 comparisons of different people matches, and when each speaker is compared with everyone's voiceprint except their own, nobody gets a name. Write down how many trials each number rests on. Write the curve and the share of people recognized into `design.md`. The AMI meetings of one series share a room and microphones, so they make matching look easier than calls do; the owner's recordings decide.
  Verify: the gate holds on both sets. If it fails on either, stop: slice 4 and 5 do not ship. If the owner's recordings do not exist yet, see 6.2: merged switched off, and not in a release until this has run on them.

- [ ] 4.3 **Store.** New migration "voiceprint":
  ```sql
  CREATE TABLE voiceprint (
    id TEXT PRIMARY KEY NOT NULL,
    person_id TEXT UNIQUE REFERENCES entity(id) ON DELETE CASCADE,
    is_owner INTEGER NOT NULL DEFAULT 0 CHECK (is_owner IN (0,1)),
    file_key BLOB NOT NULL CHECK (length(file_key) = 32),
    relative_path TEXT NOT NULL UNIQUE,
    model_revision TEXT NOT NULL,
    made_at TEXT NOT NULL,
    last_recognized_at TEXT,
    consent_at TEXT NOT NULL,
    consent_how TEXT NOT NULL CHECK (consent_how IN ('self','selfGuardian','person','personInWriting','guardian','guardianInWriting')),
    notice_version INTEGER NOT NULL,
    CHECK ((is_owner = 1) = (person_id IS NULL))
  ) STRICT;
  CREATE UNIQUE INDEX voiceprint_owner ON voiceprint(is_owner) WHERE is_owner = 1;
  CREATE TABLE voiceprint_purge_pending (relative_path TEXT PRIMARY KEY NOT NULL) STRICT;
  CREATE TRIGGER voiceprint_file AFTER DELETE ON voiceprint BEGIN
    INSERT OR IGNORE INTO voiceprint_purge_pending VALUES (old.relative_path);
  END;
  ```
  New `LocalStore+Voiceprints.swift`: `addVoiceprint(person:vector:modelRevision:consent:at:)` (seals to `Staging/`, renames into `Voices/`, replaces an older one), `voiceprints()` (names and dates, no vector), `recognizableVoices(at:)` (filters by time, decrypts), `deleteVoiceprint(id:)`, `deleteAllVoiceprints()`, `expireVoiceprints(at:)`. Create `Voices/` on first use, like `ensureAttachmentsDirectory`, with Class A and `excludeBackup: true`, and add it to `applyDirectoryFlags`. Deletion: commit, `requireFullTruncate()`, unlink, clear the pending row; at open, retry and delete files without a row.
  In `GraphIdentityJournal.apply`, when the next state is not visible, delete the person's voiceprint; the callers (`trashGraphIdentity`, `mergeGraphIdentity`, Undo, `forgetGraphIdentity`, `deleteGraphIdentityNow`) run the same cleanup after their commit.
  `commitFinalTranscript` writes a match: only on a speaker with `named_by` NULL or 'voice'; sets `person_id` (or `is_owner`) and `named_by = 'voice'`, checks that the voiceprint still exists, and moves `last_recognized_at` forward to the meeting's start, never back.
  Verify: `PurgeScanTests` for the key bytes after each deletion. Store tests: file mode, exclusion flag, wrong key, cut file; each way to delete; a crash between commit and unlink; 364 and 366 days; Trash and Restore; merge; Undo of adding a person; the decrypted database and WAL hold no vector; a scan of the vault export and Ask sources finds nothing from `voiceprint`.

- [ ] 4.4 **Consent sheet.** New `Packages/HaloUI/Sources/HaloUI/Meetings/VoiceConsentSheet.swift`, opened by "Recognize Jon in Later Meetings…" on a row that is linked to a person. Disabled with a reason when the audio is gone ("The audio of this meeting was deleted.") or there are less than 20 s of clear lines ("Needs 20 seconds of Jon speaking.").
  Text (version 1), title "Recognize Jon by voice?":
  "Halo will make a voiceprint of Jon from this meeting: numbers that describe how Jon's voice sounds. It uses them only to recognize Jon in your recordings on this Mac. The voiceprint is encrypted, Halo never sends it off this Mac, and Time Machine leaves it out. Halo deletes it when you delete it or Jon, and at the latest one year after it was made or last recognized Jon."
  "Laws in many places treat this as biometric data. Jon has to know this and agree first, in some places in writing."
  Button **Copy Text for Jon**: the same facts in the second person, then "I agree. Name, date:".
  Choice "Who agreed?": "Jon" or "Jon's parent or guardian (Jon is a minor or cannot agree)". Checkbox "They received this information and agreed". Checkbox "They agreed in writing". Button **Make Voiceprint** stays off until the first checkbox is on; Cancel is the default.
  On success a toast: "Halo will recognize Jon in later meetings." with Open Settings.
  Verify: model tests: no audio is read before the button; each choice gives the right `consent_how`; closing makes nothing; a meeting deleted meanwhile makes nothing.

- [ ] 4.5 **Use it.** `MeetingPostPass` adds `recognizableVoices(at: now)` to the request when separation runs. The sheet shows "Recognized by voice" and "Not Jon" (clears the link with `named_by = 'owner'`, Undo "Not Jon"); the transcript tooltip says the same. Log `meeting speakers recognized=`.
  Verify: post-pass tests with a fake service: matched; expired in between; "Not Jon" then Redo stays unnamed.

- [ ] 4.6 **Expiry.** `App/Meetings/VoiceprintExpiry.swift`: run at open, then every hour and at wake, as `applyAskRetention` does.
  Verify: test with an injected clock.

- [ ] 4.7 **Settings › Privacy › Voice recognition** in `PrivacySettingsView.swift`, after Meetings: one row per person, "Jon", "Made 3 Dec 2026. Deleted on 3 Dec 2027 unless Halo recognizes Jon again.", button Delete; "Delete All Voiceprints…" with a question. Empty: "No voiceprints. You can make one from a meeting's Speakers." Dates through `LibraryFormat`. A failed delete says so.
  Verify: hosted tests; `SettingsFixtures`.

- [ ] 4.8 **Legal text** (owner approves). Move **Voice recognition** from the planned section into Voice and biometric data, present tense, with every promise kept. Also: the summary bullet, What Halo stores, Children, the planned "More in the library" bullet, and in the Terms the lines "This build does not recognize who is speaking...", the list of what is not in this build, and "Voice recognition is not in this build". `noticeVersion = 1` in code points to this text. `AppStore/PrivacyInfo.xcprivacy` needs no change, nothing is collected.
  Verify: a reviewer checks each sentence of the old section against a test or a line of code and lists them in the pull request; guard 12; `make site-check`. The policy is on the website before the release.

- [ ] 4.9 **Snapshots:** `voice-consent`, `voice-consent-guardian`, `meeting-speakers-sheet-recognized`, `settings-privacy-voices`, `settings-privacy-voices-empty`.
  Verify: light and dark looked at.

## 5. Slice 5: recognize you

- [ ] 5.1 Switch "Recognize my voice" at the top of the section from 4.7, with "Used in in-person meetings, so your lines say Me." Turning it on opens the sheet from 4.4 in its own words ("a voiceprint of you"), with the choice "I am of age" or "My parent or guardian agreed". Halo takes 20 to 60 s from the Me track of the newest finished calls, only `first-party` lines of calls that are not gated. Without enough: "Record a call with headphones first." and the switch stays off. Turning it off deletes the voiceprint.
  Verify: tests: speaker and in-person lines are never used; off deletes the file.
- [ ] 5.2 In an in-person meeting a match sets `is_owner`, so the lines read Me and a task goes to Me. "Not Me" corrects it. In a call the owner's voiceprint is not sent.
  Verify: post-pass and summary tests. Snapshot `settings-privacy-voices-me`. Privacy text: your own voiceprint.

## 6. Only the owner or a person can do these

- [ ] 6.1 Approve the changed Privacy Policy and Terms (slices 1 and 4), with legal advice if wanted, and publish the website before the release.
  Verify: the approval is noted in the pull request, and the published page shows the new text.
- [ ] 6.2 Record at least five real calls with two to six people who agreed to it, some people twice. The files stay outside the repository. Used for 1.9 and 4.2. If they do not exist when slice 4 is built, 4.2 is measured on the public recordings only, slices 4 and 5 merge switched off (the menu items and the Settings section are hidden, and the Voice recognition text stays in the planned section), and the release goes out without them.
  Verify: each file has a note of who spoke when, and the two opt-in tests run on them.
- [ ] 6.3 Slice 1, by hand, before the release that contains it (synthesis D6 asks for real calls): a three person call through speakers and one with headphones; a Japanese or Mandarin meeting with speakers, on Apple's speech (its lines keep their text, and a line Apple gave no word times has no speaker); check the names against memory, use the sheet with the keyboard and with VoiceOver, dictate while the transcript is being written, look at the start reminder. This follows the release when nobody has done it by then (owner, 2026-12-14: testing never stops a release). Slice 1 is off until the person downloads its model, and the sheet says that labels can be wrong.
  Verify: speakers found, wrong lines counted, and what was odd is written in the pull request.
- [ ] 6.4 Slice 2 and 3: join, move and undo in a real meeting; write a summary again and ask Ask what one person said.
  Verify: the owner of each task and the cited lines are right.
- [ ] 6.5 Slice 4 and 5: make a voiceprint of a person who agreed; hold a second meeting; check the name; "Not Jon"; delete it; check in Finder that `Voices` is empty and in Time Machine that it is left out.
  Verify: each step is ticked in the pull request.

## Model files for 1.2

Sizes and SHA-256 computed from the probe's copy, which records revision `df2625ac79a7ac6b65ad868fee6d80f320da4232`.

| Path | Bytes | SHA-256 |
|---|---|---|
| `Embedding.mlmodelc/analytics/coremldata.bin` | 243 | `8d6706436639b53830b4dbe8aaf9c9a843f7f582d63e16f3cb8bb7c6ccd58682` |
| `Embedding.mlmodelc/coremldata.bin` | 704 | `4a705bac27d151d9642f37609296042a15602a42253039e0921dc9e75da7e004` |
| `Embedding.mlmodelc/metadata.json` | 2818 | `1854371eb6b438fb8aeac96afb45c999af7902581c06afdfcd7ff3cb1ce66be5` |
| `Embedding.mlmodelc/model.mil` | 78432 | `22fa958aef72a561c21f874a07cbdcd30fdf40ee961c0bc2fb67c119273b46d3` |
| `Embedding.mlmodelc/weights/weight.bin` | 13412288 | `99356b2985b8d43880a657024d941d450b38820451ccff903f76ed4e52d1868b` |
| `FBank.mlmodelc/analytics/coremldata.bin` | 243 | `0e8bd3a8b82ac123580989f490e4d9245127c535857630b543311268accc3f0a` |
| `FBank.mlmodelc/coremldata.bin` | 853 | `57ac436bb0671cbb5527a339134d695f752eb77f7a18966b93c6835335595759` |
| `FBank.mlmodelc/metadata.json` | 3409 | `2623785f5d186893b82d01e84aa33a7704ef763c3309e02055f22dc9d871ce9a` |
| `FBank.mlmodelc/model.mil` | 15667 | `27aaeb21569e81bdbe2eef87789f50a37cfea800039bd134448a9417de2f30ed` |
| `FBank.mlmodelc/weights/weight.bin` | 1776896 | `9e83fdd3ea78064b078069e4d9141603c61c47a27fd19e7e3142ff7476f8db36` |
| `PldaRho.mlmodelc/analytics/coremldata.bin` | 243 | `8940ea6044dbcbefa22da8cc41e0b485e1fb5ed89aecaf37c6e0c483a97ddcd7` |
| `PldaRho.mlmodelc/coremldata.bin` | 763 | `4d9741477f721c79b09fcdfe455110c4b7d4272e2de3496bf1729d966d3ee418` |
| `PldaRho.mlmodelc/metadata.json` | 2749 | `b314cf25a93e46b4076883a6f5a2f8848b73c3851bd9d36074d067f35a1c7945` |
| `PldaRho.mlmodelc/model.mil` | 7613 | `83aee2e5310d19b5f202aea97d07a0e12102556d1b32ef3ed08b36f7f9725041` |
| `PldaRho.mlmodelc/weights/weight.bin` | 200192 | `80f7d229202636d372428c90596f11a91545f07da77259f07153aaf225914a36` |
| `Segmentation.mlmodelc/analytics/coremldata.bin` | 243 | `64265f8e7ad41a5f68d630c15288c2499cca5892ad49e20096819cdeac004cdb` |
| `Segmentation.mlmodelc/coremldata.bin` | 812 | `ea51481b8bd3e496ad3cf16f066ddaa37f20e8772eaac76b3393c28de20e06bc` |
| `Segmentation.mlmodelc/metadata.json` | 3410 | `88dbf0b07208fe142e1729c2b4c974ad3599fcb2ae5d5f18fce782b225384124` |
| `Segmentation.mlmodelc/model.mil` | 43063 | `d37e4ce30b406a6b34f765f769b9baed3178cc0c2b2e299c641daa43a052dd3f` |
| `Segmentation.mlmodelc/weights/weight.bin` | 5959360 | `c3189a64946c75bc24fcb98afe89ad78c52bdbadfdf65e857fb1b81e2cc9fbb2` |
| `plda-parameters.json` | 89416 | `38ee28d4269c076cef254ee760bbd811f0738a92e0f01f9699ad372828c5de8f` |
