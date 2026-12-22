-- Two of v47's triggers again, for the tools that move items to Trash and edit notes (add-agent-tools 2.10, 2.11).

-- A card that moves a meeting to Trash which its own answer cited: the citation loses its words, the card finishes, and
-- the answer's other cards go on waiting. An erasure still closes them all: Redact and a purge raise
-- `meeting_inputs_erased` (`ask_step_reply_erased`), and a purge takes the meeting's row. While no card of the answer
-- runs, the owner did the trashing, and a card that waits closes with the citation.
DROP TRIGGER ask_step_source_removed;
CREATE TRIGGER ask_step_source_removed AFTER UPDATE OF excerpt_removed ON ask_source
WHEN new.excerpt_removed = 1 BEGIN
  UPDATE ask_step SET arguments = NULL,
    state = CASE WHEN state IN ('proposed','running') THEN 'declined' ELSE state END
  WHERE reply_id = new.reply_id AND arguments IS NOT NULL
    AND NOT (new.kind = 'meeting' AND EXISTS (SELECT 1 FROM meeting WHERE id = new.item_id)
      AND EXISTS (SELECT 1 FROM ask_step WHERE reply_id = new.reply_id AND state = 'running'));
END;

-- A note's chunk goes only with a purge, a template, or a version written in the same instant as the one after it (or
-- before it, when the clock was set back). With the chunk goes the record that the answer read the note, so a later
-- Delete Now could not find the answer: it ends, also while a step runs. A meeting keeps its own record
-- (`ask_reply_meeting_input`), so the answer that moves it to Trash lives on.
DROP TRIGGER ask_retrieval_chunk_deleted;
CREATE TRIGGER ask_retrieval_chunk_deleted BEFORE DELETE ON retrieval_chunk BEGIN
  UPDATE ask_reply SET text='',state='stopped',meeting_inputs_erased=1
  WHERE meeting_inputs_erased=0 AND id IN (
    SELECT reply_id FROM ask_reply_retrieval_input WHERE chunk_id=old.id
  ) AND NOT (
    old.kind = 'meeting' AND EXISTS (SELECT 1 FROM meeting WHERE id = old.meeting_id)
    AND EXISTS (SELECT 1 FROM ask_step WHERE ask_step.reply_id = ask_reply.id AND ask_step.state = 'running')
  );
  UPDATE ask_source
  SET excerpt=NULL,title=NULL,item_date=NULL,span_start=NULL,span_end=NULL,excerpt_removed=1
  WHERE (reply_id,number) IN (
    SELECT reply_id,number FROM ask_retrieval_citation WHERE chunk_id=old.id
  );
END;
