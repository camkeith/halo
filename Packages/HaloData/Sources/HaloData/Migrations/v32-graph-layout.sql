CREATE TABLE graph_layout (
  node_key TEXT NOT NULL REFERENCES graph_node(key) ON DELETE CASCADE,
  layout TEXT NOT NULL CHECK(layout IN ('web','strata')),
  version INTEGER NOT NULL DEFAULT 1 CHECK(version=1),
  id TEXT NOT NULL UNIQUE,
  pin_revision TEXT NOT NULL,
  x REAL NOT NULL CHECK(x BETWEEN -1000000000 AND 1000000000),
  y REAL CHECK(y BETWEEN -1000000000 AND 1000000000),
  pinned INTEGER NOT NULL CHECK(pinned IN (0,1)),
  CHECK((layout='web')=(y IS NOT NULL)),
  PRIMARY KEY(node_key,layout)
) STRICT;

CREATE INDEX graph_pin_fields ON change_field(object_id) WHERE object_kind='graphPin';
CREATE TRIGGER graph_layout_retire AFTER DELETE ON graph_layout BEGIN
  UPDATE change_set SET undo_state='tombstone',message_refs='[]',pin_until=NULL
  WHERE id IN (SELECT change_set_id FROM change_field WHERE object_kind='graphPin' AND object_id=old.id);
  DELETE FROM change_field WHERE object_kind='graphPin' AND object_id=old.id;
END;

-- A surviving endpoint can carry positions derived from a withdrawn proof.
-- Cascading edge deletion has already removed the parent when evidence fires.
CREATE TRIGGER graph_layout_edge BEFORE DELETE ON edge BEGIN
  DELETE FROM graph_layout WHERE node_key IN (old.src_key,old.dst_key);
END;
-- NoteGraph reindexes a retained version by replacing its live authored proofs.
-- Thinning deletes the version first. Purge removes the parent edge as well.
CREATE TRIGGER graph_layout_evidence BEFORE DELETE ON edge_evidence
WHEN NOT (old.episode_kind='note_version' AND EXISTS (
  SELECT 1 FROM edge e JOIN note_version v ON e.src_key='note:'||v.note_id
  WHERE e.id=old.edge_id AND v.id=old.episode_id AND e.layer='A' AND e.expired_at IS NULL
    AND (e.type IN ('LINKS_TO','EMBEDS') OR e.type GLOB 'PROPERTY:?*')
)) BEGIN
  DELETE FROM graph_layout WHERE node_key IN (
    SELECT src_key FROM edge WHERE id=old.edge_id UNION ALL SELECT dst_key FROM edge WHERE id=old.edge_id
  );
END;
-- A purged target becomes a ghost on surviving incoming links.
CREATE TRIGGER graph_layout_orphan BEFORE UPDATE OF dst_key ON edge
WHEN new.dst_key GLOB 'ghost:*' AND old.dst_key IS NOT new.dst_key BEGIN
  DELETE FROM graph_layout WHERE node_key IN (old.src_key,old.dst_key);
END;
CREATE TRIGGER graph_layout_activity BEFORE DELETE ON activity_day BEGIN
  DELETE FROM graph_layout WHERE node_key=old.node_key;
END;
CREATE TRIGGER graph_layout_mention BEFORE DELETE ON mention BEGIN
  DELETE FROM graph_layout WHERE node_key='entity:'||old.entity_id;
END;
