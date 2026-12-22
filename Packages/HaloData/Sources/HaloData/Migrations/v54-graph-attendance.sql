-- Calendar invitations, activity days and claims from structured meeting items on the shared graph
-- (add-knowledge-graph 2.1, 3.3).

-- An invitation is not presence. The writer states which one an ATTENDED edge is, so no reader has to guess.
ALTER TABLE edge ADD COLUMN basis TEXT
  CHECK(basis IN ('invited','present')) CHECK((type='ATTENDED')=(basis IS NOT NULL));

-- One Event per series of one calendar in one account. The occurrence is on the evidence, never in this key.
-- An event that does not repeat is a series of one.
CREATE TABLE graph_event_series (
  id TEXT PRIMARY KEY NOT NULL CHECK(length(id)>0),
  source_id TEXT NOT NULL CHECK(length(source_id)>0),
  calendar_id TEXT NOT NULL CHECK(length(calendar_id)>0),
  item_id TEXT NOT NULL CHECK(length(item_id)>0),
  entity_id TEXT NOT NULL UNIQUE REFERENCES entity(id) ON DELETE CASCADE,
  UNIQUE(source_id,calendar_id,item_id)
) STRICT;

-- People, companies and events whose activity_day rows no longer match their evidence.
CREATE TABLE graph_activity_dirty (
  node_key TEXT PRIMARY KEY NOT NULL REFERENCES graph_node(key) ON DELETE CASCADE,
  generation INTEGER NOT NULL DEFAULT 0 CHECK(generation>=0)
) STRICT;

-- Meetings whose tasks and decisions changed since they were last projected. graph_work already holds the
-- meeting's own mention pass under the same key.
CREATE TABLE graph_claim_work (
  meeting_id TEXT PRIMARY KEY NOT NULL REFERENCES meeting(id) ON DELETE CASCADE,
  generation INTEGER NOT NULL DEFAULT 0 CHECK(generation>=0)
) STRICT;

-- A published calendar refresh is projected from its first occurrence. A withdrawn one is not projected at all.
CREATE TRIGGER graph_calendar_published AFTER UPDATE OF state ON graph_source_generation
WHEN new.source='calendar' AND new.state='active' AND old.state<>'active' BEGIN
  INSERT INTO graph_work(kind,source_id,revision,generation) VALUES ('calendar','calendar',new.id,0)
  ON CONFLICT(kind,source_id) DO UPDATE SET
    revision=excluded.revision,generation=graph_work.generation+1,cursor=0,block_id='';
END;
CREATE TRIGGER graph_calendar_retired AFTER UPDATE OF state ON graph_source_generation
WHEN new.source='calendar' AND new.state='retired' BEGIN
  DELETE FROM graph_work WHERE kind='calendar' AND revision=new.id;
END;

-- A new or renamed person can be on an invitation that was already read.
CREATE TRIGGER graph_calendar_person_changed AFTER INSERT ON graph_identity_revision
WHEN new.operation='status' AND EXISTS (SELECT 1 FROM entity WHERE id=new.entity_id AND kind='person') BEGIN
  INSERT INTO graph_work(kind,source_id,revision,generation)
    SELECT 'calendar','calendar',id,0 FROM graph_source_generation WHERE source='calendar' AND state='active'
    ON CONFLICT(kind,source_id) DO UPDATE SET generation=graph_work.generation+1,cursor=0,block_id='';
END;
CREATE TRIGGER graph_calendar_alias_changed AFTER INSERT ON graph_alias_revision BEGIN
  INSERT INTO graph_work(kind,source_id,revision,generation)
    SELECT 'calendar','calendar',id,0 FROM graph_source_generation WHERE source='calendar' AND state='active'
    ON CONFLICT(kind,source_id) DO UPDATE SET generation=graph_work.generation+1,cursor=0,block_id='';
END;

-- A recording that finishes, or leaves or returns from Trash, changes which meeting an occurrence belongs to. Only
-- the recordings are read again, unless the occurrences still are.
CREATE TRIGGER graph_calendar_recording_changed AFTER UPDATE OF state,trashed_at ON meeting
WHEN (old.state IS NOT new.state OR old.trashed_at IS NOT new.trashed_at)
  AND EXISTS (SELECT 1 FROM meeting_calendar_proof WHERE meeting_id=new.id) BEGIN
  INSERT INTO graph_work(kind,source_id,revision,generation,block_id)
    SELECT 'calendar','calendar',id,0,'recordings' FROM graph_source_generation
    WHERE source='calendar' AND state='active'
    ON CONFLICT(kind,source_id) DO UPDATE SET generation=graph_work.generation+1,
      cursor=CASE WHEN graph_work.block_id='' THEN graph_work.cursor ELSE 0 END,
      block_id=CASE WHEN graph_work.block_id='' THEN '' ELSE 'recordings' END;
END;

-- Pins are the owner's. A suggested relation is never drawn, so losing one moves nobody. An invitation that aged out
-- of the calendar window leaves the person's other invitations to that event, and so the drawn line, in place.
DROP TRIGGER graph_layout_edge;
CREATE TRIGGER graph_layout_edge BEFORE DELETE ON edge WHEN old.status<>'suggested' BEGIN
  DELETE FROM graph_layout WHERE node_key IN (old.src_key,old.dst_key);
