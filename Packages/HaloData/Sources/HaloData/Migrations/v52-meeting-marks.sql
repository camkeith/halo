-- The moments a person marked while a meeting recorded (add-notch-meetings D14): a time on the meeting's timeline and
-- nothing else, so search and redaction have nothing to follow here. Purging the meeting takes its marks along.
CREATE TABLE meeting_mark (
  id TEXT PRIMARY KEY NOT NULL,
  meeting_id TEXT NOT NULL REFERENCES meeting(id) ON DELETE CASCADE,
  at_ms INTEGER NOT NULL CHECK (at_ms >= 0),
  created_at TEXT NOT NULL
) STRICT;
CREATE INDEX meeting_mark_time ON meeting_mark(meeting_id, at_ms);
