# Design: add-notch-meetings

Paths are relative to the repository root. Line numbers are from commit 3b5e97e42 and will drift; the symbol names are the reliable reference.

## Context

### What exists and is reused

| Piece | Where | Use here |
|---|---|---|
| `MeetingBarState`, `RecordingDot`, `MeetingNotice` | `Packages/HaloUI/Sources/HaloUI/FloatingBar/MeetingBar.swift`, `FloatingBarView.swift` | The same state, labels, dot colors and words at the notch |
| `FloatingBarReducer.meeting(_:_:reduceMotion:)` | `FloatingBarModel.swift` | The leading wing's mark model |
| `MeetingCoordinator` (`activity`, `elapsedMilliseconds`, `level`, `offer`, `start`, `pause`, `resume`, `stop`, `perform`) | `App/Meetings/MeetingCoordinator.swift` | The only source of meeting state |
| `StatusItemController.Actions` (`openMeeting`; `startMeeting`, `stopMeeting`, `pauseMeeting`, `resumeMeeting` and `recordOfferedCall`, added for the dial and used by the status menu too) | `App/StatusItemController.swift` | Every dial control runs these |
| Tokens `wingMeeting` (72), `wingBadge` (24) | `Design/System/tokens.json` | Wing widths; no new size token |
| `TimerFormat.meeting` (`h:mm:ss`) | HaloUI | The timer |
| `NoticeCenter.FeatureToast`, `postToast`, `retireToast` | `App/Notices/NoticeCenter.swift` | The offer and summary toasts |

### The old branch

There is no old notch meeting code. `git log --all -S` finds no `meetingSettled`, `compactMeeting` or `meetingWing` in any Swift file on any branch. What exists is the F1 text in `openspec/changes/add-notch-island/design.md` (states `meeting`, `meetingSettled`, `meetingPaused`, `meetingDictation`, decisions R4 and R5) and prototype pictures. Its widths, its 10 second settle and its "the dot stays beside the mark" rule are kept. Its asymmetric wings, its menu bar placement rules and its "Keep the meeting timer in the notch" setting are dropped (D2).

## Decisions

### D1. Three new shape states

Add to `NotchShapeState` (`NotchLayout.swift`):

- `.meeting`: wings 72 and 72 (`wingMeeting`), depth `metrics.h`.
- `.meetingSettled`: wings 24 and 24 (`wingBadge`), depth `metrics.h`.
- `.meetingCapture(hovered: Bool)`: a dictation inside a meeting, wings 72 and 72, hover depth as `.compactCapture`.

None is expanded. An open dial during a meeting reuses `.capturingDial`, which is already 320 wide with room for the timer right of the housing. New cases, not a flag on `.compactCapture`, because about twenty tests construct that case.

| State | Leading wing | Trailing wing |
|---|---|---|
| `.meeting`, recording | the live mark beside the housing, the solid 8 pt gold dot outside it | `h:mm:ss`, Martian Mono, ink-2 |
| `.meeting`, paused | the frozen ink-3 mark with the pause badge, the ink-3 dot | the frozen timer, ink-2 |
| `.meetingSettled`, recording | the gold dot, centered | empty |
| `.meetingSettled`, paused | an ink-3 `pause.fill` | empty |
| `.meetingCapture` | the dictation's mark, and the meeting's dot (or `pause.fill`) outside it | the dictation's own reading |

Recording and paused differ by shape, not only by color. Gold keeps its one meaning: Halo is listening.

### D2. The full form settles after 10 seconds

The full form shows for 10 s after a meeting starts, pauses or resumes, then settles.

Reason: wings 72 pt wide for an hour would cover the app's menu titles. "Stay wide while there is room" cannot work, because `MenuBarGaps` never knows the left gap (nil, counted as 0). The status item already shows the timer for the whole meeting (#195).

- **When Halo's status item is hidden behind the housing, the full form does not settle.** The dot has no words, and then no other place says a meeting is being recorded. DESIGN.md requires that consent is never ambiguous. The cost on such a Mac is what the bar costs today for a whole meeting (a moving mark), plus the mouse monitor and the 5 s gap read every compact form has.
- The settle waits while the pointer has the notch open or aware. A dictation neither extends nor restarts the 10 s.
- No setting. The status item has the timer, and hovering shows it.

