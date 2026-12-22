-- The steps of an answer that used tools (add-agent-tools D8). A card's words come from the change set and the
-- live item. Only `arguments` holds library text, and only while a card waits or runs.
CREATE TABLE ask_step (
  id TEXT PRIMARY KEY NOT NULL,
  reply_id TEXT NOT NULL REFERENCES ask_reply(id) ON DELETE CASCADE,
  ordinal INTEGER NOT NULL,
  turn_id TEXT NOT NULL,
  tool TEXT NOT NULL,
  server_id TEXT,
  state TEXT NOT NULL CHECK (state IN ('read','proposed','running','applied','declined','failed')),
  item_kind TEXT,
  item_id TEXT,
  item_count INTEGER NOT NULL DEFAULT 1,
  arguments TEXT,
  created_at TEXT NOT NULL,
  UNIQUE (reply_id, ordinal)
);
CREATE INDEX ask_step_turn ON ask_step (turn_id);
CREATE INDEX ask_step_item ON ask_step (item_kind, item_id);

-- The label of an answer, so that the next message knows whether it read text the owner did not write.
ALTER TABLE ask_reply ADD COLUMN taint TEXT CHECK (taint IN ('first-party','mixed','third-party'));

-- An erasure clears the words of a waiting card and declines it: Redact, a purged meeting or note, Forget.
CREATE TRIGGER ask_step_reply_erased AFTER UPDATE OF meeting_inputs_erased ON ask_reply
WHEN new.meeting_inputs_erased = 1 BEGIN
  UPDATE ask_step SET arguments = NULL,
    state = CASE WHEN state IN ('proposed','running') THEN 'declined' ELSE state END
  WHERE reply_id = new.id AND arguments IS NOT NULL;
END;

-- A cited dictation, note or chat was erased.
CREATE TRIGGER ask_step_source_removed AFTER UPDATE OF excerpt_removed ON ask_source
WHEN new.excerpt_removed = 1 BEGIN
  UPDATE ask_step SET arguments = NULL,
    state = CASE WHEN state IN ('proposed','running') THEN 'declined' ELSE state END
  WHERE reply_id = new.reply_id AND arguments IS NOT NULL;
END;

-- The item a card would change was deleted: a note, meeting, dictation, folder or tag. A memory goes through Forget,
-- which erases the replies and cards that say it.
CREATE TRIGGER ask_step_note_deleted AFTER DELETE ON note BEGIN
  UPDATE ask_step SET arguments = NULL,
    state = CASE WHEN state IN ('proposed','running') THEN 'declined' ELSE state END
  WHERE item_kind = 'note' AND item_id = old.id AND arguments IS NOT NULL;
END;
CREATE TRIGGER ask_step_meeting_deleted AFTER DELETE ON meeting BEGIN
  UPDATE ask_step SET arguments = NULL,
    state = CASE WHEN state IN ('proposed','running') THEN 'declined' ELSE state END
  WHERE item_kind = 'meeting' AND item_id = old.id AND arguments IS NOT NULL;
END;
CREATE TRIGGER ask_step_dictation_deleted AFTER DELETE ON dictation BEGIN
  UPDATE ask_step SET arguments = NULL,
    state = CASE WHEN state IN ('proposed','running') THEN 'declined' ELSE state END
  WHERE item_kind = 'dictation' AND item_id = old.id AND arguments IS NOT NULL;
END;
CREATE TRIGGER ask_step_folder_deleted AFTER DELETE ON folder BEGIN
  UPDATE ask_step SET arguments = NULL,
    state = CASE WHEN state IN ('proposed','running') THEN 'declined' ELSE state END
  WHERE item_kind = 'folder' AND item_id = old.id AND arguments IS NOT NULL;
END;
CREATE TRIGGER ask_step_tag_deleted AFTER DELETE ON tag BEGIN
  UPDATE ask_step SET arguments = NULL,
    state = CASE WHEN state IN ('proposed','running') THEN 'declined' ELSE state END
  WHERE item_kind = 'tag' AND item_id = old.id AND arguments IS NOT NULL;
END;

-- v25's two triggers, created again. A reply with a `running` step is changing what it read, so neither ends it.
-- A purge still does: the chunk of a deleted note version or meeting is gone with its row, and then the reply is
-- erased as before, also while a step runs.
DROP TRIGGER ask_retrieval_chunk_deleted;
CREATE TRIGGER ask_retrieval_chunk_deleted BEFORE DELETE ON retrieval_chunk BEGIN
  UPDATE ask_reply SET text='',state='stopped',meeting_inputs_erased=1
  WHERE meeting_inputs_erased=0 AND id IN (
    SELECT reply_id FROM ask_reply_retrieval_input WHERE chunk_id=old.id
  ) AND NOT (
    EXISTS (SELECT 1 FROM ask_step WHERE ask_step.reply_id = ask_reply.id AND ask_step.state = 'running')
    AND CASE old.kind
      WHEN 'note' THEN EXISTS (SELECT 1 FROM note_version WHERE note_id = old.note_id AND id = old.revision)
      ELSE EXISTS (SELECT 1 FROM meeting WHERE id = old.meeting_id)
    END
  );
  UPDATE ask_source
  SET excerpt=NULL,title=NULL,item_date=NULL,span_start=NULL,span_end=NULL,excerpt_removed=1
  WHERE (reply_id,number) IN (
    SELECT reply_id,number FROM ask_retrieval_citation WHERE chunk_id=old.id
  );
END;

DROP TRIGGER ask_retrieval_note_changed;
CREATE TRIGGER ask_retrieval_note_changed AFTER UPDATE OF retrieval_revision ON note
WHEN old.retrieval_revision <> new.retrieval_revision BEGIN
  UPDATE ask_source
  SET excerpt=NULL,title=NULL,item_date=NULL,span_start=NULL,span_end=NULL,excerpt_removed=1
  WHERE reply_id IN (
    SELECT input.reply_id FROM retrieval_chunk AS chunk
    JOIN ask_reply_retrieval_input AS input ON input.chunk_id=chunk.id
    JOIN ask_reply AS reply ON reply.id=input.reply_id
    WHERE chunk.note_id=new.id AND reply.state IN ('waiting','writing')
      AND NOT EXISTS (SELECT 1 FROM ask_step WHERE ask_step.reply_id = reply.id AND ask_step.state = 'running')
  );
  UPDATE ask_reply SET text='',state='stopped',meeting_inputs_erased=1
  WHERE state IN ('waiting','writing') AND id IN (
    SELECT input.reply_id FROM retrieval_chunk AS chunk
    JOIN ask_reply_retrieval_input AS input ON input.chunk_id=chunk.id WHERE chunk.note_id=new.id
  ) AND NOT EXISTS (SELECT 1 FROM ask_step WHERE ask_step.reply_id = ask_reply.id AND ask_step.state = 'running');
END;
