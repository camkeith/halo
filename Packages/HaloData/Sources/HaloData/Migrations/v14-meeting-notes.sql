CREATE TABLE transcript_block (
    id TEXT PRIMARY KEY NOT NULL,
    meeting_id TEXT NOT NULL REFERENCES meeting(id) ON DELETE CASCADE,
    track TEXT NOT NULL,
    start_ms INTEGER NOT NULL,
    end_ms INTEGER NOT NULL,
    byte_start INTEGER NOT NULL DEFAULT 0,
    byte_count INTEGER NOT NULL
);
CREATE INDEX transcript_block_track ON transcript_block(meeting_id, track);
CREATE TABLE transcript_block_part (
    block_id TEXT NOT NULL REFERENCES transcript_block(id) ON DELETE CASCADE,
    ordinal INTEGER NOT NULL,
    segment_id TEXT NOT NULL REFERENCES transcript_segment(id) ON DELETE CASCADE,
    PRIMARY KEY(block_id, ordinal)
);
CREATE INDEX transcript_block_segment ON transcript_block_part(segment_id);
INSERT INTO transcript_block(id, meeting_id, track, start_ms, end_ms, byte_count)
SELECT id, meeting_id, track, start_ms, end_ms, length(CAST(text AS BLOB)) FROM transcript_segment;
INSERT INTO transcript_block_part SELECT id, 0, id FROM transcript_segment;
CREATE TRIGGER transcript_block_insert AFTER INSERT ON transcript_segment BEGIN
    INSERT INTO transcript_block(id, meeting_id, track, start_ms, end_ms, byte_count)
    VALUES(new.id, new.meeting_id, new.track, new.start_ms, new.end_ms, length(CAST(new.text AS BLOB)));
    INSERT INTO transcript_block_part VALUES(new.id, 0, new.id);
END;
