-- dictation history
ALTER TABLE dictation ADD COLUMN state TEXT NOT NULL DEFAULT 'done'
  CHECK (state IN ('recording', 'untranscribed', 'done'));
ALTER TABLE dictation ADD COLUMN language TEXT;
ALTER TABLE dictation ADD COLUMN mode TEXT;
ALTER TABLE dictation ADD COLUMN app_name TEXT;
ALTER TABLE dictation ADD COLUMN engine TEXT;
ALTER TABLE dictation ADD COLUMN audio_ms INTEGER;
ALTER TABLE dictation ADD COLUMN decode_ms INTEGER;
ALTER TABLE dictation ADD COLUMN outcome TEXT;
ALTER TABLE dictation ADD COLUMN cleanup_model TEXT;
ALTER TABLE dictation ADD COLUMN cleanup_ms INTEGER;
ALTER TABLE dictation ADD COLUMN ai_edit_undone INTEGER NOT NULL DEFAULT 0;
ALTER TABLE dictation ADD COLUMN recovered INTEGER NOT NULL DEFAULT 0;
ALTER TABLE dictation ADD COLUMN previous_text TEXT;
ALTER TABLE dictation ADD COLUMN previous_engine TEXT;
ALTER TABLE dictation ADD COLUMN previous_decode_ms INTEGER;
CREATE INDEX dictation_created_at ON dictation (created_at);
