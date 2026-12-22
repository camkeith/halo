-- The owner's own questions for scoring retrieval on this Mac (add-context-retrieval O2). A result is a place in a list,
-- and no words of a source are copied here: the evidence is only its id.
CREATE TABLE retrieval_eval_question (
  id TEXT PRIMARY KEY NOT NULL,
  prompt TEXT NOT NULL CHECK (trim(prompt) <> ''),
  created_at TEXT NOT NULL
) STRICT;

CREATE TABLE retrieval_eval_evidence (
  question_id TEXT NOT NULL REFERENCES retrieval_eval_question(id) ON DELETE CASCADE,
  note_id TEXT REFERENCES note(id) ON DELETE CASCADE,
  meeting_id TEXT REFERENCES meeting(id) ON DELETE CASCADE,
  dictation_id TEXT REFERENCES dictation(id) ON DELETE CASCADE,
  CHECK ((note_id IS NOT NULL) + (meeting_id IS NOT NULL) + (dictation_id IS NOT NULL) = 1)
) STRICT;
CREATE INDEX retrieval_eval_evidence_question ON retrieval_eval_evidence(question_id);
CREATE INDEX retrieval_eval_evidence_note ON retrieval_eval_evidence(note_id) WHERE note_id IS NOT NULL;
CREATE INDEX retrieval_eval_evidence_meeting ON retrieval_eval_evidence(meeting_id) WHERE meeting_id IS NOT NULL;
CREATE INDEX retrieval_eval_evidence_dictation ON retrieval_eval_evidence(dictation_id)
  WHERE dictation_id IS NOT NULL;

CREATE TABLE retrieval_eval_result (
  run_id TEXT NOT NULL,
  question_id TEXT NOT NULL REFERENCES retrieval_eval_question(id) ON DELETE CASCADE,
  variant TEXT NOT NULL CHECK (variant IN ('words', 'hybrid')),
  rank INTEGER CHECK (rank > 0), -- the place of the first right passage, NULL when it was not found
  ran_at TEXT NOT NULL,
  PRIMARY KEY (run_id, question_id, variant)
) STRICT;
CREATE INDEX retrieval_eval_result_question ON retrieval_eval_result(question_id);

-- A question can repeat what its evidence says, so it goes with the first piece of it that is erased.
CREATE TRIGGER retrieval_eval_evidence_erased AFTER DELETE ON retrieval_eval_evidence BEGIN
  DELETE FROM retrieval_eval_question WHERE id = old.question_id;
END;
CREATE TRIGGER retrieval_eval_redacted AFTER UPDATE OF redaction_generation ON meeting
WHEN new.redaction_generation <> old.redaction_generation BEGIN
  DELETE FROM retrieval_eval_question
  WHERE id IN (SELECT question_id FROM retrieval_eval_evidence WHERE meeting_id = new.id);
END;
