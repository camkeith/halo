ALTER TABLE ask_reply ADD COLUMN meeting_inputs_erased INTEGER NOT NULL DEFAULT 0 CHECK (meeting_inputs_erased IN (0, 1));
CREATE INDEX ask_reply_erased_meeting_input ON ask_reply (id) WHERE meeting_inputs_erased = 1;
CREATE TABLE ask_reply_meeting_input (
    reply_id TEXT NOT NULL REFERENCES ask_reply(id) ON DELETE CASCADE,
    meeting_id TEXT NOT NULL,
    generation INTEGER NOT NULL CHECK (generation >= 0),
    PRIMARY KEY (reply_id, meeting_id, generation)
) WITHOUT ROWID;
CREATE INDEX ask_meeting_input_source ON ask_reply_meeting_input (meeting_id, generation);

-- Older replies only recorded cited sources. Recover explicitly known inputs when upgrading.
INSERT OR IGNORE INTO ask_reply_meeting_input
SELECT reply_id, item_id, COALESCE(meeting_generation, 0) FROM ask_source WHERE kind = 'meeting';
UPDATE ask_reply SET text = '', state = 'stopped', meeting_inputs_erased = 1
WHERE id IN (
    SELECT input.reply_id FROM ask_reply_meeting_input input
    LEFT JOIN meeting ON meeting.id = input.meeting_id
    WHERE meeting.id IS NULL OR meeting.redaction_generation <> input.generation
);
INSERT OR IGNORE INTO meeting_purge_pending (relative_path) SELECT '' WHERE changes() > 0;

CREATE TRIGGER ask_reply_meeting_redaction_au AFTER UPDATE OF redaction_generation ON meeting
WHEN new.redaction_generation <> old.redaction_generation BEGIN
    UPDATE ask_reply SET text = '', state = 'stopped', meeting_inputs_erased = 1
    WHERE id IN (SELECT reply_id FROM ask_reply_meeting_input
                 WHERE meeting_id = new.id AND generation <> new.redaction_generation);
END;

CREATE TRIGGER ask_reply_meeting_purge_bd BEFORE DELETE ON meeting BEGIN
    UPDATE ask_reply SET text = '', state = 'stopped', meeting_inputs_erased = 1
    WHERE id IN (SELECT reply_id FROM ask_reply_meeting_input WHERE meeting_id = old.id);
END;
