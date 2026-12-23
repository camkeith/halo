# Design

Code read at commit `3b5e97e42`. Measurements come from `halo-notes/diarization/{options,probe,verdict}.md` (2026-12-07, M4 Max, Xcode 26.0.1). Nothing in this plan was built or run on Xcode 27.3.

## What exists

- `MeetingPostPass` sends each kept track to a `meetingRepass` session; `MeetingRepass` removes echo, decodes blocks of at most 30 s, and returns segments; `LocalStore.commitFinalTranscript` writes all tracks in one transaction. There is no speaker in any of these types. `MeetingTrack` (`me`, `others`) is the only label, plus one text label for the whole call (`meeting.speaker_others`).
- FluidAudio 0.18.5 is already linked into `HaloSpeech.xpc` with `traits: []`. Its offline pipeline (segmentation, fbank, embedding, clustering) sits behind `#if Diarizer`.
- People are `entity` rows (`kind = 'person'`), reached through `ownerGraphDirectory` and `ownerGraphIdentity`.

## Decisions

### D1. Use FluidAudio's offline pipeline, through its `Diarizer` trait

The package is already shipped and verified; the probe measured it. macOS has no public speaker separation API. Set `traits: ["Diarizer"]`.

Unverified: on Xcode 26.0.1 any trait list fell back to all traits and pulled in text-to-speech code. Task 1.1 checks this on Xcode 27.3 before anything else. **Fallback if it still happens:** vendor FluidAudio 0.18.5 as a local package in `Packages/HaloML/Vendor/FluidAudio/` with `swiftSettings: [.define("Diarizer")]`, through `Scripts/vendor-fluidaudio.sh`, modelled on `Scripts/vendor-llama.sh`. That manifest built under Xcode 26.0.1 in the probe (`halo-notes/diarization/probe/vendor/FluidAudio/Package.swift`).

### D2. Halo loads the models itself

`OfflineDiarizerModels.load(from:)` silently downloads when it does not find its files. Halo uses the public memberwise initializer instead: four `MLModel(contentsOf:)` from the verified install, and `pldaPsi` decoded from `plda-parameters.json` (`tensors.psi.data_base64`, little-endian Float32, to `[Double]`). No FluidAudio download code runs. Same pattern as `loadedVoiceDetector` in `SpeechEngine`: nil when not installed.

### D3. Never on the GPU, and it gives way to dictation

- Segmentation, fbank and PLDA load with `.cpuOnly`; the embedding model with `.cpuAndNeuralEngine`. Never `.all`. Accuracy was identical on every compute unit.
- Measured speed: about 18 to 34 s for a 60 minute track, on a fast Mac that was also doing other work. No budget is promised until task 1.9 measures it.
- The run does **not** hold the `AneScheduler` slot: one long job would hold up a dictation for half a minute. It **pauses** instead. FluidAudio reads all audio through a source that Halo owns, in both the segmentation and the embedding loop. While a dictation or live meeting is open in the service, and for one second after the last one closed, `copySamples` waits. So a run stops within one batch, goes on where it was, and no work is lost. The extra second keeps the CPU free for dictation cleanup, which runs on the CPU with a 250 ms limit right after the speech session closes.
- `copySamples` is a synchronous call, so waiting in it blocks a thread. The run therefore has its own threads: `withTaskExecutorPreference` (macOS 15) with a small `TaskExecutor` over a concurrent `DispatchQueue` at `.utility`. Child tasks and default actors inherit it, so no thread of Swift's shared pool waits.
- Clustering at the end cannot pause. Task 1.9 measures how long it takes.
- Segmentation batch size 8 (the default 32 uses about 400 MB, 8 about 100 MB, same output).

Rejected: one scheduler job (blocks dictation); CPU only (75 to 110 s per hour and competes with dictation cleanup); stop, start over, and run through after the third stop (wastes up to half a minute each time, and the last run would slow the dictations of exactly the people who dictate most).

### D4. Separation happens inside the final pass, on the audio the decoder saw

`MeetingRepass` already has the echo-free, gated audio. When separation is on it also keeps that audio as `Int16` (about 115 MB per hour) in memory and releases it at the end. Nothing is written to disk. Over 4 hours it drops the buffer and skips separation.

Placing speakers at the end means words are kept until `finish()`, then cut into segments once:

- `exclusiveSegments = true`, so one speaker owns each moment. On the two AMI meetings checked, 2 to 5 % of speech carried the wrong name in this mode.
- A word belongs to the speaker turn it overlaps most; if none, the nearest turn within 500 ms; if none, no speaker. A line without a speaker reads "Others", as now.
- `MeetingSegmenter` breaks a segment when the speaker changes. A single word inside a sentence that disagrees with both neighbours takes theirs; a one-word sentence ("Yes.") keeps its own speaker.
- Apple's recognizer (Japanese, Chinese) returns a 30 s block without word times. When separation is on, the pass uses the existing `makeTimedSession`, and falls back to today's behavior if that throws.

A line without a speaker in an in-person meeting reads "In the room", as now.

Any failure, or a missing model, returns the transcript without speakers. It never fails the pass.

**Cancelling.** Today `finishMeetingSession` takes the session out of the responder's table first, so a later `cancelSession` finds nothing. That was harmless while `finish()` took one block. With separation it can wait as long as a live meeting runs, holding the audio. So the responder keeps a finishing meeting reachable, as it does for timing passes, and `MeetingPostPass` sends `cancelSession` when its task is cancelled (Resume, Trash, delete).

### D5. Which track

