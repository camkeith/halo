-- add-trash-everywhere D1: a deleted dictation waits in Trash for 30 days with its text and encrypted audio.
ALTER TABLE dictation ADD COLUMN trashed_at TEXT;

CREATE INDEX dictation_trashed_at ON dictation (trashed_at);

-- Erasing a dictation (Delete Immediately, Delete Now, Empty Trash, the purge, retention expiry) leaves no Undo that
-- could bring it back, as note_journal_ad does for notes.
CREATE TRIGGER dictation_journal_ad
AFTER DELETE ON dictation
BEGIN
  UPDATE change_field
  SET before_value = NULL, after_value = NULL
  WHERE object_kind = 'dictation' AND object_id = old.id;
  UPDATE change_set
  SET undo_state = 'tombstone'
  WHERE id IN (
    SELECT change_set_id FROM change_field
    WHERE object_kind = 'dictation' AND object_id = old.id
  );
END;
