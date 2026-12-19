-- The owner's answer to one name shared by several people or companies, per source. Rows hold identifiers and a hash
-- of the name, so an answer about a first name never decides a full name in the same source.
-- 0: not this one, 1: this one, 2: leave this name unlinked, 3: an answer the owner undid.
CREATE TABLE graph_name_choice (
  source_key TEXT NOT NULL CHECK(source_key GLOB 'note:?*' OR source_key GLOB 'meeting:?*'),
  name_hash TEXT NOT NULL,
  entity_id TEXT NOT NULL REFERENCES entity(id) ON DELETE CASCADE,
  decision INTEGER NOT NULL CHECK(decision IN (0,1,2,3)),
  PRIMARY KEY(source_key,name_hash,entity_id)
) STRICT;
CREATE INDEX graph_name_choice_entity ON graph_name_choice(entity_id);

-- Names found in notes and finished meetings. The text itself is read from the live source, never copied here.
CREATE TABLE graph_name_candidate (
  source_key TEXT NOT NULL CHECK(source_key GLOB 'note:?*' OR source_key GLOB 'meeting:?*'),
  block_id TEXT NOT NULL DEFAULT '',
  name_hash TEXT NOT NULL,
  revision TEXT NOT NULL,
  kind TEXT NOT NULL CHECK(kind IN ('person','organization')),
  full_name INTEGER NOT NULL CHECK(full_name IN (0,1)),
  occurrences INTEGER NOT NULL CHECK(occurrences>0),
  start_utf16 INTEGER NOT NULL CHECK(start_utf16>=0),
  end_utf16 INTEGER NOT NULL CHECK(end_utf16>start_utf16),
  PRIMARY KEY(source_key,block_id,name_hash)
) STRICT;
CREATE INDEX graph_name_candidate_hash ON graph_name_candidate(name_hash,source_key);
CREATE TABLE graph_name_scan (
  source_key TEXT PRIMARY KEY NOT NULL,
  revision TEXT NOT NULL
) STRICT;
CREATE TABLE graph_name_dismissal (
  name_hash TEXT PRIMARY KEY NOT NULL,
  dismissed INTEGER NOT NULL CHECK(dismissed IN (0,1))
) STRICT;
-- Where a dismissed name was found. Trash and a new transcript drop the candidates above before the next scan, and
-- the dismissal has to outlast that.
CREATE TABLE graph_name_dismissal_source (
  name_hash TEXT NOT NULL REFERENCES graph_name_dismissal(name_hash) ON DELETE CASCADE,
  source_key TEXT NOT NULL,
  PRIMARY KEY(name_hash,source_key)
) STRICT;
CREATE INDEX graph_name_dismissal_place ON graph_name_dismissal_source(source_key);

CREATE INDEX graph_choice_fields ON change_field(object_id) WHERE object_kind='graphInbox';
CREATE INDEX graph_suggestion_fields ON change_field(object_id) WHERE object_kind='graphNameSuggestion';
CREATE INDEX graph_bundle_fields ON change_field(object_id) WHERE object_kind='graphBundle';

-- A choice goes with its source or its person.
CREATE TRIGGER graph_name_choice_retire AFTER DELETE ON graph_name_choice BEGIN
  UPDATE change_set SET undo_state='tombstone',message_refs='[]',pin_until=NULL
  WHERE id IN (SELECT change_set_id FROM change_field
    WHERE object_kind='graphInbox' AND object_id=old.source_key||'|'||old.name_hash||'|'||old.entity_id);
  DELETE FROM change_field WHERE object_kind='graphInbox' AND change_set_id IN (
    SELECT change_set_id FROM change_field
    WHERE object_kind='graphInbox' AND object_id=old.source_key||'|'||old.name_hash||'|'||old.entity_id);
END;
-- A dismissal goes when every source that held the name is erased, or was read again to the end without finding it.
CREATE TRIGGER graph_name_dismissal_places AFTER INSERT ON graph_name_dismissal BEGIN
  INSERT INTO graph_name_dismissal_source(name_hash,source_key)
  SELECT DISTINCT name_hash,source_key FROM graph_name_candidate WHERE name_hash=new.name_hash;
END;
CREATE TRIGGER graph_name_candidate_place AFTER INSERT ON graph_name_candidate
WHEN EXISTS (SELECT 1 FROM graph_name_dismissal WHERE name_hash=new.name_hash)
  AND NOT EXISTS (SELECT 1 FROM graph_name_dismissal_source
    WHERE name_hash=new.name_hash AND source_key=new.source_key) BEGIN
  INSERT INTO graph_name_dismissal_source(name_hash,source_key) VALUES (new.name_hash,new.source_key);
