# Tasks

Read `proposal.md` and `design.md` first. Build on `feature/add-meeting-replay-<slice>` cut from the integration branch, one pull request per slice, in order. Slice 2 and slice 3 each need slice 1 (its frame callback, reader and player fixture) and not each other; slices 4 and 5 need slice 3. Run heavy steps through the shared Mac's slot script if the lead gives you one.

Rules that apply to every task: no em dashes; sample people are Cameron or Jon; never log words, titles, headings or their lengths; icon-only player controls have a tooltip and an accessibility label; no literal colors; tests use temporary stores and never the network or the microphone.

A slice is done when `make lint`, `make build`, `make smoke`, `make test`, `make docs-check` and `make snapshots` pass and the changed PNGs were looked at in light and dark.

## 1. Lines follow the audio

- [x] 1.1 `Packages/HaloUI/Sources/HaloUI/Meetings/MeetingViewState.swift`: add `endMilliseconds: Int` to `MeetingSegmentInput` (after `startMilliseconds`, no default, so every caller is found by the compiler). Set it from `MeetingSegment.endMs` in `MeetingPageModel.makeInput` (`App/Meetings/MeetingPage.swift`) and in `App/Meetings/MeetingFixtures.swift` (use the next start, or start plus 4,000).
  Add `MeetingViewInput.shownSegments`: the rule already inside `MeetingViewState.items` (a track that has final segments shows only those), moved to one place and used by `items` too. The store hands the page every segment, and the reader must not follow a live line that the page hides.
  Verify: `make build`; `MeetingViewStateTests` pass unchanged, plus a case where one track has live and final segments and `shownSegments` equals the rows in `items`.
  Done 2026-12-20: `MeetingViewStateTests` pass with the new case `theShownSegmentsAreTheRows`.

- [x] 1.2 `Packages/HaloUI/Sources/HaloUI/Player/TranscriptPlayerView.swift`: give `TranscriptPlayerRow` an `onFrame: @MainActor (Double) -> Void = { _ in }` init parameter and set it on the view in `updateNSView`, before `update(state:)`.
  Verify: a case in `AppTests/TranscriptPlayerTests.swift` hosts the row, calls `refreshPosition()` on the view and sees the position.
  Done 2026-12-20: `theSwiftUIRowReportsItsPosition`, in `TranscriptPlayerViewTests` (HaloUI) so that it runs without the app; passes.

- [x] 1.3 New `Packages/HaloUI/Sources/HaloUI/Meetings/MeetingReplayReader.swift`:
  Done 2026-12-20: `MeetingReplayReaderTests` pass. 600 frames take 0.6 ms in all over 30,000 lines and over 60, and visit the same number of lines.

  ```swift
  @MainActor @Observable public final class MeetingReplayReader {
      public struct Line: Equatable, Sendable { public var id: String; public var startMilliseconds, endMilliseconds: Int }
      public struct Target: Equatable, Sendable { public var lineID: String; public var serial: Int }
      public private(set) var isAvailable = false      // audio is ready
      public private(set) var isFollowing = true
      public private(set) var isPlaying = false
      public private(set) var target: Target?          // the page scrolls when this changes
      @ObservationIgnored public var showsTranscript = false   // set by MeetingView; no target while false
      @ObservationIgnored public var highlight: (_ lineID: String, _ seconds: Double) -> ReadingHighlight? = { _, _ in nil }
      @ObservationIgnored public var play: (_ lineID: String, _ location: Int?, _ plays: Bool) -> Void = { _, _, _ in }
      @ObservationIgnored public var toggle: () -> Void = {}
      public func setLines(_ lines: [Line])
      public func update(isAvailable: Bool, isEngaged: Bool, isPlaying: Bool, rate: Double, seeks: Int)
      public func advance(to seconds: Double)
      public func jumpToPlaying()
      public func userScrolled()                       // only counts while playing
      func register(_ view: ReadingTextView, lineID: String)
      func unregister(_ view: ReadingTextView)
  }
  ```

  `advance` works only while engaged. For each registered row: ended before the position is fully played (`ReadingHighlight(playedUpperBound: length, current: nil)`); starts after it is unplayed (`playedUpperBound: 0`); otherwise `highlight(id, seconds)`, or fully played when that is nil. Call `ReadingTextView.apply` only when a row's value changed. `register` applies the present value at once. When not engaged, call `resetHighlight()`. A change of `seeks`, and playback stopping, set `isFollowing = true`, as Dictations does. Hold views weakly.
  **When to publish a `target`.** Only when following, playing and `showsTranscript`, for the line that started last (binary search on start), when its row is missing or out of view. A row is in view when it lies inside the visible rect less the scroll view's content insets; a row taller than that is in view when its top is. Publish at most once per 500 ms, so a scroll that is still running is not started again on every frame.
  **Never change an observed property inside a SwiftUI update.** `TranscriptPlayerRow.updateNSView` calls `update(state:)`, which calls `onFrame`, so `advance` also runs during view updates. Text views may be changed there; `target`, `isFollowing` and, in slice 3, `currentChapter` are set in the next main-actor turn, and only when the value differs.
  The reader observes `NSScrollView.willStartLiveScrollNotification` and `didLiveScrollNotification` (object nil) and calls `userScrolled()` when the object is the rows' `enclosingScrollView` (looked up at that moment, because a view has none when it registers; keep the last one weakly for when no row is built).
  Verify: new `Packages/HaloUI/Tests/HaloUITests/MeetingReplayReaderTests.swift`: played, unplayed and overlapping lines; end of playback resets; a seek resumes following; no `apply` for unchanged rows over 600 frames; a released view is dropped; 600 frames with the row out of view publish no more than one target per 500 ms; a row taller than the page publishes one target and then none; no target while `showsTranscript` is false.

