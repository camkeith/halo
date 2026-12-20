-- Summaries are derived from a transcript, so they share its lifetime: a redaction or a permanent deletion removes
-- every version, every line and the journal's copies of their words in the same transaction.
CREATE TABLE meeting_summary (
  id TEXT PRIMARY KEY NOT NULL CHECK(length(id)>0),
  meeting_id TEXT NOT NULL REFERENCES meeting(id) ON DELETE CASCADE,
  created_at TEXT NOT NULL,
  template TEXT NOT NULL CHECK(length(template)>0),
  model_id TEXT NOT NULL CHECK(length(model_id)>0),
  model_ms INTEGER NOT NULL CHECK(model_ms>=0),
  transcript_key TEXT NOT NULL,
  redaction_generation INTEGER NOT NULL CHECK(redaction_generation>=0),
  dropped_lines INTEGER NOT NULL DEFAULT 0 CHECK(dropped_lines>=0),
  is_current INTEGER NOT NULL DEFAULT 0 CHECK(is_current IN (0,1))
) STRICT;
CREATE UNIQUE INDEX meeting_summary_current ON meeting_summary(meeting_id) WHERE is_current=1;
CREATE INDEX meeting_summary_version ON meeting_summary(meeting_id,created_at);

CREATE TABLE meeting_summary_line (
  id TEXT PRIMARY KEY NOT NULL CHECK(length(id)>0),
  summary_id TEXT NOT NULL REFERENCES meeting_summary(id) ON DELETE CASCADE,
  kind TEXT NOT NULL CHECK(kind IN ('overview','decision','action','topic')),
  heading TEXT,
  position INTEGER NOT NULL CHECK(position>=0),
  text TEXT NOT NULL CHECK(length(text)>0),
  -- The model's own words, so a line the person rewrote reads as theirs and Undo gives it back.
  machine_text TEXT NOT NULL CHECK(length(machine_text)>0),
  owner TEXT CHECK(length(owner)>0),
  due_phrase TEXT CHECK(length(due_phrase)>0),
  due_day TEXT CHECK(due_day GLOB '[0-9][0-9][0-9][0-9]-[0-9][0-9]-[0-9][0-9]'),
  -- A task the model found is a suggestion until the person adds or dismisses it.
  status TEXT CHECK(status IN ('suggested','dismissed','open','waiting','done')),
  taint TEXT NOT NULL CHECK(taint IN ('first-party','mixed','third-party')),
  touched INTEGER NOT NULL DEFAULT 0 CHECK(touched IN (0,1)),
  removed INTEGER NOT NULL DEFAULT 0 CHECK(removed IN (0,1)),
  -- The version this line was written in. An action the person added or dismissed moves with the current version.
  written_in TEXT NOT NULL CHECK(length(written_in)>0),
  -- The action this copy gave way to. The copy is hidden, not deleted, so Undo and Redo find it.
  replaced_by TEXT REFERENCES meeting_summary_line(id) ON DELETE SET NULL CHECK(replaced_by<>id),
  CHECK((kind='action')=(status IS NOT NULL)),
  CHECK(kind='action' OR (owner IS NULL AND due_phrase IS NULL AND due_day IS NULL)),
  CHECK((kind='topic')=(heading IS NOT NULL))
) STRICT;
CREATE INDEX meeting_summary_line_order ON meeting_summary_line(summary_id,position);
CREATE INDEX meeting_summary_action ON meeting_summary_line(status,due_day) WHERE kind='action' AND removed=0;
CREATE UNIQUE INDEX meeting_summary_replaced ON meeting_summary_line(replaced_by,summary_id)
  WHERE replaced_by IS NOT NULL;

-- The evidence is a stable transcript block. Redo keeps the block and remaps its parts; a block without parts
-- cannot be verified any more and is shown as unavailable.
CREATE TABLE meeting_summary_evidence (
  line_id TEXT NOT NULL REFERENCES meeting_summary_line(id) ON DELETE CASCADE,
  ordinal INTEGER NOT NULL CHECK(ordinal>=0),
  block_id TEXT NOT NULL REFERENCES transcript_block(id) ON DELETE CASCADE,
  PRIMARY KEY(line_id,ordinal),
  UNIQUE(line_id,block_id)
) STRICT, WITHOUT ROWID;
CREATE INDEX meeting_summary_evidence_block ON meeting_summary_evidence(block_id);

CREATE TRIGGER meeting_summary_generation BEFORE INSERT ON meeting_summary
WHEN NOT EXISTS (
  SELECT 1 FROM meeting WHERE id=new.meeting_id AND state='done' AND trashed_at IS NULL
    AND redaction_generation=new.redaction_generation
) BEGIN
  SELECT RAISE(ABORT,'meeting changed');
END;

CREATE TRIGGER meeting_summary_redacted AFTER UPDATE OF redaction_generation ON meeting
WHEN new.redaction_generation IS NOT old.redaction_generation BEGIN
  DELETE FROM meeting_summary WHERE meeting_id=new.id;
END;

CREATE TRIGGER meeting_summary_line_journal AFTER DELETE ON meeting_summary_line BEGIN
  UPDATE change_set SET undo_state='tombstone',pin_until=NULL WHERE id IN (
    SELECT change_set_id FROM change_field WHERE object_kind='summaryLine' AND object_id=old.id);
  UPDATE change_field SET before_value=NULL,after_value=NULL
  WHERE object_kind='summaryLine' AND object_id=old.id;
END;

CREATE TRIGGER meeting_summary_version_journal AFTER DELETE ON meeting_summary BEGIN
  UPDATE change_set SET undo_state='tombstone',pin_until=NULL WHERE id IN (
    SELECT change_set_id FROM change_field WHERE object_kind='meetingSummary' AND object_id=old.meeting_id
      AND (before_value=old.id OR after_value=old.id));
END;

-- A line keeps the highest label its meeting ever had, in every version, so neither a later pass nor an Undo lowers it.
CREATE TRIGGER meeting_summary_segment_added AFTER INSERT ON transcript_segment WHEN new.taint<>'first-party' BEGIN
  UPDATE meeting_summary_line SET taint=new.taint
  WHERE summary_id IN (SELECT id FROM meeting_summary WHERE meeting_id=new.meeting_id)
    AND (taint='first-party' OR (taint='mixed' AND new.taint='third-party'));
END;

CREATE TRIGGER meeting_summary_segment_raised AFTER UPDATE OF taint ON transcript_segment
WHEN new.taint<>'first-party' BEGIN
  UPDATE meeting_summary_line SET taint=new.taint
  WHERE summary_id IN (SELECT id FROM meeting_summary WHERE meeting_id=new.meeting_id)
    AND (taint='first-party' OR (taint='mixed' AND new.taint='third-party'));
END;

CREATE TRIGGER meeting_summary_in_person AFTER UPDATE OF in_person ON meeting WHEN new.in_person=1 BEGIN
  UPDATE meeting_summary_line SET taint='mixed'
  WHERE summary_id IN (SELECT id FROM meeting_summary WHERE meeting_id=new.id) AND taint='first-party';
END;

CREATE TRIGGER meeting_summary_line_label BEFORE UPDATE OF taint ON meeting_summary_line
WHEN (old.taint='third-party' AND new.taint<>'third-party') OR (old.taint='mixed' AND new.taint='first-party') BEGIN
  SELECT RAISE(ABORT,'a label never goes down');
END;
