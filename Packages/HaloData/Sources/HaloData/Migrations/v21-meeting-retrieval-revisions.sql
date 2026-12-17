ALTER TABLE meeting ADD COLUMN retrieval_revision INTEGER NOT NULL DEFAULT 0 CHECK (retrieval_revision >= 0);

CREATE TRIGGER retrieval_meeting_source_changed
AFTER UPDATE OF state, trashed_at, started_at, redaction_generation, in_person ON meeting
WHEN old.state IS NOT new.state OR old.trashed_at IS NOT new.trashed_at
  OR old.started_at IS NOT new.started_at OR old.redaction_generation IS NOT new.redaction_generation
  OR old.in_person IS NOT new.in_person BEGIN
  UPDATE meeting SET retrieval_revision = retrieval_revision + 1 WHERE id = new.id;
END;

-- Final-track replacements also increment the revision, once per changed track.
CREATE TRIGGER retrieval_meeting_changed
AFTER UPDATE OF retrieval_revision ON meeting
WHEN old.retrieval_revision IS NOT new.retrieval_revision BEGIN
  DELETE FROM retrieval_chunk WHERE meeting_id = new.id;
  DELETE FROM retrieval_work WHERE kind = 'meeting' AND source_id = new.id;
END;

CREATE TRIGGER retrieval_meeting_deleted AFTER DELETE ON meeting BEGIN
  DELETE FROM retrieval_work WHERE kind = 'meeting' AND source_id = old.id;
END;
