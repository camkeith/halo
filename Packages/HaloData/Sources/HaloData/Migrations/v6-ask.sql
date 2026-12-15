-- add-ask: chats as a tree of turns and versions, per-version attachments, replies and cited sources
CREATE TABLE ask_conversation (
  id TEXT PRIMARY KEY NOT NULL,
  title TEXT NOT NULL,
  created_at TEXT NOT NULL,
  updated_at TEXT NOT NULL,
  trashed_at TEXT,
  last_model_id TEXT
);
CREATE INDEX ask_conversation_updated_at ON ask_conversation (updated_at);
CREATE INDEX ask_conversation_trashed_at ON ask_conversation (trashed_at);

-- A turn follows one version of the previous turn (NULL for the first turn).
CREATE TABLE ask_turn (
  id TEXT PRIMARY KEY NOT NULL,
  conversation_id TEXT NOT NULL REFERENCES ask_conversation(id) ON DELETE CASCADE,
  parent_version_id TEXT REFERENCES ask_version(id) ON DELETE CASCADE,
  created_at TEXT NOT NULL
);
CREATE INDEX ask_turn_conversation ON ask_turn (conversation_id, created_at);
CREATE INDEX ask_turn_parent ON ask_turn (parent_version_id);

-- One row per send, edit or retry. look_in is the AskScope JSON.
CREATE TABLE ask_version (
  id TEXT PRIMARY KEY NOT NULL,
  turn_id TEXT NOT NULL REFERENCES ask_turn(id) ON DELETE CASCADE,
  ordinal INTEGER NOT NULL,
  text TEXT NOT NULL,
  sent_at TEXT NOT NULL,
  look_in TEXT NOT NULL,
  selected INTEGER NOT NULL DEFAULT 0 CHECK (selected IN (0, 1)),
  UNIQUE (turn_id, ordinal)
);
CREATE UNIQUE INDEX ask_version_selected ON ask_version (turn_id) WHERE selected = 1;

CREATE TABLE ask_reply (
  id TEXT PRIMARY KEY NOT NULL,
  version_id TEXT NOT NULL UNIQUE REFERENCES ask_version(id) ON DELETE CASCADE,
  text TEXT NOT NULL DEFAULT '',
  state TEXT NOT NULL CHECK (state IN ('waiting', 'writing', 'done', 'stopped', 'failed', 'searchOnly')),
  started_at TEXT NOT NULL,
  finished_at TEXT,
  model_id TEXT,
  duration_ms INTEGER,
  evidence_kinds TEXT,
  evidence_passages INTEGER,
  evidence_items INTEGER,
  failure TEXT
);

-- The numbered passages a reply showed. excerpt and title copy the source (registered derived data).
CREATE TABLE ask_source (
  reply_id TEXT NOT NULL REFERENCES ask_reply(id) ON DELETE CASCADE,
  number INTEGER NOT NULL,
  kind TEXT NOT NULL,
  item_id TEXT NOT NULL,
  span_start INTEGER,
  span_end INTEGER,
  excerpt TEXT,
  excerpt_removed INTEGER NOT NULL DEFAULT 0,
  title TEXT,
  item_date TEXT,
  PRIMARY KEY (reply_id, number)
);
CREATE INDEX ask_source_item ON ask_source (kind, item_id);

-- One row per content hash. The bytes live in Attachments/<file_id>.haloatt under the wrapped per-file key.
CREATE TABLE ask_blob (
  hash TEXT PRIMARY KEY NOT NULL,
  file_id TEXT NOT NULL UNIQUE,
  wrapped_file_key BLOB NOT NULL,
  kind TEXT NOT NULL,
  uti TEXT,
  byte_count INTEGER NOT NULL,
  extracted_text TEXT,
  page_count INTEGER,
  line_count INTEGER,
  thumbnail BLOB,
  created_at TEXT NOT NULL
);

-- A version's own attachment list. A blob is removed in Swift once no row references it.
CREATE TABLE ask_version_attachment (
  version_id TEXT NOT NULL REFERENCES ask_version(id) ON DELETE CASCADE,
  ordinal INTEGER NOT NULL,
  blob_hash TEXT NOT NULL REFERENCES ask_blob(hash),
  name TEXT NOT NULL,
  own_writing INTEGER NOT NULL DEFAULT 0 CHECK (own_writing IN (0, 1)),
  PRIMARY KEY (version_id, ordinal)
);
CREATE INDEX ask_version_attachment_blob ON ask_version_attachment (blob_hash);

-- One row per version, rowid = ask_version.rowid. halo_words is written only when the reply is final.
CREATE VIRTUAL TABLE ask_fts USING fts5(
  title,
  your_words,
  halo_words,
  tokenize='unicode61'
);

INSERT INTO ask_fts(ask_fts, rank) VALUES('secure-delete', 1);

CREATE TRIGGER ask_fts_version_insert AFTER INSERT ON ask_version BEGIN
  INSERT INTO ask_fts(rowid, title, your_words, halo_words)
  VALUES (
    new.rowid,
    (SELECT ask_conversation.title FROM ask_conversation
      JOIN ask_turn ON ask_turn.conversation_id = ask_conversation.id
      WHERE ask_turn.id = new.turn_id),
    new.text,
    NULL
  );
END;

CREATE TRIGGER ask_fts_version_delete AFTER DELETE ON ask_version BEGIN
  DELETE FROM ask_fts WHERE rowid = old.rowid;
END;

CREATE TRIGGER ask_fts_rename AFTER UPDATE OF title ON ask_conversation BEGIN
  UPDATE ask_fts SET title = new.title
  WHERE rowid IN (
    SELECT ask_version.rowid FROM ask_version
    JOIN ask_turn ON ask_turn.id = ask_version.turn_id
    WHERE ask_turn.conversation_id = new.id
  );
END;

CREATE TRIGGER ask_fts_reply_insert AFTER INSERT ON ask_reply
WHEN new.state IN ('done', 'stopped', 'failed', 'searchOnly') BEGIN
  UPDATE ask_fts SET halo_words = new.text
  WHERE rowid = (SELECT rowid FROM ask_version WHERE id = new.version_id);
END;

CREATE TRIGGER ask_fts_reply_final AFTER UPDATE OF state, text ON ask_reply
WHEN new.state IN ('done', 'stopped', 'failed', 'searchOnly') BEGIN
  UPDATE ask_fts SET halo_words = new.text
  WHERE rowid = (SELECT rowid FROM ask_version WHERE id = new.version_id);
END;

-- A purged chat leaves no title in the journal, and no set naming it can be undone.
CREATE TRIGGER ask_journal_ad AFTER DELETE ON ask_conversation BEGIN
  UPDATE change_field
  SET before_value = NULL, after_value = NULL
  WHERE object_kind = 'ask_conversation' AND object_id = old.id;
  UPDATE change_set
  SET undo_state = 'tombstone'
  WHERE id IN (
    SELECT change_set_id FROM change_field
    WHERE object_kind = 'ask_conversation' AND object_id = old.id
  );
END;

-- A deleted dictation or meeting takes its cited words out of every chat. Notes go through AskExcerptHandler.
CREATE TRIGGER ask_source_dictation_ad AFTER DELETE ON dictation BEGIN
  UPDATE ask_source SET excerpt = NULL, title = NULL, excerpt_removed = 1
  WHERE kind = 'dictation' AND item_id = old.id;
END;

CREATE TRIGGER ask_source_meeting_ad AFTER DELETE ON meeting BEGIN
  UPDATE ask_source SET excerpt = NULL, title = NULL, excerpt_removed = 1
  WHERE kind = 'meeting' AND item_id = old.id;
END;
