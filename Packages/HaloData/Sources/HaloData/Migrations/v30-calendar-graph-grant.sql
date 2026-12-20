CREATE TABLE calendar_graph_grant (
  id INTEGER PRIMARY KEY CHECK(id = 1),
  revision TEXT NOT NULL,
  start_at REAL NOT NULL,
  end_at REAL NOT NULL CHECK(end_at > start_at),
  time_zone TEXT NOT NULL CHECK(length(time_zone) > 0)
) STRICT;

CREATE TABLE calendar_graph_grant_scope (
  grant_id INTEGER NOT NULL REFERENCES calendar_graph_grant(id) ON DELETE CASCADE,
  source_id TEXT NOT NULL CHECK(length(source_id) > 0),
  calendar_id TEXT NOT NULL CHECK(length(calendar_id) > 0),
  PRIMARY KEY(grant_id, source_id, calendar_id)
) STRICT;
