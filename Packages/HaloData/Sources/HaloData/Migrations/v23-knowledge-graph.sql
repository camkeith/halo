-- Source removal must retire dependent assertions first. Never silently detach
-- a second input from a binding or upgrade the authority of the remaining one.
CREATE UNIQUE INDEX graph_note_version ON note_version(note_id, id);
CREATE UNIQUE INDEX graph_meeting_block ON transcript_block(meeting_id, id);
CREATE TABLE graph_membership (
  id TEXT PRIMARY KEY NOT NULL,
  kind TEXT NOT NULL CHECK(kind IN ('note','meeting','calendar','contacts','owner')),
  source_id TEXT NOT NULL CHECK(length(source_id)>0),
  revision TEXT NOT NULL CHECK(length(revision)>0),
  scope TEXT,
  occurrence TEXT,
  block_id TEXT,
  start_utf16 INTEGER,
  end_utf16 INTEGER,
  observed_at TEXT NOT NULL,
  taint TEXT NOT NULL CHECK(taint IN ('first-party','mixed','third-party')),
  note_id TEXT GENERATED ALWAYS AS (CASE WHEN kind='note' THEN source_id END) VIRTUAL,
  FOREIGN KEY(note_id, revision) REFERENCES note_version(note_id, id),
  FOREIGN KEY(source_id, block_id) REFERENCES transcript_block(meeting_id, id),
  CHECK((kind='meeting') = (block_id IS NOT NULL)),
  CHECK((kind IN ('note','meeting')) = (start_utf16 IS NOT NULL)),
  CHECK((start_utf16 IS NULL) = (end_utf16 IS NULL)),
  CHECK(start_utf16>=0 AND end_utf16>start_utf16),
  CHECK((kind IN ('calendar','contacts','owner')) = (scope IS NOT NULL)),
  CHECK((scope IS NULL) = (occurrence IS NULL)),
  CHECK(length(scope)>0 AND length(occurrence)>0),
  CHECK(kind!='calendar' OR taint='mixed'),
  UNIQUE(id,kind,taint),
  UNIQUE(id,kind,source_id,revision)
) STRICT;
CREATE INDEX graph_member_lookup ON graph_membership(kind,source_id,revision,block_id);
CREATE INDEX graph_scope_lookup ON graph_membership(kind,scope,source_id,occurrence);
CREATE INDEX graph_block_lookup ON graph_membership(source_id,block_id);
CREATE INDEX graph_version_lookup ON graph_membership(note_id,revision);

CREATE TABLE graph_lineage (
  id TEXT PRIMARY KEY NOT NULL,
  primary_member TEXT NOT NULL REFERENCES graph_membership(id),
  generation INTEGER NOT NULL CHECK(generation>=0),
  UNIQUE(id,primary_member)
) STRICT;
CREATE INDEX graph_primary_lookup ON graph_lineage(primary_member);
CREATE TABLE graph_dependency (
  lineage_id TEXT NOT NULL REFERENCES graph_lineage(id) ON DELETE CASCADE,
  member_id TEXT NOT NULL REFERENCES graph_membership(id),
  PRIMARY KEY(lineage_id,member_id)
) STRICT;
CREATE INDEX graph_dependent_lookup ON graph_dependency(member_id,lineage_id);
CREATE TABLE graph_edge_lineage (
  evidence_id TEXT PRIMARY KEY NOT NULL REFERENCES edge_evidence(id) ON DELETE CASCADE,
  lineage_id TEXT NOT NULL REFERENCES graph_lineage(id)
) STRICT;
CREATE INDEX graph_edge_origin ON graph_edge_lineage(lineage_id);
CREATE INDEX graph_edge_scope ON edge(scope_key,status,valid_from,valid_to);

CREATE UNIQUE INDEX graph_node_identity ON graph_node(key,kind);
CREATE TABLE entity (
  id TEXT PRIMARY KEY NOT NULL CHECK(length(id)>0),
  node_key TEXT NOT NULL UNIQUE CHECK(node_key='entity:' || id),
  kind TEXT NOT NULL CHECK(kind IN ('person','organization','project','topic','place','event')),
  display_name TEXT NOT NULL,
  lineage_id TEXT NOT NULL REFERENCES graph_lineage(id),
  FOREIGN KEY(node_key,kind) REFERENCES graph_node(key,kind)
) STRICT;
CREATE INDEX entity_origin ON entity(lineage_id);
CREATE TABLE entity_alias (
  id TEXT PRIMARY KEY NOT NULL,
  entity_id TEXT NOT NULL REFERENCES entity(id),
  kind TEXT NOT NULL CHECK(kind IN ('name','alias','asr','source')),
  spelling TEXT NOT NULL,
  lookup_key TEXT NOT NULL,
  scope TEXT NOT NULL,
  confirmed INTEGER NOT NULL DEFAULT 0 CHECK(confirmed IN (0,1)),
  lineage_id TEXT NOT NULL REFERENCES graph_lineage(id)
) STRICT;
CREATE INDEX alias_lookup ON entity_alias(scope,lookup_key,confirmed,entity_id);
CREATE INDEX alias_origin ON entity_alias(lineage_id);
CREATE TABLE entity_email (
  id TEXT PRIMARY KEY NOT NULL,
  entity_id TEXT NOT NULL REFERENCES entity(id),
  address TEXT NOT NULL,
  lookup_key TEXT NOT NULL,
  lineage_id TEXT NOT NULL,
  member_id TEXT NOT NULL,
  source_kind TEXT NOT NULL,
  taint TEXT NOT NULL,
  confirmed INTEGER NOT NULL DEFAULT 0 CHECK(confirmed IN (0,1)),
  grounding TEXT NOT NULL DEFAULT 'none' CHECK(grounding IN ('none','owner','contacts')),
  FOREIGN KEY(lineage_id,member_id) REFERENCES graph_lineage(id,primary_member),
  FOREIGN KEY(member_id,source_kind,taint) REFERENCES graph_membership(id,kind,taint),
  CHECK(grounding='none' OR grounding=source_kind),
  CHECK(confirmed=0 OR grounding!='none')
) STRICT;
CREATE INDEX email_lookup ON entity_email(lookup_key,entity_id);
CREATE INDEX email_origin ON entity_email(lineage_id);