The settled shape reaches at most 30 pt past each side of the housing, over the menu bar. Rejected: a wing on the right side only, through `NotchShape.tilt`. It would cover no app menu, but the dot would change sides whenever a dictation starts. If the check on a real Mac (tasks.md 1.12) finds a covered menu title, that is the change to make.

### D3. The settled dot is idle

While `.meetingSettled` is drawn there is no display link, no timer of the notch's own, no global mouse monitor and no five-second window list read. The panel commits once a minute, for the VoiceOver value (D4). The housing sensor is on and the panel ignores the mouse, so clicks beside the housing reach the menu bar. Hovering the housing shows the full form, and the usual dwell or a click opens the dial.

In `IslandHost.render` this means `hitTester.setShape(nil, ...)`, `gapsPeriodic(false)`, `region(of:)` treating `.meetingSettled` as `.rest`, and the sensor being on. **The sensor is set in two places and both must change:**

```swift
// top of render(), runs on every render, also when nothing is committed after it
canvas.sensorActive = env.sensorOn && (committed == nil || committed == .meetingSettled)
// just before canvas.commit(...)
canvas.sensorActive = shape == .meetingSettled && env.sensorOn
```

Today the first line turns the sensor off whenever a shape is committed, and `render()` then returns early when the content is unchanged. Changing only the second line would leave a settled notch that cannot be opened after the next app switch.

**One difference from rest:** the membrane swell (`add-notch-membrane`) does not show, because its window needs `committed == nil`. The full form on hover is the answer to the pointer instead. Making the membrane work around a drawn shape is not worth its risk.

### D4. Meeting facts reach the renderer on their own path

`IslandLiveLink.push()` reads settings and devices, so it must not run every second. Add:

```swift
/// HaloUI, Island/MeetingPresence.swift
public struct MeetingPresence: Sendable, Equatable {
    public enum Phase: Sendable, Equatable { case recording, paused }
    public var phase: Phase?          // nil: no meeting is open
    public var elapsedSeconds: Int
    public var offerAppName: String?  // a call Halo offers to record
}
```

`IslandLiveLink.attach(meetings:)` observes `activity`, `elapsedMilliseconds` and `offer` with its own `withObservationTracking` and calls `IslandHost.setMeeting(_:)`. The host stores the value. It renders when `phase` or `offerAppName` changed, when a shape that shows the timer is drawn, or when the whole minute changed (otherwise VoiceOver would read the minute at which the meeting settled). `MeetingActivity.processing` maps to nil, as on the bar.

A change of `phase` calls `push()` first, because that is where the surface is chosen (D7), and then `setMeeting`. A tick calls only `setMeeting`.

The coordinator is created when the library opens, after the notch, so `attach` is called from `AppDelegate.startMeetings` beside `floatingBar?.attach(meetings:)`.

### D5. The hotkey path is unchanged

`IslandHost.hotkey` reads only the stored `MeetingPresence`. It commits `.meetingCapture` instead of `.compactCapture` when a meeting is open. No new read, lock or observation runs on that path.

### D6. One surface draws the meeting

`NotchEnvironment` gains `meetingOnNotch`, which is true exactly when `notchDraws` is. `NotchBarSink.setPresentation` gains that flag, and where `FloatingBarMeetingChoice.make` would return `.meeting` it returns `.dictation` when the flag is set. The bar then follows its ordinary presentation and stays out. **Only the meeting moves, not the call offer:** `.notice(.offer)` still shows on the bar until slice 3 makes it a toast. The flag is also set when no meeting is open, so returning early would lose every offer on a notched Mac between slices 1 and 3.

| Halo is | Notch is the surface | Bar is the surface |
|---|---|---|
| shown | full, then settled; dial on hover | the bar, as today |
| hidden for 1 hour or until relaunch | the settled dot (the full form while the status item is hidden, D2), no sensor, no dial | the bar, as today (DESIGN.md Hidden) |
| hidden while presenting, or locked | nothing | nothing |

