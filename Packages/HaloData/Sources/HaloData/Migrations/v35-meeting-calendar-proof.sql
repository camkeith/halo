CREATE TABLE meeting_calendar_proof (
  meeting_id TEXT PRIMARY KEY REFERENCES meeting(id) ON DELETE CASCADE,
  grant_id INTEGER NOT NULL CHECK(grant_id = 1),
  revision TEXT NOT NULL,
  source_id TEXT NOT NULL,
  calendar_id TEXT NOT NULL,
  item_id TEXT NOT NULL CHECK(length(item_id) > 0),
  original REAL,
  FOREIGN KEY(grant_id, source_id, calendar_id)
    REFERENCES calendar_graph_grant_scope(grant_id, source_id, calendar_id) ON DELETE CASCADE
) STRICT;

CREATE INDEX meeting_calendar_identity ON meeting_calendar_proof(
  source_id, calendar_id, item_id, original, revision
);