END;
CREATE TRIGGER graph_name_dismissal_source_retire AFTER DELETE ON graph_name_dismissal_source
WHEN NOT EXISTS (SELECT 1 FROM graph_name_dismissal_source WHERE name_hash=old.name_hash) BEGIN
  DELETE FROM graph_name_dismissal WHERE name_hash=old.name_hash;
END;
CREATE TRIGGER graph_name_dismissal_retire AFTER DELETE ON graph_name_dismissal BEGIN
  UPDATE change_set SET undo_state='tombstone',message_refs='[]',pin_until=NULL
  WHERE id IN (SELECT change_set_id FROM change_field
    WHERE object_kind='graphNameSuggestion' AND object_id=old.name_hash);
  DELETE FROM change_field WHERE object_kind='graphNameSuggestion' AND object_id=old.name_hash;
END;

CREATE TRIGGER graph_name_note_delete AFTER DELETE ON note BEGIN
  DELETE FROM graph_name_candidate WHERE source_key='note:'||old.id;
  DELETE FROM graph_name_scan WHERE source_key='note:'||old.id;
  DELETE FROM graph_name_choice WHERE source_key='note:'||old.id;
  DELETE FROM graph_name_dismissal_source WHERE source_key='note:'||old.id;
END;
CREATE TRIGGER graph_name_note_trash AFTER UPDATE OF trashed_at,is_template ON note
WHEN new.trashed_at IS NOT NULL OR new.is_template<>0 BEGIN
  DELETE FROM graph_name_candidate WHERE source_key='note:'||old.id;
  DELETE FROM graph_name_scan WHERE source_key='note:'||old.id;
END;
CREATE TRIGGER graph_name_version_delete AFTER DELETE ON note_version BEGIN
  DELETE FROM graph_name_candidate WHERE source_key='note:'||old.note_id AND revision=old.id;
END;
CREATE TRIGGER graph_name_meeting_delete AFTER DELETE ON meeting BEGIN
  DELETE FROM graph_name_candidate WHERE source_key='meeting:'||old.id;
  DELETE FROM graph_name_scan WHERE source_key='meeting:'||old.id;
  DELETE FROM graph_name_choice WHERE source_key='meeting:'||old.id;
  DELETE FROM graph_name_dismissal_source WHERE source_key='meeting:'||old.id;
END;
-- Redaction, a new transcript, Trash and Restore all move this revision. Each one scans the meeting again.
CREATE TRIGGER graph_name_meeting_change AFTER UPDATE OF retrieval_revision ON meeting
WHEN old.retrieval_revision IS NOT new.retrieval_revision BEGIN
  DELETE FROM graph_name_candidate WHERE source_key='meeting:'||old.id;
  DELETE FROM graph_name_scan WHERE source_key='meeting:'||old.id;
END;

-- Sources the owner is waiting for go first.
ALTER TABLE graph_work ADD COLUMN priority INTEGER NOT NULL DEFAULT 0;

-- Companies and confirmed aliases link text too.
DROP TRIGGER graph_note_seed_person_changed;
CREATE TRIGGER graph_note_seed_person_changed AFTER INSERT ON graph_identity_revision
WHEN new.operation='status' AND EXISTS (
  SELECT 1 FROM entity e JOIN graph_lineage l ON l.id=e.lineage_id
  JOIN graph_membership m ON m.id=l.primary_member
  WHERE e.id=new.entity_id AND e.kind IN ('person','organization') AND m.kind='owner' AND m.source_id=e.id
) BEGIN
  INSERT INTO graph_note_seed(id) VALUES (1) ON CONFLICT(id) DO UPDATE SET after_id='';
END;
DROP TRIGGER graph_meeting_seed_person_changed;
CREATE TRIGGER graph_meeting_seed_person_changed AFTER INSERT ON graph_identity_revision
WHEN new.operation='status' AND EXISTS (
  SELECT 1 FROM entity e JOIN graph_lineage l ON l.id=e.lineage_id
  JOIN graph_membership m ON m.id=l.primary_member
  WHERE e.id=new.entity_id AND e.kind IN ('person','organization') AND m.kind='owner' AND m.source_id=e.id
) BEGIN
  INSERT INTO graph_meeting_seed(id) VALUES (1) ON CONFLICT(id) DO UPDATE SET after_id='';
END;
CREATE TRIGGER graph_seed_alias_changed AFTER INSERT ON graph_alias_revision BEGIN
  INSERT INTO graph_note_seed(id) VALUES (1) ON CONFLICT(id) DO UPDATE SET after_id='';
  INSERT INTO graph_meeting_seed(id) VALUES (1) ON CONFLICT(id) DO UPDATE SET after_id='';
END;

-- Scan the existing library once for names and for aliases confirmed before this version.
INSERT INTO graph_note_seed(id) VALUES (1) ON CONFLICT(id) DO UPDATE SET after_id='';
INSERT INTO graph_meeting_seed(id) VALUES (1) ON CONFLICT(id) DO UPDATE SET after_id='';