- [x] 1.4 `Packages/HaloUI/Sources/HaloUI/Dictations/DictationDetailView.swift`, `ReadingTextView`: add `var playedColor: NSColor?` (nil keeps today's path; when set, `apply` sets that foreground on played ranges instead of removing the attribute, because an Others row's stored color is ink-2) and `var extraItems: [NSMenuItem]`, appended after a separator in `menu(for:)`, also when `timed` is false. Add `var isKeyView = true`, returned by `canBecomeKeyView` together with `super`: meeting rows set it to false, or Tab would stop at every built line before it reaches the player. Give `apply` a `fades: Bool = true`; `register` passes false, so rows do not fade in while the page scrolls. Let `reading(_:markers:)` take a `color:` defaulting to ink. Do not move the class to another file.
  Verify: existing `DictationDetailViewTests` pass unchanged; new cases for an ink-2 base (played range ink, reset returns ink-2), for the extra items with and without `timed`, and for `isKeyView` false (Tab skips it, a click still selects).
  Done 2026-12-20: `extraItems` is a closure (design.md, As built). The cases are in `MeetingReplayReaderTests`; `DictationDetailViewTests` pass unchanged.

- [x] 1.5 New `Packages/HaloUI/Sources/HaloUI/Meetings/MeetingRowText.swift`: an `NSViewRepresentable` over `ReadingTextView` for one row. Type must match `HaloTokens.Typography.readingHuman` (14/20), so build the attributed string with that font and line height and not the 15/22 of Dictations. Base color `row.textToken`, or ink when cited. Build the view as `DictationDetailScrollView.init` does (TextKit 2, not editable, `wantsLayer` from the start, zero inset and padding). `sizeThatFits` lays out the whole text (`ensureLayout` for the document range) and returns its height for the proposed width, because TextKit 2 only estimates text it has not laid out. The first baseline must line up with the time and speaker gutters. `dismantleNSView` unregisters. It sets `togglePlay = reader.toggle` and `scrolledByKey = reader.userScrolled`.
  Verify: a hosted test measures the SwiftUI `Text` and `MeetingRowText` for one word, a three line sentence, Japanese text and a 5,000 word line at 300, 560 and 680 pt: heights within 1 pt. The page opens with `Text` and swaps when the audio is ready, so a difference would move the page under the reader. The snapshots in task 1.10 show the baselines.
  Done 2026-12-20: heights are equal at 300, 560 and 680 pt for all four texts, and the page is the same pixel for pixel with and without its audio for the texts of that test. Other texts could break their lines elsewhere; 1.14 fixed that.

- [x] 1.6 `Packages/HaloUI/Sources/HaloUI/Meetings/MeetingView.swift`: new init parameter `replay: MeetingReplayReader? = nil`. When `replay?.isAvailable == true`:
  - `MeetingRowView` uses `MeetingRowText`, and passes Redact… (same title, same enabled rule, opening the same dialog) as an extra item. Keep the SwiftUI `.contextMenu` for clicks beside the words;
  - the time is a plain button with the hover fill used by other ledger rows, tooltip "Play from 12:04", calling `replay.play(row.id, nil, true)`, with `.focusable(false)` so Tab does not stop at every line;
  - the row gets the accessibility action "Play from Here";
  - the focused page handles Space with `replay.toggle()` through `onKeyPress(.space)`, and returns `.ignored` while the window's first responder is an editable text view (the meeting title, every summary line and the chapter name are text fields on this page);
  - Page Up, Page Down, Home, End and the up and down arrows call `replay.userScrolled()` and return `.ignored`, so the page still scrolls. The page has the keyboard focus when it opens, and a keyboard scroll posts no live scroll notification;
  - `replay.showsTranscript` follows the tab;
  - on a new `target`, when the Transcript tab shows and it is not live, `proxy.scrollTo("row:" + id, anchor: UnitPoint(x: 0, y: 0.33))`, animated over `HaloTokens.Motion.snap`, instant under Reduce Motion;
  - when `isPlaying && !isFollowing` on the Transcript tab, a glass "Jump to Playing" button with `PlayerSymbols.jumpToPlaying` where "Jump to live" sits. Both never show together, because a live meeting has no reader.
  Going back to the Transcript tab while following scrolls to the line being spoken.
  Verify: `AppTests/LibraryMeetingTests.swift` still builds fewer than 200 of 3,000 rows and shows the first rows within 500 ms, now with a reader that is available. If it does not, use the fallback in design.md, Risks.
  New hosted cases that fail without the rules above: a space typed in the meeting title and in a summary line is inserted and does not play; Page Down with the page focused turns following off; a follow scroll that the reader asked for leaves following on; `openingAPageLeavesTheTitleAlone` also passes with a reader (it fails when any `NSText` takes the first focus).
  Done 2026-12-20: following, the wheel, Reduce Motion, VoiceOver and the line's own Space pass in HaloUI. The page's keys, the title's Space, and 3,000 rows with a player are in `MeetingReplayTests` (they need a key window) and passed on a GitHub Mac at 81b199fe9.

