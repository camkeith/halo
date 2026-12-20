-- A meeting checkpoint uses its original block ID and the next UTF-16 offset within it.
ALTER TABLE graph_work ADD COLUMN block_id TEXT NOT NULL DEFAULT '';
CREATE TABLE graph_meeting_seed (
  id INTEGER PRIMARY KEY CHECK(id=1),
  after_id TEXT NOT NULL DEFAULT ''
) STRICT;
INSERT INTO graph_meeting_seed(id) VALUES (1);
DELETE FROM graph_work WHERE kind='meeting' AND NOT EXISTS (
  SELECT 1 FROM meeting WHERE id=graph_work.source_id AND CAST(retrieval_revision AS TEXT)=graph_work.revision
    AND state='done' AND trashed_at IS NULL AND started_at IS NOT NULL
);

CREATE INDEX graph_final_block_order ON transcript_segment(meeting_id,pass,id);

CREATE TRIGGER graph_meeting_work_insert AFTER INSERT ON meeting
WHEN new.state='done' AND new.trashed_at IS NULL AND new.started_at IS NOT NULL BEGIN
  INSERT INTO graph_work(kind,source_id,revision,generation)
  VALUES ('meeting',new.id,CAST(new.retrieval_revision AS TEXT),0);
END;

-- The existing revision changes in the same transaction as finalization, transcript replacement,
-- Redact, Trash and Restore. Retired evidence is removed before this queues the new revision.
CREATE TRIGGER graph_meeting_work_update AFTER UPDATE OF retrieval_revision ON meeting
WHEN old.retrieval_revision IS NOT new.retrieval_revision BEGIN
  DELETE FROM graph_work WHERE kind='meeting' AND source_id=new.id
    AND (new.state<>'done' OR new.trashed_at IS NOT NULL OR new.started_at IS NULL);
  INSERT INTO graph_work(kind,source_id,revision,generation)
    SELECT 'meeting',new.id,CAST(new.retrieval_revision AS TEXT),0
    WHERE new.state='done' AND new.trashed_at IS NULL AND new.started_at IS NOT NULL
    ON CONFLICT(kind,source_id) DO UPDATE SET
      revision=excluded.revision,generation=graph_work.generation+1,cursor=0,block_id='';
END;

CREATE TRIGGER graph_meeting_work_delete AFTER DELETE ON meeting BEGIN
  DELETE FROM graph_work WHERE kind='meeting' AND source_id=old.id;
  DELETE FROM graph_node WHERE key='meeting:'||old.id AND kind='meeting';
END;

CREATE TRIGGER graph_meeting_seed_person_changed AFTER INSERT ON graph_identity_revision
WHEN new.operation='status' AND EXISTS (
  SELECT 1 FROM entity e JOIN graph_lineage l ON l.id=e.lineage_id
  JOIN graph_membership m ON m.id=l.primary_member
  WHERE e.id=new.entity_id AND e.kind='person' AND m.kind='owner' AND m.source_id=e.id
) BEGIN
  INSERT INTO graph_meeting_seed(id) VALUES (1) ON CONFLICT(id) DO UPDATE SET after_id='';
END;
