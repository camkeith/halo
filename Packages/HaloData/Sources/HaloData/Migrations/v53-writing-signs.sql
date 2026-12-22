-- What the owner's edits say about their style in one kind of writing (add-writing-styles-and-languages D9): a code, a
-- day and the dictation it came from. Never text, an app or an address. Habits are computed from the newest rows and
-- are stored nowhere.
CREATE TABLE writing_sign (
  id TEXT PRIMARY KEY NOT NULL,
  kind TEXT NOT NULL CHECK (kind IN ('email', 'workChat', 'personal')),
  trait TEXT NOT NULL CHECK (trait IN ('finalPeriod', 'lowercase')),
  value TEXT NOT NULL CHECK (value IN ('keep', 'longer', 'never', 'on', 'off')),
  source TEXT NOT NULL CHECK (source IN ('field', 'correction')),
  -- No foreign key: the dictation may still be in the journal file. NULL once it expired, or when it was never kept.
  dictation_id TEXT,
  day TEXT NOT NULL,
  created_at TEXT NOT NULL,
  UNIQUE (dictation_id, trait),
  CHECK ((trait = 'finalPeriod') = (value IN ('keep', 'longer', 'never')))
) STRICT;
CREATE INDEX writing_sign_recent ON writing_sign (kind, trait, created_at);
