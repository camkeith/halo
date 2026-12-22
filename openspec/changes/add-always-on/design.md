# Design: add-always-on

Code facts below were read at commit `3b5e97e42`. Line numbers will move; the function names are what matter. Nothing was built or run for this plan. The change keeps the name the synthesis uses; build on new branches (`feature/always-on-1-core` and so on), never on the old `feature/add-always-on`, which stays as a reference.

Words: a **conversation** is one stretch of speech Always-on kept, what the owner sees in the list. In code the kind is `heard`, so it is never mistaken for an Ask chat (`ask_conversation`).

## D1. What is reused from the old branch

The branch is 96 commits and about 17,000 added lines ahead of a merge base from 2026-12-07; develop has moved 868 commits since. Merging it would mean resolving every shared file for code that mostly serves a store this plan does not need.

| Old code | Decision | Reason |
|---|---|---|
| `AlwaysOnStore*`, three migration chains, month and year folding, HKDF files, tombstones (about 3,300 lines, plus most tests) | Drop | `LocalStore` now does sealed journals, crash recovery, Trash, retention and redaction for meetings |
| `AlwaysOnState.swift` (482 lines) | Port, cut to the reasons in D4 | The set-of-reasons model is right and tested |
| `EnergyGate.swift` (108), `EpisodeBuilder.swift` (61) | Port the gate as is; rewrite the builder as `ConversationCutter` | The gate keeps the speech service idle in a quiet room |
| `StretchGate.swift` | Drop | `VoiceGate` flags plus the cutter are enough without live decoding |
| `AlwaysOnConsent.swift`, `AlwaysOnConsentSheet.swift` | Port, new text (D10) | Versioned text and the sheet layout hold |
| `ForgetRange.swift` (81) | Port in slice 4 | Exact range words that follow the Mac's clock |
| `AlwaysOnLogLine.swift`, `ForgetPlanner`, `AlwaysOnPowerLadder`, `AlwaysOnController`, availability flag | Drop | Serve dropped parts; the few rules left fit in the controller |
| The speaker embedding spike (old design D27, task 1.5) | Reuse the findings (D12) | Model, input contract, tiling and CPU cost are measured |

Read old files with `git show feature/add-always-on:<path>`. Copy the file and its tests, then cut; do not cherry-pick.

## D2. One library: a conversation is a `meeting` row with `origin = 'heard'`

A conversation gets a `meeting` row (`origin = 'heard'`, `in_person = 1`, one `me` track), `recording` rows, `transcript_segment` rows and `meeting_span` rows. Journaling, recovery, the final pass, word-timed playback, full-text search, Redact, Trash with Undo and audio retention then work with the code that exists.

Rejected: new `heard_*` tables. The retrieval tables (`v20`, `v24`) and graph tables (`v23`) allow only `note` and `meeting` by CHECK, and recordings allow only `dictation` and `meeting`, so new tables would mean rebuilding those tables and writing the journal, pass, page, player and erasure again.

The cost: every reader of `meeting` must decide what a conversation is to it. D8 lists every one. This is the main risk of the plan, and a test guards it (`HeardReaderTests`).

Taint: every heard segment is stored `taint = 'mixed'`, whatever the output route, and stays so in slice 3. Nothing heard is ever first-party.

## D3. Migration `always-on`

Register last in `LocalStore.migrator`, named `v<next>-always-on`, pinned by SHA-256 in `MigrationTests` like the others.

```sql
ALTER TABLE meeting ADD COLUMN origin TEXT NOT NULL DEFAULT 'meeting' CHECK (origin IN ('meeting', 'heard'));
-- When a heard conversation's words are erased; NULL keeps them. Always NULL for a meeting.
ALTER TABLE meeting ADD COLUMN heard_expires_at TEXT;
CREATE INDEX meeting_origin ON meeting(origin, created_at);
```

Then drop and create these triggers with the same body plus `AND new.origin = 'meeting'` (in the `WHEN` for the root and insert triggers, in the `SELECT ... WHERE` for the two that also delete, so their deletes still run): `graph_meeting_root_insert`, `graph_meeting_root_update` (v31), `graph_meeting_work_insert`, `graph_meeting_work_update` (v27), `retrieval_project_meeting` (v24). `graph_meeting_seed` is a cursor, so `seedGraphMeetingWork` gets the condition in Swift. Check any trigger on `meeting` added after this commit (v44 included) the same way.

## D4. States and reasons

`AlwaysOnState` (HaloCore): `.off`, `.recording`, `.paused(Set<PauseReason>)`. On means recording or paused. Recording only when the set is empty, so an automatic reason ending never lifts the owner's pause.

| Reason | Set when | Cleared when | Words (all surfaces) |
|---|---|---|---|
| `owner` | Pause | Resume | "Paused" |
| `restartNeedsResume` | Launch finds On after an exit that was not clean | Resume, by click only | "Paused after Halo quit unexpectedly" |
| `meeting` | `MeetingCoordinator.activity` is recording or paused | idle or processing | "Paused during your meeting" |
| `callOnSpeakers` | `CallActivity.inputAndOutput` is not empty and `headphones` is false | either changes | "Paused during a call on speakers" |
| `locked`, `displayAsleep`, `asleep`, `sessionInactive` | the workspace and distributed notifications `DictationWiring` and `IslandLiveLink` already use, plus `NSWorkspace.screensDidSleep` | the matching wake, unlock or active event | "Paused while your Mac is locked" and alike |
| `lidClosed` | `ClamshellState.changes()` and the resolved input is built in | lid opens or the input is not built in | "Paused while the lid is closed" |
| `secureInput` | `IsSecureEventInputEnabled()` is true on two checks one second apart (not `SecureInputHolder`, which the store edition does not compile) | false | "Paused while an app has secure typing on, as password fields do" |
| `bluetoothMicrophone` | the resolved input's transport is Bluetooth | it is not | "Paused: a Bluetooth microphone would lower your sound quality" |
| `microphoneUnavailable` | permission missing, no device, or the hub reports a loss (it then drops every demand and restarts nothing by itself) | one new try after a device list or default input change, wake, or Halo becoming active; a failed try keeps the reason | "Paused: no microphone" |
| `speechUnavailable` | no engine serves the language, the detector is missing or fails (empty `speech` flags), or the speech service is lost | one new try every 30 s, and at once when model readiness or the language changes | "Paused: speech recognition isn't ready" |
| `diskLow` | less than 2 GB free (`freeSpace(at:)`) | more than 3 GB | "Paused: your Mac is almost out of space" |
| `batteryLow` | on battery at 10 % or less, or thermal state critical | charging or above 15 %, or thermal below critical | "Paused to save your Mac's battery" |
| `libraryUnavailable` | the store is closed or a journal write failed | the store opens | "Paused: Halo can't open your library" |

The shown reason is the first by this order: `restartNeedsResume`, `owner`, `meeting`, `callOnSpeakers`, then the table order. An automatic reason that can come back by itself must never depend on the input running, because a paused Always-on has no demand.

**Where the signals come from.** `CallDetector.activities` is one `bufferingNewest(1)` stream, and a second `for await` on it would take events away from meetings. The existing loop in `AppDelegate` passes each activity to both coordinators. `headphones` changes only with the process list, so the output route change that already reaches `MeetingCoordinator.routeChanged` re-checks `callOnSpeakers` too. `DictationController.signals()` gives each caller its own stream, so Always-on takes its own.

**Off persists, and so does On.** Keys in `AlwaysOnSettings`: `alwaysOn.isOn`, `alwaysOn.ownerPaused`, `alwaysOn.ranCleanly`, `alwaysOn.consentVersion`, `alwaysOn.consentAt`, plus the existing `alwaysOn.audioRetention`, and `alwaysOn.textRetention`. `ranCleanly` is written false (with `synchronize()`) when Always-on is turned on or restored, and true only in `applicationWillTerminate` and when it is turned off. It stays false during a pause: a crash while a meeting or a lock had paused it must also come back Paused. A launch with `isOn` and `ranCleanly` resumes; without it, it starts Paused with `restartNeedsResume`, which only a click on Resume clears. The owner decided this on 2026-12-09. Quitting does not wait for the store: the sealed pieces are on disk and recovery completes the conversation at the next launch. After a restart of the Mac the choice applies when Halo opens; the pane links to the existing Open Halo at login switch when that is off.

