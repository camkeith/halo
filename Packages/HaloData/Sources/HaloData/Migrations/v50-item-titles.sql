-- The short titles Halo wrote for items in the library (add-notes-ai D12, D20). Derived: one row stands only while
-- the item's own words and its stored title are the ones the row was written from, so a title a person typed wins at
-- once and no second copy of an old title exists. The table is outside the change journal, so no copy of a
-- dictation's title outlives the dictation.
CREATE TABLE item_title (
  kind TEXT NOT NULL CHECK (kind IN ('dictation', 'meeting', 'chat')),
  item_id TEXT NOT NULL,
  -- Null when the model found none, or when the person removed the title.
  title TEXT,
  -- 1 after Remove Halo's Title: Halo writes no further title for this item.
  removed INTEGER NOT NULL DEFAULT 0 CHECK (removed IN (0, 1)),
  model_id TEXT,
  created_at TEXT NOT NULL,
  PRIMARY KEY (kind, item_id),
  CHECK (removed = 0 OR title IS NULL)
) STRICT, WITHOUT ROWID;

-- A deleted item takes its title along. Trash keeps the row: a trashed item reads the same in the Trash list.
CREATE TRIGGER item_title_dictation_deleted AFTER DELETE ON dictation BEGIN
  DELETE FROM item_title WHERE kind = 'dictation' AND item_id = old.id;
END;

-- The words a title was written from changed, so the title no longer stands. The column list is the one
-- semantic_dictation_changed uses. A removed row stays: it holds no words, and it stops a second title.
CREATE TRIGGER item_title_dictation_changed
AFTER UPDATE OF raw_text, cleaned_text, corrected_text, ai_edit_undone, state ON dictation BEGIN
  DELETE FROM item_title WHERE kind = 'dictation' AND item_id = new.id AND removed = 0;
END;