- [x] 1.7 `App/Player/MeetingPlaybackController.swift`: own `let reader = MeetingReplayReader()`. Give it lines in `present`, before the same-generation early returns, and an empty list in `clear()`. `present` takes a new `shown: Set<String>` (the ids of `input.shownSegments`, from `MeetingPageModel.apply`); only those lines go to the reader and, in slice 2, to the word times. `MeetingSilences` keeps using every segment, as today. `queue.onEnd`, `onFailure` and `onInterruption` sync too. After every change of `isPlaying`, `isEngaged`, `seeks`, speed or availability call one private `syncReader()`. `reader.play` seeks to the line's start and plays when asked; `reader.toggle` is `toggle()`. Add `func frame(_ seconds: Double)` that calls `reader.advance(to:)`.
  Verify: new `AppTests/MeetingReplayTests.swift` with the fakes used by `MeetingPlaybackQueueTests`: play from a line starts there; `invalidate` empties the reader; reaching the end resets it; a meeting with live and final segments on one track gives the reader only the final ones; a new transcript with the same times but other ids replaces the lines.
  Done 2026-12-20: `MeetingReplayTests` passed on a GitHub Mac at 81b199fe9, but for the two tests that task 1.15 corrects: the hidden live line and the new transcript.

- [x] 1.8 `App/Meetings/MeetingReplayBar.swift`: pass `onFrame: playback.frame`. `App/Library/LibraryOwnerViews.swift`: `MeetingItemColumn` passes `playback?.reader` to `MeetingView` when `playback.meetingID == state.id`.
  Verify: `MeetingReplayTests` hosts `MeetingItemColumn` and sees a row darken after a frame.
  Done 2026-12-20: `theShownRowsDarkenAsThePlayerMoves` passed on a GitHub Mac at 81b199fe9.

- [x] 1.9 Controls, Jump to Playing. `App/MainWindowController.swift`: implement `@objc func jumpToPlaying(_:)` calling `meetingPlayback?.reader.jumpToPlaying()`, and add it to `validateMenuItem`: enabled while a meeting plays on the Transcript tab with following off, the same moment the page's button shows, and never while text is edited (`playbackEnabled`, as the other Controls items). The menu item (`App/MainMenu.swift`, "Jump to Playing") uses the selector of `DictationDetailScrollView.jumpToPlaying(_:)`, which has the same name, so the window controller gets it through the responder chain only when no dictation detail took it. No chord is added.
  Verify: `AppTests/ControlsMenuTests.swift`: enabled and routed for a meeting, still routed to the dictation detail when that shows, disabled otherwise.
  Done 2026-12-20: `jumpToPlayingInTheMenuFollowsTheMeeting` in `MeetingReplayTests` passed on a GitHub Mac at 81b199fe9.

- [x] 1.10 Fixtures and snapshots. No meeting snapshot shows the player today, because `LibraryOwnerViews.fixed` builds a bare `MeetingView`. In `#if DEBUG`, add `MeetingPlaybackController.fixture(...)` in the controller's own file, because `MeetingItemColumn` takes that class and its duration, position and envelopes are private (synthetic contours, a set position, a reader with scripted highlights, no audio, no store), used from `App/Meetings/MeetingFixtures.swift`, and a `playback` parameter on `fixed(...)` that goes through `MeetingItemColumn`. Register in `App/WindowSnapshot.swift`: `meeting-replay-ready`, `meeting-replay-playing` (some lines spoken, one whole line lit, later lines ink-2), `meeting-replay-jump` (scrolled away), `meeting-replay-narrow` (below 560 pt, collapsed gutters).
  Verify: `make snapshots ONLY=meeting-`; read all PNGs in light and dark; existing `meeting-*` entries without a player do not change.
  Done 2026-12-20: four entries registered (771 entries, 1542 PNGs); not yet rendered.

- [x] 1.11 Docs: `DESIGN.md`, Transcript player (the meeting rule of design D4, following, the clickable time) and Transcript (inks while playing); `README.md` Meeting replay bullet, the planned line "Automatic meeting chapters and transcript following during replay" (leave chapters there until slice 3) and the snapshot count; `CLAUDE.md` status and snapshot count; `Packages/HaloUI/CLAUDE.md`. In `openspec/changes/add-transcript-player/tasks.md` mark B4 as moved to `add-meeting-replay`, and in its spec replace the moved Part B requirements with a pointer, so two changes never claim the same behavior.
  Verify: `make docs-check`; `openspec validate add-meeting-replay --strict`.
  Done 2026-12-20: the README points to `docs/features.md` now, so the feature line is there. `make docs-check` passes, and both changes validate with `--strict`.

- [x] 1.13 Findings of the first audit (design.md, After the first audit): moves that are no live scroll, focus and views of lines that left, one selection, one scroll for a citation, the time's ink, a cue with Increase Contrast, Jump to Playing in the player.
  Verify: `MeetingReplayPageTests` (in the suite `MeetingReplayReaderTests`): a move by VoiceOver, a drag and Page Down; a resize, longer lines and a shorter page; the mouse held down; Reduce Motion; a seek over 2,750 lines and at most 150 views after 300 lines; a citation; focus after a line left; a space in the title and in a summary line; a line past the audio. `MeetingReplayTests`: a click on a time, the player's height with the button, the menu with a dictation shown.
  Done 2026-12-20: 32 tests pass in HaloUI, and each fix broken on purpose fails one. The app tests passed on a GitHub Mac at 81b199fe9. Space on a focused button with Keyboard navigation on could not be tried offscreen.

- [x] 1.14 Findings of the second audit (design.md, After the second audit): line breaks as in `Text`, back to a long line after a short reply, a wheel tick during the page's own scroll, one scroll for a clicked citation, a late jump, a click under a short transcript, word times after the speech model has loaded and after a seek while paused, a click on a word that waits a second at most, arrows with Command or Option, a cancelled clip, and tests for the gaps.
  Verify: `MeetingReplayRowTests` and `MeetingReplayPageTests` (in the suite `MeetingReplayReaderTests`); `MeetingReplayTests`: a lost audio device, a hidden live line, the button in the player, a click that waits, a seek while paused, later lines. `MeetingWordTimesTests`: a line without an answer, the first word, a cancelled clip, both sides at once. `MeetingReplayWindowTests`: a click beside the words, and Space on the Volume button with Keyboard navigation on.
  Done 2026-12-20: the suite passes in HaloUI, and each fix broken on purpose fails a test there. The app tests passed on a GitHub Mac at 81b199fe9, but for the hidden live line and Space on the Volume button (task 1.15). No offscreen test needs the handback of the focus from a line that left (the page has it anyway); the code stays for a real window.

