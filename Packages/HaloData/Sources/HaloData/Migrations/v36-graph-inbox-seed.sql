-- Review work follows the same guarded, 32-note seed pages on upgrade.
INSERT INTO graph_note_seed(id) VALUES (1)
ON CONFLICT(id) DO UPDATE SET after_id='';
