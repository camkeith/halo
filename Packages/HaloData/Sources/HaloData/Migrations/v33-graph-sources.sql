CREATE TABLE contacts_graph_grant (
  id INTEGER PRIMARY KEY CHECK(id = 1),
  revision TEXT NOT NULL
) STRICT;

-- A retired generation is a durable purge job, independent of the deleted grant.
CREATE TABLE graph_source_generation (
  id TEXT PRIMARY KEY,
  source TEXT NOT NULL CHECK(source IN ('calendar','contacts')),
  revision TEXT NOT NULL,
  state TEXT NOT NULL CHECK(state IN ('staging','active','retired')),
  remaining INTEGER NOT NULL CHECK(remaining >= 0),
  contact_count INTEGER NOT NULL DEFAULT 0
) STRICT;

CREATE UNIQUE INDEX graph_source_current ON graph_source_generation(source, state)
  WHERE state <> 'retired';
CREATE INDEX graph_source_cleanup ON graph_source_generation(state, source, revision);

CREATE TABLE calendar_graph_cursor (
  generation TEXT NOT NULL REFERENCES graph_source_generation(id),
  source_id TEXT NOT NULL,
  calendar_id TEXT NOT NULL,
  next_start REAL NOT NULL,
  pending_page TEXT,
  PRIMARY KEY(generation, source_id, calendar_id)
) STRICT;

CREATE TABLE calendar_graph_occurrence (
  id INTEGER PRIMARY KEY,
  generation TEXT NOT NULL REFERENCES graph_source_generation(id),
  source_id TEXT NOT NULL,
  calendar_id TEXT NOT NULL,
  item_id TEXT NOT NULL,
  original REAL,
  title TEXT NOT NULL,
  start_at REAL NOT NULL,
  end_at REAL NOT NULL CHECK(end_at >= start_at),
  time_zone TEXT
) STRICT;

CREATE UNIQUE INDEX calendar_graph_identity ON calendar_graph_occurrence(
  generation, source_id, calendar_id, item_id, original IS NULL, ifnull(original, 0)
);
CREATE INDEX calendar_graph_page ON calendar_graph_occurrence(generation, source_id, calendar_id, start_at);

CREATE TABLE calendar_graph_invitee (
  occurrence_id INTEGER NOT NULL REFERENCES calendar_graph_occurrence(id) ON DELETE CASCADE,
  position INTEGER NOT NULL,
  name TEXT NOT NULL CHECK(length(name) > 0 AND instr(name, '@') = 0),
  PRIMARY KEY(occurrence_id, position)
) STRICT;

CREATE TABLE contacts_graph_name (
  generation TEXT NOT NULL REFERENCES graph_source_generation(id),
  position INTEGER NOT NULL,
  name TEXT NOT NULL CHECK(length(name) > 0 AND instr(name, '@') = 0),
  PRIMARY KEY(generation, position)
) STRICT;

CREATE INDEX calendar_graph_read ON calendar_graph_occurrence(generation, source_id, calendar_id, id);
