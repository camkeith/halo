-- personalization
CREATE TABLE dictionary_entry (
  id TEXT PRIMARY KEY NOT NULL,
  term TEXT NOT NULL CHECK (length(term) BETWEEN 1 AND 60),
  folded TEXT NOT NULL UNIQUE CHECK (length(folded) > 0),
  source TEXT NOT NULL CHECK (source IN ('manual', 'learned', 'imported')),
  starred INTEGER NOT NULL DEFAULT 0,
  created_at TEXT NOT NULL,
  last_used_at TEXT,
  hit_count INTEGER NOT NULL DEFAULT 0
);

CREATE TABLE dictionary_alias (
  id TEXT PRIMARY KEY NOT NULL,
  entry_id TEXT NOT NULL REFERENCES dictionary_entry(id) ON DELETE CASCADE,
  text TEXT NOT NULL CHECK (length(text) BETWEEN 1 AND 60),
  folded TEXT NOT NULL CHECK (length(folded) > 0),
  source TEXT NOT NULL CHECK (source IN ('manual', 'learned', 'imported')),
  learned_via TEXT CHECK (learned_via IN ('correction', 'field', 'teach')),
  count INTEGER NOT NULL DEFAULT 1,
  last_seen_at TEXT NOT NULL
);
CREATE UNIQUE INDEX dictionary_alias_entry_folded ON dictionary_alias (entry_id, folded);

CREATE TABLE vocabulary_tombstone (
  id TEXT PRIMARY KEY NOT NULL,
  span_folded TEXT NOT NULL,
  term_folded TEXT NOT NULL,
  created_at TEXT NOT NULL
);
CREATE UNIQUE INDEX vocabulary_tombstone_pair ON vocabulary_tombstone (span_folded, term_folded);

CREATE TABLE learn_candidate (
  id TEXT PRIMARY KEY NOT NULL,
  wrong_folded TEXT NOT NULL,
  wrong_text TEXT NOT NULL,
  right_text TEXT NOT NULL,
  count INTEGER NOT NULL DEFAULT 1,
  first_seen_at TEXT NOT NULL,
  last_seen_at TEXT NOT NULL,
  dismissed INTEGER NOT NULL DEFAULT 0
);
CREATE UNIQUE INDEX learn_candidate_pair ON learn_candidate (wrong_folded, right_text);

CREATE TABLE snippet (
  id TEXT PRIMARY KEY NOT NULL,
  trigger_phrase TEXT NOT NULL CHECK (length(trigger_phrase) BETWEEN 1 AND 60),
  folded TEXT NOT NULL UNIQUE CHECK (length(folded) > 0),
  expansion TEXT NOT NULL CHECK (length(expansion) BETWEEN 1 AND 4000),
  created_at TEXT NOT NULL,
  updated_at TEXT NOT NULL,
  use_count INTEGER NOT NULL DEFAULT 0
);

CREATE TABLE dictation_replacement (
  dictation_id TEXT NOT NULL REFERENCES dictation(id) ON DELETE CASCADE,
  ordinal INTEGER NOT NULL,
  original TEXT NOT NULL,
  replacement TEXT NOT NULL,
  occurrence INTEGER NOT NULL,
  kind TEXT NOT NULL CHECK (kind IN ('ctc', 'exact', 'alias', 'fuzzy', 'snippet')),
  source TEXT NOT NULL CHECK (source IN ('dictionary', 'screen', 'learned', 'snippet')),
  note TEXT CHECK (note IN ('clipboardMissing')),
  undone INTEGER NOT NULL DEFAULT 0,
  PRIMARY KEY (dictation_id, ordinal)
);

ALTER TABLE dictation ADD COLUMN corrected_text TEXT;

-- FTS5 cannot add a column: rebuild dictation_fts over raw_text, cleaned_text and corrected_text.
DROP TRIGGER dictation_fts_insert;
DROP TRIGGER dictation_fts_delete;
DROP TRIGGER dictation_fts_update;
DROP TABLE dictation_fts;

CREATE VIRTUAL TABLE dictation_fts USING fts5(
  raw_text,
  cleaned_text,
  corrected_text,
  content='dictation',
  content_rowid='rowid',
  tokenize='unicode61'
);

INSERT INTO dictation_fts(dictation_fts, rank) VALUES('secure-delete', 1);

CREATE TRIGGER dictation_fts_insert AFTER INSERT ON dictation BEGIN
  INSERT INTO dictation_fts(rowid, raw_text, cleaned_text, corrected_text)
  VALUES (new.rowid, new.raw_text, new.cleaned_text, new.corrected_text);
END;

CREATE TRIGGER dictation_fts_delete AFTER DELETE ON dictation BEGIN
  INSERT INTO dictation_fts(dictation_fts, rowid, raw_text, cleaned_text, corrected_text)
  VALUES ('delete', old.rowid, old.raw_text, old.cleaned_text, old.corrected_text);
END;

CREATE TRIGGER dictation_fts_update AFTER UPDATE ON dictation BEGIN
  INSERT INTO dictation_fts(dictation_fts, rowid, raw_text, cleaned_text, corrected_text)
  VALUES ('delete', old.rowid, old.raw_text, old.cleaned_text, old.corrected_text);
  INSERT INTO dictation_fts(rowid, raw_text, cleaned_text, corrected_text)
  VALUES (new.rowid, new.raw_text, new.cleaned_text, new.corrected_text);
END;

INSERT INTO dictation_fts(dictation_fts) VALUES('rebuild');