The status item carries the timer in every row. In full screen the menu bar shows only when the pointer is at the top, which is also where the full form shows.

### D7. The surface holds during a meeting

With "Show Halo in: Automatic" the surface follows the pointer's display, and `push()` picks it again on every change. A meeting would jump between notch and bar for an hour. While a meeting is open the surface is chosen again only when: the meeting starts, pauses, resumes or stops; a dictation starts or ends; "Show Halo in" changes; or the notch becomes available or unavailable (lid, mirroring, display).

A dictation's start chooses on the hotkey path (`IslandLiveLink.hotkey()`), as it did before this change, so a dictation shows on the display that holds the pointer. That path does not ask the hold. The hold decides in `push()`, which does not choose while a dictation captures.

Opening the lid makes the notch available, so a meeting on the bar returns to the notch at once when the pointer is on the built-in display, and at the next boundary otherwise.

`SurfaceSelector.longRunningCaptureActive` is never set by the app. It is removed with its test.

Known test gap (slice 1): no live link test moves the pointer to another display and checks that a pause or a dictation's start moves the meeting to the bar. `IslandLiveLink.currentSurface()` reads `NSEvent.mouseLocation`, which has no seam. The rule is covered by the pure `MeetingSurfaceHold` tests and by a link test that a phase change runs `push()` while ten ticks do not. A pointer seam in the live link would close the gap; it is left for a later change.

### D8. The meeting dial

New `DialInputs.Layout.meeting(paused: Bool)`, used while a meeting is open and no dictation captures. A dictation's own layout wins while it runs.

| Slot | Control | Status menu twin |
|---|---|---|
| 1 (primary) | Pause recording / Resume recording, `pause.fill` / `play.fill` | Pause Meeting / Resume Meeting |
| 2 | Stop recording, `stop.fill` | Stop Recording Meeting |
| 3 | Open meeting, `doc.text` | Open Meeting |
| 4 | Mark Moment, `flag` (slice 5; empty until then) | Mark Moment |
| 5 | Start dictation, `mic.fill` | Start Dictation |
| 6 | Live captions, `captions.bubble` (slice 4; empty until then) | Show Live Captions / Hide Live Captions |
| 7 | Quick Ask | Ask Halo… |
| 8 | More | none |

Pause is the primary control, not Stop. The pinned dial's focus starts on slot 1 and Return presses it, so a stray Return pauses and loses nothing. The owner's own stop has no Resume.

The meta row reads "Recording · stays on this Mac" or "Recording paused". The timer is right of the housing. The dial is the short one: the last dictation's words do not show over a meeting. Paste and Copy stay in the status menu and on their shortcuts.

There is no Recent slot here, so `DialInputs.recentAvailable` is false in this layout. Without that, pressing Show Halo Controls a second time would open the shelf of recent dictations over a recording. Open Meeting brings Halo forward; every other control leaves the frontmost app alone.

### D9. Record Meeting at rest

All eight slots of the rest dial can be full. Paste as Spoken gives up slot 4 and becomes the Option-click of Paste, which is what the status menu already does. Copy as Spoken becomes the Option-click of Copy. More still lists both, so VoiceOver and keyboard users lose nothing.

**`always-on` planned to share this slot** with Paste as Spoken (its design D13, `DialCatalog` index 3). Record Meeting keeps it, because a meeting is started more often than always-on is switched. Always-on's controls go in More; its plan says so too.

