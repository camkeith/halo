ALTER TABLE note ADD COLUMN retrieval_revision INTEGER NOT NULL DEFAULT 0 CHECK (retrieval_revision >= 0);

-- All producers that change the current version, visibility, or folder use the note row.
CREATE TRIGGER retrieval_note_source_changed
AFTER UPDATE OF current_version_id, trashed_at, is_template, folder_id ON note
WHEN old.current_version_id IS NOT new.current_version_id
  OR old.trashed_at IS NOT new.trashed_at
  OR old.is_template IS NOT new.is_template
  OR old.folder_id IS NOT new.folder_id BEGIN
  UPDATE note SET retrieval_revision = retrieval_revision + 1 WHERE id = new.id;
  DELETE FROM retrieval_work WHERE kind = 'note' AND source_id = new.id;
END;

CREATE TRIGGER retrieval_note_close_version
AFTER UPDATE OF current_version_id ON note
WHEN old.current_version_id IS NOT new.current_version_id BEGIN
  -- Two revisions written in the same store instant have no interval between them.
  DELETE FROM retrieval_chunk
  WHERE note_id = new.id AND revision IS NOT new.current_version_id AND valid_until IS NULL
    AND valid_from >= COALESCE((
      SELECT created_at FROM note_version WHERE note_id = new.id AND id = new.current_version_id
    ), '');
  UPDATE retrieval_chunk SET valid_until = (
    SELECT created_at FROM note_version WHERE note_id = new.id AND id = new.current_version_id
  )
  WHERE note_id = new.id AND revision IS NOT new.current_version_id AND valid_until IS NULL;
END;

CREATE TRIGGER retrieval_note_template
AFTER UPDATE OF is_template ON note
WHEN old.is_template = 0 AND new.is_template = 1 BEGIN
  DELETE FROM retrieval_chunk WHERE note_id = new.id;
END;

-- The version foreign key also cascades chunk, span, vector and FTS deletion.
CREATE TRIGGER retrieval_note_history_deleted
AFTER DELETE ON note_version BEGIN
  UPDATE note SET retrieval_revision = retrieval_revision + 1 WHERE id = old.note_id;
  DELETE FROM retrieval_work WHERE kind = 'note' AND source_id = old.note_id;
END;

CREATE TRIGGER retrieval_note_deleted
AFTER DELETE ON note BEGIN
  DELETE FROM retrieval_work WHERE kind = 'note' AND source_id = old.id;
END;

-- Tags are scope, not stored body content. Invalidate work and cursors, keeping the lexical spans.
CREATE TRIGGER retrieval_note_tag_inserted
AFTER INSERT ON note_tag BEGIN
  UPDATE note SET retrieval_revision = retrieval_revision + 1 WHERE id = new.note_id;
  DELETE FROM retrieval_work WHERE kind = 'note' AND source_id = new.note_id;
END;

CREATE TRIGGER retrieval_note_tag_deleted
AFTER DELETE ON note_tag BEGIN
  UPDATE note SET retrieval_revision = retrieval_revision + 1 WHERE id = old.note_id;
  DELETE FROM retrieval_work WHERE kind = 'note' AND source_id = old.note_id;
END;
