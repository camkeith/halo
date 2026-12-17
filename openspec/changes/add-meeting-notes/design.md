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

## Risks / Trade-offs

Conservative matching can break links after text corrections. Show unavailable evidence and allow explicit reselection. Warn that previously exported files remain outside Halo.
