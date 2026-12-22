-- What Always-on heard is a meeting row with origin = 'heard' (add-always-on D2, D3), so the sealed journal, crash
-- recovery, the final pass, word-timed playback, full-text search, Redact, Trash with Undo and audio retention are
-- the ones meetings already have. Nothing here records: slice 1a lands the store dark.
ALTER TABLE meeting ADD COLUMN origin TEXT NOT NULL DEFAULT 'meeting' CHECK (origin IN ('meeting', 'heard'));
-- When a heard conversation's words are erased; NULL keeps them. Always NULL for a meeting.
ALTER TABLE meeting ADD COLUMN heard_expires_at TEXT;
CREATE INDEX meeting_origin ON meeting(origin, created_at);

-- A range of a conversation that must read as silence, in samples from its first (D6.8). It is written durably before
-- the audio is sealed again and cleared with the commit that names the new file, so a stop in between leaves it for
-- `open()`, which redoes it, or drops that conversation's audio, before recovery can transcribe the range.
CREATE TABLE heard_zero_pending (
  meeting_id TEXT NOT NULL REFERENCES meeting(id) ON DELETE CASCADE,
  start_sample INTEGER NOT NULL CHECK (start_sample >= 0),
  end_sample INTEGER NOT NULL CHECK (end_sample > start_sample),
  PRIMARY KEY (meeting_id, start_sample, end_sample)
) STRICT, WITHOUT ROWID;

-- A conversation never reaches the knowledge graph or search by meaning (D8). Each trigger below keeps the body it
-- has on develop and gains one condition: in the WHEN for the two that only insert, in the INSERT ... SELECT for the
-- two that also delete, so a row that was already projected still leaves when it stops being eligible.
DROP TRIGGER graph_meeting_root_insert;
CREATE TRIGGER graph_meeting_root_insert AFTER INSERT ON meeting
WHEN new.state='done' AND new.trashed_at IS NULL AND new.started_at IS NOT NULL AND new.origin='meeting' BEGIN
  INSERT INTO graph_node(key,kind,created_at) VALUES ('meeting:'||new.id,'meeting',new.started_at)
  ON CONFLICT(key) DO NOTHING;
END;

-- Trash and reprocessing are reversible. Graph reads enforce current eligibility;
-- graph_meeting_work_delete removes the root when the meeting is permanently deleted.
DROP TRIGGER graph_meeting_root_update;
CREATE TRIGGER graph_meeting_root_update AFTER UPDATE OF state,trashed_at,started_at ON meeting
WHEN new.state='done' AND new.trashed_at IS NULL AND new.started_at IS NOT NULL AND new.origin='meeting' BEGIN
  INSERT INTO graph_node(key,kind,created_at) VALUES ('meeting:'||new.id,'meeting',new.started_at)
  ON CONFLICT(key) DO NOTHING;
END;

DROP TRIGGER graph_meeting_work_insert;
CREATE TRIGGER graph_meeting_work_insert AFTER INSERT ON meeting
WHEN new.state='done' AND new.trashed_at IS NULL AND new.started_at IS NOT NULL AND new.origin='meeting' BEGIN
  INSERT INTO graph_work(kind,source_id,revision,generation)
  VALUES ('meeting',new.id,CAST(new.retrieval_revision AS TEXT),0);
END;

-- The existing revision changes in the same transaction as finalization, transcript replacement,
-- Redact, Trash and Restore. Retired evidence is removed before this queues the new revision.
DROP TRIGGER graph_meeting_work_update;
CREATE TRIGGER graph_meeting_work_update AFTER UPDATE OF retrieval_revision ON meeting
WHEN old.retrieval_revision IS NOT new.retrieval_revision BEGIN
  DELETE FROM graph_work WHERE kind='meeting' AND source_id=new.id
    AND (new.state<>'done' OR new.trashed_at IS NOT NULL OR new.started_at IS NULL OR new.origin<>'meeting');
  INSERT INTO graph_work(kind,source_id,revision,generation)
    SELECT 'meeting',new.id,CAST(new.retrieval_revision AS TEXT),0
    WHERE new.state='done' AND new.trashed_at IS NULL AND new.started_at IS NOT NULL AND new.origin='meeting'
    ON CONFLICT(kind,source_id) DO UPDATE SET
      revision=excluded.revision,generation=graph_work.generation+1,cursor=0,block_id='';
END;

DROP TRIGGER retrieval_project_meeting;
CREATE TRIGGER retrieval_project_meeting AFTER UPDATE OF retrieval_revision ON meeting
WHEN new.retrieval_revision <> old.retrieval_revision BEGIN
  DELETE FROM retrieval_projection WHERE kind='meeting' AND source_id=new.id;
  INSERT INTO retrieval_projection(kind,source_id,revision)
    SELECT 'meeting',new.id,new.retrieval_revision
    WHERE new.trashed_at IS NULL AND new.state='done' AND new.origin='meeting';
END;

-- A conversation never gets a summary, so it never has action items (D8).
DROP TRIGGER meeting_summary_generation;
CREATE TRIGGER meeting_summary_generation BEFORE INSERT ON meeting_summary
WHEN NOT EXISTS (
  SELECT 1 FROM meeting WHERE id=new.meeting_id AND state='done' AND trashed_at IS NULL
    AND redaction_generation=new.redaction_generation AND origin='meeting'
) BEGIN
  SELECT RAISE(ABORT,'meeting changed');
END;
