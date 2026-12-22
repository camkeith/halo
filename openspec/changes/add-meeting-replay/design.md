# Design

Base read: `next-base` at 3b5e97e42. Nothing here was built or run. Line numbers are from that commit.

## What exists

| Part | State |
|---|---|
| Two-track playback, silence skipping, speed, volumes | Done. `App/Player/MeetingPlaybackController.swift`, `MeetingPlaybackQueue.swift`, `MeetingAudioOutput.swift` |
| Docked player bar | Done. `App/Meetings/MeetingReplayBar.swift`, placed by `MeetingItemColumn` in `App/Library/LibraryOwnerViews.swift` |
| Chapter bands, gaps, hover title, click to seek, marks, VoiceOver "Chapter 2 of 7" | Drawn by `WaveformView`. Meetings pass no `segments` and no `marks` |
| Darkening words, current word fill, word click, Play from Here, Space | Done for Dictations in `ReadingTextView` (in `DictationDetailView.swift`) |
| Word times for stored audio | Done for Dictations: `DictationRetry.wordTimes(audio:language:)` and `WordTimeline` |
| Meeting hooks for all of this | Stubs at the end of `MeetingPlaybackController`: `spokenWords`, `readingHighlight` and both `wordStart` return nothing |
| Summary topics with cited times | Done. `MeetingSummaryLine(kind: .topic)` with `heading` and `citations` |

There is no unmerged replay branch. Part A, the bar and the chapter drawing are already in the base. Part B exists only as a specification, so there is nothing to port.

## Decisions

### D1. Meeting rows use `ReadingTextView` when there is audio

SwiftUI `Text` cannot say which word was clicked and cannot draw a fill under one word. `ReadingTextView` does both and is tested. A finished meeting with playable audio draws each row's words in one `ReadingTextView` through a small `NSViewRepresentable`. Live meetings, meetings without audio and snapshots without a reader keep `Text`, so recording is untouched.

The rows stay in the `LazyVStack`. One text view for the whole transcript was considered: it would give selection across lines, but it loses the gutters, the gap rows and the citation wash, and is a rewrite of the page.

### D2. A reader object drives the visible rows directly

The playhead moves 60 times a second. Publishing it through SwiftUI would rebuild every built row. `MeetingReplayReader` (HaloUI, `@MainActor @Observable`) keeps weak references to the row text views now on screen and calls `apply` on the ones that changed. SwiftUI observes four things: whether replay is available, whether it plays, whether the page follows, and the next scroll target. A frame can arrive inside a SwiftUI update (the row refreshes its position in `updateNSView`), so observed values change in the next main-actor turn. `TranscriptPlayerView.onFrame` already reports the position from the display link (every 250 ms under Reduce Motion); `TranscriptPlayerRow` passes it on.

### D3. Word times are made while you listen, and never stored

For the line being spoken and lines starting in the next 20 seconds of audio, Halo reads that stretch of the line's own track, runs the existing timing pass, and aligns the result to the stored words with `WordTimeline`.

