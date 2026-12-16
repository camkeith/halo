-- speech timing
ALTER TABLE dictation ADD COLUMN speech_ms INTEGER;
ALTER TABLE dictation ADD COLUMN word_count INTEGER;
ALTER TABLE dictation ADD COLUMN tz_offset_min INTEGER;
ALTER TABLE dictation ADD COLUMN previous_speech_ms INTEGER;
ALTER TABLE dictation ADD COLUMN previous_word_count INTEGER;
