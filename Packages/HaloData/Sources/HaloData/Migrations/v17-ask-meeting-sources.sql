ALTER TABLE ask_source ADD COLUMN meeting_generation INTEGER CHECK (meeting_generation >= 0);

-- A v16 library may already contain redactions. Its saved citations have no recorded generation.
UPDATE ask_source
SET excerpt = NULL, title = NULL, item_date = NULL, span_start = NULL, span_end = NULL, excerpt_removed = 1
WHERE kind = 'meeting' AND item_id IN (SELECT id FROM meeting WHERE redaction_generation > 0);
INSERT OR IGNORE INTO meeting_purge_pending (relative_path) SELECT '' WHERE changes() > 0;

-- Redo can change flattened offsets. Only attached excerpts from the new generation remain valid.
CREATE TRIGGER ask_source_meeting_redaction_au AFTER UPDATE OF redaction_generation ON meeting
WHEN new.redaction_generation <> old.redaction_generation BEGIN
    UPDATE ask_source
    SET excerpt = NULL, title = NULL, item_date = NULL, span_start = NULL, span_end = NULL, excerpt_removed = 1
    WHERE kind = 'meeting' AND item_id = new.id AND COALESCE(meeting_generation, 0) <> new.redaction_generation;
END;
