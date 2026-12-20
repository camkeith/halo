CREATE TABLE graph_alias_revision (
  change_id TEXT PRIMARY KEY NOT NULL REFERENCES change_set(id),
  logical_revision TEXT NOT NULL,
  alias_id TEXT NOT NULL,
  entity_id TEXT NOT NULL REFERENCES entity(id),
  lineage_id TEXT NOT NULL REFERENCES graph_lineage(id),
  spelling TEXT NOT NULL,
  lookup_key TEXT NOT NULL,
  active INTEGER NOT NULL CHECK(active IN (0,1))
) STRICT;
CREATE INDEX graph_alias_owner ON graph_alias_revision(entity_id,lookup_key);
CREATE INDEX graph_alias_history ON graph_alias_revision(alias_id);
CREATE INDEX graph_alias_origin ON graph_alias_revision(lineage_id);