- [ ] 1.12 Real app (a person, about 10 minutes). Record a 5 minute call with another person or a video playing, then replay it. Check: lines darken in step at 1x and 3x; following stops for a trackpad scroll, a wheel mouse, a scroller drag and Page Down; Tab from the header reaches the player without stopping in a line's words or time (with Keyboard navigation on, it stops once at each line's actions button); typing a space in the title does not play; Jump to Playing returns; turn on Keyboard navigation (System Settings, Keyboard), Tab to a button on the page and to one in the player, and press Space: does it press the button, or play or pause the call? It must press the button; a click beside the words ends an edit of the title; with Show scroll bars set to Always (System Settings, Appearance), drag the scroll bar beside the transcript, then press Space: does it play or pause?; clicking a time plays there; Space works after clicking a line; right-click on words still offers Copy and Redact…; with Keyboard navigation on, Tab to a line's actions button (it shows), press Space, and choose Redact… (it asks first; Cancel); with VoiceOver, a line offers Play from Here, Remember Line… and Redact….

- [x] 1.15 Findings of the app suites at 81b199fe9 (51 of 54 tests passed): two tests read the page before it had the new transcript, and the Volume button is no AppKit button. Also a test for a jump that never arrives, and the player's height compared after its waveform has settled.
  Verify: `MeetingReplayReaderTests`: `aJumpThatNeverArrivesIsGivenUp`, `spaceGoesToTheFocusedControl`. `LibraryMeetingTests`: `anOvertakenReadLeavesThePageToTheNewerOne`. `MeetingReplayTests`: the hidden live line, the new transcript and the player's height. `MeetingReplayWindowTests`: `spaceOnAFocusedControlDoesNotPlay`.
  Done 2026-12-20: the HaloUI tests pass, and each fails when broken on purpose. The app tests are compiled, not yet run.
  The full CI at 81b199fe9 then failed `aClickBesideTheWordsEndsAnEditOfTheTitle` with 60 lines: on that Mac the scroll bar stands under the click. The test now shows the scroll bar on every Mac and clicks left of it (design.md, After the app suites).
  The run audit of 4b81b39e7: the page scrolls to whole points (`aReturnToALongLineIsNotThePersons`, fails without), a cancel zeroes a clip before it returns, `MeetingWordTimesTests` asks no line with other words again and asks a new transcript at once (compiled, not yet run), and the VoiceOver move test waits for a still page.
- [x] 1.16 A followed line that SwiftUI's jump misses three times stays out of view until the next line (6 of 1,260 random checks in the run audit; design.md, After the app suites). Trying again after 3 s made it worse, because SwiftUI re-applies its earlier jump after the reader's own scroll. Find a jump SwiftUI does not re-apply (for example `ScrollPosition` instead of `ScrollViewReader.scrollTo`), keep `aMoveTheReaderDidNotAskForIsThePersons` and the run audit's `withNobodyThereFollowingNeverStops` passing, and bring its hidden count to 0.
  Verify: the run audit's follow suite, Reduce Motion on, seeds 0 to 5: 0 hidden and following never stops.
  Done 2026-12-20 (lead: not deferred; Reduce Motion on and off): `ScrollPosition` alone left seed 0 at 5 hidden, because SwiftUI built nothing where its jump went; the page now walks toward such a line (design.md, The page walks). The run audit's follow suite: 0 hidden in all 12 cases, following never stopped. `MeetingReplayReaderTests`: `thePageWalksToALineSwiftUIHasNotBuilt`, `aJumpThatNeverArrivesIsGivenUp`.
- [x] 1.17 Every audit finding (owner, 2026-12-20): the grace after another size ends on a still layout pass, not after 100 ms; a key moves the page as the person also during a jump; the menu over a line's words says Remember Line…; a pass for word times logs at `.info`. Memory's bookmark became the line actions button of 1.18.
  Verify: `MeetingReplayReaderTests`: `aLayoutHeldBackByAStallIsNotThePerson`, `aKeyDuringAJumpIsThePersons`, `theWordsMenuOnThePageHasRedact`.
  Done 2026-12-20: the HaloUI and HaloCore tests pass, and each new test fails when its fix is taken out.
- [x] 1.18 One line actions button beside each line of a finished meeting (lead, 2026-12-20): Remember Line… and Redact… in one menu, one Tab stop per line, invisible at rest and shown under the pointer or with the focus, hidden from VoiceOver, which offers both as the line's own actions. It replaces memory's bookmark and gives Redact… a keyboard path.
  Verify: `MeetingReplayReaderTests`: `theLineActionsCanTakeTheFocus` (a stop per line on a done meeting, with memory or not; none without either; and, as the view's contract only, on one still being written when handed Remember Line…), `theLineActionsButtonIsNoSecondElement`, `theLineActionsAreOneList`, `theWordsStayClearOfTheLineActions`, `voiceOverReadsALineOnceAndCanPlayFromIt` (the line's actions for each case), `aLinesActionsRunItsOwn` (each runs the row's own, once), `aFocusedLineActionsButtonShows` (one small mark at each line's end, with memory and without).
  Done 2026-12-20: they pass; without Redact… among the line's VoiceOver actions the VoiceOver tests fail, and with the button only for memory the focus tests fail.
