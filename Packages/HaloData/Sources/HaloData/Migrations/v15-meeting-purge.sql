-- The empty path requests a checkpoint even when no recording remains.
CREATE TABLE meeting_purge_pending (
    relative_path TEXT PRIMARY KEY NOT NULL
) WITHOUT ROWID;
