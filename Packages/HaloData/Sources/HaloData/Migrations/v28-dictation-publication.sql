-- Survives deletion of either canonical row until journal retirement is durable.
CREATE TABLE dictation_publication (
  dictation_id TEXT PRIMARY KEY NOT NULL,
  recording_id TEXT NOT NULL UNIQUE
);