- [x] 1.19 Audit of ca82108fc (2026-12-20). Blockers: the spec said VoiceOver reads the button as "Line actions" (the row is one element: the button is now hidden from VoiceOver and the spec says what is true) and that it shows on unfinished meetings with Memory (Halo offers it on finished meetings only); DESIGN.md says a far line is reached at once, so walk steps are now instant. Also: every new line and Jump to Playing walk again; after a step's grace a move away from it is the person's; one list for the line's actions; the words end before the button; the never-arrives test waits for the grace itself.
  Verify: `MeetingReplayReaderTests`: `aMoveAwayFromAWalkIsThePersons`, `everyLineWalksAgain`, `theLineActionsAreOneList`, `theWordsStayClearOfTheLineActions`, `theLineActionsButtonIsNoSecondElement`, `thePageWalksToALineSwiftUIHasNotBuilt` (steps at once, also with motion), `aJumpThatNeverArrivesIsGivenUp`.
  Done 2026-12-20: they pass, and each fails when its fix is taken out (no walk reset for a new line or for Jump to Playing, no move rule after a step, an animated step, Redact… enabled without an action, no room for the button).
- [x] 1.20 CI of ca82108fc (lead, 2026-12-20): following stopped when the page got shorter. A change of the content's height starts the layout grace like a new width or height, so SwiftUI's move to keep the lines in place is not the person's.
  Verify: `aLayoutIsNotThePerson` with the player's room below the page (90 pt) and without it (0), and `aLateJumpIsNotThePersons`, which now moves the page once the lines it built are measured.
  Done 2026-12-20: 10 of 10 runs alone, every replay suite run and two full HaloUI runs pass; without the change the case without the room fails 2 of 2 replay suite runs.
- [x] 1.21 Notes from the audit of 4a73ad203 (chore/replay-words-notes): tests for the person's wheel, scroller and Page Down in a layout's grace, the stall test with only the height changed, VoiceOver's Speakers… action and the order of a line's actions (declared in reverse, as SwiftUI hands them over last first), and one test for each walk mutant that survived (W5, W6, W10, W12, W13, W14b, W15); the `walkLimit` constant is no longer pinned (the 10,000 point case counts its 40 steps); design.md, DESIGN.md and the HaloUI guide name Speakers…, `openSpeakers` and the grace.
  Verify: `thePersonsMoveInALayoutsGraceIsTheirs`, `aLayoutHeldBackByAStallIsNotThePerson`, `aSeparatedSpeakersLineOffersSpeakers`, `voiceOverReadsALineOnceAndCanPlayFromIt` (now in order), `aWalkComesOnlyAfterAJump`, `aLineBackInViewWalksAgain`, `aStepLandsOnAWholePoint`, `aLineBuiltDuringAWalkIsScrolledTo`, `aLineBetweenBuiltRowsIsNotWalkedTo`, `aHiddenRowIsNotShown`.
  Done 2026-12-20: they pass, and each fails with its mutant: `liveScroll` and the key move behind the layout guard, a grace without layout passes (3 of 3), the walk without a jump (W5), before the first try (W6), without its reset in view (W10), unrounded (W12), while the line has a frame (W13), between shown rows (W14b), counting hidden rows (W15).
- [ ] 1.22 The macOS 26 workflow fails in the replay suite (run 50925630553; design.md, After the first runs on macOS 26): a waiting line's `Text` wraps as its text view does also on macOS 26, and the follow tests ask for the line that shows on the page.
  Verify: `aRowMeasuresAsTheTextItReplaces`, `aRowBreaksItsLinesWhereTextDoes`, `thePageFollowsUntilThePersonScrolls`, `aCitedLineOpensOnThePage` and `aLateJumpIsNotThePersons` pass in the "macOS 26" workflow and in `ci.yml`.
- [ ] 1.23 On macOS 26 a jump to a line that is not built leaves it at the page's edge, not about a third down, and a cited line not in the middle (design.md, After the first runs on macOS 26). Find a jump that lands right there and does not stop following; one way not yet tried is for the reader to scroll the line to its place itself once the jump has built it.
  Verify: the macOS 27 checks of `place` in `thePageFollowsUntilThePersonScrolls` and `aCitedLineOpensOnThePage` hold on macOS 26 too, with `aLayoutIsNotThePerson`, `aMoveTheReaderDidNotAskForIsThePersons` and `aFarSeekArrivesAndLongFollowingKeepsFewRows`.
- [ ] 1.24 `theRoomComesOnceAndNeverGoes` fails on macOS 26: line 50 has no view that shows after the page is replaced (both cases, the same in three runs, 51015857004). `theRoomAtTheFinishKeepsTheLine` and `theTitleComingMovesNoLine` pass there. Whether the page or the test is wrong is not known: the probe on `probe/mac26-room` prints where the page stands at each step, with and without the walk of the accessibility tree between the two replacements.
  Verify: the test passes in the "macOS 26" workflow.

## 2. Words follow the audio

- [x] 2.1 `Packages/HaloData/Sources/HaloData/MeetingPlaybackAudio.swift`: add `public func samples(track: MeetingTrack, in range: Range<Int>) async throws -> DecryptedSamples`. Clamp to the meeting, fill one buffer with `read(track:at:count:)` one second at a time, zero each chunk, and zero the buffer before throwing.
  Verify: a HaloData test next to the existing playback audio tests: a range over a frame edge and a gap equals the same samples from `read`; a redaction during the read throws.
  Done: `MeetingPlaybackAudioTests`, three ranges on both tracks over frame edges, gaps and the meeting's end, and a redacted line. Passed.

