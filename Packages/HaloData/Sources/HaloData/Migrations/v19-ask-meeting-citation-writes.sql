INSERT OR IGNORE INTO ask_reply_meeting_input
SELECT reply_id, item_id, COALESCE(meeting_generation, 0) FROM ask_source WHERE kind = 'meeting';
UPDATE ask_reply SET text = '', state = 'stopped', meeting_inputs_erased = 1
WHERE id IN (
    SELECT input.reply_id FROM ask_reply_meeting_input input
    LEFT JOIN meeting ON meeting.id = input.meeting_id
    WHERE meeting.id IS NULL OR meeting.redaction_generation <> input.generation
) AND meeting_inputs_erased = 0;
INSERT OR IGNORE INTO meeting_purge_pending (relative_path) SELECT '' WHERE changes() > 0;

CREATE TRIGGER ask_meeting_source_ai AFTER INSERT ON ask_source WHEN new.kind = 'meeting' BEGIN
    INSERT OR IGNORE INTO ask_reply_meeting_input
    VALUES (new.reply_id, new.item_id, COALESCE(new.meeting_generation, 0));
    UPDATE ask_reply SET text = '', state = 'stopped', meeting_inputs_erased = 1
    WHERE id = new.reply_id AND (
        new.excerpt_removed = 1 OR NOT EXISTS (
            SELECT 1 FROM meeting WHERE id = new.item_id
            AND redaction_generation = COALESCE(new.meeting_generation, 0)
        )
    );
    UPDATE ask_source
    SET excerpt = NULL, title = NULL, item_date = NULL, span_start = NULL, span_end = NULL, excerpt_removed = 1
    WHERE reply_id = new.reply_id AND number = new.number AND (
        new.excerpt_removed = 1 OR NOT EXISTS (
            SELECT 1 FROM meeting WHERE id = new.item_id AND redaction_generation = COALESCE(new.meeting_generation, 0)
        )
    );
END;

CREATE TRIGGER ask_erased_reply_write_bu BEFORE UPDATE OF text ON ask_reply
WHEN old.meeting_inputs_erased = 1 AND new.text <> '' BEGIN
    SELECT RAISE(ABORT, 'meeting reply erased');
END;
