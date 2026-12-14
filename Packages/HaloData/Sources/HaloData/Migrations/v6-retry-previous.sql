-- retry keeps the whole replaced transcript: the cleaned text, its cleanup, the Undo AI Edit choice, the corrected
-- text and the replacement log, so Restore Previous Transcript and Undo Retry put back what the dictation showed
ALTER TABLE dictation ADD COLUMN previous_cleaned_text TEXT;
ALTER TABLE dictation ADD COLUMN previous_cleanup_model TEXT;
ALTER TABLE dictation ADD COLUMN previous_cleanup_ms INTEGER;
ALTER TABLE dictation ADD COLUMN previous_ai_edit_undone INTEGER NOT NULL DEFAULT 0;
ALTER TABLE dictation ADD COLUMN previous_corrected_text TEXT;

CREATE TABLE dictation_previous_replacement (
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
