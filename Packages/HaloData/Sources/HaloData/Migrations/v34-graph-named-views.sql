CREATE TABLE graph_named_view (
    id TEXT PRIMARY KEY NOT NULL,
    revision TEXT NOT NULL,
    descriptor TEXT
);

CREATE TABLE graph_named_view_tag (
    view_id TEXT NOT NULL REFERENCES graph_named_view(id) ON DELETE CASCADE,
    tag_id TEXT NOT NULL REFERENCES tag(id) ON DELETE CASCADE,
    PRIMARY KEY (tag_id, view_id)
) WITHOUT ROWID;
CREATE INDEX graph_named_view_tag_view ON graph_named_view_tag(view_id);

CREATE TABLE graph_named_view_change_tag (
    change_id TEXT NOT NULL REFERENCES change_set(id) ON DELETE CASCADE,
    tag_id TEXT NOT NULL REFERENCES tag(id) ON DELETE CASCADE,
    PRIMARY KEY (tag_id, change_id)
) WITHOUT ROWID;
CREATE INDEX graph_named_view_change_tag_change ON graph_named_view_change_tag(change_id);

CREATE TRIGGER graph_named_view_tag_purge BEFORE DELETE ON tag BEGIN
    UPDATE change_set SET undo_state = 'tombstone'
    WHERE id IN (SELECT change_id FROM graph_named_view_change_tag WHERE tag_id = OLD.id);
    DELETE FROM change_field
    WHERE change_set_id IN (SELECT change_id FROM graph_named_view_change_tag WHERE tag_id = OLD.id)
      AND object_kind = 'graphNamedView';
    DELETE FROM graph_named_view_change_tag
    WHERE change_id IN (SELECT change_id FROM graph_named_view_change_tag WHERE tag_id = OLD.id);
    DELETE FROM graph_named_view
    WHERE id IN (SELECT view_id FROM graph_named_view_tag WHERE tag_id = OLD.id);
END;