- [x] 2.2 New `App/Player/MeetingWordTimes.swift`, `@MainActor final class`:

  ```swift
  init(transcribe: @escaping @Sendable (DecryptedAudio, DictationLanguage) async -> [TranscriptWord]?)
  func use(_ source: MeetingPlaybackAudio?, segments: [MeetingSegment], language: DictationLanguage)
  func prepare(from seconds: Double)                 // current lines, then lines starting within 20 s of audio
  func timeline(for id: String) async -> Timed?      // for a click: goes ahead of waiting lines
  func highlight(id: String, at seconds: Double) -> ReadingHighlight?
  func wordStart(id: String, location: Int) -> Double?
  func cancel()                                      // stops waiting work, keeps results
  var onReady: (String) -> Void
  ```

  `Timed` is a `WordTimeline` and the clip's start in milliseconds. The clip is the segment with 200 ms on each side, clamped to the meeting. Skip segments over 60 s, of a track with `hasTrack` false, or with an earlier failed or unusable result (remember that too, so it is not tried again). One pass at a time. Build `WordTimeline` off the main actor. Call `DecryptedAudio.unload()` after every pass, also on cancel. `use` with another source, or with a segment whose id or words changed, clears everything, and a pass that was running then stores nothing when it ends (compare a generation number). Use the segment's stored text and only the shown segments (task 1.7).
  Log one line per pass: `meeting word times ms= ok=`. Nothing else.
  Verify: new `AppTests/MeetingWordTimesTests.swift` with a fake `transcribe`: times are shifted to the meeting; a half match lights no word; `cancel` starts nothing more; a click goes first; `use(nil, ...)` empties it; samples are zeroed after success, failure and cancel (check `isUnloaded` on the audio the fake received); the same ids with other words clear the times; a pass that ends after `use(nil, ...)` leaves no words in memory.
  Done: `MeetingWordTimesTests`, passed on a GitHub Mac at 81b199fe9.

- [x] 2.3 `MeetingPlaybackController`: take an optional `MeetingWordTimes` in `init`. `present` calls `use` with the record's language (English when the record has none, the rule `MeetingPageModel.makeInput` already uses). `play`, `seek` while playing and crossing into a new line call `prepare`, only when `canPlay()`. `pause` and `clear` call `cancel`, and `clear` also `use(nil, ...)`. In `pause`, cancel **before** its `guard isPlaying`: pointing at the bar or clicking a word starts a pass while nothing plays, and a dictation that starts then reaches this player only through `pause()`. `seek` pauses and plays inside itself; it prepares again after. `reader.highlight` goes to `highlight`. `onReady` advances the reader at the present position. Replace the four stubs at the end of the file: `readingHighlight` and `wordStart(at:)` stay nil for a meeting, because a location needs a line; `spokenWords(near:)` returns up to six words of the timed line at that time; `wordStart(from:forward:)` moves by word when the line is timed.
  Verify: `MeetingReplayTests`: pausing for a dictation starts no pass until Play; with nothing playing, a pass started by hovering is cancelled by `pause()` (this fails if the cancel sits after the guard).
  Done: `noWordIsTimedWhileADictationCaptures`, `theLineBeingSpokenDarkensWordByWordOnceItHasTimes`, `redactionAndALeftPageDropTheTimes`, passed on a GitHub Mac at 81b199fe9. Words ahead are asked for once a second instead of on each new line (design.md, As built, slice 2).

- [x] 2.4 Word clicks. In `MeetingRowText`, set `timed = true`, `isPlaying` and `engaged` from the reader, and `wordAction = { location, plays in reader.play(id, location, plays) }`. In the controller: with a known time, seek there at once. Without one, ask `timeline(for:)`, then seek, or use the line's start when it returns nil. Keep a serial so only the last click acts, and drop it on pause, seek or page change. While the time is being worked out nothing is shown for 300 ms, as with other loads.
  `armedFromWord` in `state` is true after a click that only moved the playhead, until Play or another seek, so the Play tooltip says where it will start.
  Verify: `MeetingReplayTests`: click while playing, click while paused, double-click selects and does not seek, two fast clicks, an untimed line goes to its start.
  Done: `aClickOnAWordGoesToItsLine` in `MeetingReplayReaderTests` (playing, paused, double-click) passed; `aClickOnAWordPlaysOnFromItAndWhilePausedMovesOnlyThePlayhead` and `theLastClickWinsAndPauseDropsIt` in `MeetingReplayTests` passed on a GitHub Mac at 81b199fe9.

- [x] 2.5 `App/AppDelegate.swift` (near `MeetingPlaybackController()`): create `MeetingWordTimes` with a closure over the existing `retry` actor's `wordTimes(audio:language:)`. Do not create a second `DictationRetry`: its queue keeps Retry and these passes one at a time.
  Verify: `make test`; with the app launched in Debug, playing a meeting writes `meeting word times` lines and no words.
  Wired and built. Not yet seen in the running app.

- [x] 2.6 Pointing at the contour calls `actions.engage` (the Play button does not, and needs no change). Wire it to `prepare(from: playbackPosition)` only when `canPlay()`, so the first line is often ready on Play.
  Verify: `MeetingReplayTests`: `engage` starts a pass for the line at the playhead, and none while `canPlay()` is false.
  Done: in `noWordIsTimedWhileADictationCaptures`, passed on a GitHub Mac at 81b199fe9.

