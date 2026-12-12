ALTER TABLE dictation ADD COLUMN created_at_fraction REAL NOT NULL DEFAULT 0 CHECK (created_at_fraction >= 0 AND created_at_fraction < 1);
