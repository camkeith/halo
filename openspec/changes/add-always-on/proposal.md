# Proposal: add-always-on

## Why

The owner asked for it on 2026-12-07: "i should have the option for an always on option", "the always on mode should be able to be toggled on and off", and "in noisy environments when not in a meeting it should be able to filter out any other noises or words from other people with the voice fingerprint right". The research is report 15 and decision D32 in `docs/research/00-synthesis.md`. The Privacy Policy already describes the behavior ("Background recording"), Settings already stores the audio window (`AlwaysOnSettings`), and nothing records.

An earlier branch, `feature/add-always-on`, built a second encrypted store for what Always-on hears and stopped before any recorder, session, screen or control existed. Since it was cut, meetings shipped a crash-safe encrypted journal, a final transcript pass, playback, search, Trash, redaction and retention. This change builds Always-on on those, so most of the old work is no longer needed (design D1, D2).

## What changes

Five slices, in this order. Slice 1 is two pull requests (1a store, capture and speech, which nothing can start; 1b controls, page and legal). Slices 1 and 2 go into the same release, because a state needs its notch form.

1. **Always-on, on and off.** A consent sheet once, then On and Off from the menu bar, a global shortcut, Settings and the floating bar. While On, Halo records what the microphone hears when someone speaks, splits it into conversations, and writes each transcript when the conversation ends. It pauses on request and by itself (a meeting, a call on speakers, a locked or sleeping Mac, a closed lid, secure typing such as a password field, a Bluetooth microphone, a nearly full disk, a low battery), shows why, and resumes by itself when the reason ends. A new Always-on list in the sidebar shows the conversations with search, playback, Redact, Trash and Undo. Text is kept 90 days and audio 24 hours unless changed. The Privacy Policy and Terms say what it does now.
2. **The notch and Home.** The same state and controls in the notch dial and wing, and conversations on Home's Timeline.
3. **Only my voice.** With a voice profile of the owner (from the `speakers` change), Halo drops other people's speech and background talk before it is transcribed or stored.
4. **Forget.** Erase the last 5, 15 or 60 minutes for good, and timed pauses, including "Someone Asked Not to Be Recorded".
5. **Ask and search by meaning.** Ask can look in conversations, labelled as Always-on, never treated as the owner's own words.

## Out of scope, with reasons

- A separate store, month and year files, tombstones and a settling delay (old D10 to D13): one encrypted library already erases crash-safely.
- AAC audio: the meeting format is used. Cost: 115 MB per hour of speech, about 0.5 GB for a 4 hour speaking day at the 24 hour default (design D6).
- Live captions while Always-on records: each would keep the speech model busy all day. The transcript arrives when the conversation ends.
- Speaker names, speaker separation and sound labels: `speakers` owns them.
- The Keep or Forget card after being away, Mark, Stay Awake, coverage lanes and Day pages (D32, D33): nobody asked for them in the owner's words; Halo pauses when the display sleeps or the Mac locks instead.
- Automatic summaries, action items, graph names and calendar links from conversations: a television would fill the Inbox.
- Any start by Ask, the agent, a connected tool or a launch argument in Release. Only a person turns Always-on on.

## Impact

- **Data:** one migration named `always-on` (two columns and an index on `meeting`, six triggers rebuilt); slice 3 adds one table, slice 5 rebuilds one trigger. Numbers are assigned at merge.
- **Code:** new `HaloCore/AlwaysOn`, `HaloPlatform/AlwaysOn`, `App/AlwaysOn`; a `.standing` role in `CaptureHub`; the speech session kind `alwaysOn` changes from a dictation session to speech flags only; a reviewed decision at every reader of the `meeting` table.
- **Docs:** `docs/legal/*.md` and their copies, README, CLAUDE.md, package guides, DESIGN.md, synthesis D32 and D33 amendments.
- **Dependencies:** none in slices 1, 2, 4 and 5. Slice 3 uses the embedding model `speakers` pins.
- **Depends on:** nothing for slice 1. `notch-meetings` before slice 2, `speakers` before slice 3. If `agent-memory` or `engine-qwen4` merge first, see design D14.
