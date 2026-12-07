-- add-library-views: folders, tags
CREATE TABLE folder (
  id TEXT PRIMARY KEY NOT NULL,
  parent_id TEXT REFERENCES folder(id),
  name TEXT NOT NULL,
  name_key TEXT NOT NULL,
  created_at TEXT NOT NULL
);
CREATE UNIQUE INDEX folder_sibling_name ON folder (ifnull(parent_id, ''), name_key);

CREATE TABLE tag (
  id TEXT PRIMARY KEY NOT NULL,
  path TEXT NOT NULL,
  path_key TEXT NOT NULL UNIQUE,
  created_at TEXT NOT NULL
);

CREATE TABLE note_tag (
  note_id TEXT NOT NULL REFERENCES note(id) ON DELETE CASCADE,
  tag_id TEXT NOT NULL REFERENCES tag(id) ON DELETE CASCADE,
  PRIMARY KEY (note_id, tag_id)
) WITHOUT ROWID;
CREATE INDEX note_tag_tag ON note_tag (tag_id);

ALTER TABLE note ADD COLUMN folder_id TEXT REFERENCES folder(id) ON DELETE SET NULL;
CREATE INDEX note_folder ON note (folder_id);