Slot 4 is Record Meeting (`record.circle`, the recorded chord). While a call is offered its label is "Record Zoom call" and it runs `recordOffer(pid:appName:)`, which records only that call. It is absent until the library opens. A first recording still opens the consent window, because the control runs `MeetingCoordinator.start(source:)`, which asks first. (Audit B1 to B3: the dial's meeting controls are one-way; see Risks.)

### D10. The call offer is a toast

`MeetingToasts.key(for: .offer)` returns `"meeting.offer"` and the offer uses `FeatureToast` with Record and "Not now" (the words `MeetingNoticeAction.notNow` has today). The bar's offer card, `FloatingBarMeetingFeed`'s notice and timer, `MeetingCoordinator.onNotice`, `FloatingBarKind.meetingNotice` and `FloatingBarInput.Kind.meetingNotice` go, since nothing else uses them.

- **Tier P1, 20 s**, as on the bar. P2 waits while an app is full screen, which is when the offer matters most. A P1 toast can hold a later P1 toast for that time; Not now ends it. "Keep notices on screen" applies as to every toast: Longer makes it 40 s, and with Until I close them the offer stays until it is answered or the call ends. Rejected: 8 s like the stop toasts, because a missed offer can cost a whole meeting.
- **A dictation does not lose it.** Feature toasts use the `operationResult` row, which `NoticeQueue` puts back in the queue when a dictation starts and shows again with its full time (the #192 behavior).
- **It is retired** when the call ends, a meeting starts or Not now is chosen.
- **One change the owner can notice:** while Halo is hidden for an hour the offer waits with every other toast, instead of showing on the bar. The status menu's "Record Zoom call" is still there. Hide means hide, and one rule for all notices is simpler than an exception.
- The notice center announces the toast, so `MeetingAnnouncer` no longer announces the offer. The announcement keeps its words ("Record from the Halo menu or press Option-Command-R."), so `FeatureToast` gets one optional field, `announcement`.
- Record and Not now carry the call they were posted for (process and app name). Record checks it again when its task runs, so a call that ends in between starts nothing, and a kept Zoom button never records or silences the Teams call that replaced it.
- With the card gone, `MeetingNotice.status`, `showsRecordingDot` and `accessibilityLabel` go too, and the presenting hint's one text is the toast's.
- A toast action answers at once with true or false. Record checks that the same call is still offered, starts the work in a `Task` as the stop toast's Resume does, and returns true.

### D11. Summary ready

`MeetingSummarizer` gains `onWritten: ((String) -> Void)?`, called after a summary that Halo started by itself is stored. A summary the person asked for does not call it: they are looking at it. The toast is "Meeting summary ready" with Open, P2, info, key `meeting.summary`, with no meeting title in it. A newer one replaces an older one. It is not posted while that meeting's page shows in the key main window, and is retired when the meeting is opened or moved to Trash. `MeetingCoordinator.meetingTrashed(_:)` is the one place every move of a meeting to Trash goes through (its page and the stop toast); Delete Now and Empty Trash erase only meetings already in Trash.

As built: the coordinator owns the toast's meeting (`summaryWritten(_:)`, `meetingSeen(_:)`) beside the recovery toast's. A meeting page tells it when it is on screen and whether its window is key, so nothing in the library window changed. A summary finished after a relaunch posts too: Halo started it by itself. A summary often finishes while nobody is at the Mac; the queue already shows such a P2 notice again on return, but the notice center had dropped a feature toast's buttons by then, so the second showing was empty. `NoticeQueue.containsFeatureNotice` now counts a notice that waits for the return.

### D12. The parity test is the rule's teeth

`AppTests/NotchParityTests.swift` holds:

- `rendition(of: FloatingBarKind)`, an exhaustive `switch` with no `default` that returns the expected `NotchShapeState` or `.excluded("reason")`. A new bar state does not compile until someone decides its notch form. The test then drives `IslandHost` into each state and compares what it drew, so a wrong answer fails too.
- A table of the stored property names of `FloatingBarModel`, read with `Mirror`, each with its notch form or a reason. Other plans add to the bar with a property, not a state (`command-mode` a command flag, `styles-languages` a language code), and the `switch` alone would not see them.
- A table from every status menu item title to a `DialControlID`, "in More", or `.excluded("reason")`. No single state shows every title (Pause and Resume share an item), so the test applies the idle, dictating, recording, paused and offered states in turn and checks every item, hidden ones included.

As built, the test also checks that a row naming a dial control or More is true (some dial has the control under the same words, More has the row), and that its own comparison names a missing row. "Give a Command…" comes with `voice-ask-styles`, which adds its row.

`always-on` adds its state to `IslandHost.shapeState` after the meeting states and before the rest state, and to this test. If a meeting and always-on are both active, the meeting draws.

### D13. One captions card for both surfaces

One non-activating, click-through panel shows the last words of each side. It hangs 8 pt under the notch, or sits beside the bar (below it when there is room, otherwise above). One view for both surfaces means they cannot differ, and neither the notch shape nor the bar's size changes.

- Content: at most two rows, one per speaker, the side whose turn began last at the bottom, so both talking at once does not swap the rows every second. Each row is the speaker's name and at most the last two lines of what they said, in SF Pro 14/20 as in the transcript (DESIGN.md: a person's words are SF Pro, the machine's New York; the plan first said New York). Me is ink, Others is ink-2. The name is always written, so color is not the only sign.
- Source: `MeetingRecorderEvent.captions`. An update arrives about once a second per track, but its words change only once per block: the engine transcribes a track 11 s at a time, first after 13 s of it (`MeetingSession`). The two tracks have their own blocks, so one side's words can come up to 11 s after the other's.
- **Turns are told by the words' own times.** A side that said nothing for 3 s starts a new turn when it speaks again. The time between two updates says nothing about silence: at 11 s blocks it made every block a new turn, and the rows swapped while both sides talked (found by the audit of 2026-12-22). Tentative words can open a turn too: `LiveTranscriptUpdate.volatileStartMilliseconds` says when the first of them began, so two turns that begin within the same 2 s of context stand in their order.
- **The call heard through the speakers must not read as "Me".** `LiveTranscriptSegment.gated` does not say this: it marks words taken from voice-detected windows, and those are real words. Use `BleedDetector`, which `MeetingCoordinator.store` already runs: leave out a Me segment whose verdict is `bleed`. That verdict can come too early, because the microphone's copy can be confirmed before the call's words it repeats. So a segment said on speakers waits in `CaptionEchoFilter` until the call's track is transcribed past its end, and is compared once more (`BleedDetector.mayRepeatCall`). A fixed wait cannot do this: the audit showed that 3 s fail as soon as the tracks open 4 s apart.
  - **How far a track is transcribed** is new in the contract: `LiveTranscriptUpdate.transcribed`, the latest stretch without a hole. A window that failed starts a new stretch.
  - **What nothing can answer for is left out:** words said before the call's track began, while its tap was being rebuilt, or while no call audio is recorded at all. Only a line that overlaps such a hole goes; what was said before and after it stays (the audit of 2026-12-22 found that one lost moment took up to 24 s of the person's words with it). `MeetingRecorderEvent.othersMissing` names the holes. The `gap` events cannot: they leave out the seconds that were already saved as silence before a broken tap came back, and audio that came after its second was saved. A tap that is only idle, because nothing plays, has no hole except between the last saved second and its next sound. Two guesses are in it: a tap that starts again gives sound within 2 s or is idle, and a rebuild can have lost up to 5 s before it is reported, or less when the call was heard since.
  - **The reason.** While the call's audio is not recorded, or its captions could not open or are stuck (15 updates of Me without one of the call's), the card shows no words and says "On speakers, your words show only while Halo records and captions the call's audio too."
  - **One word heard differently.** The transcript's rule needs three shared runs of three words, and one different word breaks up to three of them, so a call sentence of five to seven words could show as Me. The card therefore also counts a line as the call's when the call said at least 60% of its words in the same order within 3 s. On the 365 call sentences of `Evals/meeting-summary`, with words exchanged at random, 0.1% then show as Me when 5% of the words differ and 0.4% at 10% (5.5% and 11.5% without it). It leaves out 6 of the person's 163 longer sentences there, against 1. How often the microphone's copy differs on a real Mac has not been measured.
  - **Short phrases.** For the same reason the transcript's rule never recognizes "Sounds good." A phrase with fewer counts as the call's while the call talks over it, and also when the call said the same words within 3 s. The price: a short "Yes, exactly." said over the call on speakers is only in the transcript. Said into a pause it shows.
  - **Me's tentative words** show only when they were said after the sound left the speakers, since nothing checks them.
  - **Order.** Words that wait hold back Me's later ones, so the order stays the one they were said in.
  - **Known limits.** An echo of five words or more of which more than 40% was transcribed differently from the call can still show. So can a few words of the call that the microphone's transcript joins to the person's own answer, with no sentence end and no second of silence between them: "Can you do that yes I will send it tonight" repeats too little of "Can you do that?" to count as the call's. A call app that stops its sound between its replies, which none is known to do, would cost the person's last line before each reply when it ends less than about 1.5 s before. A tap that stalls near the end of a block is noticed after 3 to 4 s, which can be after a line said in that moment was compared. While Meeting audio is no longer allowed but Halo has not noticed yet (60 s of silence and a probe), the call's track looks like silence.