**Not in the store edition, for now.** `AlwaysOnState.isOffered()` is false when `HaloEdition.isAppStore`, and `restored(...)` then gives Off whatever was stored. The sandbox has no lock signal Halo may use there (`com.apple.screenIsLocked` is compiled out, and a session resign does not fire on a lock), so a locked Mac with its display on would keep recording, against the `locked` reason and the consent text's "whenever your Mac is awake and unlocked". 1b hides every Always-on control when it is false. It comes back when the store edition has a lock signal it may use (audit of slice 1a, 2026-12-20).

**Read only what the owner wrote.** `AlwaysOnSettings` reads every `alwaysOn.*` key from the app's own persistent domain. `UserDefaults` also answers from the argument domain and the global domain, so `-alwaysOn.isOn YES -alwaysOn.consentVersion 1` on the command line would otherwise turn it on and skip consent (D5).

**Off stops at once.** `turnOff()` removes the hub demand first, on the main actor, before any store work: at most one more IO cycle is read, and its samples are cut at the click's host time.

## D5. Starting: only a person

`AlwaysOnController.turnOn(from: AlwaysOnStart)` is the only way to start; `AlwaysOnStart` is `.menu, .bar, .shortcut, .settings, .notch`. No consent, or an older `AlwaysOnConsentText.version`, opens the consent sheet instead and turns on only from its button. Ask, the agent, Command Mode, App Intents and launch arguments may not call it. Lint guard `alwaysOnStart` (next free number in `Scripts/lint-guards.sh`) fails when `turnOn(from:` appears outside `App/AlwaysOn/`, `App/AppDelegate.swift` and tests.

Launch and unlock use `restore()` and `clear(_ reason:)`, which can only return to a state the owner already chose.

## D6. Capture

