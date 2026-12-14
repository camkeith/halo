# Design: add-transcript-player

## Context

Sources: the owner request of 2026-12-13 (proposal.md), the lead decisions for this run (speeds, colors, privacy, Reduce Motion, keyboard, expired audio, Part A and Part B scope, word timing without a migration), the brief `halo-notes/briefs/add-meeting-replay.txt` with its magic items MG-29, MG-36, MG-37, MG-38 and P-08, the common rules (TRANSCRIPTS ARE VERBATIM, QUIET MOTION, MAGIC, CLOCK TIMES, HOVER STATES, ICONS AND LABELS, CLEAN COMPOSER and CLEAN CHAT for the no-outline rule, INTUITIVE, NO TRUNCATION, POPOVERS BUILT OUT), DESIGN.md (Touchstone) and the synthesis (`docs/research/00-synthesis.md`).

Facts read on `develop` at 12488332 and on in-flight branches, 2026-12-13:

- **Replay today** (`App/Dictations/DictationPlayer.swift`, add-dictation-history D8): `LocalStore.readSamples(recordingID:)` decrypts the whole recording into `[Float]` (16 kHz mono Float32 frames for dictations), one `AVAudioPCMBuffer`, an `AVAudioPlayerNode` on an `AVAudioEngine` connected to the main mixer. Position polled at 10 Hz from `playerTime(forNodeTime:)`. Play or Pause is a secondary button in the detail footer (`DictationDetailView.actionButtons`) labelled "Play dictation" with "0:04 / 0:12" and the accessibility value "4 seconds of 12" (`DictationsViewState.play`). Stops on selection change, window close and the history sink's `willCapture`. No seek, no speed, no zeroing of buffers.
- **The detail** is an AppKit `NSScrollView` (the column's only scroll view) whose flipped stack holds a hosted SwiftUI header, the TextKit 2 reading `NSTextView` (SF Pro 15/22, ink, selectable, not editable) and a hosted footer (fix-main-window-chrome D3, add-dictation-history D10). Replacement markers draw a 1 pt dotted ink-3 underline (add-personalization D10). D10 says nothing acts while the reading text has focus, where Space pages.
- **Shown text** is `corrected_text ?? (ai_edit_undone ? raw_text : cleaned_text)` (`DictationDetailInput.shownText`, add-personalization D23). Raw text keeps dictionary spellings (snap runs before history stores raw); cleaned text has fillers removed, punctuation, casing, number formatting and snippet expansions.
- **Token timings** (add-speech-timing design, Context, verified on FluidAudio 0.18.5): `AsrManager.transcribe` (batch up to 15 s, `ChunkProcessor` beyond) returns `tokenTimings` with TDT durations; FluidAudio's public `buildWordTimings(from:)` (`AsrTypes.swift` line 240) groups SentencePiece tokens into `WordTiming(word, startTime, endTime)`. The sliding window's updates have no durations (end is the next token's start). Apple `SpeechTranscriber` with `attributeOptions: [.audioTimeRange]` gives every word a range, but ranges are contiguous and a pause is absorbed into the following word (add-speech-timing spike); `AppleSpeechBackend` uses `preset: .transcription` today and asks for no ranges.
- **Meetings** (`origin/codex/meeting-capture-resume`, draft PR #49): `transcript_segment` (meeting, track `me` or `others`, pass `live` or `final`, `start_ms`, `end_ms`, `text`, taint, gated), `recording.track` and `recording.start_offset_ms`, retention per track (Others 7 days, Me 30 days). HaloML has `TimedWord` and `ParakeetRunner.transcribeWords` (word times from `buildWordTimings`, audio under 1 s padded with silence), used by both meeting passes, but word times are not stored. `MeetingView` is SwiftUI: a `ScrollView` with a `LazyVStack` of rows (64 pt timestamp gutter in Martian Mono 11 ink-3, 96 pt speaker gutter, SF Pro 14/20 text, Me in ink and Others in ink-2), "Jump to live" as a `.glass` button over the bottom edge.
- **Schema**: `dictation` has text and numeric columns only; `recording` holds the audio file pointer and `audio_expires_at` and is deleted when audio expires, so no deletion date survives. In-flight migrations: `v6-meeting-capture`, `v6-ask` (renumbered by the lead), `v7-notes-editor`, `v8-speech-timing` (adds `speech_ms`, `word_count`, `tz_offset_min`, `previous_*` numbers), `v10` and `v11` on `group-dictations-by-field`, `v12-trash`. The lead fixed the order through `v8-speech-timing` and reserved `v9` to `v11` for wave 2.
- **History sessions**: `SpeechSessionKind.history` has one slot in the service; `beginSession` cancels the previous session of the same kind. `DictationRetry` (App actor) runs every history pass one at a time (Retry, Transcribe, recovery). The service schedules them as `AneJobKind.historyPass` at `.utility`, after dictation finals and always-on live (add-dictation-history D9).
- **DESIGN.md** says "No waveform bars anywhere" (Live mark) and "Don't show waveform bars" (Don'ts). Both were written for the live listening states, where the mark is the meter. Motion tokens: `quick` 140, `drawOn` 220, `snap` 220, `reduceMotionFade` 120, `lead` 60 ms; curves easeOut and easeInOut. Inks: ink #141816 / #e6ebe8, ink-2 #474d4a / #acb3af, ink-3 #5b625f / #8c928f; sunken #dee3e1 / #202522.
- **Shortcuts**: `LibraryShortcuts` reserves ⌘← and ⌘→ for add-time-views, ⌘J for add-agent, ⌥⌘P and ⌥⌘B for add-meeting-capture, ⌘[ for Back.

## Goals and non-goals

Goals: one player that dictations use now and meetings use next; words that follow the voice in whatever text is shown; standard speeds with pitch kept; keyboard, VoiceOver and Reduce Motion complete; no plaintext audio on disk and nothing new persisted for dictations; no migration.

Non-goals: stored word timings, audio editing or export, waveform zoom, chapters and bookmarks, notch or bar states, the Ask chat surfaces.

## Decisions

### D1. Two parts, one player

Part A builds the shared pieces and wires the Dictations detail on `develop`. Part B wires the meeting page after PR #49 merges and is fully specified here (section "Part B") with its tasks left unchecked (lead scope). The player is split the way the rest of Halo is (HaloUI rule: views take value state and closures): HaloUI `TranscriptPlayerView` draws and reports intents; the app's `TranscriptPlayer` owns audio, time and the word timeline; HaloCore holds the pure parts (alignment, speeds, envelope, ruler) so `make test-core` covers them.

### D2. Speeds

`PlaybackSpeed` (HaloCore) is the ordered set 0.5, 0.75, 1, 1.25, 1.5, 1.75, 2 and 3 (lead decision). It is the set Apple Podcasts, YouTube and most podcast players converge on (0.5 to 2 in quarter steps), plus 3x for skimming long recordings. 5x is not offered: no mainstream player offers it as a standard step and speech at five times is not intelligible with a time-stretch (lead decision). `[` steps down and `]` steps up, clamped at the ends (no wrap). Labels use the locale's decimal separator and the multiplication sign: "1.5×" in en_US, "1,5×" in de_DE (`FloatingPointFormatStyle`), and VoiceOver reads "1.5 times". The rate is applied through `AVAudioUnitTimePitch.rate` with `pitch` 0, so voices keep their pitch (D8).

The speed is remembered per kind (`dictation`, `meeting`) as a plain setting in the app's defaults domain (`player.speed.dictation`, `player.speed.meeting`), beside the view-mode memory (`library.mode.<section>`); it is a control state, not content, so the lead allows a plain setting, and it gets no Settings row (like view modes). Reset Settings clears it. Default 1x.

### D3. Word times come from an on-demand timing pass, not from storage

Word times are never persisted for dictations. When a dictation's detail opens with readable audio and transcribed text, the app runs one **timing pass**: a `history` session over the already-decrypted samples with `wordTimes: true`, which returns words with start and end milliseconds. The result is aligned to the shown text (D5) and kept in memory (D6).

Why not store them: no existing column fits (the `dictation` columns are text and numbers; reusing `previous_text` or the FTS-indexed text columns for JSON would corrupt history and search), the lead fixed the migration order and reserved the next numbers, and a pass is expected to be cheap: it is the same batch decode a dictation's final pass runs (the measured end-to-end dictation latency was p50 93.5 ms, add-dictation), at `historyPass` priority, and replay already reads and decrypts the audio. The opt-in test in task A9.3 measures it; the budget is 1 s for 60 s of audio. Why not carry the live dictation's own token times: that changes the dictation hot path and its XPC reply for every dictation to serve the rare replay, and add-speech-timing already edits that path (Integration).

Recomputing also keeps the timeline right when the stored text changes: Retry with another engine, Undo AI Edit, Correct… and a replacement's Undo change the shown text but not the audio, so the cached words are realigned (pure, D5) and no pass reruns.

### D4. The timing pass in the speech service

- **Contract (HaloCore).** `TranscriptWord { text, startMilliseconds, endMilliseconds }` (Codable, Sendable). `SpeechSessionRequest.wordTimes: Bool` (default false, `decodeIfPresent`) and `Transcript.words: [TranscriptWord]?` (nil unless asked, `decodeIfPresent`). Older payloads decode unchanged.
- **Only on `history` sessions.** The service ignores `wordTimes` on `dictation` and `alwaysOn` sessions, so the dictation path, its reply and its latency do not change (a test pins that a dictation session with `wordTimes: true` replies with `words == nil` and runs the unchanged code).
- **Engine.** For the dictation's language: Parakeet Ultra when it can serve the language and is ready; else Parakeet TDT v2 for English; else Apple Speech for a language it serves, with `attributeOptions: [.audioTimeRange]`. The stored text's engine does not matter: the pass times the audio, and alignment absorbs word differences. With none ready the pass fails with `noEngine` and the player shows no word highlighting (D7).
- **Parakeet path.** One full-buffer `AsrManager.transcribe` (batch, or `ChunkProcessor` past 15 s, both with TDT durations, so word ends are real) on a fresh decoder state, then `buildWordTimings(from:)` mapped to milliseconds (`Int((t * 1000).rounded())`). Audio under 1 s is padded with silence to 1 s (as `transcribeWords` on the meeting branch does). Never the sliding window (its ends are the next onset, Context). No CTC boosting, no cleanup, no language detection.
- **Apple path.** Ranges are contiguous and absorb pauses (Context), so a word after a pause would light early. The pass shortens any Apple word longer than 1.2 s to its last 1.2 s (`appleMaxWordMilliseconds`), which moves the absorbed pause back out of the word; this is a heuristic, recorded as such, and only Japanese and Chinese dictations (or a Mac with no Parakeet model) take it.
- **Scheduling.** `historyPass` priority, so a dictation final never waits behind more than the one job already running (add-dictation-history D9). Logs `history timing engine=<id> ms=<n> ok=1` or `ok=0 reason=<code>`, and a `wordTiming` signpost in category `latency`; never the text, the word count or any length (CLAUDE.md section 8).

### D5. Alignment: the shown text is what lights (raw, cleaned, corrected, snippets, Undo AI Edit)

`WordTimeline` (HaloCore, pure) maps timed words onto the shown text:

1. **Tokens.** The shown text is split into word tokens with `NLTokenizer(unit: .word)` set to the dictation's language (NaturalLanguage is allowed in HaloCore, add-speech-timing D5), each with its UTF-16 range (the reading `NSTextView`'s ranges). Each timed word is tokenized the same way; when it splits, its span is divided by character share. Keys are folded for comparison: case, diacritics and width insensitive, apostrophe variants unified, surrounding punctuation dropped.
2. **Anchors.** The two key sequences are diffed with Swift's `CollectionDifference` (Myers, O((N + M) D)); tokens left in common are anchors and take the timed word's start and end.
3. **Gaps.** Between consecutive anchors, shown tokens with no match take times from the recognized tokens removed in the same gap (a substitution: a dictionary snap, "twenty five" written "25", a corrected word), spread over that span by character share; if the gap has no recognized tokens (cleanup inserted words, which it rarely does), they share the silence between the anchors. Recognized tokens with no shown counterpart (fillers and false starts cleanup removed) simply pass: no shown word is current while they play, and the played prefix stays where it was.
4. **Snippets.** A snippet expansion replaces its spoken trigger, so the expansion's words fall in the trigger's gap and light across the time the trigger was spoken. A long expansion therefore lights quickly; that is the honest mapping (it is what was said).
5. **Guarantees.** Entry starts never decrease, every end is at least its start, every entry lies inside the audio. **Coverage** is anchored shown tokens over shown tokens. A timeline with coverage under 0.5 is not drawn (the text stays plain ink, D7), because a mostly interpolated highlight would claim timing Halo does not have (MAGIC, honest).
6. **Lookup.** `index(at:)` is a binary search over starts. The current word is the last entry whose start is at or before the position, while the position is before its end plus 300 ms (so short gaps between words do not flicker); during a longer pause no word is current.

Mapping rules, stated explicitly (lead request): the timeline always maps to the text the detail shows now. Cleaned text (default): aligned as above, fillers skipped. Undo AI Edit (raw shown): realigned to the raw text, so fillers light too. Corrected text: realigned; words the user typed take the times of the words they replaced (gap rule). Dictionary and CTC replacements: substitutions in the gap rule, the dotted marker stays. Snippets: rule 4. Retry, Transcribe and Restore Previous Transcript: the new text is realigned to the same cached words. Untranscribed dictations have no text and no timeline; they play with the waveform only.

Budget: 2,000 shown tokens with 10 percent edits align in 20 ms or less on the M4 Max (`timingBudget()`, task A2.2); alignment runs off the main actor and only on load or when the shown text changes.

### D6. Timing cache in memory only

`WordTimingCache` (App, `@MainActor`) keeps the words of up to 64 dictations, keyed by dictation id and recording id, least recently used out first. It is cleared at quit, when the library locks or closes, on a memory-pressure warning, and per entry when that dictation is deleted or its audio is removed. It holds the recognized words (text and times), which are no more sensitive than the transcript text the detail already holds in memory; it is never written, logged or sent anywhere but back from the service.

The pass runs through `DictationRetry`'s one queue, because the service has one `history` slot and a second `beginSession` of that kind would cancel the first (Context): a Retry the user presses waits at most for one timing pass. A pass is started when a detail opens (after its samples are read), at most once per dictation per cache lifetime, never while a dictation is capturing (it waits for the session to settle), and a queued pass for a dictation that is no longer shown is dropped before it starts. A pass already running finishes and fills the cache.

### D7. Player availability and states

The player row is present for every dictation with a recording row. Its states:

- **Loading**: samples are being read; the row keeps its full height and shows a flat 1 pt centerline in `border` after 300 ms (no skeleton shimmer, no layout jump).
- **Ready**: envelope drawn (D10); Play enabled. Text highlighting appears when the timeline is ready and usable; until then, and when the pass fails, is unusable or has no engine, the text stays plain ink and the player works as a player. No message: an untimed transcript is complete and readable, so saying so would be noise; the hover read-out shows only the time (D10).
- **Audio removed by retention**: no player; one line in its place, caption ink-2 with the info glyph, "Audio removed on December 8, after 7 days. The transcript stays." (`deletedAfter`), or "Audio removed after transcription on December 1. The transcript stays." (`untilTranscribed`). The date is `createdAt` plus the audio window from the current settings (or `createdAt` for until-transcribed), formatted with `Date.FormatStyle` month and day (year added when not this year). The store keeps no deletion date (Context) and no migration is added to keep one; when the owner shortened the window later, the actual removal happened at that change, on or after the date shown (risk R5).
- **Unreadable**: no player; the existing "Audio can't be read." line.
- **Untranscribed**: the player plays; the existing notice and Transcribe stay.

The footer's old Play or Pause button is removed (the player replaces it; Play stays in the row context menu and the Dictations list's Space).

### D8. Audio engine, seeking and speed

`TranscriptPlayer` (App, `@MainActor @Observable`, one instance app-wide, replacing `DictationPlayer`) drives a `TranscriptAudioOutput` (protocol; tests inject a recorder). The live output graph is `AVAudioPlayerNode` → `AVAudioUnitTimePitch` (`rate` from D2, `pitch` 0) → main mixer, so the engine converts 16 kHz mono to the device rate once.

- **Seek** stops the node, schedules the segment from the target frame to the end (`scheduleSegment`), and plays again if it was playing. Each schedule carries a generation; a completion from an older segment does nothing.
- **Position** is `segmentStartFrame + playerTime.sampleTime` over the source sample rate: the player node counts source frames, before the time pitch, so position is in recording time at any speed. The time pitch unit's processing latency (tens of milliseconds) is subtracted when it reports one (`AVAudioUnit.latency`); risk R2 covers drift.
- **Speed** changes set `rate` live, with no reschedule and no gap.
- **End**: at the end the player returns to the start, paused, with the tint off (Voice Memos behavior), so the next Play plays from the start.
- **Pause** pauses the node and the engine (`AVAudioEngine.pause()`), releasing the output device while paused.
- **Interruptions**: a dictation about to capture (`willCapture`) now **pauses** and keeps the position (was stop), so the owner can resume after dictating; no audio ever plays during capture (unchanged guarantee). An output configuration change (`AVAudioEngineConfigurationChange`, headphones unplugged) pauses and keeps the position. System sleep pauses. A detail change, window close, library lock, delete of the dictation or removal of its audio unloads (D9).
- **One at a time**: starting any player stops any other (Part B's meeting player uses the same instance).

### D9. Decrypted audio stays in memory and is zeroed

The samples are read and decrypted when the detail opens (not only on Play), because the waveform must show before playing; they stay in memory while that detail is shown so Play starts at once. On unload the app overwrites everything it owns with zeros before releasing it: the samples array (`withUnsafeMutableBufferPointer`), the `AVAudioPCMBuffer` channel data, and the `Data` chunks it built to send the timing pass over XPC. Copies inside AVFoundation's render path and XPC's transport are not reachable from the app; that limit is stated, not hidden. Nothing is written to disk: no `AVAudioFile`, no temporary file, no cache file (add-dictation-history D8 and its "No plaintext audio on disk" requirement still hold). The envelope (D10) is derived data held in memory only.

Memory: dictation audio is 64 KB per second as Float32, so a 10 minute hands-free dictation holds about 38 MB while its detail is open, as replay already does on Play. Part B's frame-range reader (B9) replaces whole-buffer reads for long recordings.

### D10. The waveform, the ruler and the hover read-out

- **Envelope, not bars.** The recording is reduced once to 100 peak values per second (maximum absolute sample per 10 ms window, `WaveformEnvelope`, HaloCore), then to one value per 2 pt column of the current width. Heights map amplitude through decibels (`(20 log10(a) + 50) / 50`, clamped to 0 to 1, minimum 1 pt), mirrored around a centerline and joined by quadratic curves into one filled contour. It is a picture of a recording, not a meter: no bars, no live motion, never gold. DESIGN.md is amended to say so (D15).
- **Colors.** Unplayed contour ink-3, played contour ink (both pass 3:1 as graphics on ground in light and dark); the played tint is a mask whose right edge is the playhead. Playhead: a 1.5 pt ink line 4 pt taller than the contour. Hover line: 1 pt `border`. Nothing is gold (gold is listening and provenance only).
- **Size.** Contour 36 pt tall for dictations, ruler 16 pt under it.
- **Ruler.** Ticks and labels under the contour (`TimeRuler`, HaloCore): the step is the smallest of 1, 2, 5, 10, 15, 30 s, 1, 2, 5, 10, 15, 30 min and 1 h whose labels are at least 48 pt apart; minor ticks at a fifth or half of the step when at least 8 pt apart. Major ticks 6 pt, minor 4 pt, in `border`; labels Martian Mono 11 in ink-3, elapsed time `m:ss` (or `h:mm:ss` from one hour), never a clock time (CLOCK TIMES: positions inside a recording stay durations). The last label is dropped when it would sit within 24 pt of the end.
- **Draw-in.** When an envelope first appears, the contour and the ruler are revealed together by a left-to-right mask sweep over `drawOn` (220 ms, easeOut): the timeline draws in (QUIET MOTION). Once per load, never on resize or update. Reduce Motion: a 120 ms fade.
- **Playhead motion.** While playing, a display link (`NSView.displayLink(target:selector:)`) moves the playhead and the mask, interpolating between the 10 Hz position polls (`displayed = polled + elapsed × rate`, never stepping backwards by less than 50 ms to avoid jitter). It runs only while playing and the window is visible, and drives Core Animation layers directly (no SwiftUI re-render per frame; DESIGN.md measured `TimelineView` plus `Canvas` at about 10 percent CPU for the live mark). Reduce Motion: no display link; the playhead and mask move in 250 ms steps with actions disabled.
- **Hover read-out (MG-36).** Over the contour the pointer shows the hover line and, above the contour, a small label on `surface` with the popover shadow and no stroke: the elapsed time and up to six words spoken there ("0:07 · and then we send the"), or the time alone when untimed. The lookup is a binary search (under 1 ms). It fades in over `quick` (140 ms), and is instant under Reduce Motion.
- **Click and drag.** Click seeks; drag scrubs (audio pauses during the drag and resumes at release if it was playing).

### D11. Player anatomy and controls

One row, leading-aligned in the 680 pt measure, between the header and the reading text: Play or Pause, then the contour with the ruler under it (fills the width), then the position "0:04 / 0:12" (Martian Mono 11, ink-2, tabular digits), then the speed.

- **Play or Pause**: a 28 pt circle, graphite fill, on-graphite `play.fill` or `pause.fill`, hover graphite-hover, pressed graphite-pressed, the DESIGN.md focus ring; tooltip "Play (Space). Click any word to start there." and "Pause (Space)"; labels "Play dictation" and "Pause dictation" (existing copy).
- **Speed**: a bare text button "1×" in Martian Mono 11 ink-2, no stroke, with a soft rounded `sunken` hover fill fading in over about 120 ms and the pointing-hand cursor (HOVER STATES, CLEAN rule); pressed control-pressed; Reduce Motion instant. It opens a menu of the eight speeds with a checkmark on the current one; tooltip "Playback speed ([ and ])".
- **Sticky.** The row scrolls with the header until its top reaches the top of the visible area under the toolbar, then stays there on a `ground` fill while the text scrolls under it; no rule line, no shadow, no band (fix-main-window-chrome D2 and D3: the detail keeps one scroll view; the row is a subview of the document view repositioned on scroll, not a second scroll view or a titlebar trick).
- **Jump to Playing**: a `.glass` button centered over the bottom edge (as meeting capture's Jump to live), shown only while playing with following off (D12).
- Symbols come from one HaloUI `PlayerSymbols` table (ICONS AND LABELS: one symbol per concept; player controls icon only with tooltip and accessibility label).

### D12. The reading text follows playback

- **Engaged state.** Highlighting is on while playing, and while paused at a position after the start; at rest (never played, or back at the start after the end) the text is plain ink and no word is filled, so reading is unchanged.
- **Colors.** Played words (up to and including the current word) ink; unplayed words ink-2 (lead: secondary ink; 6.66:1 or better on ground). Changed through TextKit 2 rendering attributes on the delta range only (`NSTextLayoutManager.setRenderingAttributes`), never by editing the text storage, so selection, markers and accessibility text are untouched; the switch is instant.
- **Current word.** A soft rounded fill in `sunken` (radius 4, 2 pt horizontal padding) drawn behind the glyphs of the current word, its frame from `enumerateTextSegments`. It glides from word to word over `quick` (140 ms, easeInOut) and disappears during a pause in speech. Never gold, never an outline. Increase Contrast adds a 1.5 pt ink underline under the current word, because the fill alone is a low-contrast step on ground (accessibility over the no-outline rule, open question 2). Reduce Motion: the fill jumps.
- **Following.** While playing, when the current word's line leaves the band from 24 pt below the sticky player to 64 pt above the visible bottom, the view scrolls so that line sits a third of the way down the visible text area, over `snap` (220 ms, easeInOut), instant under Reduce Motion. A user scroll (wheel, trackpad, scroller, page keys) while playing turns following off and shows Jump to Playing; Jump to Playing, any seek and Play from Here turn it on again.
- **Click a word** (a click without drag on a timed word, no modifier) seeks to its start: playing continues from there, a paused or idle player moves its playhead there and engages, and Space plays from it. Double-click and drag still select (the seek on the first click is harmless). The word's context menu adds **Play from Here** at the top. Untimed text keeps normal click behavior.
- Replacement markers, text selection (the system color) and Correct… work as before during playback.

### D13. Keyboard, menu and focus

- **Controls menu** (new top-level menu between View and Window, as media apps have): Play or Pause (Space), Skip Back 5 Seconds (⌥⌘←), Skip Forward 5 Seconds (⌥⌘→), then Slower (`[`) and Faster (`]`), then Jump to Playing (no chord). Each item is enabled only when the main window is key, a playable dictation is shown or selected, and the first responder is the Dictations list, the reading text, the detail's scroll view or a player control. A disabled item does not take the key, so Space presses a focused button or types in a field as macOS does. The chords are added to `LibraryShortcuts` (owner `add-transcript-player`) and checked by `ShortcutCollisionTests`; ⌘← and ⌘→ are add-time-views', so the skips use ⌥⌘.
- **Space in the reading text** now plays or pauses (amends add-dictation-history D10, which let Space page there): clicking a word focuses the text, and Space must then pause. Page Down and fn-↓ still page.
- **Focused contour** (a focusable control in the Tab order): ← and → seek 5 s, ⌥← and ⌥→ go to the previous or next word when timed, Home and End go to the start and end, Space plays or pauses.
- The Dictations list keeps Space to play or pause the selected row (add-dictation-history D10).

### D14. VoiceOver

The row is a group "Playback". Play or Pause keeps its verb labels and the value "4 seconds of 12". The contour is an adjustable element "Playback position" with the value "4 seconds of 12 seconds" (whole seconds, so it changes once a second while playing), increment and decrement 5 s. The speed is "Playback speed", value "1.5 times". Jump to Playing is a button. Nothing is announced per word (it would flood); the reading text is read as text. The removed-audio line is read as text. Hint on the contour: "Adjust to move through the recording."

### D15. DESIGN.md amendment

DESIGN.md's "no waveform bars" lines are amended: the live states still show no waveform (the mark is the meter); a recorded-audio envelope is allowed in the transcript player only, as a filled contour (never bars), ink-3 unplayed and ink played, never gold and never animated except the playhead, the played mask and the one draw-in. A new "Transcript player" subsection records D10 to D12 (anatomy, colors, motion and their tokens, Reduce Motion, Increase Contrast), and the Decisions Log gets a 2026-12-13 entry citing the owner request. The owner's request postdates and narrows the old rule (it was about the live meter), so the change does not break Touchstone's intent: gold stays listening and provenance only.

### D16. Energy and performance

No timers or display links while paused or idle; the display link only while playing and visible; the envelope is computed once per load off the main actor (about 10 ms for 10 minutes of audio, a single pass); the timing pass once per dictation per cache lifetime at `historyPass` priority; alignment only on load or text change. Budgets checked in tasks: envelope of 10 minutes under 50 ms, alignment of 2,000 tokens under 20 ms, word lookup under 1 ms, timing pass for 60 s of audio under 1 s on the M4 Max (opt-in real-model test). Playback CPU at 1x and 3x is recorded with the display link running (target: at or below the live mark's measured 1 to 2 percent).

### D17. Snapshots and fixtures

New whole-window entries in light and dark from `DictationsFixtures` with a synthetic envelope and a synthetic timeline (generated in code; no audio file, no `say` audio committed): at rest; playing mid-way with following on; paused with a current word; untimed (plain text, player only); loading after 300 ms; audio removed (both copies); untranscribed with player; speed menu open; hover read-out; Jump to Playing; Increase Contrast; Reduce Motion still; a long dictation scrolled with the sticky player. Each is checked for truncation (NO TRUNCATION) and for outlines on bare controls.

## Part B: meeting replay (specified, built after add-meeting-capture merges)

### B1. Placement

On the meeting page the player is a bar docked at the bottom of the page (over the scroll view's bottom safe area, a `safeAreaInset` row on `ground` with no rule line), because a meeting transcript is long and the header scrolls away; the dictation detail keeps its sticky top row (D11). It appears when the meeting is `done`, `interrupted` or `failed` with audio on either track; a live meeting shows no player (its page follows the live edge).

### B2. Two lanes

The contour becomes two lanes, Me above and Others below, each with its own envelope from its own track aligned by `recording.start_offset_ms`. Played, Me is ink and Others ink-2, so "me versus them" reads without color as in the transcript (DESIGN.md Transcript); unplayed, both lanes are ink-3 and the lanes are told apart by position and their labels ("Me", "Others", caption ink-2 in the leading gutter). Contour height 24 pt per lane, ruler under both.

### B3. Controls

Play or Pause, Back 15 s (`gobackward.15`), Forward 30 s (`goforward.30`), speed (D2, remembered as `meeting`), Skip Silences, and a Volume control whose popover holds two sliders, Me and Others (0 to 100 percent, default 100, kept for the session). Two player nodes (one per track) feed a submixer and one time pitch, so both tracks stay in step at any speed.

### B4. Skip Silences shows its work (P-08)

Silence is any stretch of 2 s or more with no transcript segment on either track. With Skip Silences on, playback jumps over each stretch, keeping 0.5 s on each side. The toggle's label says what it saves: "Skip Silences · saves 6 min" (computed from the segments, rounded to the minute, "under 1 min" below). It is computed from stored segments, so it needs no VAD storage.

### B5. The transcript follows

Segment rows follow playback like D12: the playing segment's row is engaged; within it, words light from a per-segment timing pass (D4 on that segment's audio slice, 200 ms padding on each side, track-relative times), aligned to the segment text with D5 and cached in memory by segment id. Passes run lazily for the playing segment and the next two. Without word times the whole playing segment is ink and the rest ink-2 at segment granularity. Me words played are ink and unplayed ink-2; Others played ink-2 and unplayed ink-3 (the verbatim transcript keeps its speaker inks; TRANSCRIPTS ARE VERBATIM: nothing is rewritten for display). Following and Jump to Playing behave as D12, using the page's `ScrollPosition`.

### B6. Seeking

Click any word or a row's timestamp to seek (D12 rules); Play from Here in the row's context menu; a search hit in the page plays from 2 s before its span when the user chooses Play from Here; `play(span:)` is the entry point later callers (citations, action items, Ask) use: it opens the meeting, seeks to 2 s before the span and underlines the span's words in ink as they play (MG-37). R replays the current segment (pressing it again within 1 s goes to the one before); with a text selection, Loop Selection (⌥⌘L, menu and context menu) repeats its span until Esc or a seek outside it (MG-29).

### B7. Resume (MG-37)

The last position of each meeting is kept in the encrypted store, never UserDefaults, written on pause, unload and every 10 s of playback. Reopening a meeting with a position between 30 s from the start and 30 s from the end shows "Resume at 34:12" in the bar; Play resumes there. This needs one nullable column on `meeting` (`playback_ms`), added by Part B's own migration file, whose number the lead assigns when Part B starts (open question 1). If the lead declines the column, Part B keeps the position in memory for the app session only and the button appears only within that session.

### B8. Media keys and Now Playing (MG-38)

While Halo holds playback, `MPRemoteCommandCenter` handles play, pause, toggle, skip back 15 s and forward 30 s and change playback position; Now Playing shows the generic title "Halo replay" and the duration, unless Settings › Meetings "Show meeting titles in Now Playing" (off by default, a row shipped with Part B) is on. The commands are removed when playback unloads. Dictations do not register media commands.

### B9. Long recordings

Meeting audio is never decrypted whole. Part B adds a frame index to the store's reader (one pass over frame headers, kept in memory) and `readSamples(recordingID:frames:)`; the player decrypts about 10 s ahead of the playhead into a ring of buffers and zeroes each buffer when it is played or dropped. The envelope is built by one streaming pass that decrypts a chunk, reduces it to peaks and zeroes it. Both 16-bit and 32-bit float frames are read (AUDIO STORAGE FORMAT).

### B10. Expired tracks

Retention differs by track (Others 7 days, Me 30 days). With one track gone the player plays the other and its lane shows a flat line, and one line under the bar says "Others' audio removed on December 8, after 7 days. Your track still plays." With both gone the bar is replaced by "Audio removed on December 8. The transcript stays."

### B11. Replay during a recording

Halo's own output is not in the meeting tap (the tap targets the call app's processes, add-meeting-capture), so replay during another meeting's recording is allowed; replay through speakers during any capture would reach the microphone, so playback pauses when a dictation or a meeting starts capturing, as D8.

### B12. Snapshots

Meeting page entries with the bar at rest, playing with the engaged segment and words, Skip Silences on, Volume popover, Resume, one track expired, both expired, Jump to Playing, loop active, light and dark.

## Risks

- **R1. Alignment wrong on heavy edits.** A correction that rewrites most of a dictation leaves few anchors. Mitigation: the 0.5 coverage floor turns highlighting off rather than guessing (D5); tests cover corrected, cleaned, snippet and dictionary cases.
- **R2. Position drift with the time pitch unit.** The player node renders ahead of the time pitch, so the reported position can lead the heard audio by the unit's latency. Mitigation: subtract `AVAudioUnit.latency` when nonzero; the opt-in real-audio test (task A9.4) records the measured lead at 1x and 3x and tunes a fixed offset if needed.
- **R3. The timing pass competes with dictation.** It is a `historyPass` job, so a final waits at most one job (add-dictation-history D9); a pass never starts while a dictation captures. G0 is not required (no background work while dictating), but task A9.5 checks that a dictation started during a timing pass keeps its latency within the dictation budget.
- **R4. Long hands-free dictations hold large buffers.** A one-hour dictation would hold about 230 MB while its detail is open (replay already did on Play). Mitigation: Part B's frame-range reader (B9) is adopted by dictations above 20 minutes when Part B lands; until then the cost is the same as today's replay.
- **R5. The removal date is computed.** After a shortened window the real removal happened later than the date shown (D7). Mitigation: stated here; storing a deletion date needs a migration and is not worth one now (open question 4).
- **R6. Apple word ranges are coarse.** Only Japanese and Chinese (or a Mac without Parakeet) use them; the 1.2 s cap is a heuristic (D4).
- **R7. Space in the reading text changes a shipped behavior.** Mitigation: Page Down and fn-↓ still page; the Controls menu lists Space; the change is recorded against add-dictation-history D10.

## Integration with in-flight changes

- **add-speech-timing (PR #151, `feature/add-speech-timing`).** Both edit `SpeechContract.swift`, `DictationSession.swift` and `ParakeetBackend.swift`. This change adds only optional fields (`wordTimes`, `words`) and a separate full-buffer timed method on the runner; it does not touch `finish()` or the sliding collector. Expected conflicts are adjacent-line merges; the lead resolves. One wording conflict: add-speech-timing's requirement "Transcript carries speech time" says only `speechMilliseconds` crosses XPC for timing, "no token, token time or word list". That holds for dictation and always-on replies, which this change leaves unchanged; the word list crosses only in the reply to a `history` session that asked for it (this change's speech-service requirement), and it carries words the transcript text already exposes (CLAUDE.md: transcript text may cross XPC from the service to the app, never to a log). At merge the lead narrows that sentence to dictation and always-on replies (open question 6).
- **add-meeting-capture (PR #49, `codex/meeting-capture-resume`).** That branch adds HaloML `TimedWord` and `ParakeetRunner.transcribeWords`. If it merges first, Part A's Parakeet timing path calls `transcribeWords` and maps `TimedWord` to `TranscriptWord` instead of adding a second method; if Part A merges first, the meeting branch's merge maps its `TimedWord` onto HaloCore's `TranscriptWord` or keeps both with a one-line mapping. The lead chooses at merge; Part B starts after PR #49 is on `develop`.
- **group-dictations-by-field (`v10`, `v11`).** If the detail becomes a field group, the player attaches per dictation item; the seam is `DictationDetailView`'s player row.
- **add-trash-everywhere (`v12-trash`).** A trashed dictation keeps its audio; Put Back restores replay. The Trash view does not show the player in this change.
- **add-time-views.** Owns ⌘← and ⌘→; the skips use ⌥⌘← and ⌥⌘→ (D13).
- **update-legal-terms.** Dictation audio defaults to 7 days; the removed-audio copy reads the setting, so it follows whichever default is on `develop`.
- **Migrations.** None in Part A. Part B's resume column is the lead's to number (open question 1).

## Open questions

1. Part B resume (B7) needs `meeting.playback_ms`. Which migration number does the lead assign when Part B starts, or should resume stay in memory for the app session?
2. Increase Contrast adds a 1.5 pt ink underline to the current word (D12). Accept it as the accessibility exception to the no-outline rule, or prefer a darker fill?
3. The owner's same message asked for clean in-chat components; that is the Ask changes' work (CLEAN CHAT) and is not in this change. Confirm it is tracked there.
4. Should a later change store a real audio deletion date (R5)?
5. DESIGN.md's waveform amendment (D15): the lead confirms it before implementation (task A1.1).
6. add-speech-timing's "no word list crosses XPC for timing" sentence (Integration): narrow it to dictation and always-on replies at merge, as proposed?

## Review decisions

(Filled during review.)

## Records

(Filled during implementation: pin rechecks, baselines, measured budgets.)

## Snapshot review

(Filled during implementation.)
