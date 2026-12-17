-- The seed cursor walks existing source IDs. A source transaction queues every
-- later revision even when its ID sorts before the current seed cursor.
CREATE TABLE retrieval_seed (
  kind TEXT PRIMARY KEY NOT NULL CHECK(kind IN ('note','meeting')),
  after_id TEXT NOT NULL DEFAULT ''
) STRICT;
INSERT INTO retrieval_seed(kind) VALUES ('note'), ('meeting');

-- One projection checkpoint per source. A nonzero offset is within version_id;
-- zero resumes after version_id. For meetings only the offset is used.
CREATE TABLE retrieval_projection (
  kind TEXT NOT NULL CHECK(kind IN ('note','meeting')),
  source_id TEXT NOT NULL,
  revision INTEGER NOT NULL CHECK(revision>=0),
  version_id TEXT NOT NULL DEFAULT '',
  piece_offset INTEGER NOT NULL DEFAULT 0 CHECK(piece_offset>=0),
  PRIMARY KEY(kind,source_id)
) STRICT;

CREATE TRIGGER retrieval_project_note AFTER UPDATE OF retrieval_revision ON note
WHEN new.retrieval_revision <> old.retrieval_revision BEGIN
  DELETE FROM retrieval_projection WHERE kind='note' AND source_id=new.id;
  INSERT INTO retrieval_projection(kind,source_id,revision)
    SELECT 'note',new.id,new.retrieval_revision
    WHERE new.trashed_at IS NULL AND new.is_template=0 AND new.current_version_id IS NOT NULL;
END;
CREATE TRIGGER retrieval_project_note_deleted AFTER DELETE ON note BEGIN
  DELETE FROM retrieval_projection WHERE kind='note' AND source_id=old.id;
END;

CREATE TRIGGER retrieval_project_meeting AFTER UPDATE OF retrieval_revision ON meeting
WHEN new.retrieval_revision <> old.retrieval_revision BEGIN
  DELETE FROM retrieval_projection WHERE kind='meeting' AND source_id=new.id;
  INSERT INTO retrieval_projection(kind,source_id,revision)
    SELECT 'meeting',new.id,new.retrieval_revision
    WHERE new.trashed_at IS NULL AND new.state='done';
END;
CREATE TRIGGER retrieval_project_meeting_deleted AFTER DELETE ON meeting BEGIN
  DELETE FROM retrieval_projection WHERE kind='meeting' AND source_id=old.id;
END;
