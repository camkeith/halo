ALTER TABLE meeting ADD COLUMN redaction_generation INTEGER NOT NULL DEFAULT 0 CHECK (redaction_generation >= 0);
CREATE TABLE meeting_redaction_span (
    meeting_id TEXT NOT NULL REFERENCES meeting(id) ON DELETE CASCADE,
    start_ms INTEGER NOT NULL CHECK (start_ms >= 0),
    end_ms INTEGER NOT NULL CHECK (end_ms > start_ms),
    PRIMARY KEY (meeting_id, start_ms, end_ms)
) WITHOUT ROWID;
