-- Dictionary and snippet bulk removals move to Trash (issue 169).
-- A live key stays unique. A row in Trash does not block adding that word or snippet again.
-- v8-speech-timing is not this migration.

CREATE TABLE dictionary_entry_new (
  id TEXT PRIMARY KEY NOT NULL,
  term TEXT NOT NULL CHECK (length(term) BETWEEN 1 AND 60),
  folded TEXT NOT NULL CHECK (length(folded) > 0),
  source TEXT NOT NULL CHECK (source IN ('manual', 'learned', 'imported')),
  starred INTEGER NOT NULL DEFAULT 0,
  created_at TEXT NOT NULL,
  last_used_at TEXT,
  hit_count INTEGER NOT NULL DEFAULT 0,
  trashed_at TEXT
);

INSERT INTO dictionary_entry_new (
  id, term, folded, source, starred, created_at, last_used_at, hit_count
)
SELECT id, term, folded, source, starred, created_at, last_used_at, hit_count
FROM dictionary_entry;

DROP TABLE dictionary_entry;
ALTER TABLE dictionary_entry_new RENAME TO dictionary_entry;

CREATE UNIQUE INDEX dictionary_entry_folded_live
  ON dictionary_entry (folded) WHERE trashed_at IS NULL;
CREATE INDEX dictionary_entry_trashed ON dictionary_entry (trashed_at);

ALTER TABLE dictionary_alias ADD COLUMN trashed_at TEXT;
DROP INDEX dictionary_alias_entry_folded;
CREATE UNIQUE INDEX dictionary_alias_entry_folded
  ON dictionary_alias (entry_id, folded) WHERE trashed_at IS NULL;
CREATE INDEX dictionary_alias_trashed ON dictionary_alias (trashed_at);

ALTER TABLE vocabulary_tombstone ADD COLUMN trashed_at TEXT;
DROP INDEX vocabulary_tombstone_pair;
CREATE UNIQUE INDEX vocabulary_tombstone_pair
  ON vocabulary_tombstone (span_folded, term_folded) WHERE trashed_at IS NULL;

ALTER TABLE learn_candidate ADD COLUMN trashed_at TEXT;
DROP INDEX learn_candidate_pair;
CREATE UNIQUE INDEX learn_candidate_pair
  ON learn_candidate (wrong_folded, right_text) WHERE trashed_at IS NULL;

CREATE TABLE snippet_new (
  id TEXT PRIMARY KEY NOT NULL,
  trigger_phrase TEXT NOT NULL CHECK (length(trigger_phrase) BETWEEN 1 AND 60),
  folded TEXT NOT NULL CHECK (length(folded) > 0),
  expansion TEXT NOT NULL CHECK (length(expansion) BETWEEN 1 AND 4000),
  created_at TEXT NOT NULL,
  updated_at TEXT NOT NULL,
  use_count INTEGER NOT NULL DEFAULT 0,
  trashed_at TEXT
);

INSERT INTO snippet_new (
  id, trigger_phrase, folded, expansion, created_at, updated_at, use_count
)
SELECT id, trigger_phrase, folded, expansion, created_at, updated_at, use_count
FROM snippet;

DROP TABLE snippet;
ALTER TABLE snippet_new RENAME TO snippet;

CREATE UNIQUE INDEX snippet_folded_live ON snippet (folded) WHERE trashed_at IS NULL;
CREATE INDEX snippet_trashed ON snippet (trashed_at);