CREATE TABLE mention (
  id TEXT PRIMARY KEY NOT NULL,
  lineage_id TEXT NOT NULL,
  member_id TEXT NOT NULL,
  source_kind TEXT NOT NULL CHECK(source_kind IN ('note','meeting')),
  taint TEXT NOT NULL,
  entity_id TEXT NOT NULL REFERENCES entity(id),
  resolved INTEGER NOT NULL DEFAULT 0 CHECK(resolved IN (0,1)),
  FOREIGN KEY(lineage_id,member_id) REFERENCES graph_lineage(id,primary_member),
  FOREIGN KEY(member_id,source_kind,taint) REFERENCES graph_membership(id,kind,taint),
  UNIQUE(member_id,entity_id),
  UNIQUE(id,member_id,entity_id,resolved)
) STRICT;
CREATE INDEX mention_entity ON mention(entity_id,member_id);
CREATE INDEX mention_origin ON mention(lineage_id);
CREATE INDEX graph_member_time ON graph_membership(observed_at,id);
CREATE TABLE cooccur_event (
  kind TEXT NOT NULL,
  episode TEXT NOT NULL,
  revision TEXT NOT NULL,
  lhs TEXT NOT NULL,
  rhs TEXT NOT NULL CHECK(lhs<rhs),
  lhs_mention TEXT NOT NULL,
  rhs_mention TEXT NOT NULL,
  lhs_member TEXT NOT NULL,
  rhs_member TEXT NOT NULL,
  resolved INTEGER NOT NULL DEFAULT 1 CHECK(resolved=1),
  FOREIGN KEY(lhs_member,kind,episode,revision) REFERENCES graph_membership(id,kind,source_id,revision),
  FOREIGN KEY(rhs_member,kind,episode,revision) REFERENCES graph_membership(id,kind,source_id,revision),
  FOREIGN KEY(lhs_mention,lhs_member,lhs,resolved) REFERENCES mention(id,member_id,entity_id,resolved),
  FOREIGN KEY(rhs_mention,rhs_member,rhs,resolved) REFERENCES mention(id,member_id,entity_id,resolved),
  PRIMARY KEY(kind,episode,revision,lhs,rhs)
) STRICT;
CREATE INDEX cooccur_left ON cooccur_event(lhs_mention);
CREATE INDEX cooccur_right ON cooccur_event(rhs_mention);
CREATE TABLE activity_day (
  node_key TEXT NOT NULL REFERENCES graph_node(key),
  source_kind TEXT NOT NULL CHECK(source_kind IN ('note','meeting','calendar','contacts','owner')),
  day TEXT NOT NULL,
  evidence_count INTEGER NOT NULL CHECK(evidence_count>0),
  lineage_id TEXT NOT NULL REFERENCES graph_lineage(id),
  PRIMARY KEY(node_key,source_kind,day)
) STRICT;
CREATE INDEX activity_origin ON activity_day(lineage_id);

CREATE TABLE distinct_pair (
  lhs TEXT NOT NULL REFERENCES entity(id),
  rhs TEXT NOT NULL REFERENCES entity(id) CHECK(lhs<rhs),
  lineage_id TEXT NOT NULL REFERENCES graph_lineage(id),
  PRIMARY KEY(lhs,rhs)
) STRICT;
CREATE TABLE suppression (
  scope TEXT NOT NULL,
  rule_key TEXT NOT NULL,
  lineage_id TEXT NOT NULL REFERENCES graph_lineage(id),
  PRIMARY KEY(scope,rule_key)
) STRICT;
CREATE TABLE graph_review (
  dedup_key TEXT PRIMARY KEY NOT NULL,
  kind TEXT NOT NULL,
  lineage_id TEXT NOT NULL REFERENCES graph_lineage(id)
) STRICT;
CREATE TABLE graph_identity_revision (
  change_id TEXT NOT NULL REFERENCES change_set(id),
  ordinal INTEGER NOT NULL CHECK(ordinal>=0),
  operation TEXT NOT NULL CHECK(operation IN ('merge','split','status')),
  entity_id TEXT NOT NULL REFERENCES entity(id),
  other_id TEXT REFERENCES entity(id) CHECK(other_id!=entity_id),
  status TEXT,
  lineage_id TEXT NOT NULL REFERENCES graph_lineage(id),
  CHECK((operation='status')=(status IS NOT NULL)),
  CHECK((operation='status')=(other_id IS NULL)),
  PRIMARY KEY(change_id,ordinal)
) STRICT;

CREATE TABLE graph_work (
  kind TEXT NOT NULL CHECK(kind IN ('note','meeting','calendar','contacts','owner')),
  source_id TEXT NOT NULL CHECK(length(source_id) BETWEEN 1 AND 256),
  revision TEXT NOT NULL CHECK(length(revision) BETWEEN 1 AND 256),
  generation INTEGER NOT NULL CHECK(generation>=0),
  cursor INTEGER NOT NULL DEFAULT 0 CHECK(cursor>=0),
  PRIMARY KEY(kind,source_id)
) STRICT;
