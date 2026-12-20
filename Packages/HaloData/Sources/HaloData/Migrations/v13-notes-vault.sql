-- One-shot imports. Entry IDs are opaque, never source paths or access grants.
CREATE TABLE source (
  id TEXT PRIMARY KEY NOT NULL,
  kind TEXT NOT NULL,
  display_label TEXT NOT NULL,
  created_at TEXT NOT NULL,
  status TEXT NOT NULL
);

CREATE TABLE source_item (
  source_id TEXT NOT NULL REFERENCES source(id) ON DELETE CASCADE,
  note_id TEXT NOT NULL UNIQUE REFERENCES note(id) ON DELETE CASCADE,
  entry_id TEXT NOT NULL,
  clipping INTEGER NOT NULL CHECK (clipping IN (0, 1)),
  PRIMARY KEY (source_id, entry_id)
);

-- Sidecars from adjacent Apple Notes folders have no link evidence.
CREATE TABLE source_attachment (
  note_id TEXT NOT NULL REFERENCES source_item(note_id) ON DELETE CASCADE,
  attachment_id TEXT NOT NULL REFERENCES attachment(id) ON DELETE CASCADE,
  sidecar INTEGER NOT NULL CHECK (sidecar IN (0, 1)),
  PRIMARY KEY (note_id, attachment_id)
);
CREATE INDEX source_attachment_file ON source_attachment(attachment_id, sidecar);

-- Bind provenance to the exact version of the imported note.
CREATE UNIQUE INDEX note_version_owner ON note_version(note_id, id);
CREATE TABLE source_version (
  version_id TEXT PRIMARY KEY NOT NULL,
  note_id TEXT NOT NULL REFERENCES source_item(note_id) ON DELETE CASCADE,
  provenance BLOB NOT NULL,
  FOREIGN KEY (note_id, version_id) REFERENCES note_version(note_id, id) ON DELETE CASCADE
);

-- A planned ID may precede the target commit. Only a committed ID is a live edge.
CREATE TABLE source_occurrence (
  version_id TEXT NOT NULL REFERENCES source_version(version_id) ON DELETE CASCADE,
  ordinal INTEGER NOT NULL CHECK (ordinal >= 0),
  utf16_start INTEGER NOT NULL CHECK (utf16_start >= 0),
  utf16_length INTEGER NOT NULL CHECK (utf16_length > 0),
  syntax TEXT NOT NULL,
  pending_note_id TEXT,
  target_note_id TEXT REFERENCES note(id) ON DELETE SET NULL,
  target_attachment_id TEXT REFERENCES attachment(id) ON DELETE SET NULL,
  CHECK (target_attachment_id IS NULL OR (pending_note_id IS NULL AND target_note_id IS NULL)),
  CHECK (pending_note_id IS NULL OR target_note_id IS NULL),
  PRIMARY KEY (version_id, ordinal)
);
CREATE INDEX source_occurrence_pending ON source_occurrence(pending_note_id) WHERE pending_note_id IS NOT NULL;
CREATE INDEX source_occurrence_target ON source_occurrence(target_note_id) WHERE target_note_id IS NOT NULL;

-- The opaque asset ID names its sealed file. The relative name is metadata only.
CREATE TABLE source_asset (
  id TEXT PRIMARY KEY NOT NULL,
  source_id TEXT NOT NULL REFERENCES source(id) ON DELETE CASCADE,
  entry_id TEXT NOT NULL,
  original_relative_name TEXT NOT NULL CHECK (
    original_relative_name <> '' AND substr(original_relative_name, 1, 1) <> '/'
    AND instr('/' || original_relative_name || '/', '/../') = 0
  ),
  kind TEXT NOT NULL CHECK (kind IN ('canvas', 'base')),
  byte_count INTEGER NOT NULL CHECK (byte_count BETWEEN 0 AND 100000000),
  sha256 TEXT NOT NULL,
  file_key BLOB NOT NULL,
  UNIQUE (source_id, entry_id)
);

CREATE TABLE export_receipt (
  export_id TEXT NOT NULL,
  phase TEXT NOT NULL CHECK (phase IN ('current', 'pending')),
  kind TEXT NOT NULL,
  managed_identity BLOB NOT NULL,
  relative_manifest BLOB NOT NULL,
  proof BLOB NOT NULL,
  PRIMARY KEY (export_id, phase)
);

-- The proof is an audio-key HMAC bound to the live recovery envelope.
CREATE TABLE vault_recovery_confirmation (
  singleton INTEGER PRIMARY KEY CHECK (singleton = 1),
  envelope_digest BLOB NOT NULL CHECK (typeof(envelope_digest) = 'blob' AND length(envelope_digest) = 32),
  proof BLOB NOT NULL CHECK (typeof(proof) = 'blob' AND length(proof) = 32)
);

-- Keyset exports and the visible-version check use these journal associations.
CREATE INDEX vault_history_after_version ON change_field(after_version_id) WHERE field_name = 'body';
CREATE INDEX vault_history_before_version ON change_field(before_version_id) WHERE field_name = 'body';