- **A new language or a turned In person switch starts the card over.** The words it has go, and so do those said until then that are still being transcribed: they are in the old language, or were said "In the room" and would now read "Me".
- The other side's name is the meeting's own ("Others", or what the person renamed it to), as on its page.
- A language without live captions shows the sentence the meeting page already uses (`MeetingViewState.liveCaptionsUnavailable`).
- Before the first words, and after the card was hidden (it keeps none), it says "The next words show here."
- The panel's level is 24, one under the bar and the toasts (25) and under the notch (27), and the placement stays out of the corner of the display where a background toast shows. A toast inside Halo's own key window sits at that window's level, so a card beside the bar can cover it where the two meet; accepted.
- The meeting's language, label and In person switch are read once when the card shows and again after one of them changed, not on every caption.
- Off by default, remembered in `meetings.showLiveCaptions`. Switched in the dial, the status menu and Settings › Meetings.
- While off or not visible, no text is collected for the card and nothing is drawn. The text lives in memory, is cleared on stop, and is never logged or announced. VoiceOver can read the card; the meeting page keeps "Read latest caption".
- The card is drawn under the dial, so an open dial covers it.
- It follows D6: hidden for an hour, presenting or locked draws no card.

### D14. Mark Moment stores a time and nothing else

Table `meeting_mark`: `id`, `meeting_id` (cascade), `at_ms`, `created_at`. No label and no words, so redaction and search are not affected. The cascade removes marks when a meeting is purged, as it does for `meeting_summary`, so no purge handler is needed. A meeting in Trash keeps its marks, and Restore brings them back. Names and notes for a mark were not asked for.

