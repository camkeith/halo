# Proposal: add-notch-meetings

## Why

On a Mac with a notch, dictation shows at the notch and a meeting still shows on the floating bar, so Halo is in two places at once. The owner asked for meetings in the notch too, and for the notch to keep up with every new feature (`halo-request-audit-2026-12-18.md`, rows 26 and 60; `briefs/update-notch-sync.txt`; `briefs/add-meeting-live-panel.txt`). That request replaces the interim rule of `add-notch-island` D17 that kept meetings on the bar.

Today, in the code this plan was read against (commit 3b5e97e42):

- `App/FloatingBar/FloatingBarController.swift` `sync()` draws a meeting on the bar even when the notch is the surface.
- The dial has no meeting control. Recording can be stopped, paused and opened from the bar and the status menu only.
- The call offer ("Zoom is using your mic.") is the one meeting notice that is not a toast, so it is tied to the bar.
- Nothing tells the person that a meeting's summary is written.
- Live captions exist only on the meeting's page in the main window.

## What changes

Five slices, each merged and useful alone, most valuable first:

1. **A meeting shows at the notch.** Recording and paused draw at the notch when the notch is Halo's surface, and the bar stops drawing them there. The wings show the live mark, the gold dot and the timer for 10 seconds, then settle to the dot alone.
2. **Meeting controls in the dial.** Pause or Resume, Stop Recording, Open Meeting and Start Dictation while a meeting is open. Record Meeting in the dial at rest.
3. **Notices and a parity test.** The call offer becomes a toast, the same on both surfaces. A new toast says a summary is ready, with Open. A test fails when a bar state or a status menu item has neither a notch form nor a written reason for having none.
4. **Live captions.** One small card with the last words from Me and Others, under the notch or beside the bar. Off until the person turns it on.
5. **Mark Moment.** One press (Option-Command-B, the dial or the status menu) marks a moment in the recording. The mark shows in the transcript.

## Out of scope, with the reason

- **Always-on at the notch:** belongs to the plan `always-on`. This change leaves the seam in design.md D12. That plan wanted the dial slot Record Meeting takes; its controls go in More (D9).
- **"Next meeting in N minutes" with Join and Record:** belongs to `meeting-calendar`, which posts through the toast API used here.
- **Voice in notes, Command Mode:** belong to `notes-ai` and `command-mode`. The parity test makes them supply a notch form or a reason.
- **Model downloads, self-tests, Ask's ring, answer-ready, Quick Ask:** already at the notch (status figure, toasts, dial).
- **A pop-out transcript window with notes:** the meeting's page already shows the live transcript in a window that can sit beside a call, and the audit counts that request as done. The captions card covers a full-screen call, and Mark Moment covers the bookmark.
- **"Your name came up" and "Catch me up":** both came from a study of other apps, not from the owner. The first needs a name matcher over tentative captions and would raise false alarms. The second runs the language model during a call, which summaries avoid on purpose.

## Impact

- **Code:** `Packages/HaloUI` (Island, FloatingBar, Meetings, Settings), `App/Island`, `App/FloatingBar`, `App/Meetings`, `App/StatusItemController.swift`, `App/AppDelegate.swift`, `App/WindowSnapshot.swift`. Slice 5 also touches `Packages/HaloData` and `Packages/HaloPlatform/Sources/HaloPlatform/Hotkeys`.
- **Data:** slices 1 to 4 store nothing new in the library (slice 4 adds one preference). Slice 5 adds one table, `meeting_mark`. The build order assigns its migration number.
- **Dependencies, network, GPU, permissions:** none.
- **Replaced requirements:**
  - `add-meeting-capture`: "Offer, never auto-record", "Offer timing and visibility", "Meeting bar visibility", "Meeting notices", "Meeting announcements", "Status menu", "Record Meeting commands", "Meetings Settings pane", "Snapshots of the bar and the meeting view", "The meeting bar in its production panel".
  - `improve-notch-island`: "Paste as Spoken", "No dead controls", "The tools act without stealing focus"; and "Fixed slots" as `add-app-notification-toasts` last changed it.
  - `add-notch-island`, the first notch design, whose meeting part was never built: "Meeting presentation", "Meeting pause", "Paused meeting settles", "Meeting settles to a dot" and "Long-running wing placement" are removed; "Recording consent stays visible" is replaced.