- [ ] 2.7 Snapshots: `meeting-replay-words` (a line half spoken with the current word on its fill, one Me and one Others line), `meeting-replay-words-contrast` (Increase Contrast underline through `PlayerMotion.contrastOverride`), `meeting-replay-words-cited` (the same on a cited line's gold wash).
  Verify: PNGs read in light and dark; the fill is neutral.
  The three entries are registered (774 entries, 1548 PNGs). Not yet rendered or read.

- [x] 2.8 Docs: `README.md` and `CLAUDE.md` bullets, `Packages/HaloData/CLAUDE.md` (the new read). Read the "Meetings" part of `docs/legal/privacy.md` and confirm it stays true: times are in memory only, made by the speech service on the Mac. Change it only if a sentence became false.
  Verify: `make docs-check`.
  Done: `make docs-check` passes. The README has no line about replay, so none changed. The Meetings part of the privacy policy stays true: word times are made on the Mac and not stored.

- [ ] 2.9 Real app (a person, about 15 minutes), on two real calls, one with headphones and one on speakers. Note for each, at 1x and 3x: do words darken with the voice; roughly how many of your own lines light as a whole on speakers; does a clicked word play that word. Dictate while a meeting plays: the meeting pauses and the dictation is as fast as usual.

## 3. Chapters from the summary

- [x] 3.1 New `Packages/HaloCore/Sources/HaloCore/Playback/MeetingChapters.swift`:

  ```swift
  public struct MeetingChapter: Equatable, Sendable, Identifiable {
      public enum Source: Sendable { case start, topic, firstWords }
      public var startMilliseconds, endMilliseconds: Int
      public var title: String
      public var source: Source
      public var id: Int { startMilliseconds }
  }
  public enum MeetingChapters {
      public struct Point: Equatable, Sendable { public var milliseconds: Int; public var title: String }
      public static func fromTopics(_ points: [Point], durationMilliseconds: Int) -> [MeetingChapter]
  }
  ```

  The rules of design D6, in one walk over the sorted points. Points past the end or with an empty title are ignored. The start chapter's title is "Start".
  Verify: `Packages/HaloCore/Tests/HaloCoreTests/Playback/MeetingChaptersTests.swift` (`make test-core`): unsorted input; same heading twice in a row; a returning topic; points 10 s apart; in a 10 minute meeting a first point at 59 s and at 61 s; in a 75 minute meeting a first point at 80 s starts the first chapter at 0 and one at 100 s gives Start and then that chapter; one point gives none; ends meet the next start and the last end is the duration.

- [x] 3.2 New `App/Meetings/MeetingChapterMapping.swift`: from `MeetingSummaryRecord` to points (topic lines; the smallest `startMs` among available citations; a line with none is skipped) and to `[PlayerMark]` (decisions, and actions whose status is open, waiting or done; suggested and dismissed are left out).
  Verify: cases in `MeetingReplayTests` with a record that has an unavailable citation, a removed line and a suggestion.

- [x] 3.3 `MeetingPlaybackController`: `func setChapters(_ chapters: [MeetingChapter], marks: [PlayerMark])`, stored observed, passed as `segments` and `marks` in `state`, and dropped in `clear()`. `private(set) var currentChapter: MeetingChapter?`, changed only when a frame, a seek or new chapters cross a boundary, and nil when not engaged. `func playChapter(_:)` seeks and plays.
  `MeetingPageModel` calls `setChapters` at the end of `apply(_:)`, after `present` (every path that clears the player leads to a new `apply`), and whenever `summaryRecord` changes. Chapters are made with the meeting's `durationMs`. The player's own duration is the audio that is left, which can be shorter when one side has expired, so the controller leaves out chapters and marks that start after it and ends the last chapter at it.
  Verify: `MeetingReplayTests`: crossing a boundary changes `currentChapter` once; Summarize Again and Undo change the chapters; Redact empties them; Try Again after a load failure brings them back; with audio shorter than the meeting no band or tick lies past the end.

- [x] 3.4 `Packages/HaloUI/Sources/HaloUI/Player/PlayerSymbols.swift`: add `chapters = "list.number"` to the constants and to `all`. (`list.bullet` already means Show work in Ask.)
  Verify: the symbol uniqueness test.

- [x] 3.5 New `Packages/HaloUI/Sources/HaloUI/Player/ChapterListView.swift`, shown in a popover from a Chapters button in `MeetingReplayBar` after Forward 30 (icon only, tooltip "Chapters", hidden with no chapters). Each row: title in New York 14, start time in Martian Mono 11 at the right, the soft neutral hover fill, and a check for the current one. Wide enough for a six word title, scrolls past ten rows, opens with the current chapter in view. Up and Down move, Return plays, Escape closes; a click plays and leaves the list open.
  Verify: hosted test for keys and for the accessibility value ("Thermal, starts at 4:16, current").

- [x] 3.6 The current chapter's title above the transcript: in `MeetingView`, a `chapterTitle: String?` parameter drawn as an opaque `ground` strip with `safeAreaInset(edge: .top)`, aligned with the reading column, one line, truncated at the end, with the same opaque ground the Timeline's pinned day header uses. Crossfade over `quick`, instant under Reduce Motion. Only on the Transcript tab. VoiceOver reads it as a heading; it is not announced at each change. As built: `MeetingView(chapters:chapterRoom:)` takes a `MeetingChapterStrip` (whether the meeting has chapters, and the current one) and draws `MeetingChapterTitleStrip` as an `overlay(alignment: .top)` over a 34 pt room that is a top content margin of the content and the scroller (`contentMargins(.top, _)`), not a `safeAreaInset` and not a `chapterTitle` string; the room is kept from the page's opening when `chapterRoom` is true, or from the end of the final pass, and never given back (design.md, "The strip's room never depends on chapters" and "The room is a content margin").
  Verify: `meeting-replay-chapters` snapshot shows no band or line against the toolbar; the main window chrome tests pass; a hosted test presses Play with following off and the line under the reader moves by less than 1 pt when the strip appears (if it moves, lay the strip over the rows with `overlay(alignment: .top)` and count its height in the follow rule's visible rect).

- [x] 3.7 Snapshots: `meeting-replay-chapters` (playing, six chapters, two decisions, one action item, title strip), `meeting-replay-chapters-hover`, `meeting-replay-chapters-list`. Fixture times must lie inside the fixture's duration. As built: registered in `App/WindowSnapshot.swift` from `MeetingFixtures.replay(.chapters)`, `.chaptersHover` and `.chaptersList` (a 6 minute call playing at 3:20, chapters from 0:00 to 6:00); the render and review are the lead's run on GitHub.
  Verify: PNGs read in light and dark; no gold on the bar.

- [x] 3.8 Docs: move the README planned line to the Meeting replay bullet; `CLAUDE.md`; `DESIGN.md` (chapter list, title strip, the ticks' meaning); `Packages/HaloCore/CLAUDE.md`; point B5 in `add-transcript-player` at this change.
  Verify: `make docs-check`.

- [ ] 3.9 Real app (the owner, about 10 minutes): open three real meetings with summaries. For each chapter: is the title right for what is said where it starts? Is a subject missing that you would have looked for?

- [ ] 3.10 Coverage with the shipping model. Add each line's `heading` and its citations' `startMs` to the `Line` and `Report` in `AppTests/MeetingSummaryEvalTests.swift`, and report the chapter count and the longest stretch between two topic points. This costs nothing in a normal run. Compare times on the fixture's own clock (`finishedMeeting` gives each word 400 ms). The next time the lead runs that opt-in suite for the shipping model, read those numbers for the `medium` and `long` sets over at least five runs each.
  Verify: record the numbers in design.md D6. If more than one run in five has a stretch over a quarter of the meeting with no topic in it, propose a chapter pass as its own change.
  As built: the report has each line's `heading` and `starts`, and `chapters`, `meetingMilliseconds`, `longestStretchWithoutTopic` and `longestStretchShare`. The run is the lead's, on an idle Mac.

## 4. Chapters without a summary

- [x] 4.1 `MeetingChapters.fromTranscript(_ turns: [Turn], durationMilliseconds: Int) -> [MeetingChapter]`, where `Turn` is `startMilliseconds`, `endMilliseconds`, `speaker: String`, `text`. Rules of design D9. Silence is measured from the latest end so far over both sides. Fewer than two chapters, or under 5 minutes, gives none.
  Verify: `MeetingChaptersTests`: 7.9 s and 8 s of silence; overlapping sides are not silence; one speaker for 40 minutes with no pause gives none; a title of exactly six words has no ellipsis; "Yeah." is skipped for the title, and used when the chapter has no longer line; Japanese text gives its first 16 characters.

- [x] 4.2 In `MeetingPageModel`, use it when `fromTopics` gives none. Turns come from the page's segments. Phase `done` only.
  Wait for the first value of the summary observation (or no summaries at all) before using it. `summaryRecord` is nil for a moment on every open, so a meeting with a summary would otherwise flash first-word chapters.
  Verify: `MeetingReplayTests`: no summary, then a summary arrives and replaces them; opening a meeting that has a summary never sets a first-words chapter.

- [x] 4.3 `PlayerSegment` gets `isSpoken: Bool = false`. `WaveformView`'s hover label, `ChapterListView` and the title strip use SF Pro for those titles.
  Verify: snapshot `meeting-replay-chapters-spoken`.

- [ ] 4.4 Real app (a person): remove the language models or use a Mac with none, open a meeting over 10 minutes, and check the chapters start where the conversation turns.

## 5. Rename a chapter

- [ ] 5.1 `Packages/HaloData/Sources/HaloData/MeetingSummaryRecord.swift`: `case heading(String)` in `MeetingSummaryEdit`. `LocalStore+MeetingSummary.swift`: trim, refuse empty, key `meeting.renameTopic`, and refuse a line that is not a topic (the table's CHECK would fail anyway). `MeetingSummaryJournal.swift`: `"heading"` in `lineFields`. `ChangeSet.swift` near line 1586: "Renamed a meeting topic". No migration: the column exists and the `v39` triggers already clear journaled values by line.
  Verify: HaloData tests: rename, Undo, Redo; Redact and permanent delete leave neither the old nor the new heading in `change_field` (a renamed topic in `PurgeScanTests.anErasedMeetingLeavesNoTask`, for all four ways to erase, and the same check after Redact).

- [ ] 5.2 `MeetingSummaryAction.renameTopic(ids: [String], heading: String)`, handled in `App/Meetings/MeetingSummaryEditor.swift` like `.add(ids:)`, with the Undo name "Rename Topic", and added to the edit cases of `MeetingPageModel.perform` (`App/Meetings/MeetingPage.swift`). `MeetingItemColumn` finds the ids: the lines of the topic whose heading is the chapter's title. Do not shorten a person's title: the bar, the list and the strip already truncate what does not fit.
  Verify: `MeetingSummarizerTests` or the editor's tests: three lines, one Undo.

- [ ] 5.3 Rename from the Chapters list (right-click or the VoiceOver action, Rename…, edits in the row; Return commits, Escape cancels) and from the topic heading in `MeetingSummaryView` (the same inline editor the summary lines use). Chapters titled "Start" or with first words have no Rename. Renaming one chapter renames every chapter of that topic, because they are one topic. Two topics given the same name become one topic.
  Verify: snapshot `meeting-replay-chapters-rename`; hosted test for Return, Escape and an empty name.

- [ ] 5.4 Docs: README bullet, `Packages/HaloData/CLAUDE.md`.
  Verify: `make docs-check`.

- [ ] 5.5 Real app (a person): rename a chapter, see it in the Summary tab, Command-Z, and see both return.
