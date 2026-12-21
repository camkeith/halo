-- The speakers one meeting's final pass told apart, per track (add-meeting-speakers D4, D8). A row holds a typed
-- name or a link to a person, never both; no voice data is stored. Speaker rows outlive a Redo when they match.
CREATE TABLE meeting_speaker (
  id TEXT PRIMARY KEY NOT NULL,
  meeting_id TEXT NOT NULL REFERENCES meeting(id) ON DELETE CASCADE,
  track TEXT NOT NULL CHECK (track IN ('me','others')),
  ordinal INTEGER NOT NULL CHECK (ordinal > 0),
  name TEXT,
  person_id TEXT REFERENCES entity(id) ON DELETE SET NULL,
  is_owner INTEGER NOT NULL DEFAULT 0 CHECK (is_owner IN (0,1)),
  named_by TEXT CHECK (named_by IN ('owner','voice')),
  merged_into TEXT REFERENCES meeting_speaker(id) ON DELETE SET NULL,
  CHECK (name IS NULL OR person_id IS NULL),
  CHECK (is_owner = 0 OR (name IS NULL AND person_id IS NULL)),
  CHECK (merged_into IS NULL OR merged_into <> id)
) STRICT;
CREATE INDEX meeting_speaker_meeting ON meeting_speaker(meeting_id, track, ordinal);
CREATE INDEX meeting_speaker_person ON meeting_speaker(person_id);
CREATE INDEX meeting_speaker_merged ON meeting_speaker(merged_into);
ALTER TABLE transcript_segment ADD COLUMN speaker_id TEXT REFERENCES meeting_speaker(id) ON DELETE SET NULL;
ALTER TABLE transcript_segment ADD COLUMN speaker_moved INTEGER NOT NULL DEFAULT 0 CHECK (speaker_moved IN (0,1));
CREATE INDEX transcript_segment_speaker ON transcript_segment(speaker_id);
-- Set when the meeting is recorded with Tell speakers apart on and the model ready (D11), or by Tell Speakers Apart.
ALTER TABLE meeting ADD COLUMN compares_voices INTEGER NOT NULL DEFAULT 0 CHECK (compares_voices IN (0,1));

-- Forgetting a person also clears names typed for a speaker before it was linked to them.
CREATE TRIGGER meeting_speaker_person_erased BEFORE DELETE ON entity BEGIN
  UPDATE change_set SET undo_state='tombstone', pin_until=NULL WHERE id IN (
    SELECT change_set_id FROM change_field WHERE object_kind='meetingSpeaker' AND object_id IN (
      SELECT id FROM meeting_speaker WHERE person_id=old.id
      UNION SELECT object_id FROM change_field
        WHERE object_kind='meetingSpeaker' AND (before_value=old.id OR after_value=old.id)));
  UPDATE change_field SET before_value=NULL, after_value=NULL
  WHERE object_kind='meetingSpeaker' AND object_id IN (
    SELECT id FROM meeting_speaker WHERE person_id=old.id
    UNION SELECT object_id FROM change_field
      WHERE object_kind='meetingSpeaker' AND (before_value=old.id OR after_value=old.id));
END;

-- A deleted speaker or line takes its journal values along, as meeting_summary_line_journal does.
CREATE TRIGGER meeting_speaker_journal AFTER DELETE ON meeting_speaker BEGIN
  UPDATE change_set SET undo_state='tombstone', pin_until=NULL WHERE id IN (
    SELECT change_set_id FROM change_field WHERE object_kind='meetingSpeaker' AND object_id=old.id);
  UPDATE change_field SET before_value=NULL, after_value=NULL
  WHERE object_kind='meetingSpeaker' AND object_id=old.id;
END;

CREATE TRIGGER meeting_line_journal AFTER DELETE ON transcript_segment BEGIN
  UPDATE change_set SET undo_state='tombstone', pin_until=NULL WHERE id IN (
    SELECT change_set_id FROM change_field WHERE object_kind='meetingLine' AND object_id=old.id);
  UPDATE change_field SET before_value=NULL, after_value=NULL
  WHERE object_kind='meetingLine' AND object_id=old.id;
END;