- **Why not store them in the final pass.** It needs a service contract change, a migration and a change to the segmenter that `speakers` also changes. Meetings already recorded would have none. Word times are useless without audio, and audio is kept 7 or 30 days by default.
- **Why not time the whole meeting on open.** An hour of two tracks is minutes of work for someone who may play 30 seconds.
- 20 seconds of audio is 6.7 seconds of warning at 3x.
- Lines longer than 60 seconds are not timed and light as a whole. Parakeet's lines end with a sentence or a 1 second pause, so they are short. Apple's engine returns 30 second blocks without word times, and `MeetingSegmenter` ends a line only at `.`, `?` or `!`, so a Japanese or Chinese meeting today can be one line per side. Such a meeting gets playback and, from a summary, chapters, but no useful following. That is a fault of the transcript, not of replay, and is listed under Open.
- A line whose words match the audio by less than half (`WordTimeline.isUsable`) lights as a whole. This happens when your microphone picked up the other side from the speakers.
- A line whose track has expired (the call's audio goes first, after 7 days by default) also lights as a whole while the other track plays.
- Times live in a dictionary in memory and go when the page closes, the transcript changes, or anything is redacted or deleted. Audio copies are zeroed after each pass.
- The passes share the one queue that Retry uses, and the service already puts a dictation ahead of them. Playback stops when a dictation or a meeting starts. Pausing cancels the running pass and the waiting ones, also when nothing was playing.

### D4. Ink

| | Not played yet this time | Already spoken | Current word |
|---|---|---|---|
| At rest (never played, or finished) | Me ink, Others ink-2, as today | | |
| Playing, or paused part way | ink-2 | ink | ink on `sunken` |

Part B had a different rule for the other side: ink-2 when spoken and ink-3 when not. This change uses one rule for everyone. The owner asked for words that get darker, the speaker's name already tells the sides apart, and ink-3 is for timestamps, not body text. Cited lines keep their gold wash, where ink and ink-2 are both allowed. Nothing about playback is gold.

### D5. Following

The line being spoken scrolls to about a third from the top when it is out of view, over `snap` (instant under Reduce Motion), at most twice a second. A line that is not built is reached at once, without animation: by SwiftUI's jump, and where that leaves it unbuilt by the walk of task 1.16, whose steps are also instant. A line taller than the page counts as in view when its top is. Any move of the page that Halo did not ask for (a wheel, a scroller, a key, VoiceOver, a selection dragged past the edge) stops it and shows "Jump to Playing" in the player's bottom row. A new layout is not a move by the person, and nothing scrolls while the mouse button is down. Any seek starts it again. When both sides talk at once, the line that started last is the one followed; both lines darken. When that line ends and the other side still speaks an earlier one, following returns to that one (As built, after the second audit). Nothing scrolls while the Summary tab shows.

A SwiftUI `ScrollView` on macOS is an `NSScrollView`, so the reader listens for `willStartLiveScrollNotification` and `didLiveScrollNotification` from the scroll view that holds its rows, as Dictations does. Keys, VoiceOver and a dragged selection post neither, so it also looks at every change of the clip view's bounds (As built, after the first audit). The builder confirms this with a trackpad, a wheel mouse and a scroller drag (task 1.12).

### D6. Chapters come from the summary's topics

No new model pass, no new table. Each topic line gives one point: its heading and its earliest available citation. Points are sorted by time, and the rules below (pure code in `HaloCore`) make chapters:

1. Neighboring points with the same heading are one chapter. A topic that comes back later is a new chapter with the same title.
2. A point closer than `max(20 s, duration / 50)` (the shortest chapter) to the start of the current chapter is dropped.
3. If the first point is within 60 s of the start, or within the shortest chapter if that is longer, the first chapter begins at 0. Otherwise a chapter titled "Start" comes first.
4. Fewer than two chapters shows no bands and no Chapters button.

A chapter starts at a cited moment, so clicking it plays words that prove its title. The first one is the exception: it begins at 0.

**Checked against existing results.** I applied rules 1 and 2 to summary runs already on disk, for the synthetic meeting sets, with the two Qwen3.5 models and several versions of the summary prompt. Times were estimated from word counts at 150 words a minute, because the reports hold quotes and not times.

| Synthetic meeting | Runs | Chapters | Runs with a stretch over a quarter of the meeting without a topic |
|---|---|---|---|
| 39 minutes | 12 | 6 to 15 | 2 (0.29 and 0.43 of the meeting) |
| 75 minutes (two meetings joined) | 12 | 11 to 20 | 0 |
| Under 5 minutes | 54 | mostly 0 to 3 | not counted |

Titles were short and in order. The weak point is coverage, because topics leave out what the summary's decisions and tasks already say. In the worst run, one chapter covers 17 minutes and several subjects its title does not name. The bar is right about where a topic is discussed. It is not a full outline. No real meeting and no Qwen4 run was measured.

The review counted again with its own script over all 30 reports of the two long sets on disk, using every topic point before rule 2: 2 of 30 had such a stretch (0.43 of a 39 minute meeting, 0.27 of a 75 minute one), and in one 75 minute run the first topic came after 15 minutes. The same picture, with one different run over the line.

**When to reconsider.** Task 3.10 measures this again with the model that ships. If more than one run in five has a stretch over a quarter of the meeting with no topic in it, write a dedicated chapter pass as its own change. It was not chosen now because it costs another model run after every meeting and a table, for a result the owner has not yet judged.

### D7. Marks

Decisions, and action items the person added, become ink ticks at their first available citation. Suggested action items do not: they are not the person's yet.

### D8. The current chapter's title

The owner's rule puts it above the transcript. In the page's content it would scroll away, so it is a thin opaque `ground` strip under the toolbar, as the Timeline's pinned day header is. It shows only on the Transcript tab, only while playing or paused part way, and only with chapters. New York, because a model wrote it.

### D9. Chapters without a summary

Used when the summary gives fewer than two chapters (no model, failed, not written yet) and the meeting is at least 5 minutes long. A new chapter starts at a line when either is true:

- at least 8 seconds of silence on both sides came before it and the current chapter has run at least 60 seconds;
- the speaker changes and the current chapter has run at least `max(120 s, duration / 12)`.

The title is the first six words of the chapter's first line with three or more words (or of its first line when none has), with an ellipsis when words were left out. Text without spaces gives its first 16 characters. These are people's words, so they are SF Pro. They are replaced when a summary arrives and cannot be renamed, because they are stored nowhere.

### D10. Renaming a chapter renames the topic

A chapter's title is the topic's heading. A separate chapter name would disagree with the Summary tab. Rename changes `heading` on every line of that topic through the change journal, as one Undo. The journal only needs `heading` in its list of fields, so there is no migration. Summarize Again writes new headings, as it does for edited lines today, and its Undo brings the renamed ones back. A renamed title stays in New York: the table does not record that a heading was reworded, and a migration only for a typeface is not worth it.

### D11. No Settings row

There is nothing to choose. Dictations follow without a setting.

## Order with other work

- `speakers` (planned) splits segments where the speaker changes, makes a speaker's name a button and adds a Spoken By menu to each line. Either order works. Its menu must reach the words through `ReadingTextView.extraItems`, because a text view shows its own menu and not SwiftUI's; `extraItems` takes items with a submenu. Rows here are keyed by segment id, and the chapter rules take a speaker key as a string, so named speakers need no change. Whoever merges second reruns the meeting snapshots.
- Superseded by task 1.18 (one line actions button with Remember Line… and Redact…): `agent-memory` adds a Remember… item to each meeting row and a bookmark button. If it is already merged, pass Remember… through `ReadingTextView.extraItems` (task 1.4) beside Redact…, and keep the room it leaves for its bookmark button.
- `meeting-calendar` corrects words in place and underlines them in `MeetingRowView.text`. Segment ids stay while the words change, so word times are dropped when the words change, not only the ids. Whoever merges second draws those underlines through `ReadingTextView`'s markers.
- `import-filing` can show this player for imported recordings if it stores them as meetings. Nothing here needs it.
- `engine-qwen4` changes which model writes the topics. Nothing here calls a model.

## Risks

- **3,000 rows.** Each built row is now an AppKit text view. `LibraryMeetingTests` caps a long page at under 200 built rows and 500 ms to the first rows. If the cap fails, keep `Text` for rows away from the playhead and give the text view to rows within one screen of it.
- **Echo.** On speakers, your own lines may light as a whole more often than word by word. This is honest, and measured by the owner in task 2.9.
- **Sparse topics.** See D6.
- **Selection.** As today, text selection stays inside one line.

## Open

- **Japanese and Chinese meetings** can be one long line per side (D3). Ending a line also at `。`, `？` and `！` in `MeetingSegmenter` is a small fix for new transcripts, but it belongs to the meeting transcript and not here. `speakers` touches that code; the lead should put it there or in a fix of its own.
- **Unproven until built:** that a SwiftUI `ScrollView` posts live scroll notifications for these rows, that 3,000 rows stay within the budget, how many of a person's own lines light by word on speakers, and that the chapter strip does not move the page when it appears. Tasks 1.6, 1.12, 2.9 and 3.6 answer them.
- **Chapter quality** on real meetings and with the shipping model (tasks 3.9 and 3.10).

## Build order (2026-12-19)

`../BUILD-ORDER.md` joins the 15 plans. Where it changed this one:

- **Place.** slices 1, 2: wave 1, branch `feature/replay-words`; slices 3, 4: wave 5, branch `feature/replay-chapters`; slice 5: wave 7, branch `feature/speaker-names`.
- **Slices 1 and 2 land in wave 1.** `ReadingTextView` and `MeetingRowText` are then the one way a transcript line is drawn. `speakers` (Spoken By), `meeting-calendar` (underlines) and `notch-meetings` (marks) add menu items and markers to it.
- **`MeetingSegmentInput.endMilliseconds` is built here** (1.1); `notch-meetings` uses it.
- **Remember… of `agent-memory`** goes through `extraItems` (1.4). Whoever merges second moves it.
- **Line ends in Japanese and Chinese** are `speakers` 1.5.

## As built, slice 1 (2026-12-20)

Where the code differs from the plan, and why:

- **A frame looks only at the lines being spoken.** The plan went through every registered row on each frame. The reader keeps the lines in start order with the number that have started and the few that have not ended, so playing on looks at one or two lines. Going back, a seek and new lines look at every line once. 600 frames visit as many lines in a call of 30,000 lines as in one of 60 (`aFrameCostsTheSameInALongCall`), and take about 1 microsecond each on an M4 Max in a Debug build.
- **`Target.isTall`.** A line taller than the page scrolls to its top. At a third of the page its top would be in view but most of the page would show the line before it.
- **At most three scrolls for one line.** A line that stays out of view, for example the last one, is not asked for twice a second until the next line starts.
- **`extraItems` is a closure** that makes new menu items each time the menu opens. An `NSMenuItem` fits one menu, and Redact… can be off. `MenuAction.item(_:isEnabled:run:)` makes one from a closure. Later changes add their items there.
- **Lines that start after the audio that is left has ended are not given to the reader.** Their time stays plain text, because Play there would start the meeting from 0:00.
- **The letters sit where SwiftUI puts them.** AppKit places a fixed line height's extra space above the letters, and SwiftUI below. The row uses a 17 pt line with 3 pt between lines, a height of whole 20 pt lines, and states its first baseline. The page with and without its audio is the same pixel for pixel at 760 and 420 pt (`thePageLooksTheSameWhenItsAudioIsReady`).
- **Scrolling the summary does not stop following**, because nothing follows there.
- **Following a citation** holds the reader's own scroll for half a second, so the page moves once.

After the first audit (2026-12-20):

- **Who moved the page.** The reader hears every bounds change of the rows' clip view. A move is the person's unless it lies between where the reader's own scroll was and where it goes, belongs to the reader's jump to an unbuilt line, which ends when that line is in view (with the walk of task 1.16, a move away from where a step went is the person's once that step's grace is over), or follows a citation within half a second, comes with or in the grace after a new width or height of the page or of its content, or takes a page that got shorter up to its new end.
- **The reader scrolls the clip view itself** to a line that has a view. After an animated `ScrollViewProxy.scrollTo`, SwiftUI took the page back to its target on the next move from outside, even a second later. A line without a view is reached with SwiftUI's jump, not animated: `ScrollPosition.scrollTo(id:anchor:)` on the page's own `scrollPosition` since task 1.16, also for a cited line.
- **A line can have two views.** SwiftUI keeps the views of some lines that left, hidden, and can show either again without an update. The reader writes to both and measures the one that shows. After a window resize it had measured none, and following stood still or scrolled three times for nothing.
- **The page's focus sits on a view behind its content**, not on the `ScrollView`. With the focus on the whole page, a page that is scrolled gave it to the title, and the page heard Space for the buttons on it. The view handles Space, and the arrow and page keys itself: offscreen, SwiftUI did not scroll for them.
- **A focused line that leaves the page gives the focus back to it.** SwiftUI hides the row first and AppKit moves the focus to the title, so the view reports the loss when it resigns while hidden.
- **A selection stays in one line**: a line drops its own when it loses the focus.
- **A cited line is shown once.** Opening the Transcript tab again leaves the page where it was.
- **Jump to Playing stands in the player's bottom row**, beside Volume, at a fixed row height, so it covers no line and the page does not move. Where the title does not fit it is the symbol alone.
- **Increase Contrast** adds a 2 pt ink rule beside the lines already spoken. A line's time is `ink-2` on its fill.

After the second audit (2026-12-20):

- **A line breaks where `Text` broke it.** With AppKit's defaults 24 of 750 random rows put their last words on another line once the audio was ready, though every height was equal; the first comparison had only texts where both agree. A meeting's rows use the standard line break strategy and left alignment, and 0 of 750 differ. Dictations keep their own breaks.
- **Back to a long line after a short reply.** The followed line is the last one that is still being spoken. If a later line has ended, the page asks only whether the long line's spoken row is in view (the whole line while it has no word times), and goes to that row when it is not. It comes back to the long line, and leaves it again for the next reply, only 3 s after its last scroll, so short replies do not take it back and forth. A seek or Jump to Playing does not wait.
- **One wheel tick ends the page's own scroll.** The rule of the first audit covers it; it has a test now.
- **A jump ends when its line is in view**, not after half a second: on a busy Mac it landed later, counted as the person, and stopped following. After three jumps without the line in view the page's moves are the person's again. A scroll to a citation has the same rule.
- **The view with the page's focus is at least as tall as the window**, so a click under a short transcript also ends an edit of the title.
- **A clicked citation holds following from the click**, not from its own scroll a moment later, or the page went to the line twice.

After the app suites at 81b199fe9 (2026-12-20):

- **The page does not miss a new transcript.** Two tests did, not the page. Every change in the store makes the page read again, and of two reads that overlap only the one that started last counts. The test's own read was overtaken and ended first, so the test looked too early. The last read always starts after the change, and it fills the page. The tests now wait for the page, and `anOvertakenReadLeavesThePageToTheNewerOne` holds both reads to show this order each time. The page model is unchanged.
- **A click on the scroll bar is not a click beside the words.** A Mac without a trackpad shows a 17 pt scroll bar beside a long page, and the test's click at x 790 of 800 landed on it. `NSScroller` says it accepts the focus, so the test's click helper gave it the focus, and Space went to the scroll bar. The test now shows the scroll bar on every Mac and clicks at x 770. Whether a real click on the scroll bar takes Space from the page cannot be tried in a window off screen, because AppKit drops its mouse events; it is a check for a person in task 1.12. If it does, the fix is for the page's scroll bars to refuse the focus.
- **The page scrolls to whole points.** A return to a long line goes to the row of its spoken word, at a fraction of a point. SwiftUI then moved the page by a point, and under Reduce Motion, where the scroll has no goal left, that move counted as the person's: following stopped by itself in 8 of 12 calls of the run audit. The reader now rounds where it scrolls to, and where it stops a scroll (`aReturnToALongLineIsNotThePersons`). With it 0 of 12 stop, with and without Reduce Motion.
- **A cancel zeroes a clip before it returns**, also when the words had already come back: the clip is zeroed inside the cancellation handler's reach, so no cancel finds it still full. Before, a pass that was matching its words zeroed the clip up to 1.5 ms after `cancel()` returned. No test can stop a pass in that moment, so this one has none.
- **A test of a VoiceOver move waited too little on a busy Mac.** The page reached its line after the test stopped waiting, and the move came while the page still settled. The test now waits for the line, then for the page to hold still; the reader is unchanged.
- **The page walks to a line SwiftUI's jump left unbuilt (task 1.16).** When SwiftUI jumps to a line it has not built, it puts the page where it guesses the rows above add up to. After a resize or new words those guesses can be wrong: in the run audit's seed 0 the page went to 387 for line 5, where SwiftUI built lines 10 to 18 and not line 5, and asked again it did not move. The page then stayed there until the next line (5 of 70 checks in seed 0, 6 of 1,260 in the whole run audit, also before this change). Jumping with `ScrollPosition` in place of `ScrollViewReader` alone did not change that count. Now, after its first jump, the page walks toward the line: up or down by 0.8 of the page at once, without animation as SwiftUI's jump goes, from where the built rows lie, once each 0.5 s, without using up the jump's three tries, until the line is built (at most 40 steps, `walkLimit`, and never past the page's end, where the walk is over for that line and the tries go on). Each step holds the layout grace, so the page moving while SwiftUI places the rows it built is not the person, also once the line is in view and the jump has ended; a wheel or a scroller still is (`liveScroll`). Once a step's grace is over, a move away from where the step went is the person's too, so the walk never rides over VoiceOver or a dragged selection for long (`aMoveAwayFromAWalkIsThePersons`). Every new line, and Jump to Playing, starts a new walk (`everyLineWalksAgain`). The run audit's follow suite on the final reader: 0 hidden in all 12 cases (seeds 0 to 5, Reduce Motion on and off) and following never stopped. Its person, jump, monologue and return cases passed unchanged (40 of 40 moves heard, 0 of 45 returns stopped, motion on and off) on the reader before the walk's last two limits (the end at the page's end, and only walk steps walk), which only walk less. `thePageWalksToALineSwiftUIHasNotBuilt` and `aJumpThatNeverArrivesIsGivenUp` hold it; each fails without the walk, without the grace after a step, without the end at the page's end, or when the jump's other tries walk too. Earlier, trying the line again after 3 s made it worse, because the page stood where SwiftUI's jump had put it and the reader's next own scroll was taken back.
- **Space on a focused SwiftUI button stays a check for a person (task 1.12).** The player's Volume, Back and Forward are SwiftUI buttons without an `NSButton`. They take the focus only when the Mac's own Keyboard navigation setting is on: setting the flag and the default inside the test changes nothing, and a test must not change the Mac's setting. Tests give the focus to a stand-in view instead: Space reaches it, and the page neither plays nor pauses. A Space handler around the whole page fails that test.

Answered: a SwiftUI `ScrollView` posts the live scroll notifications for a wheel event, its `contentInsets` include the player below it, and VoiceOver reads a row as one element with Play from Here and does not see the text view in it. All three are tests. A trackpad and a scroller drag are for task 1.12.

After the merge with agent memory (2026-12-20):

- **Remember Line… comes first in the menu over a line's words**, then Redact…. Once the audio is ready a line is a text view with its own menu, and memory's context menu on the row would not show over the words. It takes the whole line, as memory's row menu does, so it says Line: in Dictations the same menu's Remember… takes the selected words.
- **One line actions button beside a line holds Remember Line… and Redact…** (lead's decision, 2026-12-20), in place of memory's bookmark. Without VoiceOver it is the only way to either from the keys: the lines refuse key view status, their times are not Tab stops, a context menu needs a secondary click, and the menu bar's Remember acts on notes only. It is one Tab stop per line, invisible at rest and shown while hovered or focused, with the help tag "Line actions". It stands beside each line of a finished meeting: Halo offers Remember Line… only once the transcript is final (`LibraryOwnerViews`, memory's D4), and Redact… only once the meeting is done. The view also shows it on an unfinished meeting when it is handed Remember Line… (`theLineActionsCanTakeTheFocus` checks that as the view's contract; Halo never does it). The button is hidden from VoiceOver: the row is one element, and VoiceOver reaches Play from Here, Speakers… (on a line of a speaker the final pass told apart, from `add-meeting-speakers`' `openSpeakers`), Remember Line… and Redact… as the line's own actions, in that order, also while the button has the keyboard focus (`theLineActionsButtonIsNoSecondElement`, `aSeparatedSpeakersLineOffersSpeakers`). SwiftUI hands a view's actions to VoiceOver last first, so the row declares them in reverse. The button's menu, the row's menu and VoiceOver take one list (`MeetingRowView.lineActions`), so Redact… without an action is dimmed in both menus and not offered to VoiceOver (`theLineActionsAreOneList`), and the line's words end before the button (`theWordsStayClearOfTheLineActions`). Replay's rule covers its own lines and times, so Tab passes each line's button on the way to the player, and Space on a focused button opens its menu rather than playing. The glyph is an ellipsis in a 16 pt square that takes the click. `theLineActionsCanTakeTheFocus`, `aFocusedLineActionsButtonShows`, `voiceOverReadsALineOnceAndCanPlayFromIt` and `aLinesActionsRunItsOwn` hold it too; a test off screen cannot open a SwiftUI menu without drawing it, so task 1.12 opens the menu itself.
- **Tests wait for their turns, not only their time.** Other suites share the main thread and held it for up to 6 s during a test's wait, so a wait in the reader's suite polls at least 200 times before it gives up.
- **The grace after another size counts layout passes.** Under a very heavy load one run stopped following in 7 of 45 returns to a long line with Reduce Motion on: a stall held SwiftUI's next layout past the 100 ms grace, and the reader took the move it made for the person. The grace now lasts 100 ms and then until a layout pass of the main run loop in which the page held still (an observer after every other one as the loop is about to wait, at most 20 passes). `aLayoutHeldBackByAStallIsNotThePerson` makes only the page lower, so no line wraps again and the content's height starts no grace of its own, holds the main thread 300 ms and moves the page in the two layouts after it: the old grace fails it 3 of 3 times, the new one passes, and a move after the grace is still the person's. (With a narrower page as well, the content's new height restarted the grace and the old one failed it only 2 of 6 times alone.)
- **The content's height starts the grace too.** When a line above the page gets fewer words (a redaction, a transcript redone during playback), SwiftUI keeps the lines in place by moving the page up, here by 160 pt right after the content got 274 pt shorter, and the reader took that move for the person's. The content's height now counts as a size: a change starts the same grace, so a move that comes with it is a layout. The person's wheel, scroller and keys are heard on their own and still win at once. A move by VoiceOver or a dragged selection while the lines just built are still being measured (about 100 ms and a still pass) is taken for the layout; a move after the grace is the person's (a drag every 30 ms had 1 to 4 moves, at most about 150 ms, taken for the layout, then stopped following). `thePersonsMoveInALayoutsGraceIsTheirs` checks that a wheel, the scroller and Page Down in the grace stop following. `aLayoutIsNotThePerson` runs with the player's 90 pt room below the page and without it: without the change, the case without it fails 2 of 2 replay suite runs and 2 of 3 traced runs; with it, 10 of 10 runs alone and every suite run pass.
- **A key is the person's also during a jump.** While the page's own jump had not landed, a move by a key was taken for the reader's. That is at most about 1.5 s for SwiftUI's three jumps; with the walk of task 1.16 a step's grace adds at most about 0.4 s each, after which a move away from where the step went is the person's. The page's arrow, Home and End keys and the scroll keys in a line now mark the move they make as the person's (`keyScrolls`); a key that cannot move the page still leaves following on (`aKeyDuringAJumpIsThePersons`). VoiceOver's moves announce nothing, so one during SwiftUI's jumps or a step's grace is still taken for the reader's (accepted by the lead), and the next one counts.
- **A pass for word times is not kept in the log.** `historyPass` is now an `.info` line, which macOS does not store: a meeting that plays makes one pass a line. Retry keeps its own stored `history retry` line.
- **Redact… on a meeting line now has a keyboard path**, in the line actions button above. It was older than replay and memory (the row's context menu needs a secondary click).

After the first runs on macOS 26 (2026-12-21):

- **On macOS 26 the page's `Text` reads its own layout.** The products of Xcode 27.3 run on macOS 26.7.3 wrapped two of the five test texts, Japanese and Chinese, elsewhere once the audio was ready, and a line of 5,000 words was 5 to 14 lines shorter. The line break strategy is not the cause: in the iOS 26.0 simulator, which gives the same line counts and the same breaks, every strategy leaves both differences. There SwiftUI's `Text` takes more characters down to a short last line than TextKit does (it differed in 4 of 1,050 random rows, all with Japanese or Chinese), and past 10,240 UTF-16 units it measures without kerning. A `Text` whose `Text.LayoutKey` someone reads wraps as TextKit does (0 of 1,050 differ), so on macOS 26 the row's `Text` (`MeetingRowPlainText`) has a reader that does nothing. On macOS 27 a plain `Text` already wraps as TextKit does (0 of 480), and nothing is added. The other way round, making the text view wrap as `Text` does, would mean guessing `Text`'s own rules.
- **On macOS 26 a jump takes its place from the page.** `ScrollPosition.scrollTo(id:anchor:)` ignores its anchor there and scrolls only until the line shows, so a far line stood at the page's edge, right above the player, and a cited line too, not in the middle. In the iOS 26.0 simulator the line lands at 521.5 of 542 pt with every anchor, and where it was asked to (172 for a third) once the page's `scrollPosition(_:anchor:)` has the same anchor. So on macOS 26 each jump sets that anchor as well (`jumpAnchor`), and what moves the page later (a scroll, another size, a line that gets taller) goes on as without it. macOS 27 takes the jump's own anchor, and nothing changes there. The macOS 26 workflow's Mac says the same: a line lands at 0.98 of the page without the page's anchor and at 0.34 with it. The page jumped with `ScrollViewReader` before task 1.16, which has the anchor right on both; `thePageFollowsUntilThePersonScrolls` failed on macOS 26 from then on.
- **A jump has the layout grace too.** On macOS 26 SwiftUI jumps in two moves: to where it guesses the line is, and in the next layout again, by 20 to 35 pt here, once the rows it built are measured, without a new content height. With the right anchor the line is in view after the first move, so the jump had ended and the second move counted as the person's: following stopped by itself. A move of SwiftUI's jump now starts the grace that a step of the walk has (`aJumpsSecondMoveIsNotThePersons`).
- **`aLateJumpIsNotThePersons` was too early on macOS 26.** With lines of different heights the jump can build its line outside the page, and the reader's next scroll brings it in view. The test waited only until the line was built, so no frame came after the line stood in view, which is what ends the jump. It now waits until the line shows. The reader is unchanged: during playback the next frame comes at once. `aCitationMovesThePageOnce` measured a scroll view that had left with the old root view, and passed whatever the page did; it now uses the one on the page. `aMoveEndsThePagesOwnScroll` failed once when a busy Mac finished the scroll before the test's turn; it then takes the next line.

## As built, slice 2 (2026-12-20)

- **Words ahead are asked for once for each second of audio**, not when a new line starts. Both find the same lines, and this needs no signal from the reader. It also finds a line that comes within 20 seconds while a long one is still being spoken. The search starts 60 seconds before the playhead, the longest line that is timed, so its cost does not grow with the meeting (`askingAheadInALongCallCostsTheSame`).
- **A pass waits for the one before it to end, also a cancelled one**, so two clips are never in memory at once.
- **Nothing shows while a clicked word's time is worked out**, also after 300 ms. A clip is at most a minute and goes first; the click acts when the time is there, or at the line's start when there is none. It waits at most a second, because the pass can stand behind a Retry of a long dictation; then it goes to the line's start, and another click, a seek or a pause ends the wait.
- **Option and an arrow key on the contour** move by word in a timed line, and by line past its ends and everywhere else. The plan gave a line without times no step at all.
- **While a dictation or a meeting captures**, a click on a word without a known time moves the playhead to its line, because no pass may start.
- **The Play tooltip** says it plays from the word you clicked only after a click that moved to a word. After one that went to a line's start it stays "Play (Space)".
- **A line whose words did not match is not tried again** until the page opens again or the transcript changes, as planned. A line the service gave no answer for, for example while its model loads, is tried again after 5 seconds when playback next asks for it.
- **A seek while paused times the new place**, once the playhead has been let go.
- **A first word heard before its line starts with the line.** The clip begins 200 ms earlier, and the line is not lit there.
- **A cancelled pass zeroes its clip at once**, also while it waits behind a Retry. The empty buffer, at most 3.9 MB, is freed when its turn comes.

## As built, slice 3 (2026-12-20)

- **Rule 4 counts topic chapters.** "Start" before a single late topic is not a second chapter: a meeting with one topic has no turn to show, so one point gives none wherever it lies (lead, 2026-12-20).
- **Rule 1 compares a point with the chapter shown before it**, by its heading as shown (trimmed), so two headings that differ only by spaces at their ends are one chapter and never show one title twice. A heading that rule 2 dropped between two points of one topic does not split it.
- **A title with nothing to draw is no title.** Whitespace, controls, format characters (zero-width spaces and joiners, direction marks, tag characters), default ignorable code points (variation selectors, Hangul fillers, the combining grapheme joiner) and the blank Braille pattern do not count, so such a heading makes no chapter. `InvisibleText` was not on develop when this started; whoever merges second can use it here. A citation before 0 counts as 0.
- **The player cuts the chapters to the audio that is left** (`MeetingChapters.cut`): chapters that start at or after its end go, the last one ends there, and fewer than two left that are not "Start" give none (rule 4), so the Chapters button hides too. Ticks past the end go. The page makes chapters with the meeting's length. The current chapter is the cut one, and the Chapters list plays a chapter found by its start, so a chapter whose end was cut still plays.
- **The page makes chapters again only when the summary or the meeting's length changed**, and gives the player the ones it made after every `apply`, because a cleared player dropped them. The player ignores equal ones, so the contour does not redraw on a tick, and a page that no longer owns the player changes nothing.
- **The current chapter changes in the main actor turn after a frame, a seek, new chapters or a change of play state**, only when it differs. Many crossings in one turn, such as a storm of seeks, set it once, where the last one landed. A position that is not a number is ignored.
- **The strip's room never depends on chapters** (audit of 2026-12-20). A first build kept a `safeAreaInset` only while the meeting had chapters; chapters come and go (the audio becomes ready, a summary is written, undone or redacted, a load fails, a window is closed and opened again), so the room came and went and moved every line 34 pt under a reader who was not following. The page now keeps 34 pt above its header on both tabs when it can ever show chapters (a finished meeting whose audio is kept, with a player: `MeetingChapterMapping.canShowChapters`), taken when the page opens (`MeetingView`'s `chapterRoom` is `@State`) and never given back, so no other page has a blank band and chapters never move the page. A page opened during the final pass takes the room once, when that pass finishes (the page changes then anyway): `MeetingView` draws the room in the update whose `chapterRoom` turns true and latches it. The strip is an `overlay(alignment: .top)` drawn over that room on the Transcript tab once the meeting has chapters; its title fills it while the meeting plays or is paused part way.
- **The room is a content margin, not padding** (audit round 2). With the room as padding and the strip as an overlay, the opaque strip lay over the page's top 34 pt while everything else counted that band as in view: the reader left a playing line under it after Jump to Playing, a seek or Back 15, a tall line went to its top under it, and VoiceOver's scroll to a line read back put the line under it. The room is now `.contentMargins(.top, room)`, which becomes part of the scroll view's top inset, as the toolbar is, and stacks on the toolbar's inset under a unified toolbar: the reader's `visible(in:)` starts below it, AppKit's Page Down stops at it, and SwiftUI's scroll to an element for VoiceOver honours it, with and without a toolbar (both auditors measured the line landing at the strip's bottom; with the padding and the overlay alone the line landed under the strip, which `audit2VoiceOverReadingBackLandsBelowTheStrip` catches), so no line is ever left under the strip and `MeetingReplayReader` needs no change. The auditor's alternative, a `coveredTop` in the reader, would have fixed following but not VoiceOver or Page Down. When the margin grows at the end of the final pass, AppKit keeps the content at the same distance from the margin's edge, so every line would move down by the room, at the page's end too; `RoomKeeper`, a zero-size view in the page's content that takes no click, notes where the page was and puts it back at each move of the layout that grows the margin (the scroll view moves it with the margin, then again as it measures the content), until the next main actor turn, after `holdTarget()` while the reader follows so it does not take the move for the person's. A cited, followed or scrolled line keeps its place, also at or near the page's end, and following goes on; a page at its top goes to its new top, so its header moves down once and the strip covers none of it. In the page tests, a page without chapters has no room (`room ?? (chapters != nil)`), so the reader's own tests see the page as it was before chapters. Tests: `theTitleComingMovesNoLine`, `chaptersArrivingWhilePlayingKeepFollowing`, `theRoomComesOnceAndNeverGoes`, `theRoomAtTheFinishKeepsTheLine` (following, cited, at the top), `thePlayingLineComesOutFromUnderTheStrip` (Jump to Playing and a seek), `aPageWithoutTheRoomHasNoBand`, the app's `MeetingChapterWindowTests` (a cited line and a scrolled page through chapters coming, changing and going), and the audit's `auditChaptersArrivingWhileReadingMoveNoLine`, `auditChaptersGoingAwayWhileReadingMoveNoLine`, `auditTheCitedLineStaysWhenTheAudioBecomesReady`, `auditTheStripTakesOneHeightForAnyTitle` (the strip's own height and line 0's place), and round 2's `audit2ThePlayingLineIsNeverUnderTheStrip`, `audit2BackFifteenNeverHidesThePlayingLineUnderTheStrip`, `audit2VoiceOverReadingBackLandsBelowTheStrip`, `audit2ATallPlayingLineStartsBelowTheStrip`, `audit2PageDownSkipsNoTextUnderTheStrip`, `audit2RoomAtTheEndOfThePageMovesNoLine`, `audit2RoomNearTheEndMovesNoLine` (0, 10, 30, 60 and 200 pt from the end), `audit2RoomJustBelowTheTopMovesNoLine`, `audit2RoomWhilePausedMovesNoLineAfterAnyLayout`, `audit2RoomInAnAnimatedUpdateMovesNoLine` and `audit2RoomWithNewLinesBelowMovesNoLine`. These page tests wait for the page to come to rest on a signal (`MeetingReplayReader.isAtRest`: no scroll of the reader's own and no layout after a resize pending) and on layout passes they drive, never on the page holding still for a time, which failed when other suites held the main actor for seconds. They reach the playing line on a driven page (`reach`: the reader's clock moves 0.1 s with each frame the test runs, and its scrolls land at once), and every wait is bounded by frames (`frames`, at most 1,000), not by a deadline, so a slow Mac or another suite holding the main actor makes them slower but never changes what they see; with frames held 400 ms each they still pass.
- **Round 3 notes** (the chapter notes chore, after both auditors approved the margin).
  - *The scroller.* The margin has the default placement, so it is the scroller's too. With `for: .scrollContent` SwiftUI set the scroller's top inset to minus the room, so the opaque strip hid the top 34 pt of the track, and the whole knob at the page's top. Test: `theScrollerStartsBelowTheStrip`, with and without a toolbar.
  - *The keeper lets go at the next main actor turn,* or after a second when the margin never grows. A scroll by the person in the turn after the room came is kept (`audit3AScrollAfterTheRoomIsKept`).
  - *A scroll in the same turn is undone, and that stays.* `RoomKeeper` puts back every move between the margin growing and the end of that main actor turn, so a scroll by the person handled inside that one turn would be undone (the run audit's `audit3AScrollDuringTheRestore`, which scrolls synchronously in a test, so it is not adopted). AppKit drains the main queue before it delivers the next event in the ordinary case, so this needs an event handled inside the layout's own turn; it loses that one scroll and moves no line. Telling it apart from the scroll view's own two moves in that layout would need reasons AppKit does not give.
  - *Two residual risks.* `RoomKeeper` reads the old inset in `updateNSView` and relies on SwiftUI applying the margin later in the same update; if that order changed, the keeper would do nothing, and the immediate checks of the `audit2Room*` tests would fail. It restores an absolute offset, so a correction of the offset by the lazy stack in that same turn would be undone; no test or line-by-line sampling has shown one.
  - *Tests adopted from round 3:* `audit3TheMarginStacksUnderTheToolbar` (a unified toolbar: the margin is the toolbar's inset plus 34 and the strip lies between them), `audit3UnderAToolbarThePlayingLineIsNeverUnderTheStrip`, `audit3UnderAToolbarVoiceOverReadingBackLandsBelowTheStrip`, `audit3UnderAToolbarPageDownSkipsNoText`, `audit3UnderAToolbarTheRoomMovesNoLine` (mid-page, at and near the end, near and at the top, Reduce Motion on and off), `audit3TheRoomAtTheEndWhileFollowing`, `audit3ChaptersFlickerAtTheEndWhileFollowing`, `audit3PageDownAfterTheRoomAndPlayStopsFollowing`, `audit3TheRoomDuringTheReadersScroll`, `audit3AShortPageGoesBelowTheStrip` and `audit3TheRoomWithNewLinesAtTheEnd`; in the app, `MeetingChapterWindowTests.theRoomAtTheFinishMovesNoLine` (the room offered while the library window shows the page, mid-call and at its top, then chapters).
  - *The page tests' strip bottom* is the page's whole top margin, and the tests stop when it is not: a toolbar in the harness would stack the margin on its inset and weaken them silently. `thePlayingLineComesOutFromUnderTheStrip` runs under Reduce Motion and waits for the reader to rest: an animated move runs on the Mac's time while a driven page's clock runs up to ten times faster, and once outlasted the reader's goal in the run audit. Because `reach` forces Reduce Motion, the reader's own scroll is rarely in flight when a wait starts, so `isAtRest` is not what most of these waits rest on (the round 2 run audit's mutants W1 to W3 and W5b survive); the three still layout passes and the frame bound are.
  - *Not adopted, not chapters':* `audit2AResizeWithTheRoomMovesTheLineBack` and its control fail with and without the room, and `aLayoutIsNotThePerson` fails alone on the base too; both are the reader's (replay-words). `audit2AKeyMoveRightAfterTheRoomStopsFollowing` (a key move within `holdTarget`'s 0.5 s after the room comes while following) is not adopted: the run auditor judged it cannot happen in the app, since the room comes only when the meeting's phase turns done.
  - *Not verified in process:* the real `NavigationSplitView` with the inspector open, the toolbar's scroll edge effect drawn over the strip under Liquid Glass (the snapshots on CI), the page frame by frame on a real display while the final pass ends, and spoken VoiceOver.
- **Type**: titles are `readingMachine` (New York 15/22) in the list and the strip, and `readingHuman` (SF Pro 14/20) for first words; no new token. The hover read-out keeps its 12 pt.
- **The list has its own chosen row**, apart from the current chapter that only playback moves. Arrow keys announce the row they reach, since VoiceOver's cursor does not follow them. The list is 360 pt wide, rows are 34 pt, and more than ten scroll.

## As built, slice 4 (2026-12-20)

- **The first words are the fallback whenever the topics give none**, also for a summary with one topic or none. The summary's ticks stay. A finished meeting only.
- **The fallback waits until the summary was read**, and a page stopped and started again (Back to it) reads it again, because `stop()` forgets it: the observation's first value, its end with an error, an observation that could not start, or a page without summaries or without a `LocalStore`. Until then the page gives the player no first-words chapters, so a meeting with a summary never shows them (`openingAMeetingThatHasASummaryNeverShowsFirstWords`).
- **A turn's speaker is its side** (`me` or `others`) until speaker labels merge; then it is the speaker's id, so a change between two people on the far side counts.
- **The turns are the lines the page shows**, so a redacted line is gone from them. Redacting the cited line of a summary on a call under 5 minutes still leaves no chapters; on a longer call the first words take over.
- **Only titles and starts made on the Mac**: `fromTranscript` is pure and the chapters live only in the player, like topic chapters.

## Review

Independent review on 2026-12-19, against `next-base` at 3b5e97e42. Nothing was built or run. The named files, types and stubs hold: the four meeting stubs, `ReadingTextView`, `DictationRetry.wordTimes`, `WordTimeline`, the chapter bands meetings do not use yet, the `heading` column, and the `v39` triggers that clear journaled values are all there as described. The scope stays: chapters from topics, the no-model fallback and Rename are all in the owner's chapter rule of 2026-12-13.

What changed, and why:

1. **Hidden lines.** The store returns live and final segments, and the page hides the live ones of a track that has final ones. The reader would have followed lines nobody can see. One shared rule now picks the lines (1.1, 1.7, 2.2).
2. **Dictation latency.** `pause()` returns at once when nothing plays, so a pass started by pointing at the bar or clicking a word would have kept running when a dictation began. The cancel goes before that guard, with a test that fails otherwise (2.3).
3. **Space in text fields.** The page's Space handler sits above the title and every summary line. It now gives way to text being edited, with a test (1.6).
4. **Tab.** Each line becoming an AppKit text view would have made each one a Tab stop on the way to the player. Lines and their times stay out of the Tab order; VoiceOver keeps Play from Here (1.4, 1.6).
5. **Page keys.** The page has the focus when it opens, and keyboard scrolling posts no scroll notification, so Page Down would not have stopped following (1.6).
6. **Scroll storms.** The target rule could fire on every frame while a scroll ran, and for ever on a line taller than the page. It is limited to twice a second and has a rule for tall lines (1.3).
7. **Changes during a SwiftUI update.** The frame callback also runs inside `updateNSView`. Observed values are set in the next turn (1.3).
8. **Row height.** A measured test replaces comparing two pictures, because the page swaps from `Text` to the text view when the audio is ready (1.5).
9. **Chapter rules.** Rules 2 and 3 disagreed for long meetings: in a 75 minute one, a first topic at 80 s would have been dropped after "Start". Rule 3 now uses the longer of 60 s and the shortest chapter (D6, 3.1).
10. **Chapters past the end.** With one side's audio expired the timeline can be shorter than the meeting. Chapters and ticks are cut to it (3.3).
11. **A flash of fallback chapters** on every open, before the summary is read. The fallback waits for the first read (4.2).
12. **Wrong claims.** Long lines do not come from one odd engine block; see D3 and Open. Slices 3 and 4 need more of slice 1 than task 1.2. The chapter count was repeated independently (D6).
13. **Smaller corrections.** A timing pass that ends after a redaction or a closed page keeps nothing (2.2). The meeting's language falls back as the page already does, not to the dictation language (2.3). Only the contour prepares words ahead, because the Play button sends no such call (2.6). Pausing turns following back on, as in Dictations (1.3, 1.9). A title a person types is no longer cut to 48 characters without telling them (5.2).
14. **Missing edits.** `MeetingPageModel.perform` needs the new rename action, the fixture needs a factory in the controller's own file, and the `speakers` and `meeting-calendar` plans, now written, meet this one in the meeting rows (Order with other work).

Checked and left as it was: no migration, no Privacy Policy change (word times are in memory, made on the Mac, and the policy already says everything done with a meeting runs there), erasure of renamed headings through the existing triggers, gold kept off playback, and no API newer than macOS 26.
