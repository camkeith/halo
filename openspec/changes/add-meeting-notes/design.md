# Design

## Context

LocalStore replaces segments during redo. Ask offsets lose their meaning when the transcript changes.

## Goals / Non-Goals

Preserve verified evidence across revisions. Context ranking belongs to row 18. External exports are outside Halo's deletion boundary.

## Decisions

- Migrate after v13-notes-vault (confirm ordinal at integration). Backfill immutable block IDs and revision mappings in one encrypted transaction. Resolve ordered spans by track and time overlap plus exact quote verification. Reject ambiguous mappings instead of guessing by nearest offset. Revalidate before publishing async results.
- Reuse NoteViewContext.makeHost and journal writes to preserve recovery checks and Undo. Register Board only for Action items. Use action ID as the shared key and reject conflicting revisions.
- Use ModelManager background scheduling with explicit thinking configuration and 40k-token context support. Use 4B post-call only on 8 GB, 4B on 16 GB, 9B on 32 GB and Qwen3.6-35B-A3B-4bit on 48 GB and above. Validate up to five quoted decisions and nullable action fields before committing.
- Store evidence and event time on DECIDED_IN, ASSIGNED_TO, DUE_ON, STATUS and ABOUT relations. Keep 16 GB extractions as suggestions until touched. Require G4 precision of at least 90% on 100 audited items per tier before automatic acceptance.
- Fence writes during Redact, invalidate jobs, purge dependent records and affected audio, clear caches and truncate the WAL. Persist pending cleanup across crashes before allowing reads.
- Use the selected transcript segment's time range to silence both audio tracks, including bleed from the selected speaker. Keep playback timing and samples outside that interval. Remove overlapping saved captions as whole segments because the stored captions lack per-word timing. Invalidate the entire anchor when any mapped part is removed.
- Commit a new redaction generation and its time interval with the deletion. Reject a live or final pass using a previous generation, including a delayed failure update. A current pass discards captions that overlap an earlier redaction. Treat a point caption as one millisecond. Decide whether Redo can start in the same transaction that moves it to processing.

## Decisions made while building (2026-12-18)

- **D1, one table of lines.** `v39-meeting-summaries` holds a version per run (`meeting_summary`) and its lines (`meeting_summary_line`: overview, decision, action, topic), each with evidence rows that name transcript blocks, not offsets. A line whose evidence no longer resolves says the transcript changed and neither plays nor jumps. `machine_text` keeps what the model wrote, so the page can tell the two apart.
- **D2, nothing without proof.** The model answers in JSON lines, one object per line with the numbers of the transcript lines it used, so a broken line costs only itself (the 4B model often dropped a bracket in one nested object, and that lost the whole summary). Swift, not the model, decides what is kept: up to three transcript lines have to hold at least half of the meaningful words in the sentence and every number and name in it, a citation a few lines off is moved to the line that says it, and any other line is dropped and counted. An English action item also needs a cited line where somebody promises, asks for or calls for the work, because the model turned plain facts ("the new mesh is stiffer") into tasks, and an English decision needs a cited line that settles it, because suggestions were listed as decided. These are checks of words, not of meaning. A second request then shows the model every kept line beside its cited words, and a line it calls wrong is dropped too; that pass can only remove lines, and not an English task that a cited sentence plainly asks for or promises. A name at the start of a task ("Jon updates the page") is moved out of the sentence and held to the owner rule (D3). At most five decisions, ten action items and eight topics are kept for each part. A sentence can still twist what was said; the citation beside it is how a person finds out.
- **D3, owners and dates only when said.** "Me" needs first-person words on a cited line of the owner's own track. Any other owner needs the name in the cited words. A due phrase has to be in the transcript, and it becomes a calendar day only when it names one day (Swift, in the meeting's zone and from the meeting's date); otherwise the words are shown in quotes.
- **D4, long meetings.** Transcripts are summarized in parts of about 16,000 characters and one request combines the overviews. Decisions and action items are merged by Swift, never rewritten by the combining request. This replaces incremental prefill during the call: no summary work runs while a meeting records, so capture and captions never share the GPU with it.
- **D5, model.** Summaries use the main model chosen in Settings, through the public contract with the background `notes` role, which waits for memory and yields at every step to dictation and to Ask. Without a model the page names what is needed and opens Models; on an 8 GB Mac it says which model fits and how much memory has to be free.
- **D6, when it runs.** A summary starts by itself when the final transcript is written (Settings › Meetings, on by default), and at launch for meetings of the last 24 hours that have none. It never replaces a summary somebody edited; Summarize Again does, keeps items somebody touched, and can be undone. Three versions are kept. Failures are shown on the page and not stored.
- **D7, redaction erases every summary of the meeting.** Sentences can repeat the erased words in any line, so all versions, action items and evidence go in the redaction's own commit, together with their change history. The confirmation says so and says that exported files are outside Halo. A summary written from the transcript as it was before the redaction is refused by its generation.
- **D8, two tabs.** Summary and Transcript. The Notes tab, the split editor and transcript embeds are not built: a person writes in Notes, and a second editor inside the meeting would need its own recovery and conflict rules. They stay open in 3.1.
- **D9, Action items is a list.** To do, Waiting and Done in one column instead of a drag board: every item is readable at the window's smallest width and reachable with the keyboard. The meeting page and Action items edit the same record through one editor, so both directions and Undo are the same code.
- **D10, templates are built in.** General, One on one, Stand-up, Planning, Customer call and Interview change the instructions, not the checks. Custom templates are not built.
- **D11, graph.** Summaries publish nothing to the graph yet. `ASSIGNED_TO` and the other relations need a person confirmed as the speaker, which needs 13.1, and the G4 audit that gates them has not run.

## Risks / Trade-offs

Conservative matching can break links after text corrections. Show unavailable evidence and allow explicit reselection. Warn that previously exported files remain outside Halo.
