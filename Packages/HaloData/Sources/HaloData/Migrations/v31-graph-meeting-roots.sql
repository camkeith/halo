-- Finalized meetings have a graph identity even before any mention is indexed.
INSERT INTO graph_node(key,kind,created_at)
SELECT 'meeting:'||id,'meeting',started_at FROM meeting
WHERE state='done' AND trashed_at IS NULL AND started_at IS NOT NULL
ON CONFLICT(key) DO NOTHING;

CREATE TRIGGER graph_meeting_root_insert AFTER INSERT ON meeting
WHEN new.state='done' AND new.trashed_at IS NULL AND new.started_at IS NOT NULL BEGIN
  INSERT INTO graph_node(key,kind,created_at) VALUES ('meeting:'||new.id,'meeting',new.started_at)
  ON CONFLICT(key) DO NOTHING;
END;

-- Trash and reprocessing are reversible. Graph reads enforce current eligibility;
-- graph_meeting_work_delete removes the root when the meeting is permanently deleted.
CREATE TRIGGER graph_meeting_root_update AFTER UPDATE OF state,trashed_at,started_at ON meeting
WHEN new.state='done' AND new.trashed_at IS NULL AND new.started_at IS NOT NULL BEGIN
  INSERT INTO graph_node(key,kind,created_at) VALUES ('meeting:'||new.id,'meeting',new.started_at)
  ON CONFLICT(key) DO NOTHING;
END;
