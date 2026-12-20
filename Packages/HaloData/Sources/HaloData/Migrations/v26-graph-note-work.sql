-- Seed existing notes in bounded ID order. Committed edits enqueue independently,
-- including edits to a note behind the seed cursor.
CREATE TABLE graph_note_seed (
  id INTEGER PRIMARY KEY CHECK(id=1),
  after_id TEXT NOT NULL DEFAULT ''
) STRICT;
INSERT INTO graph_note_seed(id) VALUES (1);
DELETE FROM graph_work WHERE kind='note' AND NOT EXISTS (
  SELECT 1 FROM note WHERE id=graph_work.source_id AND current_version_id=graph_work.revision
    AND trashed_at IS NULL AND is_template=0
);

CREATE TRIGGER graph_note_work_insert AFTER INSERT ON note
WHEN new.trashed_at IS NULL AND new.is_template=0 AND new.current_version_id IS NOT NULL BEGIN
  INSERT INTO graph_work(kind,source_id,revision,generation)
  VALUES ('note',new.id,new.current_version_id,0);
END;

CREATE TRIGGER graph_note_work_update AFTER UPDATE OF current_version_id, trashed_at, is_template ON note
WHEN old.current_version_id IS NOT new.current_version_id
  OR old.trashed_at IS NOT new.trashed_at OR old.is_template IS NOT new.is_template BEGIN
  DELETE FROM graph_work WHERE kind='note' AND source_id=new.id
    AND (new.trashed_at IS NOT NULL OR new.is_template<>0 OR new.current_version_id IS NULL);
  INSERT INTO graph_work(kind,source_id,revision,generation)
    SELECT 'note',new.id,new.current_version_id,0
    WHERE new.trashed_at IS NULL AND new.is_template=0 AND new.current_version_id IS NOT NULL
    ON CONFLICT(kind,source_id) DO UPDATE SET
      revision=excluded.revision,generation=graph_work.generation+1,cursor=0;
END;

CREATE TRIGGER graph_note_work_delete AFTER DELETE ON note BEGIN
  DELETE FROM graph_work WHERE kind='note' AND source_id=old.id;
END;

-- A newly added or renamed Person can match text in a note that was already scanned.
CREATE TRIGGER graph_note_seed_person_changed AFTER INSERT ON graph_identity_revision
WHEN new.operation='status' AND EXISTS (
  SELECT 1 FROM entity e JOIN graph_lineage l ON l.id=e.lineage_id
  JOIN graph_membership m ON m.id=l.primary_member
  WHERE e.id=new.entity_id AND e.kind='person' AND m.kind='owner' AND m.source_id=e.id
) BEGIN
  INSERT INTO graph_note_seed(id) VALUES (1) ON CONFLICT(id) DO UPDATE SET after_id='';
END;