END;
DROP TRIGGER graph_layout_evidence;
CREATE TRIGGER graph_layout_evidence BEFORE DELETE ON edge_evidence
WHEN NOT (old.episode_kind='note_version' AND EXISTS (
  SELECT 1 FROM edge e JOIN note_version v ON e.src_key='note:'||v.note_id
  WHERE e.id=old.edge_id AND v.id=old.episode_id AND e.layer='A' AND e.expired_at IS NULL
    AND (e.type IN ('LINKS_TO','EMBEDS') OR e.type GLOB 'PROPERTY:?*')
)) AND NOT (old.episode_kind='calendar' AND EXISTS (
  SELECT 1 FROM edge_evidence rest WHERE rest.edge_id=old.edge_id AND rest.id<>old.id
)) AND NOT EXISTS (SELECT 1 FROM edge WHERE id=old.edge_id AND status='suggested') BEGIN
  DELETE FROM graph_layout WHERE node_key IN (
    SELECT src_key FROM edge WHERE id=old.edge_id UNION ALL SELECT dst_key FROM edge WHERE id=old.edge_id
  );
END;

-- A day can lose its evidence while the person keeps other days: a meeting that was moved, for one.
DROP TRIGGER graph_layout_activity;
CREATE TRIGGER graph_layout_activity BEFORE DELETE ON activity_day
WHEN NOT EXISTS (
  SELECT 1 FROM activity_day rest
  WHERE rest.node_key=old.node_key AND (rest.source_kind,rest.day)<>(old.source_kind,old.day)
) BEGIN
  DELETE FROM graph_layout WHERE node_key=old.node_key;
END;

-- Claims are projected from a summary's lines, so they are read again when a line or the current version changes.
CREATE TRIGGER graph_claim_version AFTER UPDATE OF is_current ON meeting_summary BEGIN
  INSERT INTO graph_claim_work(meeting_id) VALUES (new.meeting_id)
  ON CONFLICT(meeting_id) DO UPDATE SET generation=graph_claim_work.generation+1;
END;
CREATE TRIGGER graph_claim_line AFTER UPDATE ON meeting_summary_line BEGIN
  INSERT INTO graph_claim_work(meeting_id) SELECT meeting_id FROM meeting_summary WHERE id=new.summary_id
  ON CONFLICT(meeting_id) DO UPDATE SET generation=graph_claim_work.generation+1;
END;
-- Trash, a new transcript and a redaction move this revision.
CREATE TRIGGER graph_claim_meeting AFTER UPDATE OF retrieval_revision ON meeting
WHEN old.retrieval_revision IS NOT new.retrieval_revision
  AND EXISTS (SELECT 1 FROM meeting_summary WHERE meeting_id=new.id) BEGIN
  INSERT INTO graph_claim_work(meeting_id) VALUES (new.id)
  ON CONFLICT(meeting_id) DO UPDATE SET generation=graph_claim_work.generation+1;
END;
-- A task given to a name can mean someone else once the names change.
CREATE TRIGGER graph_claim_person_changed AFTER INSERT ON graph_identity_revision
WHEN new.operation='status' AND EXISTS (SELECT 1 FROM graph_node WHERE key GLOB 'item:*') BEGIN
  INSERT INTO graph_claim_work(meeting_id) SELECT meeting_id FROM meeting_summary WHERE is_current=1
  ON CONFLICT(meeting_id) DO UPDATE SET generation=graph_claim_work.generation+1;
END;
CREATE TRIGGER graph_claim_alias_changed AFTER INSERT ON graph_alias_revision
WHEN EXISTS (SELECT 1 FROM graph_node WHERE key GLOB 'item:*') BEGIN
  INSERT INTO graph_claim_work(meeting_id) SELECT meeting_id FROM meeting_summary WHERE is_current=1
  ON CONFLICT(meeting_id) DO UPDATE SET generation=graph_claim_work.generation+1;
END;
-- A deleted line takes its claims along in the same transaction: a claim can repeat the name it was given.
CREATE TRIGGER graph_claim_line_deleted AFTER DELETE ON meeting_summary_line BEGIN
  DELETE FROM edge WHERE src_key='item:'||old.id AND layer='C';
  DELETE FROM graph_node WHERE key='item:'||old.id;
END;

-- Count what is already linked, and read notes and meetings once more so the people in them are paired.
INSERT INTO graph_activity_dirty(node_key) SELECT node_key FROM entity;
INSERT INTO graph_note_seed(id) SELECT 1 WHERE EXISTS (SELECT 1 FROM mention WHERE source_kind='note')
ON CONFLICT(id) DO UPDATE SET after_id='';
INSERT INTO graph_meeting_seed(id) SELECT 1 WHERE EXISTS (SELECT 1 FROM mention WHERE source_kind='meeting')
ON CONFLICT(id) DO UPDATE SET after_id='';
INSERT INTO graph_work(kind,source_id,revision,generation)
SELECT 'calendar','calendar',id,0 FROM graph_source_generation WHERE source='calendar' AND state='active'
ON CONFLICT(kind,source_id) DO NOTHING;