- **Hub role `.standing`** in `CaptureRole`. `.standing` readers are delivered last, never defer a device change (`applyPendingSelection` and the selection setter count only other readers), and get a `discontinuity` chunk after the rebuild. Without this a microphone change would wait for hours. A `.standing` client never sets the selection.
- **Sleep.** Audio input can keep a Mac awake. While `.standing` is the only demand, set `kAudioHardwarePropertySleepingIsAllowed` to 1 on the system object (SDK header `AudioHardware.h`); restore the previous value when a dictation, meeting or meter also demands input. Every write is made on the hub's drain thread, the last one too: when the hub goes, the drain puts the value back as it exits. The property is per process. Task 3.2 checks the effect with `pmset -g assertions`; if the Mac still stays awake, say so in Settings' footer and record it here.
- **`AlwaysOnRecorder`** (HaloPlatform, an actor over `MeetingMicSource`, `MeetingTrackSink`-style closures and `MachTimebase`, so tests use fakes):
  1. Each `TimedChunk` goes into a memory buffer and through `EnergyGate`.
  2. While the gate or a piece is open, whole seconds go to the speech service's `alwaysOn` session with `appendAudioForUpdate`; the reply's `speech` flags say whether anyone spoke. A flag covers 4,096 samples (256 ms) counted from the start of the session, not from the append, so the recorder keeps a window counter to place it in time. A piece stays on the service even when the gate closes, so a rising room noise does not cut a conversation.
  3. The first speech flag opens a conversation (or a new piece of the open one) 2 s before the flagged moment, from the buffer. Before a piece is open the buffer holds 4 s plus the seconds whose reply has not come; at 30 s waiting the service counts as lost (`speechUnavailable`).
  4. **Nothing is journaled until it is known to belong.** Sealed frames can only be added, never cut back; the one exception is a late signal, which makes the store seal a written range again with zeros (point 8). A piece journals the seconds up to 2 s after the last speech. Later seconds wait in memory. When speech returns within 30 s they are journaled in order, so a short pause is kept; at 30 s they are dropped and the piece ends. That is at most 30 s of samples, about 2 MB. A crash loses up to the waiting part, which held no speech. A later piece of the same conversation begins at its own `startOffsetMs`, which the journal and `MeetingTrackTimeline` already support for a resumed meeting.
  5. `ConversationCutter` ends the conversation after 5 minutes without speech, or after 25 minutes at the first second without speech, and at 30 minutes at the latest. The 30 minute limit is what lets a 1 hour audio window still reach the transcript.
  6. Pause, Off and quit end it at once and drop what waits in memory. While a piece is in its speech or tail, `stop(at:)` writes the seconds not yet answered up to the click, but never past the last speech second plus the 2 s tail, since they may be silence (D15); silence that waits is past that cap. Seconds still in the holdback (point 8) are written only when the owner passes `signalsDelivered`: every dictation and own-sound signal from before the click already reached the recorder, because the controller sends signals and the stop on one serial path (task 5.12). Otherwise a key-down still on its way could not zero them, so they are dropped.
  7. **Host times, not a sample count.** Each whole second is anchored to the host time of its first sample (its chunk's `hostTime` plus its offset in the chunk), as `TrackTimeline.place` does for meetings, and mutes, spans and the stop cut are computed against the anchor of the chunk that holds each host time, as `TrackTimeline.place` does per chunk. A host time in a gap between two chunks maps to the later chunk's first sample. A backward step under the jump limit makes two chunks claim the same host times: a mute or a cut then starts at the earliest sample any chunk maps at or after its instant, and a mute ends after the latest sample any chunk maps before its end, so the overlap is muted from both sides and nothing dictated escapes (`AlwaysOnClock`). An input clock that drifts against host time (tens of ppm for many USB microphones, 0.36 s after two hours at 50 ppm) then moves a mute by at most one chunk's drift (under 2 samples at 1,000 ppm with the hub's 1,600-sample chunks), and a gap or a backward step under the jump limit moves nothing. A chunk that starts more than 100 ms from where the last one ended is a new run, like a `discontinuity`. A new run keeps the gate's floor (`EnergyGate.restarted()`), so speech that goes on across the break opens the next conversation at once. A device change is different: the hub marks the chunk after a rebuild for a configuration change or a new selection `deviceChanged` (not one for a `coreaudiod` restart, a stall or dropped cycles), and the recorder makes a new gate there, since the old microphone's floor says nothing about the new room. A new gate, and one that started under a mute, recomputes its floor at every frame for its first 3 s of the room (`learningFrames`) instead of once a second. The costs, measured by tests: a louder new room (18 dB) sends nothing to the detector, where the carried floor fed it 56 s of room tone; speech that is already going on when the new microphone starts does not open the gate until it pauses (the floor learns the speech first), and the 2 s pre-roll keeps the onset only from 2 s before the gate opens. A break that is not a device change (a stall, dropped cycles, a `coreaudiod` restart) into a louder room keeps the old floor and feeds the detector about 56 s of room tone, the same as a room that gets louder with no break. The hub also marks the first chunk after `prepare` rebuilt the input on a new default device while a paused reader waited. A device change across sleep carries no mark, since the hub tears the input down at sleep and builds it fresh at wake; the controller stops the recorder at sleep (task 5.12), so the recorder after the wake is a new one with a new gate. A run that starts under a dictation still takes the muted zeros as its floor, so speech right after the dictation opens the gate; once the room has opened it for 2 frames the zeros leave the history, so a quiet room after a 30 s dictation feeds the detector about 4 s of room tone (the open, the 2 s pre-roll and the 2 s close), where it used to feed it 58 s. At a new run the open conversation ends, and the seconds of the old run still in the holdback are dropped, up to about 2 s of sound before the hole: they have not waited for a late key-down, and the privacy promise comes before keeping them.
  8. **Held back 1 s, then zeroed late.** A second reaches the gate, the detector and the sink only once the newest chunk's host time is 1 s past its end, its end being the end of its last chunk on that chunk's own host time, so gaps inside a second never shorten the wait. The newest chunk never runs ahead of now, so a key-down, Pause or Off that reaches the recorder up to 1 s late still applies before anything of it is sent or written. A key-down or own sound later than that:
     - Seconds released but not yet written take the mute when they are written, with the end as far as it is known by then. When the settle also comes after some of them were written under the open mute, they stay zero past it (toward silence), but the settle cuts the open span and the dictation ranges of the seconds still in memory at its instant, so the span ends at the settle. Only a span already sent before the settle came (its piece ended, or Always-on stopped) keeps its end. A closed mute inside the open one (a dictation whose settle came first, point 10) loses its span past the open mute's settle; its zeros stay, so only the label is lost.
     - Seconds already written are zeroed through the sink's `zero(conversation:from:to:)`, in an ended conversation too, from the instant to the end of what was written when the signal came. The settle is not known yet when the key-down arrives, so written audio between the settle and that end is lost as silence; it is never marked as dictation. The dictated part becomes a span through the sink's `dictation(conversation:from:to:)` when the dictation settles, from the instant to the settle. A key-down whose settle came first (point 10) zeroes only up to the settle, and its span is written at once.
     - Late zeroing outlives the recorder. The controller owns one `AlwaysOnRewrites` and gives it to every recorder it makes (`Dependencies.rewrites` is required). Each recorder registers its sink there and remembers each second it writes (its conversation, offset and chunk anchors, no samples). A running recorder sends the zeroes of its own seconds through its sink queue, in order with its writes; the seconds of a recorder that stopped (Off, Pause, quit, a detector or journal failure) are zeroed on that recorder's own queue in `AlwaysOnRewrites`, after its last write, so a queue never waits for another recorder. A signal can reach a stopped recorder, a newer recorder after Resume, or the controller (`AlwaysOnRewrites.dictation(_:at:)`, `ownSound(playing:at:)`). While a recorder runs, `AlwaysOnRewrites` gives every signal that reaches it, or a stopped recorder, to the running one, in the order they came, so that recorder mutes what it has not written yet as well; with none running it zeroes the written seconds itself. Each path zeroes the same seconds. The controller runs one recorder at a time: with two at once, a signal reaches only the newer one.
     - `stop(at:)` flushes, ends the conversation and leaves `AlwaysOnRewrites` before it waits for the input to stop, so a signal that comes during that wait finds the flushed seconds remembered. A settle that reaches a recorder that never saw its key-down still ends the span of a key-down an earlier recorder or the controller zeroed late. Overlapping dictations share one mute; a key-down whose instant is before the open mute's start (two signal paths) moves the start back and zeroes what was written in between, with its span at once. A span may be sent twice for the same range (a key-down replayed to a new recorder, task 5.12); the store keeps their union (task 2.2).
     - Quit: one 2 s bound covers the whole sequence (task 5.12). The controller stops the recorder, whose `stop(at:)` waits for its sink with no bound of its own, then awaits `AlwaysOnRewrites.drain(timeout:)` with what is left, which returns when every signal given so far was handled and every zero queued for a stopped recorder returned, or false at the bound, so a store that does not answer never holds quit. When the bound passes first the controller logs `alwaysOn drain timedOut=1` and quits. A zero the store has not made durable by then is lost with the process, the running recorder's own late zeros on its sink queue included, and so is one cut off by a crash; recovery then transcribes that audio. The store makes a zero durable at its start, with a pending-zero marker written before the reseal that `open()` honors before recovery (task 2.2), so the loss is only a zero whose marker was not written. The spec ("A late zero at quit or crash") and the policy sentence name this exception (tasks 5.13, 6.2).
     - The window: a second can be zeroed until seconds whose end is more than 5 minutes (`rewriteWindow`) of host time later have been written. While Always-on records, a signal up to 5 minutes late therefore zeroes all it covers; after a stop nothing newer is written, so the last 5 minutes stay zeroable until a new recorder has written 5 more. What a signal can no longer zero is logged as `beyond=1`.
     - Those seconds did reach the detector, which keeps no audio (D7).
     - Logs, codes only: a running recorder logs `alwaysOn keyDown late ms= written= beyond=` (or `ownSound late`), with `ms` measured to the end of the last released second; `AlwaysOnRewrites` logs `alwaysOn keyDown after stop ms= written= beyond=` (or `ownSound after stop`), with `ms` from the instant to when the controller saw it, for a signal that reached written time after the recorder stopped; a zero the store refuses logs `alwaysOn rewrite failed op=`.
     - Off drops the sound of the seconds the detector has not answered as speech by the click: at least the holdback (about the last 1 to 2 s before the click) without `signalsDelivered`, and more while replies lag, up to the 30 s reply limit, since the flush stops at the last answered speech second plus the 2 s tail.
     - **The store's contract for `zero` (task 2.2).** The range is written again as silence under a new key and a new nonce prefix, and the old key is shredded, as `resealForRedaction` does for Redact: AES-GCM frames are sealed with the prefix plus the frame index under one file key, so resealing in place would reuse a nonce, and any surviving copy of the old ciphertext (copy-on-write blocks, a backup) would give the dictated audio and the authentication key. For an open journal that means moving the recording to a new file under a new key and going on journaling there. The zero is durable (`F_FULLFSYNC`, as the journal's finish commit is) before the store returns, so crash recovery never transcribes the range. Before the reseal starts, the store writes a durable pending-zero marker (the conversation and the range, `F_FULLFSYNC`) and clears it after; `open()` honors every marker before recovery transcribes: it redoes the zero, or discards that conversation's audio as a failed zero does. A zero may repeat for the same range (a key-down replayed to a new recorder, task 5.12, also queues a second zero on the old writer's queue); resealing twice is harmless. A zero that fails leaves no readable audio: the store deletes that conversation's audio file and keeps its row with no audio; a running recorder then reports `journalFailed`, and a stopped recorder's zero logs `alwaysOn rewrite failed op=zero`. A conversation in Trash is zeroed in Trash (Redact's `inTrash` refusal does not apply); one already deleted is ignored. Words already made from the range are removed as Redact does, and a transcription running on that conversation is ordered against the zero through the redaction generation: the zero bumps it, so `markFinalDone(redactionGeneration:)` and the segment commit reject words made from the old audio, and the pass reruns on the zeroed audio. One live sink per recorder: conversation numbers start at 0 in each recorder, so a sink never takes another recorder's numbers, and a stopped recorder's sink stays able to zero its conversations for the window.
- **Dictation first.** From `keyDown` to `settled` the samples are zeroed, and a `dictation` span is written, as in `MeetingRecorder`. The owner passes the instant it saw each signal (`dictation(_:at:)`, `ownSound(playing:at:)`): a key-down's mute starts at the earlier of that and its own key instant, and a settled dictation's or a stopped sound's mute ends at it, never at the moment the signal arrives. Zeros, not the dictated samples, reach the service while a session is open, so its window count stays in step. Muted frames are quiet to `EnergyGate` and stay out of its floor once it has heard the room, so a long dictation does not pull the floor to digital silence and let room tone open the gate. The dictation is already in Dictations. The words are not stored twice: point 8 zeroes what an earlier signal missed, whether Always-on still records, was paused or turned off, failed, or was resumed with a new recorder, for signals up to 5 minutes late, except a zero the store has not made durable when Halo quits after its 2 s bound or crashes (point 8, Quit). A later signal is logged with `beyond=1`; task 5.13 measures how late signals come before the policy sentence ships.
  9. **Halo's own sound ends late.** Its mute ends at the stop instant plus the output device's latency (`OutputRoute.outputLatencySeconds()`: device latency, safety offset, IO buffer and the first output stream's latency over the nominal rate, at most 1 s, read by `OutputRouteObserver` at the last route change and cached, so the stop reads no Core Audio property; the controller passes it, task 5.12) plus 100 ms for the room's echo, so the tail of Halo's own playback that is still in the air is muted too. The cost is that much of the room after each playback.
  10. **Out-of-order signals.** Signals carry their instants. A settle that arrives before its key-down is kept (by session id, at most 8 kept); when the key-down comes, its mute ends at the kept settle, so the mute ends and later speech is kept (a test keeps 30 s of later speech). Own sounds carry no id, so their mutes come from the signals in instant order, not arrival order. `AlwaysOnRewrites` keeps the owner's last 32 own-sound signals sorted by instant, a start before a stop at one instant (so a zero-length sound ends), whichever recorder or path took them, and Halo's own sound plays at an instant when the latest signal at or before it is a start. Each recorder derives its runs from that one list: at `start()` (so a recorder started while a sound plays mutes it as it writes), at each signal it takes while it runs, and when `AlwaysOnRewrites` takes one (forwarded from a recorder that is not running, before its `start()` or after its stop, or given to the owner) while it runs. A recorder takes a signal only while it runs, so a signal given to one that is still starting reaches the running recorder through `AlwaysOnRewrites`, and the starting one seeds it from the list. A stop is kept whether or not a recorder runs. A recorder pads its own stops with its output latency at the stop (point 9); a stop `AlwaysOnRewrites` took has no padding of its own, and the recorder that derives its runs pads it with its current output latency, so it is muted as long as the recorder's own stops are. With no recorder running a start also zeroes the stopped recorders' written seconds from its instant, as a key-down does (point 8), toward silence: to the first kept stop at or after it, plus that stop's padded end when a recorder took it, or 1.1 s (the most a recorder pads: point 9's 1 s latency cap and 100 ms) when `AlwaysOnRewrites` took it, or to the end of what was written when no such stop is kept yet. Speech after the stop's true padding, up to that 1.1 s, is lost to it, toward silence. A run goes from a start with none open to the next stop, plus that stop's padding (point 9); a start while a run is open joins it, and a stop with none open ends nothing. Each signal rebuilds the runs, and a run with a new start zeroes what was written from that start (point 8); a new signal ends a run no later than before, so a run with an unchanged start zeroes nothing again. A route change is the one way a run ends later: a stop `AlwaysOnRewrites` took is padded with the deriving recorder's latency at each derivation, so a longer latency lengthens that stop's echo tail, and the seconds written in the added tail are not zeroed. Any arrival order therefore gives the mutes of the instant order: a stale stop ends the earlier sound at its instant, a stale start mutes its own seconds, and the time between two sounds is not muted. Of that time, seconds still held back are kept; seconds already written under a run that was open then stay zero, toward silence. So speech after a stop is lost when it was written before the stop's signal reached Always-on, or, with no recorder running, before the start's signal did (the spec's exception). A mute is open only while the latest signal by instant is a start, so no arrival order, path or Resume leaves one open after the newest stop. Past 32 signals the earliest is forgotten, which never opens a mute; a signal older than every kept one is then ignored, so that sound's own seconds are not muted. The owner sends one own-sound state, playing from the first sound's start to the last one's stop (task 5.12), so overlapping sounds are one; two overlapping start and stop pairs would end the mute at the first stop.
- **Halo's own sound.** The same muting applies while Halo plays a recording on speakers and while a word calibration take runs, so Halo does not transcribe itself.
- **App Nap.** While recording, hold `ProcessInfo.beginActivity(.userInitiatedAllowingIdleSystemSleep)`. It does not keep the Mac awake.
- **Memory.** The hub itself keeps the last 30 s of input in memory while any input runs, zeroed when it stops. With the buffer above, up to about a minute of sound exists in memory and is never written. The policy text says so.
- **Storage cost** (arithmetic, not measured): 16 kHz, 16 bit is 32 KB per second, 115 MB per hour of speech. Settings shows the real figure from `SUM(byte_count)`.

## D7. Speech service

`SpeechSessionKind.alwaysOn` exists, is used by no app code, and opens a `DictationSession`. Change it to open `MeetingSession(runner: nil, ...)` through `beginMeeting`: speech flags, no decode, no ANE use. Four facts of today's code matter:

- `SpeechServiceResponder.beginSession` sends only the two meeting kinds to `beginMeeting`, and `appendAudioForUpdate` answers other kinds with an empty update. Both gain `alwaysOn`.
- `SpeechEngine.beginMeetingSession` routes the language first and returns `.noEngine` when nothing serves it. Keep that: sound that could never be transcribed must not be recorded. If the voice detector is not installed, return `.engineFailed`, not a session without flags.
- `MeetingSession` appends every sample to `ring` and trims it only in `decodeWindow`. Without a runner it would grow by about 64 KB a second all day. With `runner == nil` keep the sample count and no samples.
- `blocksPostJobs` already leaves `alwaysOn` out, so the transcripts it feeds can run. Pin it with a test.

A piece's session ends with `cancelSession`, because no transcript is wanted from it.

**No idle timeout (task 4.2, checked 2026-12-20).** The service closes no session for being quiet: `SpeechEngine` holds an XPC transaction once a model is ready, so launchd does not idle-exit it, and nothing in `SpeechEngine`, `SpeechServiceResponder` or the sessions expires an open session. A session is lost only when the service is interrupted or relaunched; `SpeechServiceClient` then marks it lost and the next `appendAudioForUpdate` throws `sessionNotFound`, which `AlwaysOnSpeechDetector` passes on and the recorder reports as `speechUnavailable`. The recorder also sends nothing while the room is quiet: it opens a session when the gate opens (with the gate's pre-roll still in memory), closes it when a piece ends, and closes it when the gate closes without a piece, so an hour of silence holds no session open (`AlwaysOnRecorderTests.anHourOfSilenceBetweenTwoWords`). `AneScheduler.alwaysOnLive` then has no caller; leave the scheduler alone and say so in `Packages/HaloML/CLAUDE.md`.

**The transcript** uses the existing `MeetingPostPass` and `meetingRepass` sessions, so only one pass runs at a time and each block yields to dictation. Changes: a real meeting goes ahead of waiting conversations in `queue`, and also where the queue is filled again (`MeetingRecovery.run`, `queueWaitingPasses`); `onFinished` starts no summary for a conversation; in Low Power Mode a conversation waits, until 30 minutes before its audio expires. A conversation whose transcript has no words is deleted at once with its audio (a television with no speech, a slammed door).

Language is `DictationSettings.language` at the start of the conversation.

**The voice detector** (Silero, about 1 MB, `ModelRegistry.meetings`) is required. When it is missing the consent sheet's line says "Downloads the voice detector (1 MB) from huggingface.co." and its button starts that download, then turns on.

## D8. What every reader of `meeting` does with a conversation

Rule: a conversation appears only where this table says so. `M` means add `origin = 'meeting'`. `H` means it must include conversations. `-` means it works by id and needs nothing.

| Reader | Slice 1 | Note |
|---|---|---|
| `LocalStore.libraryRowsNow` `.meeting` | M | a new `.heard` scope lists `origin = 'heard'` |
| `LocalStore.searchNow` and `LibrarySearch` (`meetingMatch`, table name from `kind.rawValue`) | M | `.heard` runs the same SQL on table `meeting` with `origin = 'heard'`; do not use `rawValue` as its table |
| `LocalStore` trash rows | split | kind `meeting` or `heard` by `origin` |
| `LocalStore` trash restore, purge, Empty Trash, `deleteMeetingNow` | H | erasure must reach conversations |
| `retainNow`, `sweepRetention` | H | plus the rules in D9 |
| `sweepableMeetingsSQL`, `applyMeetingRetention`, `meetingAudioCount`, `deleteAllMeetingAudio`, `failedMeetingAudioDeletion` | M | Keep my meeting audio must never change a conversation's window |
| `meetingIDs(in:)`, `recoverMeetings` | H | recovery and the pass are shared |
| `lastMeetingRecoveryBatch` | M | no "Recovered 1 meeting." for a conversation; it recovers silently |
| `RetrievalBackfill` (`Source.meeting`, its SQL is `FROM \(kind)`) | M | the first grep of this plan could not see it; without it every conversation would reach search by meaning and Ask at the next backfill. Slice 5 opens it |
| `GraphSourceScope`, `LibrarySearch.graphSourceIDs` and `sourcePredicates` | M | |
| `actionItems()`, `observeActionItems()`, `MeetingSummaryJournal`, the other functions of `LocalStore+MeetingSummary` | - | they need a summary, and a conversation never gets one; the test asserts the list stays empty |
| `TranscriptBlocks`, `ChangeSet` message titles, `meetingTitle(id:)`, `LocalStore+Ask` citation checks | - | by id |
| `calendarLinks`, `linkMeetingCalendar`, `MeetingCalendarProof` | M | |
| `meetingsWithoutSummary`, `MeetingSummarizer.transcriptWritten` | M | no automatic summary, no action items |
| `seedGraphMeetingWork`, `GraphWorkPriority.raise` (both overloads), `GraphNameSuggestions`, `GraphMeetingMentions`, `GraphInbox`, `GraphTimeline`, `GraphNeighbors`, `LocalStore+Graph` line 396 | M | conversations never reach the graph |
| `RetrievalMeetingProjection.read` and `isCurrent`, `RetrievalLexicalSearch`, `LocalStore+SemanticIndex`, `AskRetrievalBindings`, `LocalStore+Ask` 417, `AskRetriever` | M | slice 5 opens these |
| `meeting(id:)`, segments, playback, redaction, `MeetingJournal`, `MeetingPostPass` | - | by id |
| Calendar's Halo items, Home's meeting count, note insert picker (`NoteInsertSource`), the Inbox | M | read through library rows, so the new kind keeps them out; check each `switch` over `ItemKind` |

`MeetingRecord` gains `origin`. The compiler finds every `switch` over `ItemKind`, `SearchScope` and `TrashKind` once the new case exists; the SQL is what it cannot find, and some of it is built from strings (`FROM \(kind)`, `"meeting"`), so a grep for `FROM meeting` is not enough. The test inserts one `done` conversation with a word used nowhere else and asserts, per row of this table, that it is absent or present.

## D9. Retention and Trash

- **Text:** Keep what was heard: 30 days, 90 days (default), 1 year, Forever. `heard_expires_at` is written at creation and recomputed for every conversation when the setting changes. Past it, the sweep purges the row with `MeetingJournal.purge`, in Trash or not.
- **Audio:** Keep Always-on audio: 1 hour, 6 hours, 24 hours (default), 3 days, 7 days, from each recording's `created_at`. This is a hard limit: it applies to any conversation that is not recording, transcribed or not, unlike meetings. The policy promises a time, not a condition.
- A conversation whose audio expires before any transcript was written is deleted, since nothing readable is left.
- **What the sweep must keep doing.** `sweepRetention` calls `invalidateMeetingPlayback` for expiring rows before it erases, skips a journal that is open and a recording not yet salvaged (`frame_count = 0`), truncates the WAL in full, and only then finishes the purge receipts (`finishMeetingPurgesAfterTruncate`). Conversations go through the same steps; a second sweep is not written.
- **Only a stopped conversation can be trashed.** `MeetingJournal.trash` refuses one that is recording. Delete All, Erase Immediately and Forget first end the open conversation through the controller. Always-on then goes on with a new one.
- A shorter window that erases something now asks first, as `MeetingRetentionModel` does.
- **Delete** moves to Trash with Undo, like every item. **Delete All Conversations...** in Settings moves them all to Trash, with Erase Immediately beside it, as Delete All Dictations does.

**Backups.** The 2026-12-07 lead decision kept heard text out of Time Machine by default. This plan overrides it: text lives in the one library, which is in backups, as dictation and meeting text is. Keeping it out would need the second store this plan drops. The audio stays out, as all recordings do. The consent sheet and the policy say both plainly.

## D10. Words

Feature name: **Always-on**. List name: **Always-on**. Item: **conversation**, titled by its time span until renamed ("2:01 to 2:26 PM", through `LibraryFormat.clockTime`). `ItemKind.heard` needs its own `singular` and `plural`: the defaults are `rawValue` and `rawValue + "s"`, which would read "heards". The meeting page's and `ChangeMessage`'s words that say meeting or call (Delete Meeting..., Delete this meeting?, the Redact text with its summary and action items, the Undo names) get a conversation form.

Consent sheet (`AlwaysOnConsentText.version = 1`; shown again only when the version changes; the filled-in windows follow the settings):

> **Turn on Always-on?**
> Halo will record and transcribe the people it hears around your Mac whenever your Mac is awake and unlocked. People nearby can't see that Halo is recording.
> It stays encrypted on this Mac. Nothing Halo hears leaves it. Halo keeps the words for 90 days and the audio for 24 hours; you can change both in Settings. Mac backups include the words, not the audio.
> Many places require everyone's consent to record a conversation, and recording one you are not part of is against the law almost everywhere. Pause it or turn it off around people who have not agreed. At work, your employer's rules may apply.
> Halo always shows when it is recording. Turn it on or off with ⌃⇧⌘O.
> [Cancel] [Turn On Always-on]

Cancel has Escape; Turn On has no Return default, so a stray key never starts it. The shortcut sentence is left out when no chord is set.

Toasts (`NoticeCenter.FeatureToast`, keys `feature.alwaysOn.*`): "Always-on is on", "Always-on is off", "Always-on is paused" with Resume after `restartNeedsResume`, and the disk, microphone and library reasons once each when they begin. `speechUnavailable` counts as one of these. Other automatic pauses show only their state. VoiceOver hears every change of state.

## D11. Surfaces in slice 1

- **Status menu** (`StatusItemController`): after the meeting items, "Always-on" with a checkmark while On, "Pause Always-on" or "Resume Always-on" while On, and a disabled reason line while paused. The icon keeps its plain image with a small template dot while recording, so it differs from dictation and meetings; the accessibility label ends with "Always-on is recording" or "Always-on is paused".
- **Floating bar:** `FloatingBarKind.alwaysOn(AlwaysOnBarState)`: 132 by 36, the still mark, an 8 pt dot (`goldInk` recording, `ink3` paused; it never animates), "Always-on" or "Paused", Pause or Resume, and Turn Off on hover. No meter (DESIGN.md "Always-on at rest draws no meter"). Dictation and meetings take the bar over it. Hide Halo hides it; the status item still shows the state.
- **Shortcuts:** `ShortcutAction.toggleAlwaysOn` ⌃⇧⌘O and `.pauseAlwaysOn` ⌃⇧⌘A, recordable, `.global` in `LibraryShortcuts` with owner `add-always-on`. Neither chord is in the table today. Pause never turns Always-on on.
- **Settings › Always-on** (tab after Meetings, symbol `ear`, because `waveform` already marks a dictation in Calendar and in Ask's sources; replaces the unused `AlwaysOnSettingsView`): the switch; the state line and Resume; the two shortcuts; Keep what was heard; Keep audio; space used; Delete All Conversations...; a link to the policy section. The pane shows once the library is open, as Meetings does.
- **Sidebar:** `LibrarySection.heard`, title "Always-on", symbol `ear`, in the Library group so no ⌘ digit moves. It shows while Always-on is on or any conversation exists, filtered in `LibrarySectionRegistry.visibleSections` as Trash is. `kinds(in: .home)` returns every visible kind, so it must subtract `.heard` until slice 2. This overrides D33's "no new sidebar section": the list is where deleting happens, and mixing it only into Home would hide it.
- **Item page:** `MeetingItemRoot` with `MeetingViewState.isConversation`: transcript, player, rename, Copy, Export, Redact, Move to Trash. No Summary tab, Graph button, In person, calendar, echo or other-side label. Playback starts with Skip Silences on, because the gaps between pieces can be up to 5 minutes.
- **Search:** `type:conversation`, its own result group after Dictations.
- **Diagnostics:** state, reason codes, voice detector, bytes of audio. Codes only.
- **Logs:** `alwaysOn state=<code> reasons=<codes> source=<code>`, `alwaysOn piece seconds=`, `alwaysOn conversation seconds= words=0|1`, `alwaysOn retention conversations= audio=`, `alwaysOn failed reason=`. Never words, titles or device names.

## D12. Slice 3: Only my voice

**Contract with `speakers`** (its plan is `next-plans/speakers`, change `add-meeting-speakers`). This slice uses: the `voiceprint` row with `is_owner = 1` (256 floats, `model_revision`, consent record), its sealed file in `Voices/`, its Settings rows and delete, the pinned embedding model, and its legal text. It needs speakers slices 4 and 5 (recognize people, recognize you) merged; slices 1 to 3 there are not enough. Two things that plan does not give, built here:

- **Own thresholds.** Its match numbers are for whole meetings with 10 s or more of speech. Always-on decides every 3 s, so it needs its own `keep` and `drop` pair, measured for this use and stored as constants beside the model pin.
- **A second source for the owner's voiceprint.** That plan makes it only from calls on headphones. Someone who only dictates would never get one. Add: at least 8 dictations with kept audio and 40 s of speech together. The consent screen names dictations as a source, and the owner starts it.

If speakers' slice 4 fails its own gate, its storage and consent can still merge without meeting recognition; ask for that split before rebuilding it here.

**One pin.** The model is `ModelRegistry.speakerSeparation` from `speakers` slice 1 (revision `df2625ac79a7ac6b65ad868fee6d80f320da4232`). This slice adds no entry and no download, and 9.1 measures with that revision. The facts below come from an older revision of the same repository, so check them again.

Spike facts from the old branch, at `7eab74f3463c736418d0eb10296261ae581146c9`: `FBank.mlmodelc` and `Embedding.mlmodelc`, 15,291,553 bytes, CC-BY-4.0, load without FluidAudio's Diarizer trait; a 3 s window tiled to 10 s; about 18 ms per window on the CPU. Tiling matters: padding with silence gave unrelated vectors (cosine 0.10).

**Method.** The app sends the profile once with `setOwnerVoice(sessionID:profile:)`. The `alwaysOn` session scores each 3 s of speech every 1.5 s on the CPU and answers with ranges `owner`, `unsure` or `other` and `settledThrough`. The recorder keeps seconds in memory until they are settled (at most 6 s; older unsettled audio is dropped, never stored), zeroes `other`, and journals the rest. Speech under 1 s follows its neighbour within 1 s, else it is dropped. Other people's numbers exist only inside the call that compares them: never stored, logged, sent over XPC or kept for the next call.

`unsure` ranges go to a new table `heard_unsure_span(meeting_id REFERENCES meeting ON DELETE CASCADE, start_ms, end_ms)`, and those lines show "May not be you" in `ink3`.

**Setting.** Settings › Always-on › Hear: Only my voice, Everything I hear. Only my voice is the default once a profile is ready, with one toast "Always-on now keeps only your voice." and Change. Without a profile the row shows Everything I hear and "Halo can keep only your voice." with Set Up Voice Profile. If the profile or its model is deleted while Only my voice is chosen, Always-on pauses with `voiceProfileMissing` and Choose; it never widens by itself.

**Gate.** Before the row ships, measure on held-out speech of 2 s or more: at least 97 % of the owner's words kept and at least 90 % of other speech dropped, with one other talker and with a television. Use public speech for the others. If it misses, this slice does not merge and the numbers are recorded here. Overlap is kept when the owner dominates; the page says "Where someone spoke over you, their words may be in yours."

## D13. Slices 2, 4 and 5

**Slice 2, notch and Home.** The wing (`HaloTokens.Island.wingAlwaysOn`, 40, exists and is unused) shows the still mark and dot beside the housing. The dial's More menu gets On, Off, Pause and Resume, and no slot at rest: `notch-meetings` gave slot 4 to Record Meeting (its D9); `DialCatalog.menuTitle` gives the same words as the status menu. On a Mac showing the notch the bar then yields. If `notch-meetings` slice 3 is already merged when slice 1b is, its parity test (its D12) needs an entry for the new bar state and each menu item: use `.excluded("slice 2 of always-on")` and remove it here. Until this slice merges, the small bar shows on those Macs too, as it does for meetings; do not set `SurfaceSelector.longRunningCaptureActive`, which would also take dictation off the notch. The owner's rule is that a state has its notch form in the same change, so slices 1a, 1b and 2 go into the same release. `notch-meetings` owns the long-running wing; follow its state type and add a case. Home: `kinds(in: .home)` includes `.heard`, the rail mark is a short horizontal bar (`RailMark.bar`), and the Now part of `home-dashboard`'s Overview (`HomeOverviewState`) gets one line, "Always-on is recording" or "Always-on is paused", with Pause or Resume. There is no second line above the rail. Conversations show in Home's Timeline and in Latest, never in Today's or Insights' numbers. Keep the edit to a few lines, as `home-dashboard` K3 asks.

**Slice 4, Forget.** `LocalStore.forgetHeard(_ interval: DateInterval)` generalizes `redactMeetingSegment` into `redactMeeting(id:span:)`: a conversation fully inside the interval is purged, one partly inside loses that span of audio, text and index, in Trash or not. `meeting.started_at` has whole seconds, so widen the span by 1 s at both ends. The controller first ends the open conversation and drops the ring. A conversation still `processing` is queued again, because its pass is refused by the changed `redaction_generation`. Forget Last 5, 15 and 60 Minutes sit in the status menu, the list's toolbar and Settings. The confirmation names the exact range and says it can't be undone. It is the one permanent delete, on purpose: 30 days in Trash would break the promise made to the person who asked. No global chord, so nothing is erased by a slip. Dictations and meetings in the range are not touched, and the sheet says so. Timed pauses: Pause for 15 Minutes, 1 Hour, Until Tomorrow (`ownerUntil(Date)`), and Someone Asked Not to Be Recorded (`someoneAsked`, only a click resumes), which then offers Forget.

**Slice 5, Ask.** Recreate `retrieval_project_meeting` without the origin condition and queue existing conversations. `AskScope.Kind.heard` ("Always-on") after Dictations; sources read "Always-on, 2:01 PM" with mixed evidence. Graph readers stay `M`. "Everything" includes conversations only if a check passes: on the existing retrieval fixtures plus 500 made-up conversations, hits at 8 for notes, meetings and dictations fall by no more than 2 points. If not, Everything leaves them out and they are chosen in Look in. The default is whichever the check gives; there is no setting.

## D14. Changes in flight

- **agent-memory (`v44`):** `MemoryStore` reads meeting text by id and calls it first-party when no segment is mixed. Heard segments are always mixed, so they are never first-party. Hide Remember This on a conversation page, and extend its eraser to `redactMeeting(id:span:)` in slice 4.
- **speakers:** its separation runs in the final pass on the Me track of in-person meetings, and a conversation looks like one. It separates only a meeting whose `compares_voices` is 1, set when a recording starts. A conversation never sets it, and Tell Speakers Apart is hidden on its page: its consent covers meetings the owner starts, not strangers all day. Its migration and this one are independent.
- **engine-qwen4:** no overlap. Conversations use no language model.
- **notes-ai, agent-tools, command-mode:** none may call `turnOn`. An agent tool may read conversations only after slice 5 and must treat them as third-party.
- **import-filing** adds `meeting.imported_at` and `meeting.folder_id` and also reorders the pass queue. Order after both: recorded meetings, then conversations, then imports, since a conversation's audio expires soonest. Conversations have no folder.
- **notch-meetings** removes `SurfaceSelector.longRunningCaptureActive`; this plan never sets it.
- **replay, meeting-calendar, home-dashboard:** they may add `meeting` readers. Whoever merges second extends the D8 table. Dashboard numbers leave conversations out.

## D15. Legal text

The writer never approves this text: an independent auditor compares it with the code (the sentence "It does not keep what you dictate a second time" holds for key-down signals up to 5 minutes late, whether Always-on still records or stopped, except a zero the store has not made durable when Halo quits after its 2 s bound or crashes, D6.8, and ships only after task 5.13, qualified for that exception), and the owner decides whether a lawyer reads it (owner item). Use these words in slice 1b, in `docs/legal/` and the byte copies in `App/Resources/Legal/`, and set the effective date to the release date.

**privacy.md, Summary**, after the meetings line: "- Always-on is off until you turn it on and agree. While it is on, Halo records and transcribes the speech your microphone picks up, including other people's, and keeps it only on your Mac."

**privacy.md, What Halo stores**, new paragraph after Meetings:

> **Always-on.** Always-on is off until you turn it on and agree to its notice. While it is on and your Mac is awake and unlocked, Halo listens through your microphone for speech. When someone speaks, it records the sound, including other people nearby, a phone on speaker and a television, until it has been quiet for a while. It seals the audio in encrypted pieces as it arrives, writes the transcript on your Mac when the conversation ends, and then keeps both in the encrypted library. Pauses shorter than about half a minute inside a conversation are kept with it; other sound without speech is held only in memory, for up to about a minute, and is never written. If Halo finds no words in a conversation, it deletes it and its audio at once. Halo pauses Always-on while you record a meeting, while a call plays through your speakers, while your Mac is locked, asleep or its lid is closed, and while an app has secure typing on, as password fields do. It also pauses, and says so, when it cannot or should not use the microphone, when speech recognition is not ready, or when space or battery runs low. It does not keep what you dictate a second time, unless Halo quits or stops unexpectedly before it has finished removing it. The menu bar shows when it records, and the floating bar does too unless you hide it. Only you can turn it on: Ask and other features cannot.

**privacy.md, Where it is kept:** replace the sentence that starts "So is the one choice in the Always-on pane of Settings" with "So are your Always-on choices: whether it is on or paused, how long to keep what it heard, and when you agreed to its notice and to which version."

**privacy.md, Backups:** "the words of your dictations and meetings" becomes "the words of your dictations, meetings and Always-on conversations", and "Halo marks dictation and meeting audio" becomes "Halo marks dictation, meeting and Always-on audio".

**privacy.md, Permissions, Microphone:** add "and, while Always-on is on, to listen for speech around your Mac".

**privacy.md, Voice and biometric data:** add after the sentence about meetings: "Always-on makes the same check for speech and creates no voiceprints. Its audio can hold the voices of people near you."

**privacy.md, People you record**, new paragraph: "Always-on records people who may not know that Halo is running. Turn it on only where you may lawfully record everyone it can hear, and pause it or turn it off when someone has not agreed. You can delete a conversation, or redact one line of it, at any time."

**privacy.md, Keeping and deleting data**, two list lines: "- **Always-on words:** 90 days unless you choose 30 days, 1 year or Forever." and "- **Always-on audio:** 24 hours unless you choose 1 hour, 6 hours, 3 days or 7 days. Halo then deletes it even if it has not finished the transcript." And a paragraph: "**Always-on.** Deleting a conversation moves it to Trash with its audio for up to 30 days, so you can put it back. Your two choices keep applying in Trash, so Halo can erase its words or audio sooner. **Delete Now**, **Empty Trash** and **Erase Immediately** erase them at once and for good. Halo applies the choices when it opens, when you change them, when your Mac wakes and every hour; while Halo is not running it cannot delete, so it catches up when it next opens. When a shorter choice would erase conversations or audio you already have, Halo tells you how many and asks first." Reset Settings: add that it does not turn Always-on on or off and does not change its two choices. The code changes with it: `AppDelegate.resetSettings` calls `alwaysOn.reset()` today, and that call goes, since resetting could lengthen what is kept.

**privacy.md, Planned:** delete "### Background recording" and, under "### More in the library", the line "- audio while Halo is recording in the background;"; in "### Voice recognition" leave the text for `speakers`.

**terms.md line 29:** delete the Background recording item from the "are not in this build" sentence, and add "It can also record the speech around your Mac while you have Always-on turned on." **Line 66:** "Halo is designed to record only after you turn it on, to show that it is recording, and to let you" becomes "Halo records only after you turn it on and agree to its notice, shows that it is recording, and lets you". This does not touch Disputes and arbitration, so `TermsAssent.currentVersion` stays; the Always-on consent sheet is the notice.

**Slice 3** adds, with the sheet version raised to 2: "With Only my voice, Halo compares each few seconds of speech with your voiceprint on your Mac and drops other people's speech before it is written or transcribed. For that moment Halo works out numbers that describe each voice, uses them once and keeps none of them. It can make mistakes both ways: it can keep some of another person's words, above all when you speak at the same time, and it can drop yours." **Slice 4** adds the paragraph about Forget. **Slice 5** adds Always-on to the sources Ask reads.

## Risks

1. **A missed `meeting` reader** shows private talk in the wrong place. The D8 table, `HeardReaderTests` and an independent review cover it.
2. **Battery and heat** are unmeasured. The silent path is one energy check per chunk. Task 7.4 measures an hour before release; above 3 % of one core while nobody speaks, the gate is wrong.
3. **Dictation latency:** the microphone is already running, which should not slow a key press, but a transcript block can hold the ANE. The scheduler bounds it to one block; task 7.4 compares.
4. **Law.** Continuous recording of others, and comparing voices even for a moment, can fall under wiretap and biometric laws. The text says so; only a lawyer can clear it (owner item).
5. **Wrong voice dropped** in slice 3 loses the owner's words for good. Hence the gate, `unsure` is kept, and Everything I hear stays one click away.
6. **Long transcripts of television.** Until slice 3, everything heard is kept. The sheet says it.
7. **Terminals and password managers** can hold secure typing for hours. Always-on then stays paused, and the words say why. Recording through it would be worse.

## Build order (2026-12-19)

`../BUILD-ORDER.md` joins the 15 plans. Where it changed this one:

- **Place.** slice 1a: wave 5, branch `feature/always-on-store`, migration `v48-always-on`; slices 1b, 2: wave 6, branch `feature/always-on-controls`; slices 3, 4: wave 12, branch `feature/always-on-voice`, migration `v56-always-on-voice`; slice 5: wave 13, branch `feature/always-on-ask`, migration `v58-always-on-retrieval`.
- **The dial has no Always-on slot.** Record Meeting owns slot 4. The controls are in More (D13).
- **Home's line is in Overview's Now part,** because `home-dashboard` slice 1 lands first (D13).
- **The symbol is `ear`.** `waveform` means a dictation (D11).
- **One model pin for voices,** `speakers`' (D12).
- **Readers that exist before this change lands** and must get `M` in D8 and a row in `HeardReaderTests`: `agent-tools`' `list_items`, `open_item` and `search_library`, Overview's Today and Latest in slice 1a (Latest opens in slice 2), and `speakers`' name and voice readers. Readers that land later add their own row: Insights and `meeting_talk`, item titles, meeting names, folders.
- **Slices 1a, 1b and 2 ship in one release.** Between their merges nothing on screen can start Always-on until 1b, and 1b and 2 are one branch.
- **A second use of the voiceprint needs a second yes.** Slice 3 uses the owner's voiceprint to decide what is recorded. The Privacy Policy promises a use "only to recognize that person", and the first consent sheet says the same. 9.7 changes both texts and asks again (`notice_version` 2) before Always-on may use it.

## Lead decisions 2026-12-21

Taken by the builder of the controls half of slice 1b (`feature/always-on-controls`), with the reason and what would change each.

**D16. Offered only when nothing it needs is missing.** `AlwaysOnOffer.missing` (App) names what this build lacks: `store` (2.1 to 2.7), `speechSession` (4.1), `visibleState` (5.4 and 5.5), `libraryPage` (5.8 and 5.9) and `auditedLegalText` (6.2). While one is left, no `AlwaysOnWiring` is made, the pane is absent, and `LiveShortcuts.withheld` keeps both chords unregistered, unshown and free for other apps. Reason: the spec's "Recording is always visible" and "Conversations have their own place" cannot hold before those parts exist, and a consent sheet that says "Halo always shows when it is recording" would be false. Each pull request that brings a part removes its line; `AlwaysOnWordsTests.alwaysOnIsOfferedOnlyWhenNothingIsMissing` changes with the last one. What would change it: nothing short of those parts.

**D17. Conversations have a transcript pass of their own.** `AlwaysOnTranscripts` runs one conversation at a time over a second `MeetingPostPass`, instead of ranking conversations inside the meeting queue (D7, BUILD-ORDER decision 12). A conversation starts only while no meeting's pass runs or waits, and one that is running when a meeting's pass starts is stopped and starts again after it, so meetings always go first and two passes never run together. The meeting pass therefore needs no knowledge of `origin`: its `onFinished` starts summaries for meetings only, and imports can rank themselves behind meetings in the meeting queue without a third rule. The library is the queue (`waitingHeard()`), so an earlier run's conversations are taken up at launch. For this, `LocalStore.meetingIDs(in:)` must be `M` in D8, not `H`, so `MeetingRecovery` does not also run them. What would change it: a measured cost of restarting a stopped pass (at most 30 minutes of audio).

**D18. What is said, and when.** One toast key (`feature.alwaysOn.state`), so a newer state replaces the older one and retires its Resume.
- On, Off and Pause each post one toast. Turned on while something already pauses it, the On toast's detail says why it does not record yet.
- "Always-on is paused" with Resume shows only after an unexpected quit, as D10 says. A clean relaunch posts nothing.
- The four reasons that need an answer post once each when they begin, with the reason as the detail. A failed try to go on again is not a new beginning: the microphone is told again only after it started, and speech recognition only after a piece was recorded. While the owner paused Always-on they stay silent.
- Speech recognition that is only loading waits 30 s before its toast, so a launch says nothing while its models load.
- VoiceOver hears every change of state with the feature's name ("Always-on is paused during your meeting"). A change that posted a toast is announced by the notice center instead, so nothing is said twice.

**D19. The store seam.** `AlwaysOnLibrary` is what the App calls; `App/AlwaysOn/AlwaysOnLibraryStore.swift` conforms `LocalStore` to it and refuses every call until the heard store merges. The mapping to redo there:

| `AlwaysOnLibrary` | Heard store (task 2.2) or meeting journal |
|---|---|
| `createHeard` | `createHeard(id:startedAt:language:textExpiresAt:)` |
| `beginHeardPiece`, `appendHeardAudio`, `finishHeardPiece` | `beginMeetingJournal`, `appendMeetingAudio`, `finishMeetingJournal` on the `me` track |
| `addHeardDictationSpan` | `addSpan` with reason `dictation` (the store keeps the union) |
| `finishHeard` | `setMeetingState(.processing, endedAt:durationMs:)` |
| `discardHeard` | `discardHeard(id:)` |
| `zeroHeardAudio` | the `zero` of D6.8, in samples of the conversation |
| `waitingHeard` | ids of `heard` rows in `processing` or `interrupted`, oldest first, with the earliest audio expiry |
| `heardHasWords` | any `transcript_segment` with text |
| `heardCount`, `heardBytes` | `heardCount(textBefore:audioBefore:)`, `heardBytes()` |
| `applyHeardRetention` | `applyHeardRetention(textSeconds:audioSeconds:at:)`, returning counts |
| `trashAllHeard`, `deleteAllHeardNow` | `trashAllHeard(at:)`, `deleteAllHeardNow()` |

The start of a conversation is the wall-clock time of its first sample (the recorder begins it a few seconds later), each piece's audio window runs from its own first sample, and a conversation in which no second was written is discarded.

**D20. The controller's details.**
- The demand is dropped on the main actor before the recorder's stop is asked for, so Off, Pause, sleep and lock end the input within one audio cycle whatever the store does.
- `NSWorkspace.willSleepNotification` is also taken directly, since the environment's stream reaches the main actor a turn later.
- The environment's reasons are taken together at each change, not one change at a time, so a wake into the lock screen never records between "asleep" and "locked".
- A microphone that cannot start is reported to the environment as lost, which then clears it by its own rule (a device change, a wake, an activation).
- Off then On is one new try for the library and for speech recognition.
- The Terms come first, as for dictation and meetings: without them turning on asks for them, and a stored On waits, without recording, until they are accepted.
- The pause shortcut adds the owner's pause while something else pauses Always-on, and never lifts the wait after an unexpected quit (D4, "by click only").
- Quit asks Always-on last, after Ask and notes, because both can cancel the quit.
- A shorter keep window whose count cannot be read is not written, and the pane says so.
- The consent window is a plain window, so a toast never covers its text, and closing it during the download turns nothing on.

**D21. The legal text waits as a patch.** `legal-text.patch` holds D15's edits to `docs/legal/` and the byte copies in `App/Resources/Legal/`, ready for `git apply`. It is not applied: the site renders `docs/legal/` and the app bundles it, and the policy's own rule is that a feature leaves "Planned for later releases" with the change that ships it. **An independent auditor must approve the patch and the consent text (`AlwaysOnConsentText`) before `auditedLegalText` is removed.** Comparing D15 with the code added five things it did not have: the facts Always-on reads about the Mac (lock, sleep, lid, secure typing, space, battery, heat), the voice detector's download from Turn On, whether Halo last quit normally (`alwaysOn.ranCleanly`) among the stored choices, and conversations in the Trash and "remove everything" paragraphs. The dictation sentence carries the exception for a quit or a crash; task 5.13's week of use still decides whether it stays.

**D22. Settings needs a wider window when the pane shows.** Task 5.7 expected every tab to fit 920 points. Measured on 2026-12-21 with `SettingsTabViewController` and the thirteen labels: at 920 the first tab starts at 56, under the zoom button that ends at 69; 950 is the first width that clears it (71), and 980 keeps about the margin the twelve tabs have today (86 against 92). `settingsWindow.width` stays 920 while the pane is hidden, since widening it now would change every Settings window for nothing; the pull request that empties `AlwaysOnOffer.missing` sets 980 in `DESIGN.md` and `tokens.json`, runs `make design`, and gives `SettingsWindowTests.everyTabIsVisibleInTheToolbar` the thirteenth pane.

## Review

An independent reviewer checked this plan against the code at `3b5e97e42` on 2026-12-19 by reading only; nothing was built or run. The main design (one library, a `meeting` row with an origin) holds. These things were wrong or missing and are now corrected above, in the tasks and in the specs.

1. **The end of a piece could not work.** The plan journaled 30 s of silence and then cut the sealed journal back. Frames can only be added. Silence now waits in memory (D6).
2. **The policy text said "a few seconds" in memory.** The hub alone keeps 30 s. It now says up to about a minute, and says that a conversation without words is deleted (D15). The item in Planned about background audio was also left in; it goes.
3. **A crash during a pause would have recorded again without a click**, against the owner's decision of 2026-12-09, because `ranCleanly` was true while paused (D4).
4. **`RetrievalBackfill` was missing from D8.** Its SQL is built from a string, so the plan's grep could not find it, and every conversation would have reached search by meaning and Ask in slice 1. Other missing readers were added and the grep is wider.
5. **The speech session would have grown all day** in the service's memory without a runner (D7).
6. **No reason existed for speech recognition that is not ready**, so sound could have been recorded and then deleted unread (`speechUnavailable`, D4, D7).
7. **"No microphone" could never clear**, because its condition needed the input that the pause had stopped (D4).
8. **The call signal has one reader.** A second one would have taken call offers from meetings (D4).
9. **`SecureInputHolder` is not in the store edition**, and "a password field" was not always true (D4).
10. **Delete All, Erase and Forget fail on an open conversation** unless it is ended first (D9).
11. **Erasure had no test on raw pages and files.** `PurgeScanTests` cases were added for every way a conversation can go (tasks 2.7 and 10.1).
12. **Speakers:** `separate: false` does not exist; the switch is `compares_voices` (D14).
13. **Smaller:** the words "heards", a Graph button, meeting words on a conversation, conversations on Home before slice 2, silent playback gaps, the notch parity test, a test file that does not exist (`NotchHullGeometryTests`), the reset call, the pinned tests to change, and the number of the lint guard (22 today).
14. **Slice 1 was one XL pull request.** It is now 1a (store, capture, speech; nothing can start it and nothing shows) and 1b (controls, page, legal). 1a lands the `meeting` origin early, before other changes add more readers. Both, and slice 2, go into the same release.

Checked and kept as they were: the reuse table, the triggers named in D3, the two chords (no default uses them), the retention numbers, text in backups (the one library), and the five surfaces. Not checked, because it needs a running Mac: battery use, the effect of the sleep property, and dictation latency (tasks 7.4 and 7.5).
