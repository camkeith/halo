-- Keep every admitted passage, including passages the reply did not cite.
CREATE TABLE ask_reply_retrieval_input (
  reply_id TEXT NOT NULL REFERENCES ask_reply(id) ON DELETE CASCADE,
  chunk_id INTEGER NOT NULL REFERENCES retrieval_chunk(id) ON DELETE CASCADE,
  PRIMARY KEY(reply_id,chunk_id)
) WITHOUT ROWID;
CREATE INDEX ask_retrieval_input_chunk ON ask_reply_retrieval_input(chunk_id,reply_id);

-- The numbered quote lives in ask_source. The binding stores only the chunk,
-- the selected in-chunk span offsets, and the original folder scope.
CREATE TABLE ask_retrieval_citation (
  reply_id TEXT NOT NULL,
  number INTEGER NOT NULL CHECK(number>0),
  chunk_id INTEGER NOT NULL,
  span_offsets TEXT NOT NULL,
  folder_scope TEXT,
  PRIMARY KEY(reply_id,number),
  FOREIGN KEY(reply_id,chunk_id) REFERENCES ask_reply_retrieval_input(reply_id,chunk_id) ON DELETE CASCADE
) WITHOUT ROWID;
CREATE INDEX ask_retrieval_citation_chunk ON ask_retrieval_citation(chunk_id,reply_id,number);

-- The existing erasure bit also fences indexed inputs. Ask already watches it
-- to drop live previews and stops every later write of generated text.
CREATE TRIGGER ask_retrieval_chunk_deleted BEFORE DELETE ON retrieval_chunk BEGIN
  UPDATE ask_reply SET text='',state='stopped',meeting_inputs_erased=1
  WHERE meeting_inputs_erased=0 AND id IN (
    SELECT reply_id FROM ask_reply_retrieval_input WHERE chunk_id=old.id
  );
  UPDATE ask_source
  SET excerpt=NULL,title=NULL,item_date=NULL,span_start=NULL,span_end=NULL,excerpt_removed=1
  WHERE (reply_id,number) IN (
    SELECT reply_id,number FROM ask_retrieval_citation WHERE chunk_id=old.id
  );
END;

-- A note edit or scope change can retire a running answer before its evidence
-- is purged. Settled answers can still cite the exact retained note revision.
CREATE TRIGGER ask_retrieval_note_changed AFTER UPDATE OF retrieval_revision ON note
WHEN old.retrieval_revision <> new.retrieval_revision BEGIN
  UPDATE ask_source
  SET excerpt=NULL,title=NULL,item_date=NULL,span_start=NULL,span_end=NULL,excerpt_removed=1
  WHERE reply_id IN (
    SELECT input.reply_id FROM retrieval_chunk AS chunk
    JOIN ask_reply_retrieval_input AS input ON input.chunk_id=chunk.id
    JOIN ask_reply AS reply ON reply.id=input.reply_id
    WHERE chunk.note_id=new.id AND reply.state IN ('waiting','writing')
  );
  UPDATE ask_reply SET text='',state='stopped',meeting_inputs_erased=1
  WHERE state IN ('waiting','writing') AND id IN (
    SELECT input.reply_id FROM retrieval_chunk AS chunk
    JOIN ask_reply_retrieval_input AS input ON input.chunk_id=chunk.id WHERE chunk.note_id=new.id
  );
END;