Others in a call; Me in an in-person meeting (its label is "In the room"). Never Me in a call: that is the owner's microphone.

### D6. Defaults: no setting of the number of speakers, no tuning

FluidAudio's defaults, except D3's batch size and `exclusiveSegments`. A forced wrong count made results worse, so Halo does not ask how many people spoke. If one speaker is found, the transcript keeps "Others" until that speaker is named.

### D7. Data

```
meeting_speaker(id, meeting_id, track, ordinal, name, person_id, is_owner, named_by, merged_into)
meeting + compares_voices
transcript_segment + speaker_id, speaker_moved
voiceprint(id, person_id, is_owner, file_key, relative_path, model_revision, made_at,
           last_recognized_at, consent_at, consent_how, notice_version)      (slice 4)
voiceprint_purge_pending(relative_path)                                     (slice 4)
```

- A speaker shows, in this order: Me (`is_owner`), the linked person's current name, the typed name, "Speaker N" (`ordinal`). `name` and `person_id` are never both set.
- "Same person as" sets `merged_into`; lines keep their own speaker, so Undo is one field.
- `person_id` is `entity.id`. People's public id is `entity:<id>` (`GraphOwnerIdentity.id`); the store converts.
- `person_id` is `ON DELETE SET NULL`: forgetting a person leaves "Speaker N". A name typed before the link is still in the change journal, so a trigger on the deletion of an `entity` row also clears the journal of every speaker that is or was linked to it. A typed name without a link, and a summary already written, keep their words, as notes do (Privacy Policy, "People and companies").
- `meeting.compares_voices`: see D11.
- Every column ships in slice 1's migration, though slice 2 is the first to write `person_id`, `is_owner`, `merged_into` and `speaker_moved`. One migration is cheaper than two on the same table, and the next slice follows directly.

### D8. Corrections survive Redo

Redo deletes and rewrites a track's segments. Before that, the store maps new speakers to old ones: greatest total time overlap first, one to one. A matched speaker keeps its row, name, person and merge. A line the owner moved (`speaker_moved`) is applied again to each new segment that it covers by at least half. If the new pass has no speakers (model removed, failure), each new segment takes the old speaker it overlaps most, when that is at least half of it. Then speakers without lines are deleted, except one that others are joined into: deleting it would take the name off their lines. Redact does the same cleanup, so a name typed for a redacted line goes too.

### D9. One sheet for names

**Speakers…** in the meeting menu, or a click on a speaker's name, opens one sheet: a row per speaker with a Play button, time spoken, a name field, a People button and a "Same person as" menu. A context menu, **Spoken By**, moves one line, or the whole turn when opened on the speaker's name. It lists every speaker and **New Speaker**. Without New Speaker, two people heard as one could never be told apart by hand, and that is the most likely error (1 of the 4 AMI meetings found 2 of 4 people). No new shortcut: the sheet is used once per meeting. "Rename Call Audio…" stays only for meetings that have no separated speakers.