- A mark can be made only while the meeting records, not while it is paused. One within 2 s of the last is ignored (a double press).
- A press shows the toast "Moment marked" with Undo (P1, info, the catalog's 6 s for a toast with an action).
- The stored time is the press itself on the recording's clock, not the last second already saved, which can lie up to 1.5 s behind and put the mark one line early. The write stands in line with the meeting's other writes, so a press right after Resume or right before Stop is kept.
- **Marks are not in the change journal** (an exception to "every write is journaled"): a mark is a time without words, History would have nothing to show, and Undo on the toast and Edit › Undo on the page cover it. When agent tools can write to meetings, the mark writers need an entry in their coverage test ("not yet").
- The transcript shows "Marked 12:04" (the row times' own format; the plan first said "0:12:04") before the first segment that ends after the mark. A gap that had not begun yet stays after it. Nothing is snapped or rewritten, so a final transcript that replaces the live one keeps the marks in the right place. `MeetingSegmentInput` has only a start, so it gains `endMilliseconds`. Rejected: moving the mark back to where the turn began (the brief's MG-12). Placing it before the segment being spoken gives the same reading without changing a stored time.
- Remove is on the row; Edit › Undo puts it back.
- Option-Command-B is already reserved for this in `LibraryShortcuts` ("Bookmark Moment"). Other apps use it too, so it is registered only while a meeting records, through the pattern of `QuickAskRegistration` (install and remove one `KeyboardShortcuts` handler, `MarkMomentShortcut`). It goes the moment Stop is chosen, not when the save is done. `pauseDictation` is no model for it: that chord belongs to the dictation's session keys.
- The symbol is `flag`, not `bookmark`: `feature/add-agent-memory` uses `bookmark` for Remember… on the same transcript rows.

### D15. Accessibility and motion

- Full to settled uses the `morph` spring; under Reduce Motion it cross-fades. The dot never pulses.
- The island's VoiceOver value gains "Recording meeting, 12 minutes" ("1 minute", and "Recording meeting" alone in the first minute) or "Meeting paused". Minutes, not seconds, so the value changes once a minute. `MeetingAnnouncer` already says "Recording started" and "Recording paused"; the notch adds no announcement.
- Under Increase Contrast the settled and full forms carry the 1 pt `border-hc` lower edge that Aware has.
- `gold-ink` on `island-hull` is already a declared pair at 4.5:1 (`text_on_island_hull_4.5`), so no token or contrast work is needed.

## Risks

- **[`IslandHost` is 2,669 lines with many coupled states]** Slice 1 adds states to its exhaustive switches and its pure helpers, not a second renderer. The first-frame, hit-test and interaction suites run unchanged first.
- **[Toasts light the settled shape]** The notch plays its neutral outline cue for a toast whenever it draws a shape, so it will do so during a meeting. That is the existing rule and is kept.
- **[The settled dot covers a menu title]** At most 30 pt, and clicks pass through. Checked on a real Mac (1.12), with a known next step (D2).
- **[A person misses that recording runs]** The status item shows the timer for the whole meeting, and the full form stays when that item is hidden (D2).
- **[Surface hold leaves the meeting on the wrong display]** It moves at the next boundary in D7. Pressing pause is enough.
- **[Controls swap under a pinned dial]** A meeting that starts or stops, a pause or resume, or a call offer that comes, goes or changes, while the dial is open changes what a slot does. Each meeting control does one thing: `.startMeeting` (Record meeting), `.stopMeeting` (Stop recording), `.pauseMeeting`, `.resumeMeeting`, `.openMeeting` and `.recordOffer(pid:appName:)`, which records only while that process and app are still the call offered. The coordinator ignores each one in the wrong state, so a second click or a stale Return repeats the person's choice and never undoes it, and Stop never starts a meeting even while the coordinator's activity lags its state (a sleep stop). Every such change also changes the slot's action, so `swapsControls` arms the 300 ms guard: clicks wait it out (the click gate), and Return waits it out for every control, not only the meeting's (`dialKey(.activate)`), so a Return meant for Stop never starts a dictation. The ring returns to the first control when a meeting opens or closes, and Stop closes the dial. The bar's Pause is one-way and has the same hold: `FloatingBarController` records when its meeting button turns from Pause to Resume or back and ignores any press in the 300 ms after it, a VoiceOver or keyboard press included, and the second click of a double-click (`RepeatClick`: a mouse event with `clickCount` above 1 from the last 100 ms and, when named, in the bar's panel). Outside those 300 ms a press with no click of its own acts, even after an earlier double-click. The library's Record and Stop Recording (`LibraryWindowModel.recordMeetingPressed`) have the same hold. Stop closes the dial only when it stopped a live meeting; just after a sleep stop, while the dial still shows Stop with no live meeting, the dial stays open. Every other Record or Stop control is one-way too: the status menu's items act on the intent drawn on the clicked item (`MeetingIntent` in `representedObject`, so More's copies of these rows, made while the status item is hidden, act as their titles say), keep their titles and actions while the menu is open (an auto-stop cannot turn the Stop under the pointer into Record), (Stop Recording Meeting never starts, Pause Meeting never resumes, Open Meeting needs an open meeting, Record Zoom call records only that call through `MeetingCoordinator.recordOffer(pid:appName:)`), the app menu's item acts by the title it was validated with, the library's Record, Stop Recording and palette rows carry their intent (`LibraryAppCommand.meeting(stop:)`), and Option-Command-R decides at the key press from `MeetingActivity.isOpen`, so a meeting that stops on its own a moment later is not followed by a new one. `MeetingCoordinator.toggle()` is gone.
- **[The captions card is visible in a shared screen]** macOS lets screen sharing capture Halo's panels. Settings and the Privacy Policy say so, and Hide While Presenting hides the card.
- **[Other plans edit the same files]** `always-on`, `meeting-calendar`, `command-mode` and `speakers` touch the dial, the status menu or the meeting page. Merge slice 1 and 2 before them where possible. `always-on` gave up slot 4 (D9).

- **[Archive order]** The replaced requirements live in `add-meeting-capture`, `add-notch-island`, `improve-notch-island` and `add-app-notification-toasts`, none of which is archived. Archive them first, in this order: `add-notch-island`, `improve-notch-island`, `add-app-notification-toasts`, `add-meeting-capture`. Otherwise `openspec archive` refuses this one. "Fixed slots" is changed by two of them; the text here starts from the newest.

## Rollback

Slices 1 to 4 revert as code. Slice 5's table can stay empty.

## Build order (2026-12-19)

`../BUILD-ORDER.md` joins the 15 plans. Where it changed this one:

- **Place.** slices 1, 2: wave 2, branch `feature/notch-meeting`; slices 3, 4, 5: wave 4, branch `feature/notch-offers`, migration `v47-meeting-marks`, now `v52-meeting-marks`: the lead gave v47 to v51 to the branches that merge before it (2026-12-21).
- **`endMilliseconds` is built once,** by `replay` slice 1. Slice 5 uses it (5.4).
- **Marks are markers of `replay`'s transcript text view,** or rows between segments; they add no second way to draw a line.
- **The parity test is built here.** Changes that land later add their own entry: `styles-languages` (2.6) and `always-on` (5.5, 8.2).

## Review

An independent review on 2026-12-19 read the plan against commit 3b5e97e42. Nothing was built or run. The direction, the slices and their order stand. These parts were wrong or missing and are corrected above, in `tasks.md` and in the specs.

**Would have shipped a bug**

1. **The settled notch could not be opened again** (D3, 1.5, 1.9). The plan changed one of the two lines that set the sensor. The other one turns it off on the next render.
2. **The call offer would have disappeared on notched Macs** between slices 1 and 3 (D6, 1.8). The flag that keeps the meeting off the bar is true with no meeting open too, and it hid the offer as well.
3. **The surface would not have been chosen again** when a meeting starts, pauses, resumes or stops (D4, D7, 1.7). The new observation loop did not run `push()`, the place that chooses it at those boundaries.
4. **VoiceOver would have read an old minute** for the rest of a meeting (D4, D15, 1.5).
5. **The shelf of recent dictations could open over a recording** through a second Show Halo Controls (D8, 2.4).
6. **The captions card could show the call's words as "Me"** on speakers (D13, 4.3). The plan filtered by `gated`, which means something else.
7. **A mark could not be placed as described:** the transcript view's segment input has no end time (D14, 5.4).

**Did not match the code or another decision**

8. Reset Settings does not touch meeting settings, so 4.2 no longer claims it.
9. `pauseDictation` is registered by the session keys; Mark Moment follows Quick Ask's registration (D14, 5.5).
10. The button reads "Not now", not "Not Now".
11. The notch needs no new contrast pair (D15, 1.11), and marks need no purge handler (D14, 5.2). Both tasks are gone.
12. `bookmark` is taken by Remember… on the same rows, so a mark is a `flag` (D14).
13. Hidden for an hour with a hidden status item drew only the dot, against D2's own reason. It draws the full form (D6).
14. `always-on` claims the same dial slot (D9). Record Meeting keeps it.

**Specs**

15. The deltas replaced whole requirements but dropped some of their scenarios, and "Fixed slots" undid the newer text of `add-app-notification-toasts`. All are restored. In a scratch copy, `openspec validate --strict` passes and the five changes archive cleanly in the order under Risks.
16. Requirements this change contradicts were not listed. Added: "Meeting announcements", "Status menu", "Record Meeting commands", "Meetings Settings pane" and the two snapshot requirements in `meeting-surfaces`; "No dead controls" and "The tools act without stealing focus" in `notch-tools`; and a new `notch-island` delta that retires the meeting requirements of the first notch design, whose one-sided wing and timer setting D2 drops.

**Tests that could not fail**

17. The parity `switch` only had to compile. It now compares with what the notch draws, and a second table covers bar properties, which is how two other plans extend the bar (D12, 3.5).
18. `restCost` in Debug builds does not know the new settle task, so the idle test would have passed with a timer running (1.5).

Considered and kept: 72 pt wings for 10 s, no setting for the timer, P1 for the offer, Pause as the primary control, and slices 4 and 5 last, so each can be left out without touching the rest.
