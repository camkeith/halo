CREATE TABLE dictation (
  id TEXT PRIMARY KEY NOT NULL,
  created_at TEXT NOT NULL,
  expires_at TEXT NOT NULL,
  bundle_id TEXT,
  raw_text TEXT NOT NULL,
  cleaned_text TEXT
);

CREATE TABLE meeting (
  id TEXT PRIMARY KEY NOT NULL,
  created_at TEXT NOT NULL,
  title TEXT,
  started_at TEXT,
  ended_at TEXT
);

CREATE TABLE note (
  id TEXT PRIMARY KEY NOT NULL,
  created_at TEXT NOT NULL,
  title TEXT,
  body TEXT NOT NULL
);

CREATE TABLE recording (
  id TEXT PRIMARY KEY NOT NULL,
  subject_kind TEXT NOT NULL CHECK (subject_kind IN ('dictation', 'meeting')),
  subject_id TEXT NOT NULL,
  created_at TEXT NOT NULL,
  audio_expires_at TEXT,
  sample_rate INTEGER NOT NULL,
  channel_count INTEGER NOT NULL,
  frame_count INTEGER NOT NULL,
  byte_count INTEGER NOT NULL,
  relative_path TEXT NOT NULL,
  wrapped_file_key BLOB NOT NULL
);

CREATE INDEX dictation_expires_at ON dictation (expires_at);
CREATE INDEX recording_audio_expires_at ON recording (audio_expires_at);
CREATE INDEX recording_subject ON recording (subject_kind, subject_id);

CREATE VIRTUAL TABLE dictation_fts USING fts5(
  raw_text,
  cleaned_text,
  content='dictation',
  content_rowid='rowid',
  tokenize='unicode61'
);

INSERT INTO dictation_fts(dictation_fts, rank) VALUES('secure-delete', 1);

CREATE TRIGGER dictation_fts_insert AFTER INSERT ON dictation BEGIN
  INSERT INTO dictation_fts(rowid, raw_text, cleaned_text)
  VALUES (new.rowid, new.raw_text, new.cleaned_text);
END;

CREATE TRIGGER dictation_fts_delete AFTER DELETE ON dictation BEGIN
  INSERT INTO dictation_fts(dictation_fts, rowid, raw_text, cleaned_text)
  VALUES ('delete', old.rowid, old.raw_text, old.cleaned_text);
END;

CREATE TRIGGER dictation_fts_update AFTER UPDATE ON dictation BEGIN
  INSERT INTO dictation_fts(dictation_fts, rowid, raw_text, cleaned_text)
  VALUES ('delete', old.rowid, old.raw_text, old.cleaned_text);
  INSERT INTO dictation_fts(rowid, raw_text, cleaned_text)
  VALUES (new.rowid, new.raw_text, new.cleaned_text);
END;

CREATE VIRTUAL TABLE meeting_fts USING fts5(
  title,
  content='meeting',
  content_rowid='rowid',
  tokenize='unicode61'
);

INSERT INTO meeting_fts(meeting_fts, rank) VALUES('secure-delete', 1);

CREATE TRIGGER meeting_fts_insert AFTER INSERT ON meeting BEGIN
  INSERT INTO meeting_fts(rowid, title) VALUES (new.rowid, new.title);
END;

CREATE TRIGGER meeting_fts_delete AFTER DELETE ON meeting BEGIN
  INSERT INTO meeting_fts(meeting_fts, rowid, title) VALUES ('delete', old.rowid, old.title);
END;

CREATE TRIGGER meeting_fts_update AFTER UPDATE ON meeting BEGIN
  INSERT INTO meeting_fts(meeting_fts, rowid, title) VALUES ('delete', old.rowid, old.title);
  INSERT INTO meeting_fts(rowid, title) VALUES (new.rowid, new.title);
END;

CREATE VIRTUAL TABLE note_fts USING fts5(
  title,
  body,
  content='note',
  content_rowid='rowid',
  tokenize='unicode61'
);

INSERT INTO note_fts(note_fts, rank) VALUES('secure-delete', 1);

CREATE TRIGGER note_fts_insert AFTER INSERT ON note BEGIN
  INSERT INTO note_fts(rowid, title, body) VALUES (new.rowid, new.title, new.body);
END;

CREATE TRIGGER note_fts_delete AFTER DELETE ON note BEGIN
  INSERT INTO note_fts(note_fts, rowid, title, body)
  VALUES ('delete', old.rowid, old.title, old.body);
END;

CREATE TRIGGER note_fts_update AFTER UPDATE ON note BEGIN
  INSERT INTO note_fts(note_fts, rowid, title, body)
  VALUES ('delete', old.rowid, old.title, old.body);
  INSERT INTO note_fts(rowid, title, body) VALUES (new.rowid, new.title, new.body);
END;