**The name rule** (audit round 3). A name exists so the transcript can read it, and only the owner names their own speakers, so a name that merely looks like a label deceives nobody: there is no attacker to guard against. The rule only keeps a name from being taken for one of the transcript's own labels, and keeps it one visible line. It keeps every other character as typed, with no normalization (round 4: canonical composition replaced CJK compatibility ideographs, such as the dotted 塚 U+FA10, with characters fonts draw differently). It removes only these: format, control and other default-ignorable characters, except joiners and selectors after a character other than a space, and, in a name with a right-to-left letter, the direction marks (LRM, RLM, ALM) and isolates closed by a PDI (round 6: without such a letter a mark could only reorder the name into what it does not say, "‏e‏M" drawing "Me", so the marks go and no mark can reorder it; round 7: its other right-to-left characters, such as Hebrew and Arabic punctuation or the rial sign, still reorder it, but each draws ink, so it is an accepted lookalike at most); tag characters outside a well-formed emoji tag flag (U+1F3F4, one to seven tag letters or digits, the cancel tag), which would otherwise be hidden ASCII for the language model in slice 3; a joiner or selector at the start or after a space; at the end, a joiner, the Mongolian vowel separator, or a text or emoji selector after a character that is not an emoji (an emoji's selector, an ideographic variation selector and the free variation selectors stay); and spaces at either end and all but the first of a run. Tabs, line breaks and the blank fillers count as an ordinary space, and a typed space separator stays as typed (round 5: a Japanese input method types U+3000 between family and given name), also after a tab in the same run; a kept direction mark or isolate does not split a run, a run at the very start or end goes, inside an isolate too, and a run's space beside an isolate's edge sits outside it, before its initiator or after its PDI, so the words around the isolate keep their space ("Jon ⁨דוד⁩ Ana"). Noncharacters go, and the Ogham space mark, which draws a stroke, stays as a character of the name (the notes chore). It needs one character sure to draw; private-use and unassigned characters stay in a name, but they count as drawing nothing, except the Apple logo U+F8FF, so a name whose only sure-drawing character is the Apple logo is a name and one with none is refused (notes chore: "\u{F850}" alone was saved and drew an empty gutter). They do not all draw: inside a name CoreText draws nothing for Apple's private-use U+F850, U+F85F to U+F86B and U+F870 to U+F87F, for unassigned characters such as U+0E00, U+181A to U+181F and U+FB0F, and for U+FFFC (round 5 sampled too few and called them all LastResort boxes), so "Me\u{F850}" drew "Me" (notes chore audit 1). Text of only White_Space clears the name; a zero-width space alone is refused like any name that draws nothing. It refuses a name only when, without the direction marks, isolates, joiners, selectors and tags, and without its private-use and unassigned characters, U+FFFC and U+1D159 (any of which may draw nothing; "Me" with the Apple logo is refused as "Me", a safe over-refusal), its compatibility form (NFKC), without case and with single spaces, is exactly "me", "others", "in the room" or "speaker" with a number; since a name with marks has a right-to-left letter, which draws, no mark can make a name draw as a label (round 5 tried reversing words, which missed runs split by marks, round 6). A strong right-to-left number (N'Ko, Adlam or Mende Kikakui digits, historic numbers such as the Phoenician ones) is the one character that reorders a name without a mark into a label without drawing anything a label lacks: "߂ Speaker" draws "Speaker ߂". So a name holding a number from the right-to-left blocks is a label when, without its spaces and numbers, it folds to "speaker", wherever the numbers sit (round 7; "speaker" is the only label that takes a number). The check counts every number in those blocks, so it also refuses, on purpose and safely, names that draw as typed: the weak Arabic-Indic, Hanifi Rohingya and Rumi digits ("٢ Speaker") and a number inside the word ("Spe߂aker"). Their reason says the name mixes "Speaker" with numbers rather than calling it a label. Wherever a label is drawn in a line (the transcript's gutter and its tag, the sheet's Play tag and refused reason, a citation's quote, and the PDF and Markdown exports) it sits inside FSI ... PDI, so a name that mixes directions never reorders the words around it. An earlier rule also folded accents and lookalike letters from other scripts; it refused real names (the Vietnamese "Mẹ", "Mệ" and "Mễ", the Cherokee "ᎷᎬ") and could never be complete, so it is gone. Save never refuses silently: the sheet stays open with the reason under the field. When the call track is first separated, the renamed call audio no longer shows and can no longer be renamed, so it is cleared through the journal.

### D10. Undo

Name, person, Me, merge and move go through a new `MeetingSpeakerJournal`, shaped like `MeetingSummaryJournal`. Voiceprints never enter the journal: making one has no Undo, its Delete is one click.

### D11. Notice before recording

The Terms say the owner's notice must cover the comparison of voices. New meetings are separated only when the model is installed and `Tell speakers apart` is on (default on). The start of the recording stores that in `meeting.compares_voices`, and the final pass separates only meetings that have it. So a call recorded before the download is never compared silently by a later pass or Redo, because nobody was told. The model is downloaded by hand, next to a sentence that says what it does. When separation is on, the start reminder, the first-use page and the message the Copy button gives all mention it. No second consent page for existing users: without the download nothing changes for them.

For an older meeting the Speakers sheet has the button **Tell Speakers Apart**, next to the sentence "Tell the people in this meeting first." It sets `compares_voices` and runs the pass. The same holds for recordings that another change imports.

### D12. In-meeting voice summaries are never kept

FluidAudio's `speakerDatabase` and embeddings stay inside `SpeakerSeparator` and are dropped when it returns. They never cross XPC, reach a log or make a voiceprint (the policy forbids it). Slice 4 makes a voiceprint by reading that person's kept audio again, after consent.

### D13. Voiceprint

- One per person: the mean of `embedSpans` over the person's longest lines (2 s or more each, 20 s needed, 60 s used), normalized, 256 Float32.
- File `Voices/<id>.halovoice`: one AES-256-GCM box like `sealAttachment`, with the id as authenticated data; random key in the row; mode 0600; Class A when available; folder and file excluded from Time Machine.
- `voiceprint.person_id` cascades on delete. A trigger records the file of every deleted row in `voiceprint_purge_pending`, so no path can forget the file. The store truncates the WAL and unlinks after the commit, and retries at open. Files in `Voices/` without a row are deleted at open. `ShippingRelocationSource` (the move to the store edition, not used by the app yet) refuses a library with a folder it does not know, as it does for `Attachments` today. The change that turns it on must carry both.
- Hiding a person in any way (Trash, Forget, merge into another person, Undo of adding them) deletes the voiceprint in the same transaction. Restore does not bring it back. A merge does not move it: the owner can make a new one, and a wrong merge must not join two voices.
- Time limit: 365 days after the later of `made_at` and `last_recognized_at`. Checked at open and daily. Every read also filters on it, so an expired one is never used even if the sweep failed.

### D14. Matching

The app sends the live voiceprints with the repass request. The service compares each with the speakers of that meeting (cosine) and returns only which id matched which speaker. A match needs: enough similarity, a clear lead over the next best person, and 10 s of speech. One voiceprint names at most one speaker. Otherwise the line stays "Speaker N".

The numbers are **not** chosen here: nothing has measured same-person similarity across meetings. Task 4.2 sets them from recordings and has a gate: at most 1 wrong match in 100 comparisons of two different people, and no wrong name at all when a speaker without a voiceprint is compared with everyone else's. The second part matters because the chance of a wrong name grows with every voiceprint kept. If the gate fails, slice 4 does not ship, and slices 1 to 3 stand alone.

A recognized name is used like a typed one everywhere. It is marked "Recognized by voice" in the sheet and the tooltip, and "Not Jon" removes it with Undo. After that the speaker counts as decided by the owner, so Redo does not bring the wrong name back. Rejected: asking to confirm each match, because it would make recognition slower than typing the name.

### D15. Your own voice

Made only when the owner turns it on for themselves, from the Me track of calls with headphones (label `first-party`: not in person and not on speakers). In an in-person meeting the matching speaker becomes Me. Not used in calls, where the track already says Me.

### D16. The old branch

`feature/add-voice-labels` (7 files, +759) was written for always-on episodes, and its own design excludes meetings. It has no model call, no store and no UI. **Dropped.** Its types (episodes, revisions, taint on labels) would have to be removed again. Two ideas are kept and written fresh: a match needs a lead over the runner-up, and short or unclear speech stays unnamed. The branch stays for the `always-on` plan to judge.

`feature/upgrade-toolchain-xcode-27` only proposed `traits: ["Diarizer", "NemoTextProcessing"]`; the second trait is not needed.

## Risks

- The trait may still fall back to all traits (D1 has a fallback that built on Xcode 26.0.1).
- The number of speakers was wrong in 1 of 4 AMI meetings (TS3003a: 2 found of 4). The 2 to 5 % above comes from two of the meetings where it was right.
- Call audio after compression was never measured; AMI is room audio. Real calls may separate worse.
- Similar voices can merge into one speaker, and turns under a second can be lost. Halo cannot split one speaker into two by itself; the owner moves turns to a New Speaker.
- FluidAudio starts its inner tasks at `userInitiated` priority. Task 1.9 measures dictation while it runs.
- The model load cannot pause once it has started. It waits on the gate first (D3), but then it hashes the 22 MB of files and loads four Core ML models in one go, so a dictation that starts during the load waits behind it on the CPU and the ANE, as it does behind a read already in flight. Task 1.9 measures that: dictation latency with the load running, against the idle-Mac budget.
- Biometric law: the wording needs the owner's approval, and where needed a lawyer's, before slices 1 and 4 are released.

## Build order (2026-12-19)

`../BUILD-ORDER.md` joins the 15 plans. Where it changed this one:

- **Place.** slice 1: wave 3, branch `feature/speaker-labels`, migration `v46-meeting-speakers`; slices 2, 3: wave 7, branch `feature/speaker-names`; slices 4, 5: wave 11, branch `feature/voiceprints`, migration `v54-voiceprint`.
- **The segmenter also ends a line at `。`, `？` and `！`** (1.5). Only new transcripts change.
- **The transcript row is `replay`'s text view** (`ReadingTextView`), already merged. Spoken By goes through its `extraItems`, the name button stays beside the text.
- **Labels of imports.** `import-filing` adds `MeetingRecord.othersName` ("Speaker" for an import). From then on `MeetingSpeakerNames` takes its label for an unplaced line from it. An import has `compares_voices` 0 until Tell Speakers Apart is used.
- **Conversations from `always-on`** never set `compares_voices` and have no speakers.
- **The voice model is pinned here once** (1.2). `always-on` uses this entry.
- **A person's test does not hold a release** (owner, 2026-12-14). 6.3 may follow the release, against point 8 of the review, because slice 1 does nothing until its model is downloaded and every label can be corrected. Voiceprints are different: a wrong name is a claim about a person, so slices 4 and 5 stay switched off until 4.2 has run on real calls.
- **`always-on` slice 3 widens the owner's consent** (its 9.7) from recognizing to filtering, with `notice_version` 2.

## Review

An independent review on 2026-12-19 against commit `3b5e97e42`, the FluidAudio 0.18.5 source in the probe, and the Privacy Policy and Terms. Nothing was built. Checked and correct: the named files, types and tests; the model sizes and hashes (recomputed from the probe's copy, 21,599,417 bytes); the public initializer of `OfflineDiarizerModels`; raw `file_key` in a row, as `attachment` has.

Changed:

1. **Dictation.** The fourth run ignored dictations, which broke this plan's own spec, and every stop threw work away. The run now pauses and goes on (D3, 1.4). It also waits one second after a dictation, because the old plan restarted CPU work exactly while cleanup runs.
2. **Cancel.** A pass that is separating could not be cancelled: the service forgets the session when it finishes (D4, 1.6).
3. **Consent.** Redo Final Transcript would have compared voices in old recordings whose people were never told. The Terms ask for the notice before recording. A column on `meeting` now decides, and old meetings need a button press (D11, 1.7, 1.8, 1.11).
4. **Erasure.** Forgetting a person left a name typed before the link in the change journal. A trigger clears it; `PurgeScanTests` and `GraphErasureTests` are now named (D7, 1.7). The spec no longer says that no text holds the name: summaries already written keep their words, as the policy says of notes and meetings.
5. **Joined speakers.** Deleting speakers without lines would have deleted the target of a join and with it the name (D8).
6. **Correction.** Two people heard as one could not be separated by hand. Added New Speaker and moving a whole turn (D9, 2.1, 2.3).
7. **Tasks in a room.** Summaries treat every line of the Me track as "Me", so in an in-person meeting Jon's promise would become the owner's task even after naming. One `party` on the turn now replaces all places that read the track; the plan had listed four of at least eight (3.2).
8. **Gates.** 1.9 measured only the two AMI meetings that went well; it now runs all four and reports the number of speakers found. 4.2 adds the test without the person's own voiceprint. Slice 1 may merge on the AMI numbers, but is not released before 6.3 on real calls.
9. **A test that could not fail.** Offline mode with the files present passes even if Halo called the downloading loader. A source guard replaces it (1.4).
10. **Wording.** "Not in backups" promised too much: the policy only says that Time Machine leaves voiceprints out (4.4). "Others" for an unplaced line was wrong in a room.

Still open: whether the trait builds on Xcode 27.3 (1.1), whether the task executor behaves as documented (1.4 tests it), accuracy on real calls, same-person matching, and the owner's approval of the legal text.

## Slice 1 audit (2026-12-20)

Two auditors read slice 1 at `891cf279b`. Fixed in slice 1: the Privacy Policy now names Set Up Meetings among the places that download the speaker model; the model load waits on the gate like every read (D3); a Save that arrives after a Redo removed one of its speakers keeps the other names; the store applies the sheet's name rule (`MeetingSpeakerNames.storedName`: no invisible or bidi characters, no "Me", "Others" or "Speaker 2", also in lookalike letters), since slice 3 gives "Me" a meaning; lines without a speaker read "Others" once the call audio has speakers, because the renamed call label can no longer be changed; Speakers… is not offered when the track a rerun would separate has no audio; and the Copy Message hint names voices in the speakers reminder.

Every other finding of that audit is fixed in slice 1 as well (the owner's rule of 2026-12-20: no finding waits for a later slice unless it needs code that slice builds):

- **Apple's timed path.** With separation on, a Japanese or Mandarin block keeps Apple's word times when the timed words are Apple's text in order, whitespace aside; punctuation and symbols Apple left untimed (a `。`, say) join the timed word beside it (`MeetingRepass.joiningUntimed`, round 3): closing marks the word before, opening marks the word after (round 4). When a letter or digit is untimed, the block is Apple's whole text as one span, and when the timed finish throws it is decoded untimed as before; either way that block's words get no speaker rather than a guessed one. Still not verified on a device (task 6.3).
- **The fallback cut.** When separation cannot run (no model, over the limit, an engine failure), the pass writes the segments the unseparated path would have cut, block by block, kept as each block decodes. That is exact for Parakeet; an Apple block keeps the text of its timed session, which the unseparated path does not open, because decoding every block twice to keep the other would double the pass (round 3); before, it cut all the words at once, so a line could join across two blocks. With speakers, lines are still cut once at the end, so a line may run on into the next block: they follow the speakers, not the decoder's blocks.
- **Join loops.** `removeUnheardSpeakers` keeps a speaker without lines only when a speaker with lines reaches it along its joins (one recursive query), so a loop with no line goes with its names. Task 2.1's merge follows a target's chain to its end, so a loop cannot form.
- **A Redo that drops a name.** Matching stays one to one (D8), so a Redo that finds fewer speakers drops the name of the one it cannot match. Once any speaker has a name, Redo Final Transcript and Retry ask first: "Names stay with the speakers Halo finds again. If it does not find a speaker you named, that name is removed."
- **The written policy for the voice summaries.** The Privacy Policy again states its written policy (retention, destruction, incident) for the summaries compared within one meeting, which an earlier edit had narrowed to voiceprints.
- **The sheet's download state** follows the model's readiness as it changes (the page reads it live).
- **A consent flag without a pass.** Tell Speakers Apart now stores `compares_voices` in the same write that starts the Redo (`prepareFinalTranscript(id:language:comparesVoices:)`), so a refused Redo leaves the flag off (round 2).
- **The shared invisible-text filter.** `InvisibleText` is not on develop yet; task 1.16 moves `storedName` onto it at that merge.

Both auditors approved slice 1 again at `ad7b927b4`. Their notes are fixed in slice 1 too:

- **Forget and speaker names** (task 1.18). Memory's Forget question names a call whose speaker name or renamed call audio says the memory, and the names before a rename are the owner's earlier text, which Erase earlier text removes with their Undo.
- **Letters that draw nothing.** The name rule drops every default-ignorable character except joiners, tags and variation selectors, turns the braille blank and the two blank Hangul fillers into spaces, and so also catches them around "Me" or "Speaker 2". (Round 2 also added a lookalike table; round 3 removed it, see below and D9.)
- **Citations and Action Items** (task 1.17) read the label the transcript shows, and the summary writer and Ask read "Others" for a call with speakers until slice 3 names them. The summary writer still reads the Me track as "Me" in an in-person meeting; task 3.2 changes that with the owner rule (round 3 corrects the claim that it read as the page does).
- **The written policy** names exactly what it covers (the voice summaries compared within one meeting, and nothing else), with purpose, retention, destruction and the incident response.
- **The model load** cannot pause once started: a risk above, measured by task 1.9.

The third round (run auditor approved, code auditor asked for changes at `a2f73bdb2`) is fixed in slice 1 as well (task 1.19):

- **The name rule refused real names.** Folding accents and lookalikes refused "Mẹ", "Mệ", "Mễ" and "ᎷᎬ", silently. The rule is now the simple one in D9, with the reason in the sheet.
- **A modifier before a reserved word** ("\u{FE0F} Me") and **the Mongolian vowel separator** dropped by the old rule: a joiner or selector with no visible base goes, so the first is "Me" and refused; U+180E stays after a letter.
- **The hidden call label.** The first separation clears the renamed call audio through the journal, under its own history message ("Replaced the call audio name with speakers in a meeting", not a rename nobody made), and Erase earlier text clears one an Undo put back ("Forgot a hidden call audio name in a meeting"), with its journal values.
- **Apple's untimed punctuation** joins the word beside it, so Japanese and Mandarin blocks keep their speakers.
- **The fallback wording** says "for Parakeet" (above).
- **The summary writer in person** keeps "Me" until task 3.2; the claim is corrected.
- **The Privacy Policy** says a security notice comes "in a Halo update" (this build has no update check and no network of its own), and its Automatically paragraph names the Speakers sheet as a place to download the speaker model again.
- **The spec** says names stay with the speakers a Redo finds again, and has a scenario for Redo's question.
- **Citations across joins** wait for task 2.6, which needs the joins slice 2 builds.
- **The sheet had no edge in dark** (the lead's review of `meeting-speakers-sheet-dark`): its `ground` fill matched the page. It is now DESIGN.md's `sheet`: `surface` with a 1pt `rule` hairline inside its edge, `border` under Increase Contrast, classified in the contrast check.

The fourth round (both auditors asked for changes at `505e360d3`) is fixed in slice 1 as well (task 1.20):

- **Compatibility ideographs changed** (blocker). The name was stored in canonical composition, which replaces U+FA10, U+FA19, U+FA1A, U+FA30 and the other compatibility ideographs. Names are now stored with the scalars typed, and the tests compare scalars, since Swift's `==` treats canonically equivalent strings as equal.
- **A zero-width space alone cleared the name** (blocker). Foundation's whitespace set holds U+200B, which is not White_Space; only text of White_Space now clears a name, and a zero-width space alone is refused with the reason.
- **Direction marks, isolates, private use, unassigned characters and tags** follow the rule in D9; the spec says exactly what is removed.
- **Untimed opening marks** join the word after them (`Hi (Jon)`, `はい「こんにちは」`), so a turn that starts at that word takes its bracket; a mark with spaces on both sides, as in French, stays with the word before.
- **The hidden call audio name** is the meeting's current name, so Forget's question names it apart ("the hidden call audio name of 1 call") instead of as an old speaker name.
- **Sheet sizing and fill** have tests, and the test in Halo found a defect: a presented sheet keeps the size it opened at, and when Save added reason lines SwiftUI raised only the window's minimum, which AppKit does not apply, so with three refused names the last reason was cut off (the sheet opens with some spare room, which hid it for one name). `SheetWindowGrowth` now grows the window to the content. HaloUI checks the growth of a presented sheet and that the fill reaches the bottom of a taller window; AppTests' `MeetingSpeakersSheetPresentationTests` checks three reasons and the fill in Halo.
- **Comments.** The speaker journal's comment no longer says lookalikes are refused, and the dead check in `joiningUntimed` is gone.

The fifth round (both auditors asked for changes at `52efaed1c`) has its blockers fixed in slice 1 (task 1.21); its other notes go to `chore/speaker-labels-notes` after the merge:

- **Typed spaces were changed.** Every White_Space became U+0020, so `山田　太郎` and a no-break space were changed. A run of spaces now keeps its first space as typed; only tabs, line breaks and the blank fillers become U+0020, and the label check collapses spaces after NFKC.
- **Names drawn in a line without the isolate.** The PDF export (a Hebrew or Arabic name set the whole turn right to left), the Markdown export and the refused reason now isolate the name.
- **The spec, D9 and the features page** said joiners, an emoji's selector and spaces beside a kept mark were removed; they now say what the code keeps.
- **A direction mark could draw a label** ("‏2 Speaker" draws "Speaker 2"); such a name was refused as that label (replaced in round 6, below).

The sixth round (both auditors asked for changes at `80510b1ac`) has its blockers fixed in slice 1 (task 1.22):

- **A mark could still draw a label.** Bidi reverses runs split by the marks, not words, so RLM "e" RLM "M" drew "Me" and "2" RLM "Speaker" drew "Speaker2". A name with no right-to-left letter now keeps no direction mark or isolate, so no mark can reorder it (round 7 found right-to-left numbers reorder it without a mark, below); the reversed-word check and its over-refusals are gone.
- **The spec, D9 and the rule's comment** said a space beside a kept mark stays; only a space at the very start or end goes, and a kept mark between spaces splits their run.
- **The action item owner** is isolated in the PDF and Markdown exports, like a speaker's name.

The seventh round (the code auditor approved `476ecba46`; the run auditor asked for one change) has its blocker fixed in slice 1 (task 1.23):

- **A right-to-left number drew a label without a mark.** N'Ko, Adlam and Mende Kikakui digits and historic numbers such as the Phoenician and Kharoshthi ones are strong right to left without being letters, so "߂ Speaker" drew "Speaker ߂", a label typed the other way. A name holding a number from the right-to-left blocks is now a label when, without its spaces and numbers, it folds to "speaker".
- **The wording** said a name without a right-to-left letter draws left to right and stores what it draws. Hebrew and Arabic punctuation, the rial sign and spaced Arabic-Indic digits still reorder such a name, but each draws ink, so it is a lookalike at most. D9, the rule's comments, the HaloCore guide, task 1.22 and the spec now say the name keeps no mark, so no mark can reorder it.

The notes chore (`chore/speaker-labels-notes`, after slice 1 merged; task 1.24) takes the non-blocking notes of rounds 4 to 8:

- **The right-to-left number rule's wording and reason.** D9, the `typedName` doc and the HaloCore guide say the weak digits are refused on purpose; the sheet's reason for a name with a right-to-left number says it mixes "Speaker" with numbers, which the transcript keeps for its own labels.
- **Spaces.** A run of spaces, tabs, line breaks and blanks keeps its first typed space separator, so a tab before U+3000 gives way to it; a direction mark or isolate does not split a run, a run at either end goes inside an isolate too (`\u{2068} דוד \u{2069}` keeps no space), and a run's space beside an isolate's edge moves outside it (audit 1: it had stayed inside, so "Jon ⁨ דוד ⁩ Ana" drew "Jon  דודAna"), scanning only to the isolate's other edge, so it never crosses an empty isolate and a second save keeps the name (audit 2). The Ogham space mark draws a stroke at the baseline, so it is a character of the name ("Speaker\u{1680}2" reads "Speaker_2"). Noncharacters go.
- **Mutants.** N7 (the base of a joiner looks past the marks) and U13 and U14 (the gutter and its help tag isolated, now `MeetingRow.gutterName` and `gutterHelp`) have tests; R9 (the re-split of the folded text, equivalent) is gone; the round 8 tests are kept.
- **VoiceOver.** The Play button's label, a refused field's hint and announcement, and a citation's label carry no isolates (`MeetingSpeakerNames.withoutIsolates`). The help tags keep them, since they draw the name in a line, and SwiftUI may offer the Play button's tag to VoiceOver as its hint, where an isolate is silent (audit 1: `say` speaks "Play ⁨Jon⁩" byte for byte as "Play Jon").
- **Characters that may draw nothing** (audit 1, B1, older than the chore). The label check reads a name without its private-use and unassigned characters, U+FFFC and U+1D159, since some draw nothing inside a name: "Speaker\u{F850}2", "Speaker 2\u{FB0F}", "Me\u{0E00}" and "Others\u{181A}" drew pixel for pixel as labels. The name keeps them as typed. A name made only of such characters is refused as drawing nothing, unless one of them is the Apple logo. The label check collapses and trims the spaces again after dropping them, so a space left beside one is no part of the label (audit 2: "Me \u{F850}" drew "Me").
- **The sheet's size.** `SheetWindowGrowth` fits a presented sheet's window to its content, so it no longer opens taller than its content, and stops at the bottom of the screen, where the rows scroll (`ViewThatFits`) and the buttons stay in view.
- **Apple's untimed marks.** A run of marks between whitespace is decided whole, by its spacing first: whitespace before and none after opens, after and none before closes (German `„Hallo“`), otherwise the category decides (French `Quoi ?!` stays with the word before, `« bonjour` opens).

## Slices 2 and 3 as built (Lead decisions 2026-12-21)

Decided while building, each with its reason and what would change it:

- **A correction holds at once; only names wait for Save.** The person menu, Same Person As, Separate and Open are one change set each, with their own Undo after the sheet closes. After the first one the sheet's Cancel reads **Close**, since it no longer takes everything back. Staging them until Save would have made one Save several change sets. *Changes it:* people who expect Cancel to undo a link.
- **A join keeps the name.** "Same Person As" on Jon's row with Speaker 1 chosen joins Speaker 1 into Jon, not the other way: nobody wants the name gone from Jon's lines. Between two named speakers the chosen one shows.
- **Me moves.** Marking a second speaker as Me takes the mark off the first in the same set. Refusing it (the first version) left no way out when the marked speaker had been joined into another and no longer had a row. Linking the marked speaker to a person takes the mark off too: the person menu lists People on that row, and the store used to refuse every one of them. The store refuses a mark outside the microphone track of a meeting in person (D5), which the sheet never offers.
- **A speaker without lines is left out by the store**, in `meetingSpeakerRecords`, so the sheet, the menus, the labels, citations and Action items agree. New Speaker takes such a speaker again, so Redo brings the same one back and no number is skipped.
- **A name typed over a person in Trash replaces the link.** Their row reads "Speaker 2" with an open field, and refusing Save there would have been silent. Undo puts the link back.
- **A person's name follows the name rule when it is read.** People may be called "Me" or "Others"; in a transcript, and from slice 3 in a summary, those words mean something else. Such a person is not offered, cannot be linked, and shows no name if renamed so later.
- **An Undo out of order** (another window, the journal) keeps a field that no longer fits beside what changed since: a name beside a link, a second Me, a join that would loop, a speaker that is gone. Before, SQLite's checks refused the whole Undo.
- **Two menus, named for what they move:** "Spoken By" and "Whole Turn Spoken By", both over a line, and the second on the name, so the keyboard reaches both through the Line actions button. A VoiceOver action holds no submenu, so there both open a small sheet.
- **Back from a person's page goes to People**, as the `.graphIdentity` route does from everywhere.
- **Undo says when it could not.** A line rewritten by Redo Final Transcript, or a speaker that is gone, posts "This change can't be undone because the transcript changed since." A Redo that hears every line as before writes nothing (`replaceTrackSegments`, older than this change), so the moved line is still the same row and its Undo holds: it never acts on a line other than the one that was moved.
- **The prompt changes only for a meeting with speakers.** Every other meeting gets the system prompt it always had, so the measured scores stand without a new run. With speakers it adds the name in front of a line as an owner, and forbids "In the room" and "Speaker" with a number. *Changes it:* task 3.5's run. The checks do not depend on the model: an owner comes from who spoke, never from the reply.
- **A request that names a person names a speaker** when exactly one speaker has that name: "Jon, could you send it?" gives Jon Park the task. With two Jons it stays "Jon", as it was said.
- **The name in a request is no proof of who answered** (audit 3, B1). "Jon, could you send it?" and "Sure" from a voice without a name gave Jon Park the task, although that voice was told apart from his. When a speaker of the meeting is called Jon and another voice answers, or a line nobody could place, the task has no owner: none is better than a wrong one. The same holds for "Jon will send it" and "Jon's assistant" in a sentence. While no speaker is called Jon the voice may be his, so the task stays "Jon". A long meeting is checked in parts, and each part knows the speakers of the whole meeting. *Changes it:* a voice Halo recognizes (slice 4).
- **The owner rules** (audit 3, third round; Lead decision 2026-12-22). Three rounds of phrase rules each opened a new hole, so an owner is written only on clear evidence, and otherwise the task has none (rule 5 and the additions to rules 1 to 3 are from audit 6):
  1. **The name in a request holds** until a different known person clearly takes this task in the very next turn. Clear is a promise that names the work ("I'll draft the budget"), or one that means it ("I'll draft it tonight", "I'm on it", "Leave it with me") when nothing else was spoken of since the request: after "The gate is late", "I'm on it" may mean the gate, and nobody has the task. The same holds for what Jon himself answers: after "I still need the gate code" or "My laptop is broken" nobody has it, and after a plain no ("Sorry, I can't", "I'm buried this week") "I'm on it" takes it. "I'm on it" that comes later, after a "Good idea" from a third voice, leaves nobody.
  2. **A yes moves nothing.** "Sure" or "Okay" from somebody else leaves the task with nobody, since they may have it or only agree; when Jon himself then says yes, it is his. "Yes, please", "Okay, next topic", "Yes, Jon knows the numbers" and "I'll book the venue" leave it with Jon. A voice whose known name is not Jon is somebody else, also when no speaker is called Jon; the owner, or a voice without a name, may then be him.
  3. **An answer belongs to one request:** the last one that names whoever answers, wherever it stands, or else the last one. So Cameron's "Sure" after "Jon, could you draft the budget? Cameron, please book the venue." is for the venue. A promise that names the budget still takes it. After two requests without a name, one "Sure" answers the second. "Jon and Cameron, could you draft it?" asks two people, so neither name is the owner until one of them takes it.
     A request without a name is over once somebody is named for other work: "Could you draft it? Cameron, could you review it?" "Sure" is for the review. Until then it belongs to whoever says a yes with nothing of its own ("Sure", "Okay, by Friday", "Yes, I can do that"), "I'm on it", a promise of this work, or a yes with a promise of the same thing ("Yes, I can pull that together tonight"). "I can send you the numbers", "Okay, next topic" and "Yes, that is a good idea" take nothing, and "Thanks, Jon. Could you draft it?" is asked of Jon. Me keeps the wider reading of 0.0.2, where any line that opens with a yes, "I'll" or "I can" takes it: in most calls "you" is the owner.
  4. **One person's lines that follow each other are one turn.** A transcript line is one sentence, so "Okay. I'm on it." is two of them. Up to three sentences that say something, within six lines, are read, and "Sorry, I can't" after a yes leaves nobody, also a few lines later, until other work is asked for. The lines of a track whose people were not told apart are not joined, since they may be two people's.

  5. **Another name for the same work ends the first one's hold.** "Sorry, I mean Cameron", "No, Cameron", "Or Cameron?", "Cameron should do it", and "Cameron, could you?" from Jon, the asker or a third voice, leave nobody. Cameron has the task once he takes it by rule 1; a plain "Sure" is enough only after a real question to him ("Cameron, could you?", "Could Cameron do it?") or "I mean Cameron". "Okay, Cameron" is the next topic unless he then says yes. When Jon answers with a third person ("Ask Cameron", "That's Cameron's job") or asks back ("Can you?"), nobody has it. A name with something else to say ("Thanks, Cameron", "Cameron knows the numbers") changes nothing.

  "Can you help draft it?" and "I'll help draft it" are about helping and never move the task.

  A line nobody could place may be the asker's: when a known person says "I'm on it" right after it, nobody has the task. "No, Jon should do it" from the next voice leaves nobody too. A refusal still drops the task, unless the next turn clearly takes it. "I'll remind him to draft it" is Jon's work and "I'll draft the agenda for the budget meeting" is other work, so neither takes it. `MeetingTaskOwnerTests` holds every talk of the audit as tables. *Changes it:* a model that reads who takes what better than these rules.
- **A meeting without speakers** is read by the same rules, so three things differ from before: Me takes a task that was asked of a name by "I'm on it" or a promise after any opening word; one "Sure" after two requests answers the second; and "Sure" followed by "Sorry, I can't" is nobody's. In a room whose people were not told apart every line is Me, so no line there counts as one person's, and "Jon, could you draft it?" stays Jon's. In the 13 meetings of `Evals/meeting-summary` two owners changed, both from nobody: to the person who says "Fine, I'll do it" after a no, and to Victor, who says "Sure, I'll call them" after "Victor, can you?".
- **"Jon will draft it" and then "I'm on it" from another voice** follow the same rules, except that a yes there agrees that Jon does it, so it stays his.
- **The one who asked may go on** ("It is for finance.") for up to eight lines before somebody answers. More about the work changes nothing. After another subject or question, only a promise that names the work takes it: "I'm on it" is then a doubt, and a yes answers what was said last. "Never mind" takes the request back, and "Actually, leave it with me" is the asker's own.
- **"Speaker 2 lost two crates"** is kept only when a cited line is Speaker 2's own, since nobody says that label aloud. A summary may hold such a sentence; naming the speaker offers a new one.
- **Labels in a prompt are cut at 60 characters** and count for the size of a part: every line repeats its label, and a typed name has no limit.
- **The summary key** adds who says each line only once a meeting has speakers, so no summary written before turns stale.
- **Ask's index stays as it is, and its passages still say who spoke.** Once a meeting is indexed, search reads the index and not the transcript text of 3.3, so names would have reached Ask only before the backfill. The labels are read with the passage; a citation quotes the words alone. *Changes it:* a measured cost on long passages.
- **After Forget**, a summary or an answer in Ask that was already written keeps the name, as D7 decided and the Privacy Policy now says for both.

Not verified: spoken VoiceOver, the new snapshots, and the prompt with speakers on a real model (3.5).
