-- Which dictations taught a learned word, spelling or suggestion (add-small-requests D2). A row with no source is
-- permanent: the owner added or confirmed it, its dictation expired, or it was learned before this migration.
-- No foreign key to dictation: the store decides what a deleted dictation takes with it.
CREATE TABLE learned_source (
  object_kind TEXT NOT NULL CHECK (object_kind IN ('dictionary_entry', 'dictionary_alias', 'learn_candidate')),
  object_id TEXT NOT NULL,
  dictation_id TEXT NOT NULL,
  -- The stamp the object's trashed_at got when its last dictation went to Trash.
  forgotten_at TEXT,
  PRIMARY KEY (object_kind, object_id, dictation_id)
);
CREATE INDEX learned_source_dictation ON learned_source (dictation_id);
