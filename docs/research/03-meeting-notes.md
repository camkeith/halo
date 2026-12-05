# 03: Meeting notes apps and local meeting capture

Research for Halo's main desktop app (meetings and notes). Written 2026-11-30.

- Scope: AI notetakers and meeting-notes apps, with emphasis on how they capture audio on macOS without a bot, attribute speakers, structure notes, and organize the main window. The output is a prioritized feature list and an information architecture (IA) for Halo.
- Method: source code and READMEs read through `gh` (anarlog, formerly Hyprnote; Meetily; Muesli; meeting-transcriber; FluidAudio; speech-swift; AudioCap), vendor help centers downloaded as Markdown (Granola, anarlog, Notion), Apple developer documentation JSON, and news coverage. Every version and release carries a date.
- Confidence legend: **(H)** verified in source code, official docs, or release metadata; **(M)** official marketing or a single credible secondary source; **(L)** vendor roundup, competitor blog, or my own inference. Vendor claims are labeled as such.
- Licenses: everything recommended for reuse below is MIT, Apache-2.0, or BSD-2. Where code used to be GPL (Char), that is called out.

---

## 1. Executive summary

1. **Dictation and meeting notes are merging, which supports Halo's premise.** Within four months in 2026, Wispr Flow shipped a meeting Notetaker (2026-08-05), anarlog (formerly Hyprnote) added dictation into other apps (v1.4.25, 2026-09-20), Fireflies launched "Talk" dictation (2026-09-29), and Granola launched Voice Typing (reported 2026-10-29). Muesli (MIT, native Swift) already pairs local dictation with meetings. Halo's differentiators therefore cannot be "dictation plus notes" alone. They are **fully local by default, swap in any Hugging Face LLM, an agent with tools (MCP), and the adaptive context graph.** (H/M, sources in section 3)
2. **On macOS, the right way to capture audio without a bot is Core Audio process taps, not ScreenCaptureKit and not a virtual audio driver.** In June 2026 an Apple media engineer recommended taps for audio-only capture over ScreenCaptureKit. Every serious open-source app (anarlog, Meetily, Muesli, meeting-transcriber, Talat's AudioTee) uses `CATapDescription` plus `AudioHardwareCreateProcessTap` inside an aggregate device. This requires macOS 14.2+ and `NSAudioCaptureUsageDescription`. (H)
3. **Keep the microphone and the call audio as two separate tracks on one host clock.** That alone gives you "Me vs Them" speaker attribution for free, which is what Granola shows when its speaker tags are off. It also makes diarization cleaner, because diarization then runs only on the remote track. Meetily mixes both sources into one stream and has to sell speaker ID as a Pro feature. anarlog and meeting-transcriber record two tracks. (H)
4. **Echo, ducking, and silent permission failures are the hard engineering problems, not ASR.** With Apple voice processing, anarlog measured the call 8 dB quieter on built-in speakers, and macOS has no public way to turn that ducking off. A denied system-audio permission produces silence rather than an error, and the only preflight is private TCC SPI. Device changes need the tap rebuilt rather than the recording ended. anarlog's Swift `meeting-capture` helper (MIT, ported from Char) is the best public reference for all of this. (H)
5. **The interaction model the category has converged on (Granola's) should be Halo's baseline.** While the meeting runs you type rough private notes. The AI then "enhances" them from transcript plus notes plus calendar context through a template. Each meeting has Notes, Summary, and Transcript views. Every summary line links back to transcript quotes, and a chat bar is scoped to the current view (one meeting, a folder, a person, or everything). Saved prompts are called "Recipes" in Granola and "Skills" in Notion. (H)
6. **Detect meetings automatically, but ask before recording.** Every mainstream app detects mic use by a meeting app and *notifies*; none silently starts recording by default (anarlog: "Microphone detection is a reminder; it does not start recording by itself"). Auto-stop uses the meeting app releasing the mic, the calendar end time, a 15-minute inactivity timeout, and sleep. Each signal has known misfires, such as back-to-back calls merging into one recording. (H)
7. **Agent integration is now table stakes.** Granola (MCP, 2026-02-04), Otter (MCP server, Oct 2025; MCP client connectors, 2026-04-28), Wispr Notetaker, Talat, Muesli, and anarlog all expose meetings to agents. anarlog's local MCP design is a good template for a small local LLM: list, then get, then paged transcript (200 words by default, capped at 500), with writes staged as proposals the user reviews as a diff. (H)
8. **Recommended IA:** a three-column macOS `NavigationSplitView`. The sidebar has Home, Meetings, Notes, Dictations, Action Items, People, Ask, and Graph, then user Folders and Tags. The content column offers four view modes (Timeline, List, Calendar, Board), and Graph is a fifth mode where it applies. The detail column has Notes, Summary, and Transcript tabs plus an inspector for chat and properties. Add a live-meeting split mode and the shared floating bar. See section 6.

---

## 2. Market snapshot (late 2026)

| Product | Capture on Mac | Local processing | Speaker attribution | Chat | Calendar and detection | Notable 2025-2026 releases | License or price |
|---|---|---|---|---|---|---|---|
| **anarlog** (formerly Hyprnote, then "char") | Core Audio process tap plus mic, two tracks | Yes, optional: Soniqo (speech-swift), Apple Speech, whisper.cpp; LLM via Ollama, LM Studio, Unsloth, Apple Intelligence | Mic/system channels, on-device diarization (v1.4.17), voiceprints, AX roster | Single and cross-meeting, proposals with diff | Apple Calendar (EventKit), Google, Outlook; mic detection; auto-stop | Native Rust/GPUI rewrite (v2.0.x, 2026-11-26 to 2026-11-30); dictation (v1.4.25) | MIT community, plus commercial enterprise |
| **Granola** | Mic plus "system audio" (combined stream, cannot isolate apps) | No (cloud ASR; OpenAI and Anthropic models) | Me/Them, plus "speaker tags" from Zoom/Meet/Teams via Accessibility or a Chrome extension | Agentic, citations, Recipes | Google/Outlook; notifications; auto-stop | Chat across meetings (2025-05-08), Recipes (2025-09-30), MCP (2026-02-04), agentic Chat (2026-04-21), Briefs (2026-05-20), Agent brief (2026-11-11), Voice Typing (~2026-10-29) | Proprietary; free tier limited to 30 days of history |
| **Meetily** | Core Audio tap (cidre) plus mic, **mixed** into one stream | Yes: Whisper or Parakeet; Ollama by default | Pro only | Pro, "coming soon" | Pro (auto-detect); calendar "coming soon" | v0.5.0 Linux (2026-11-14) | MIT community; Pro $10/user/month |
| **Muesli** | Core Audio tap, ScreenCaptureKit fallback | Yes: Parakeet, Nemotron, Whisper, Apple Speech, etc.; MLX LLMs | pyannote diarization | "Ask Meetings" with @-attach and citations | EventKit; camera and mic activity detection | Active (pushed 2026-11-30) | MIT, native Swift |
| **Wispr Flow Notetaker** | On-device capture (method undocumented) | No (cloud) | Per-line speaker labels (method undocumented) | Across full history, with links back to the moment | Calendar context, pre-meeting brief | Launched 2026-08-05 (Mac), Windows 2026-09-17 | Proprietary |
| **Otter** | Botless Mac desktop app (late 2025), Windows (Apr 2026) | No | Learned speaker tags (subject of BIPA litigation) | AI Chat, MCP client connectors | Yes | MCP server (Oct 2025); enterprise suite (2026-04-28) | Proprietary |
| **Fireflies** | Desktop app, system audio mode | No | **None in botless mode** (speaker labels require the bot) | AskFred | Yes | Desktop app with Live Assist; Talk dictation (2026-09-29) | Proprietary |
| **Notion AI Meeting Notes** | Desktop: mic plus system audio; browser: mic only | No; "not available offline" | Speaker labels best for 1:1; calendar names | Skills during and after the meeting | Notion Calendar; auto-detect via a process using the mic | Launched 2025-05-13 | Business/Enterprise plans |
| **Krisp** | Virtual "Krisp Speaker/Microphone" devices | On-device transcription claimed (vendor) | n/a | n/a | n/a | n/a | Proprietary |
| **Apple Notes** | Mic only (Record Audio attachment) | Yes (M1+, limited languages) | None documented | Apple Intelligence summary only | None | Same features on macOS 26 and 27 pages | Built in |
| **Talat** | Core Audio taps (founder's AudioTee library) | Yes: FluidAudio Parakeet; Qwen3-4B-4bit by default | Real-time, manual reassignment | n/a | n/a | TechCrunch 2026-03-24 | $49 one-time (vendor) |
| **meeting-transcriber** (pasrom) | `CATapDescription` app audio plus mic, two tracks | Yes (FluidAudio) | Dual-track diarization; Sortformer, Nemotron | n/a | Power-assertion detection | Active (2026-11-30) | MIT, Swift |
| **Zoom My Notes** | Zoom client | No | n/a | n/a | n/a | Works across Zoom, Teams, Meet, in-person (May 2026) | Zoom plans |
| **Limitless** (formerly Rewind) | n/a | n/a | n/a | n/a | n/a | Acquired by Meta 2025-12-05; Rewind desktop being sunset | Discontinued |

Other 2026 local or botless entrants named in roundups, all **(L)** vendor or affiliate claims: Resonant, Humla, Quill Meetings, Mac Note Taker, Thoth, Hedy, MimicScribe, Dettivo, echo99, Summit AI Notes, and MacWhisper (botless meeting recording since a September 2026 update). See [humla.team roundup](https://humla.team/blog/best-local-ai-meeting-notetakers-mac) and the [FluidAudio showcase list](https://github.com/FluidInference/FluidAudio).

---

## 3. Product deep dives

### 3.1 anarlog (formerly Hyprnote, briefly "char"): source-level read

**Identity and status (H).** `github.com/fastrepl/hyprnote` now redirects to [fastrepl/anarlog](https://github.com/fastrepl/anarlog), described as an "Open-source, local-first AI notepad for private meetings. Bot-free, local SQLite, BYOK & native Rust/GPUI alternative to Granola." It has about 10.0k stars and was pushed 2026-12-01. Releases: `desktop_v2.0.4` 2026-11-30, `desktop_v2.0.3` 2026-11-28, `desktop_v2.0.2` 2026-11-26, and `desktop_v1.4.36` 2026-11-25 (flagged "Latest"). The README explains the name history: "anarlog started as Hyprnote, then briefly used the char name... char is Fastrepl's agentic todo notepad, and anarlog is Fastrepl's open-source, local-first meeting notetaker." The community app is MIT; `enterprise/` is commercially licensed.

**License caveat (H).** Several capture files carry PROVENANCE notes saying they were ported from Char (`fastrepl/char` at commit `d4608723`), which was **GPL-3.0-or-later**, and that "On 2026-11-19, Fastrepl authorized distribution of its Char code ported here under Anarlog's MIT license." `fastrepl/char` now returns 404. Treat the anarlog copies as MIT, as Fastrepl states, but keep provenance notes if Halo adapts anything and prefer reimplementing from the documented behavior. ([crates/audio/PROVENANCE.md](https://github.com/fastrepl/anarlog/blob/main/crates/audio/PROVENANCE.md), [tools/meeting-capture/README.md](https://github.com/fastrepl/anarlog/blob/main/tools/meeting-capture/README.md))

**Architecture (H)** (from the [README](https://github.com/fastrepl/anarlog) and repo tree):
- `apps/desktop-gpui` is the native Rust desktop app on Zed's GPUI. The v2.0.4 changelog says it "completes native desktop parity" (M, [changelog](https://anarlog.so/changelog)). It replaces the earlier web-tech shell.
- `crates/*` holds about 150 Rust crates: `audio`, `audio-device`, `aec` (echo cancellation), `vad`, `detect` (meeting detection), `meeting-capture`, `tcc` (permissions), `transcribe-soniqo` (Swift bridge to [soniqo/speech-swift](https://github.com/soniqo/speech-swift): Parakeet, Parakeet streaming, Omnilingual, VAD), `transcribe-speechanalyzer` (Apple SpeechAnalyzer, macOS 26), `whisper-local`, `pyannote-local` (ONNX/CoreML), `voiceprint`, `template-app` (Jinja prompt templates), `summary`, `search-core`, `embedding`, `mcp`, `apple-calendar`, `apple-todo` (Reminders), `dictation-core`, `dictation-ui-macos`, `export-core`.
- `apps/cli` provides the local CLI and **MCP server**. `skills/anarlog` is a published agent skill.
- **"How AI works": transcription and intelligence are separate stages,** and "You can change either one without changing the other." The active provider and model are always visible under Settings → Transcription and Settings → Intelligence. This matches Halo's ASR/LLM split exactly.
- Storage: "Sessions, notes, and transcripts live in local SQLite. Recordings and attachments are plain local files. Export Markdown whenever it fits your workflow."

**System audio and mic capture** ([tools/meeting-capture](https://github.com/fastrepl/anarlog/tree/main/tools/meeting-capture), Swift, macOS 15+ for the helper) (H):
- "The call track is a Core Audio process tap of the confirmed call's app and its helper processes, or of the whole Mac except the helper when no single call is confirmed." `CallAudio.swift` builds `CATapDescription(monoMixdownOfProcesses:)` for one app's process tree. It walks parent PIDs with `sysctl(KERN_PROC_PID)`, because "Chrome plays a Meet call from `com.google.Chrome.helper`". Otherwise it uses `CATapDescription(monoGlobalTapButExcludeProcesses: [self])`. Taps are `isPrivate = true` and `muteBehavior = .unmuted`.
- "Both tracks are 48 kHz mono float CAF files... placed by host time. Device clock drift stays within tolerance... pauses, late starts and device gaps are silence. Device changes rebuild the tap or microphone instead of ending the recording." A watchdog rebuilds a tap that has delivered audio and then goes silent for 3 s while its processes are still playing.
- Microphone: "Voice processing runs on speakers and not on headphones... Voice processing ducks every other app's audio, the call included: on built-in speakers the call measured 8 dB quieter... and macOS has no public setting that turns ducking off. `plain` records the raw microphone with no ducking, and the adapter cancels the call's echo with Anarlog's echo canceller against the call track."
- "Accessibility reads Zoom, Meet in Chromium browsers, Teams and Webex windows for one confirmed call and visible roster rows. No app has shown a speaking signal, so observations never carry one." That conflicts with Granola's claim that it reads active-speaker information (section 3.2), so treat AX-based "who is speaking" as unproven.
- The protocol is a framed stdout stream (event lines plus PCM frames tagged with track and frame index) and a per-line-synced `capture.journal`. That makes it crash-recoverable; v2.0.2 notes "Recover interrupted recordings."
- Release builds "don't bundle the helper yet," and default cutover is "pending... Bluetooth/USB/input-switch qualification." So even anarlog considers this not fully production-hardened.
- **Permission preflight** uses private SPI: `dlopen` of TCC.framework, then `TCCAccessPreflight("kTCCServiceAudioCapture")`, adapted from [insidegui/AudioCap](https://github.com/insidegui/AudioCap) (BSD-2-Clause). ([crates/tcc](https://github.com/fastrepl/anarlog/tree/main/crates/tcc))

**Meeting detection** ([crates/detect](https://github.com/fastrepl/anarlog/tree/main/crates/detect), [docs: automatic capture](https://docs.anarlog.so/automatic-capture.md)) (H):
- Core Audio property listeners on `kAudioDevicePropertyDeviceIsRunningSomewhere` for input devices, plus 1 s polling of the list of mic-using apps, emit `MicStarted(apps)` and `MicStopped(apps)`. It also tracks Zoom's mute state and sleep state.
- From the user docs: "Microphone detection is a reminder; it does not start recording by itself. Choose a detection delay from 5 seconds to 2 minutes, and exclude apps." "Stop when meeting ends" fires when the meeting app releases the mic, with a warning that "If you switch audio devices... automatic stop detection can misfire." Under Pro, "Start when meeting begins" covers calendar-backed notes and skips overlapping meetings. "Post recording disclosure in meeting chat" and "Capture meeting chat in Memos" both use Accessibility.

**Speakers** (H): The changelog lists on-device speaker diarization (v1.4.17) and telling apart "people sharing one mic" (v1.4.18). The `voiceprint` crate picks clean single-speaker spans (1.5 to 10 s, at most 3 per speaker, 400 ms merge gap), embeds them, and assigns names by cosine similarity with a uniqueness margin, then "completes by elimination" against remote calendar participants.

**Notes model** ([docs: notes](https://docs.anarlog.so/notes.md)) (H): Each note has **Memos** (yours), **Summary** (AI), and **Transcript**. In the transcript you can select a speaker label and use "Apply to all"; enter write mode after recording; use Change speaker on a selection; delete blocks, after which same-speaker neighbors merge; Resume listening on the same note; and re-transcribe retained audio. Deleting a recording keeps the text. **A pending edit banner** shows a unified diff whenever the CLI, MCP, or Chat proposes a memo or summary change, and nothing changes until you apply it. Export to PDF, text, Markdown, or Org.

**Templates** ([docs](https://docs.anarlog.so/customize-summaries.md), [enhance prompts](https://github.com/fastrepl/anarlog/tree/main/crates/template-app/assets)) (H): A template picker sits beside Summary. "Changing the selected template does not rewrite an existing summary automatically. Regenerate." The default "Auto" prompt is user-editable, and a Dictionary feeds ASR. The enhance prompt (MIT) is worth studying:
  - It separates **Pre-Meeting Notes** (a snapshot taken at recording start) from **Meeting Notes**, so the model can tell what the user added during the call.
  - It treats user emphasis as a signal: bold, italic, underline, strikethrough, and "H3 headers... indicate highly important topics."
  - It bans filler sections ("Overview", "Participants").
  - Default format: one level of `#` sections, at least 3 bullets each, and a final `# Next Steps` with "explicit or unambiguous owners, commitments, and deadlines."

**Chat** ([docs](https://docs.anarlog.so/chat.md)) (H): The open meeting is added to context automatically. Chat can search other meetings, contacts, and calendar events. During recording it suggests "recap the last five minutes, suggest what to ask next, or list action items so far." Tool steps collapse into one "Activity" row. You can drag a meeting into chat, and chat can create folders and move meetings. Warning from the docs: web search sends the query out "even when Transcription and Intelligence are both fully local."

**Calendar, automations, MCP** (H): Apple Calendar uses EventKit on macOS; Google and Outlook are read-only (Pro). Event reminders offer "Join & record." "Add to folder" plus "Auto-add" files future occurrences of a recurring meeting. Automations trigger "after the meeting summary is ready" or "after the meeting ends," with actions for Slack, Notion, Linear, a local Markdown export with a `{date} {title}.md` filename pattern, and Google Drive. **Local MCP** (`anarlog mcp`, stdio, "opens no port") exposes `list_meetings`, `list_folders`, `get_meeting`, `get_meeting_transcript` (paged, 200 words by default, 500 max), `get_recurring_meeting_history`, `export_meeting`, `propose_summary_edit`, `propose_memo_edit`, `list_proposals`, and `decline_proposal`, plus `anarlog://meetings/...` resources ([MCP reference](https://docs.anarlog.so/reference/mcp.md)).

**Dictation** ([docs](https://docs.anarlog.so/dictation.md)) (H): Hold to talk, or a hands-free toggle. It stops after 5 minutes and **pauses while a meeting records**. Esc cancels, and "Copy last dictation" is the fallback when insertion fails. Muesli makes the opposite choice (section 3.3).

**Main-window IA** (H, from `apps/desktop-gpui/src/workspace`): The left sidebar is one **timeline of notes** grouped by Date or Folder (sorted newest or oldest), with Tomorrow/Today/Yesterday buckets, a "Now" line, and an upcoming event chip. The main area uses **browser-style tabs with pinned tabs** and a "New tab" state. Routes are Note, Contacts (Human, Organization), Templates, Automations, Folders, Calendar, Daily summary, Task, Settings (including an Insights page), and Changelog. v2.0.2 removed the global `Cmd/Ctrl+Shift+H` show shortcut "so it no longer conflicts with system or third-party shortcuts," which argues for configurable, conservative global hotkeys.

### 3.2 Granola: the UX benchmark (cloud)

Sources are the [Granola updates page](https://www.granola.ai/updates) and [docs.granola.ai](https://docs.granola.ai/llms.txt) (H unless noted).

- **Capture:** "Granola captures your system audio inputs and outputs... can't isolate audio from a single application; it captures the combined system audio stream." Permissions are Microphone plus "Screen & System Audio Recording." It does **not save audio**: "there are no audio files to play back later." It cannot import recordings. ([transcription](https://docs.granola.ai/help-center/taking-notes/transcription.md))
- **Start and stop:** Transcription starts only when you click a meeting notification, open a meeting after its start time, open an upcoming meeting before it starts (it then begins at the scheduled time), or click New Note. Auto-stop combines "transcript length, whether your call app... is still active, and the scheduled end time," plus 15 minutes with no audio, plus sleep. Known failure: back-to-back calls where Zoom keeps the mic open "may combine both calls into one transcript." Resume appends to an existing note.
- **Live UI:** Green animated bars at the bottom of the note show it is listening. A transcript panel opens from a waveform icon, with gray left bubbles for system audio and green right bubbles for your mic, plus pause, search, copy, and delete-chunk actions. "When another app is in front... a floating live meeting indicator appears on the right side of your screen."
- **Speakers:** Me/Them by default. **Speaker tags** use "the participant names and active-speaker information shown by your meeting app," read via macOS Accessibility (Zoom and Teams desktop apps, Meet in Chrome) or a Chrome extension. Names are not applied retroactively, and shared room devices cannot be separated. ([speaker tags](https://docs.granola.ai/help-center/taking-notes/speaker-attribution.md))
- **Enhanced notes:** Inputs are transcript, private notes, calendar event, and profile. "Points tied to your own private notes appear highlighted in black." Hover a line and click the magnifying glass to see "a short summary plus the matching quotes from the transcript. Click a quote to jump to that spot." There are tabs for **My notes** and **Enhanced**, and a 🔁 regenerate button. ([AI-enhanced notes](https://docs.granola.ai/help-center/taking-notes/ai-enhanced-notes.md))
- **Templates:** Type `/` in your notes during a call to pick one, or change it after via the Enhanced dropdown. Writing guidance: purpose and context, length and style, sections with per-section prompts, iterate. Templates can be shared by domain. ([templates](https://docs.granola.ai/help-center/taking-notes/customise-notes-with-templates.md))
- **Chat:** "Granola Chat automatically searches the meetings in your current view": the home screen, a single meeting, a folder, a People/Companies view, or meetings selected with checkboxes. It can edit summaries (with Undo/Reapply), regenerate or switch templates, rename meetings, add prep notes to upcoming meetings, organize folders, and import transcripts. It became agentic with inline citations on 2026-04-21. ([chat](https://docs.granola.ai/help-center/getting-more-from-your-notes/chatting-with-your-meetings.md))
- **Recipes** (2025-09-30): saved prompts invoked with `/` in the chat bar, each scoped to either "Single meeting" or "Multiple meetings." They have Discover, My recipes, and Workspace tabs, can be shared by link, and are static (no variables). ([recipes](https://docs.granola.ai/help-center/getting-more-from-your-notes/recipes.md))
- **Briefs** (2026-05-20): overnight prep for external meetings, typically 2 to 3 bullets drawn from past notes, workspace notes, the web, the calendar, and optionally Gmail. "We'd rather show nothing than pad the brief with filler." **Agent brief** (2026-11-11): a profile with Current priorities, Key relationships, Projects, Glossary, Habits, Communication style, and Identity & role. It is built after 10 meetings, editable, and exposed to agents via MCP `get_agent_brief`. This is functionally a small personal context graph. ([agent brief](https://docs.granola.ai/help-center/customising-granola/agent-brief.md))
- **Snapshots:** automatic screenshots of screens *others* share (Zoom, Meet in Chrome, Teams). They need Accessibility plus Screen Recording on macOS 14+, collect in an "Images" stack, and pause when the meeting window is hidden. ([snapshots](https://docs.granola.ai/help-center/taking-notes/capture-shared-screens.md))
- **Organization:** Spaces ("My notes" private, plus a team space) contain folders, nested one level deep, and a note can sit in many folders. People and Companies views are built automatically from calendar attendees and cannot be added manually. "Shared with me" view (2025-09-17).
- **IA and keys:** The home screen shows "Coming up" (calendar) above "Your notes." The sidebar holds spaces and folders, a Views menu (People, Companies), Recipes, and Connect (agent brief, MCP). Documented shortcuts: **⌘K** command palette ("Go to people"), **⌘J** chat, **⌘S** sidebar toggle, `/` for templates in notes and recipes in chat, Esc to close chat. ([Granola 101](https://docs.granola.ai/help-center/getting-started/granola-101.md), [spaces and folders](https://docs.granola.ai/help-center/sharing/folders/spaces-and-folders.md), [people](https://docs.granola.ai/help-center/people-and-companies.md))
- **Consent:** an automated chat message, a "Granola Watermark" virtual camera, "Heads Up" calendar links, and workspace transcription policies. ([index](https://docs.granola.ai/llms.txt))
- **Voice Typing:** hold **fn** to talk, or hands-free via double-tap or hold plus Space. It is limited to 20 minutes per dictation, Esc cancels, it removes fillers and formats lists, uses "Smart context" from the target app, and mutes other audio. It is free on all plans and in beta. ([voice typing](https://docs.granola.ai/help-center/voice-typing/intro.md)) Launch date ~2026-10-29 (M, [mrktcorrect](https://mrktcorrect.com/blog/granola-voice-typing)).

### 3.3 Other open-source and local references (Swift-relevant)

- **Muesli** ([Muesli-HQ/muesli](https://github.com/Muesli-HQ/muesli), MIT, Swift/AppKit/SwiftUI, macOS 14.2+, pushed 2026-11-30) (H). It is the closest analog to Halo: "agent-native local meeting transcription + dictation for macOS (Granola + WisprFlow + Littlebird alternative)."
  - Stack: "CoreAudio process tap, ScreenCaptureKit fallback, Silero VAD, pyannote diarization," "SQLite in WAL mode; CloudKit private database for text sync," EventKit, App Intents, MLX Swift LM, WhisperKit.
  - Sidebar default order (`SidebarOrder.swift`): **Timeline, Time Turner (screen history), Dictations, Vidshots, Meetings (with folders), Meeting Chat ("Ask Meetings"), Dictionary**. The order can be rearranged by drag, and ⌘F searches all history.
  - "Ask Meetings": "Use `@` to attach saved meetings... open cited passages."
  - Dictation during a meeting: "The meeting's local microphone track is silenced from an admitted explicit dictation start... Meetings that are recording continue to capture system audio." This is better than anarlog's pause-dictation approach, because people dictate into Slack during calls.
  - Failed-dictation recovery keeps audio for retry. Live transcription is "off by default."
  - Calendar is EventKit only: "direct Google Calendar sign-in is not available." That is a good local-first precedent.
- **meeting-transcriber** ([pasrom/meeting-transcriber](https://github.com/pasrom/meeting-transcriber), MIT, Swift) (H):
  - It detects Teams, Zoom, and Webex "via the power assertions they hold during a call (no window titles, so no Screen Recording needed)." Browser meeting detection and mic-input detection are opt-in.
  - "Dual-track diarization: App and mic tracks diarized separately."
  - "Echo bleed handling": it detects remote voices picked up by the mic, then offers optional AEC and an optional transcript dedup. Both are off by default, because dedup "can mistake a quiet remark made over the far end for echo."
  - Other features: mute your mic track in the recording only, a record-only mode, and a local HTTP automation API.
- **Meetily** ([Zackriya-Solutions/meetily](https://github.com/Zackriya-Solutions/meetily), MIT, 33k stars, Tauri with a Rust backend and Next.js UI, v0.5.0 2026-11-14) (H). It uses a cidre Core Audio tap plus aggregate device. The pipeline "converts input to mono, resamples... and buffers samples for mixing." Mixed audio goes to the recorder, and VAD segments go to ASR at 16 kHz ([architecture.md](https://github.com/Zackriya-Solutions/meetily/blob/main/docs/architecture.md)). Mixing throws away the Me/Them signal. Pro features: speaker ID, templates, PDF/DOCX, auto-detect, MCP/CLI/webhooks; chat and calendar are "Coming Soon."
- **Talat** (TechCrunch, [2026-03-24](https://techcrunch.com/2026/03/24/talats-ai-meeting-notes-stay-on-your-machine-not-in-the-cloud/)) (M). FluidAudio Parakeet on the Neural Engine, Qwen3-4B-4bit as the default summarizer, Ollama or cloud as alternatives, Obsidian auto-export, webhooks, and an MCP server. The founder wrote the [audiotee](https://github.com/makeusabrew/audiotee) Core Audio taps wrapper (no license declared on GitHub, so do not copy). Design quote: "get out of your way" and let users build workflows via exports and MCP ([Week in Voice AI, 2026-05-14](https://www.weekinvoiceai.com/p/how-talat-built-a-local-first-stack)).
- **Building blocks for Halo (H):**
  - [FluidAudio](https://github.com/FluidInference/FluidAudio) (Apache-2.0, v0.18.5 2026-11-29): Parakeet TDT v3, Parakeet EOU streaming, Nemotron, online and offline diarization, Sortformer (overlap-aware), speaker embeddings, Silero VAD, and LocalVQE AEC ("removes loudspeaker echo... given a far-end reference").
  - [soniqo/speech-swift](https://github.com/soniqo/speech-swift) (Apache-2.0, v0.0.30 2026-11-27): MLX and CoreML ASR (Parakeet, Nemotron streaming, Qwen3-ASR, MOSS Transcribe Diarize), diarization, VAD, and forced alignment. anarlog pins 0.0.27.
  - [insidegui/AudioCap](https://github.com/insidegui/AudioCap) (BSD-2, sample for 14.4+).
  - ASR model choice belongs to the ASR research report. This report covers only the pipeline shape.

### 3.4 Cloud incumbents and platform features (short)

- **Wispr Flow Notetaker** (2026-08-05; Windows 2026-09-17) (M, [Wispr post](https://wisprflow.ai/post/wispr-flow-notetaker), [9to5Mac](https://9to5mac.com/2026/08/05/wispr-flow-takes-on-ai-meeting-assistants-with-notetaker-its-first-product-beyond-dictation/)). It sits in the app's navigation as a "Notetaker" tab next to "Dictation." It reuses the dictation personal dictionary. Before the meeting it gives a brief with "each line linked to its source." During the meeting there is a live transcript and "What did I miss." After it ends, "Notetaker re-reads the entire recording with additional context," a second, higher-accuracy pass. You can ask questions across your history, and it supports MCP. A competitor's review (tl;dv, discloses the conflict) says it keeps no audio and used about 1 GB of RAM (L, [tl;dv](https://tldv.io/ko/blog/wispr-flow-notetaker-review/)).
- **Otter** (M): botless Mac desktop app late 2025 and Windows announced April 2026. It added an MCP server (Oct 2025) and "AI Chat Connectors" that make Otter an MCP client (2026-04-28) ([TechCrunch](https://techcrunch.com/2026/04/28/otters-new-feature-lets-users-search-across-their-enterprise-tools)). **Legal:** in Aug 2026, in N.D. Cal., Judge Eumi K. Lee let Illinois BIPA claims proceed on the allegation that Otter's speaker tagging captured voiceprints. This is a pleading-stage ruling, not a merits finding ([idtechwire](https://idtechwire.com/otter-ai-must-face-voiceprint-claims-under-illinois-biometric-law/), [Sheppard Mullin](https://www.sheppard.com/insights/blogs/when-ai-takes-notes-court-allows-privacy-claims-against-otterai-to-proceed)).
- **Fireflies** (M): the desktop app records system audio. Its "Live Assist" is a floating, movable real-time pane. Its own feature table shows **no speaker labels and no audio/video recordings in botless mode** ([Fireflies guide](https://guide.fireflies.ai/articles/6666374717-how-to-record-meetings-without-a-bot-on-the-fireflies-desktop-app)). Talk dictation launched 2026-09-29 ([TechCrunch](https://techcrunch.com/2026/09/29/fireflies-adds-dictation-to-its-desktop-notetaking-apps/)).
- **Krisp** (M): the virtual-device approach. "Select Krisp Speaker and Microphone in your communication app," then toggle Note Taker. This is legacy for Halo; taps make virtual drivers unnecessary.
- **Notion AI Meeting Notes** (launched 2025-05-13, [TechCrunch](https://techcrunch.com/2025/05/13/notion-takes-on-ai-notetakers-like-granola-with-its-own-transcription-feature)) (H, [help](https://www.notion.com/help/ai-meeting-notes)):
  - Start with `/meet` inside any page, which makes notes a *block* inside a document.
  - The desktop app "captures both mic and system audio"; the browser gets "only mic inputs." Auto-detect "from a running process using your mic, not from the audio itself."
  - Citations on hover. Skills during the meeting ("Catch me up," "Suggest questions," "Recap decisions") and after ("Create follow-up tasks").
  - Audio is stored on the recorder's device, off by default. Limit of 10 hours per day, "Not available offline."
  - It requires macOS 13+, which predates Core Audio taps (14.2), so Notion likely uses ScreenCaptureKit at least on older macOS (L, my inference).
- **Apple Notes** (H, [Apple support, macOS 27 page](https://support.apple.com/en-au/guide/notes/apdb5106e334/4.13/mac/27)): Record Audio attachment, live transcript, "click any text in the transcript to play the audio from that point," Find in Transcript, Add Transcript to Note, append recording, Apple Intelligence summary. Requires M1+ and limited languages. No system audio or speaker labels are documented. This is the free baseline Halo's transcript view must beat.
- **Zoom My Notes** (M): an AI personal notetaker across Zoom, Teams, Meet, and in-person conversations (May 2026, [Zoom news](https://news.zoom.com/my-notes-on-mobile/)).
- **Jamie** (M, vendor): botless, "Speaker 1/2" diarization, then "Speaker Memory" voice profiles you name from a clip.
- **Limitless** (H): acquired by Meta 2025-12-05. It stopped selling the pendant, and the Rewind desktop app is being sunset ([TechCrunch](https://www.techcrunch.com/2025/12/05/meta-acquires-ai-device-startup-limitless/)). Lesson: "record everything" lifelogging did not survive as a standalone product. Halo's context graph should be *derived* from deliberate captures, not 24/7 recording.
- **Platform note** (M): macOS 27 ("Golden Gate") was announced at WWDC 2026 and ships for Apple silicon (M1+) only ([TechRadar](https://techradar.com/computing/mac-os/macos-27-golden-gate-announced-at-wwdc-2026-heres-everything-you-need-to-know)). The dev machine runs macOS 26.1. Target macOS 26 as the minimum and test on 27.

---

## 4. Cross-cutting techniques (what Halo should copy, and how)

### 4.1 Capturing mic plus system audio on macOS without a bot

| Approach | Permission | Per-app isolation | Used by | Verdict for Halo |
|---|---|---|---|---|
| **Core Audio process tap** (`CATapDescription` → `AudioHardwareCreateProcessTap` → aggregate device → IOProc) | "System Audio Recording Only" (Info.plist `NSAudioCaptureUsageDescription`), prompted on first start of a tapped aggregate device | Yes: by process object list, or global excluding a list | anarlog, Meetily, Muesli, meeting-transcriber, Talat | **Use this.** Apple-recommended for audio-only (June 2026) |
| ScreenCaptureKit audio (`SCStreamConfiguration.capturesAudio`) | Screen Recording (heavier, and alarming to users) | App or window filters | Muesli (fallback), likely Notion | Fallback only |
| Virtual audio driver (Krisp, BlackHole style) | Driver install; user must reroute meeting app devices | Device level | Krisp | Avoid |
| Meeting bot / platform APIs (Recall, Zoom RTMS, Graph) | Cloud | Per meeting | anarlog enterprise (`meeting-capture` crate) | Out of scope (not local) |

Evidence: [Apple sample "Capturing system audio with Core Audio taps"](https://developer.apple.com/documentation/coreaudio/capturing-system-audio-with-core-audio-taps) says "ensure that you're using macOS 14.2 or later... include the `NSAudioCaptureUsageDescription` key... The first time you start recording from an aggregate device that contains a tap, the system prompts" (H). An Apple media engineer in [forum thread 832345](https://developer.apple.com/forums/thread/832345) (June 2026) points an app that was "using ScreenCaptureKit and discards the video stream" to Core Audio taps (H). Several developer posts report that the settings entry sits under "Screen & System Audio Recording → System Audio Recording Only," that **denial yields silent buffers rather than an error**, and that there is no public preflight API ([forum 771864](https://developer.apple.com/forums/thread/771864), [recall.ai docs](https://docs.recall.ai/docs/macos-permissions)) (M).

Halo implementation checklist (synthesized from anarlog, meeting-transcriber, and Muesli):
1. **Two tracks, one clock.** Record the mic (AVAudioEngine or an AUHAL input unit) and the tap as separate tracks, stamped with host time and aligned on a shared frame timeline (anarlog uses 48 kHz). Feed each track to ASR separately, so every word carries `channel = me | them`. Never mix before ASR.
2. **Tap scope.** Default to "call app process tree" once a meeting app is confirmed. Walk descendants via parent PID, since Chromium plays audio from helper processes. Otherwise use a global tap that excludes Halo itself. Never let a re-opened capture broaden from one app to the whole Mac (an anarlog rule).
3. **Resilience.** Listen for default-output changes, process-list changes, format changes, and `coreaudiod` restarts, and rebuild the tap or mic rather than ending the recording. Run a stall watchdog (rebuild if a tap that was delivering goes quiet for about 3 s while its processes still report playing). Fill gaps with silence so timestamps stay true.
4. **Echo.** On headphones, no AEC is needed. On speakers, either (a) use Apple voice processing and accept the call being ducked about 8 dB, or (b) record the raw mic and run AEC with the tap as the far-end reference (FluidAudio LocalVQE, Apache-2.0). Also detect echo bleed, and offer opt-in transcript dedup (meeting-transcriber). Report which mode was used so AEC never runs twice.
5. **Permissions UX.** Show preflight status in onboarding: Microphone (AVCaptureDevice), System Audio (no public API; either the AudioCap-style private TCC preflight, flagged as private SPI, or a 1 s "test tap" that checks for non-zero buffers while a test tone plays), Accessibility, Calendar, and optionally Screen Recording. Detect "tap delivered only zeros while processes are playing" during a meeting and surface a banner.
6. **Crash safety and storage.** Stage to a journaled, append-only format (CAF plus an event journal) so an interrupted recording can be recovered on next launch. Then compress for retention. Raw 48 kHz mono float32 is 48,000 × 4 B = 192 KB/s, about **691 MB per hour per track**. AAC at about 64 kb/s is about 29 MB per hour per track. Let the user set retention (keep, N days, delete after transcription). Keeping audio enables click-to-play and later re-transcription with better models. That is a real advantage over Granola and Wispr Notetaker, which keep no audio.
7. **Dictation during a meeting.** Copy Muesli: while the dictation hotkey is held, silence the *meeting's mic track*, route mic audio to dictation, and keep recording the system track.

### 4.2 Meeting detection and auto start/stop

Signals, in decreasing order of reliability:
- **Calendar:** an event with a meeting URL (Zoom, Meet, Teams, Webex) whose start time has passed. Use it for "Join & record" (anarlog) and "open early to prep" (Granola).
- **Mic in use by a known meeting app:** use Core Audio `kAudioDevicePropertyDeviceIsRunningSomewhere` plus the process object list with each process's bundle ID and "is running input" (anarlog, Notion). Debounce for 5 s to 2 min, and keep an exclusion list.
- **Power assertions** held by Teams, Zoom, and Webex during calls (meeting-transcriber). This needs no Screen Recording permission.
- **Camera in use** (Muesli, optional).
- **Accessibility window inspection** of Zoom, Meet in Chromium, Teams, and Webex to confirm a call and read the roster (anarlog, Granola). It requires the Accessibility permission, which Halo already needs for dictation insertion.

Behavior rules the market converged on:
- **Notify, do not auto-record,** unless the user enables "auto-start for calendar meetings."
- **Auto-stop** on mic release, calendar end, about 15 minutes of no new speech, or sleep. Always show a visible "still recording" state, because both anarlog and Granola document misfires and merged back-to-back calls.
- **Resume** recording on an existing note.
- **Discard empty automatic captures** (anarlog).

### 4.3 Speaker attribution (layered)

1. **Channel:** mic = Me, tap = Them. This is free and exact for 1:1 remote calls.
2. **Diarize the Them track only,** with Sortformer or pyannote-class models via FluidAudio or speech-swift. Diarize the mic track only when multiple people share the room mic (anarlog v1.4.18 does this).
3. **Name the clusters** from the calendar attendee list, AX roster rows, and the user's corrections ("Apply to all").
4. **Voiceprints across meetings** (anarlog, Jamie, Otter) as an **explicit opt-in**, kept local, with a per-person delete control. Otter's BIPA litigation (Aug 2026) shows the legal risk of creating voiceprints of non-consenting participants. Local storage lowers the risk but does not remove it.
5. Treat "active speaker from AX" as unreliable. Granola claims it, but anarlog's helper reports that "No app has shown a speaking signal."

### 4.4 Live transcript UI patterns
- Chat-bubble transcript with left/right alignment by channel (Granola), or speaker blocks with name chips (anarlog). Auto-scroll that **does not yank you down** when you scroll back (anarlog v2.0.2 fixed exactly this).
- Clear recording affordance inside the note (Granola's green bars at the bottom) plus a floating indicator when Halo is not frontmost (Granola, anarlog, Fireflies, Muesli's notch indicator). For Halo, the dictation floating bar can switch into a **meeting mode**: timer, Me/Them level meters, pause, stop, hide, "catch me up," and open note.
- In-meeting AI actions: "What did I miss" (Wispr), "Catch me up / Suggest questions / Recap decisions" (Notion), "recap the last five minutes / what to ask next / action items so far" (anarlog).
- Live text first, then a final high-accuracy pass after the meeting (Wispr "re-reads the entire recording"; anarlog's "After recording" models; Muesli's preview plus final model).

### 4.5 Note enhancement and templates
- Inputs: transcript (with channel and speaker labels), the user's memo (both the **pre-meeting snapshot and the in-meeting delta**), calendar context (title, attendees, agenda), the user profile or "about me," and the dictionary.
- Output: structured Markdown sections from a template. Render the user's own points distinctly (Granola highlights them in black). Every bullet links to supporting transcript spans: hover to see quotes, click to seek audio.
- Templates: Auto plus built-ins (1:1, standup, discovery or sales, interview, project review, lecture), custom templates with per-section prompts, applied via `/` in notes or the picker afterward. Changing template never silently rewrites; you regenerate explicitly. Keep a version history of summaries so regenerating is undoable.
- For small local models, use anarlog-style constraints: one heading level, a bullet minimum, no filler sections, and a final "Next Steps" section with owner and due date only when explicit.

### 4.6 Action items and next steps
- Extract them into structured rows (text, owner, due, source span, status) instead of leaving them only as summary text. Granola's chat can add checklists; anarlog's `get_meeting` returns action items, and it has a Linear automation and a "Collect action items" export option.
- Aggregate across meetings (an "Action Items" view, per person, per folder), with check-off that writes back to the note.
- Local push targets: Apple Reminders via EventKit (anarlog has an `apple-todo` crate), Markdown, and agent tools via MCP.

### 4.7 Chat with a meeting and across meetings
- **Scope follows the view:** the current meeting, the current folder or person, multi-selected rows, or everything (Granola). Add `@`-mentions to attach meetings or people explicitly (Muesli, Granola). Start a new thread to reset context.
- **Agentic retrieval with citations:** search tool, get-meeting tool, then paged transcript reads (anarlog's MCP limits suit an 8B to 32B local model). Citations are clickable down to the transcript timestamp.
- **Writes are proposals:** the agent's edits to notes appear as a diff to accept or decline (anarlog), with Undo/Reapply (Granola).
- **Saved prompts ("Recipes"):** invoked with `/`, scoped to single or multiple meetings, shareable as files.
- Warn when a tool would leave the machine (anarlog warns about web search).

### 4.8 Calendar
- Use EventKit (Apple Calendar) as the only built-in integration. It works offline and needs no OAuth; users add Google or Exchange in System Settings → Internet Accounts (Muesli's approach). Anything else breaks "everything runs locally."
- Features: a "Coming up" list, pre-created notes for upcoming events with prep notes, attendee chips that link to People, a meeting-link "Join & record" action, recurring-series history and auto-filing (anarlog), and a "time remaining" indicator (Granola, Dec 2025).

### 4.9 Search
- Full-text search (SQLite FTS5) across titles, memos, summaries, and transcripts, returning **excerpts with timestamps** (Granola's API distinguishes "search notes" from "search transcripts... pass an excerpt's start_time... to read the conversation from there") ([Granola API](https://docs.granola.ai/api-reference/search-transcripts.md)).
- Semantic search over embeddings, shared with the context graph.
- Filters: date, person, company, folder, tag, has-action-items, and source (meeting, note, dictation).

### 4.10 Organization
- Folders: one level of nesting (Granola) or nested paths such as `Projects/Launch` (anarlog, nested folders since v1.4.17; maximum depth not documented). Multi-membership like tags (Granola allows a note in many folders). Folder descriptions help chat focus (Granola). Auto-filing rules for recurring meetings.
- Tags and smart folders (saved queries).
- People and Companies built from calendar attendees, plus the graph. Each entity page shows meetings, open action items, and notes, with chat scoped to that entity.
- Skip team spaces: Halo is single-user and local.

### 4.11 Export, share, automation, agents
- Export Markdown with YAML frontmatter, PDF, plain text, and copy as rich text. Offer an Obsidian-style folder export with a filename pattern like `{date} {title}.md` and collision safety (anarlog, Talat).
- Post-meeting hooks that run locally: export to a folder, add Reminders, run a user script or Shortcut (Muesli has App Intents and "post-meeting executable hooks"), and a localhost webhook.
- A local MCP server (stdio) for external agents, plus Halo's own agent using the same tools.

### 4.12 Keyboard-centric UX (evidence)
- Granola: ⌘K palette, ⌘J chat, ⌘S sidebar, `/` templates and recipes, Esc. Muesli: ⌘F global search. anarlog: ⌘S saves the transcript in write mode, Esc exits, Enter opens the speaker picker. Granola Voice Typing: fn hold, double-tap for hands-free.
- Lesson from anarlog v2.0.2: remove or avoid global shortcuts that collide with system or third-party apps, and make every global hotkey user-configurable.

### 4.13 Consent and privacy
- Show a consent reminder before recording. Optional disclosure in meeting chat: anarlog posts via Accessibility; Granola sends an automated chat message. Simpler for Halo is "copy disclosure text," with an AX auto-post as opt-in.
- Make local-only status visible at all times (anarlog shows the active Transcription and Intelligence provider and model). Halo should show a "100% local" badge that turns amber if any tool or MCP server makes a network call.
- Voiceprints are opt-in (section 4.3). Provide a per-meeting "delete audio, keep text" action (anarlog).

---

## 5. Prioritized feature list for Halo's meetings and notes app

P0 = needed for a credible v1. P1 = needed to compete with Granola and anarlog. P2 = differentiators and polish. P3 = later or optional. Each row notes where the evidence comes from.

### P0 (MVP)
| # | Feature | Notes | Evidence |
|---|---|---|---|
| 1 | Botless dual-track capture (mic plus Core Audio process tap), host-clock aligned, device-change resilient, crash-recoverable | Section 4.1 checklist; macOS 26+ target | Apple sample, anarlog helper, meeting-transcriber |
| 2 | Permissions onboarding with status checks and silent-tap detection | Mic, System Audio, Accessibility, Calendar | Apple forums, anarlog `tcc` |
| 3 | Live streaming transcript with Me/Them channels, plus a final batch re-transcription pass | Two-stage ASR; models picked in the ASR report | Wispr, anarlog, Muesli |
| 4 | Meeting note with **Notes / Summary / Transcript** tabs; rich-text memo; edit transcript; rename speakers with Apply to all; click a word to play audio | Granola, anarlog, and Notion all use this triad | anarlog notes docs, Apple Notes |
| 5 | AI enhancement through templates (Auto plus 5 to 6 built-ins plus custom), `/` picker, explicit regenerate, summary version history | Local LLM; prompt rules from section 4.5 | Granola, anarlog |
| 6 | Structured action items and next steps (owner, due, source span), checkable | Feeds the Action Items view and the graph | anarlog `# Next Steps`, Granola checklists |
| 7 | Local full-text search with timestamped transcript excerpts | SQLite FTS5 | Granola API, Muesli ⌘F |
| 8 | EventKit calendar: Coming up, pre-created notes, attendees, Join & record | Local only | anarlog, Muesli |
| 9 | Meeting detection (mic-in-use by a meeting app) → notification; auto-stop (mic release, calendar end, 15 min silence, sleep); Resume | Never auto-record by default | anarlog, Granola, Notion |
| 10 | Floating bar meeting mode (timer, levels, pause, stop, hide, open note); global record hotkey (configurable) | Shared with the dictation bar | Granola indicator, anarlog floating bar |
| 11 | Export: Markdown with frontmatter, PDF, copy; per-meeting "delete audio, keep text"; retention policy | | anarlog, Talat |
| 12 | Independent ASR and LLM selection, always visible; any Hugging Face MLX LLM | Core Halo promise | anarlog "How AI works" |

### P1 (competitive parity)
| # | Feature | Evidence |
|---|---|---|
| 13 | Chat with a meeting and across meetings: scope follows view, `@` mentions, agentic retrieval, clickable citations | Granola, Muesli, anarlog |
| 14 | In-meeting AI: "What did I miss," suggested questions, action items so far | Wispr, Notion, anarlog |
| 15 | Summary-to-transcript citations (hover quotes, click to seek) | Granola, Notion |
| 16 | Diarization of the Them track; naming from calendar roster and AX roster | FluidAudio, anarlog, Granola |
| 17 | Echo handling on speakers (AEC with tap reference; bleed detection; opt-in dedup) | anarlog, meeting-transcriber, FluidAudio LocalVQE |
| 18 | Folders (nested), tags, smart folders; auto-file recurring meetings | Granola, anarlog |
| 19 | People and Companies pages (meetings, action items, scoped chat) | Granola |
| 20 | Saved prompts ("Recipes") via `/` in chat, scoped single or multiple | Granola |
| 21 | Agent edits shown as reviewable diffs with Undo | anarlog, Granola |
| 22 | Shared custom vocabulary for dictation and meetings | anarlog Dictionary, Granola jargon, Wispr |
| 23 | Import audio, video, SRT, or VTT; re-transcribe with another model | anarlog, Meetily, Muesli |
| 24 | Local MCP server (list, get, paged transcript, propose edit) | anarlog MCP, Granola MCP |
| 25 | Dictation during a meeting (mute the meeting mic track, keep system audio) | Muesli |

### P2 (differentiators and polish)
| # | Feature | Evidence or rationale |
|---|---|---|
| 26 | Pre-meeting brief from **local** history: past meetings with the same people, open action items, graph facts (no web) | Granola Briefs, Wispr brief |
| 27 | Personal "agent brief" profile maintained from the context graph, editable, readable by the agent | Granola Agent brief (2026-11-11) |
| 28 | Opt-in local voiceprint speaker memory, with per-person delete | anarlog, Jamie; BIPA caution |
| 29 | Snapshots of shared screens (ScreenCaptureKit window capture while someone else shares) | Granola |
| 30 | Local automations: post-meeting export, Reminders, Shortcuts or script hooks, localhost webhook | anarlog, Muesli, Talat |
| 31 | Consent tooling: disclosure text, optional AX post to meeting chat | anarlog, Granola |
| 32 | Insights: meeting load, talk-time ratio from channel durations | anarlog Insights |
| 33 | Capture meeting chat into memos via AX | anarlog |

### P3 (later or optional)
- An iPhone companion with text-only sync over CloudKit (Muesli); this needs a decision on whether iCloud violates "everything local."
- Meeting video recording (Muesli).
- Multi-device recorder coordination (anarlog).
- Team sharing and links. These conflict with local-only and are probably out of scope.

### Explicit non-goals
- Do not build a bot that joins calls, do not upload audio, and do not require an account.
- Do not capture continuously (the Limitless/Rewind lesson; also a privacy risk). **Superseded 2026-12-04** by the owner addendum (synthesis D32): always-on records everything, made safe by honesty and control.

---

## 6. Recommended information architecture

### 6.1 Window structure (SwiftUI `NavigationSplitView`, three columns plus inspector)

```
+------------------+---------------------------+-------------------------------------------+-----------------+
| SIDEBAR          | CONTENT (collection)      | DETAIL (item)                             | INSPECTOR (opt) |
|                  | [Timeline|List|Cal|Board] | [Notes | Summary | Transcript]  [Split]   | [Ask | Info]    |
| (search) ⌘K      |                           |                                           |                 |
| + New note  ⌘N   |  Upcoming                 |  Weekly sync w/ Acme       ● REC 12:04    |  Ask (scoped to |
| ● Record  ⌥⌘R    |   10:00 Acme sync  [Join] |  Notes                                    |  this meeting)  |
|                  |  ── now ──                |   - rough bullets typed live              |  /recipes  @    |
| Home             |  Today                    |  Summary (template: 1:1 ▾)  ⟳             |                 |
| Meetings         |   09:00 Standup   3 todos |   # Decisions  [quotes on hover]          |  Info:          |
| Notes            |  Yesterday                |   # Next Steps  ☐ Sam: send deck (Fri)    |  attendees,     |
| Dictations       |   ...                     |  Transcript                               |  folder, tags,  |
| Action Items     |                           |   Them  "..."   00:12  ▶                  |  related, graph |
| People           |                           |   Me    "..."   00:15  ▶                  |  entities,      |
| Ask              |                           |                                           |  audio/retention|
| Graph            |                           |                                           |                 |
| ── Folders ──    |                           |                                           |                 |
|   Projects/...   |                           |                                           |                 |
| ── Tags ──       |                           |                                           |                 |
| ──────────────── |                           |                                           |                 |
| Templates & Recipes                          |                                           |                 |
| Models  ● local  |                           |                                           |                 |
| Settings         |                           |                                           |                 |
+------------------+---------------------------+-------------------------------------------+-----------------+
```

### 6.2 Sidebar sections (ordered, user-reorderable like Muesli)
1. **Home:** Coming up (EventKit), a "now" divider, recent items, open action items due soon, and a daily brief card. This combines Granola's home with anarlog's timeline.
2. **Meetings:** all captured and upcoming meetings. Smart filters: Upcoming, Recorded, Needs review (unprocessed or failed), With action items.
3. **Notes:** standalone notes, including voice notes created from dictation.
4. **Dictations:** system-wide dictation history (app, time, text), failed-dictation retry (Muesli), and "promote to note."
5. **Action Items:** aggregated tasks across meetings and notes.
6. **People** (with a Companies or Organizations toggle): entity pages derived from the calendar and the graph.
7. **Ask:** agent chat threads, saved recipes, MCP tools in use, and global scope.
8. **Graph:** context-graph explorer (entities, relations, provenance).
9. **Folders** (collapsible; nested; drag targets) and **Tags**.
10. Footer: **Templates & Recipes**, **Models** (current ASR and LLM, with a local-only badge), **Settings**.

Rationale: Muesli's evidence shows that putting dictation history and meetings in one app works if each gets its own sidebar item and they share a Timeline. Granola's evidence shows that People/Companies and Recipes deserve first-class navigation. "Ask" and "Graph" are Halo's differentiators and belong at the top level, not buried in settings.

### 6.3 Content-column view modes (toolbar segmented control; View menu; ⌘⌥1 to ⌘⌥5)
| Mode | Best for | Details |
|---|---|---|
| **Timeline** (default for Home and Meetings) | "What's next, what just happened" | Day buckets (Tomorrow, Today, Yesterday, dates) with a "now" line and upcoming above (anarlog, Granola). Mixes meetings, notes, and dictations on Home (Muesli Timeline) |
| **List / Table** | Power users, bulk actions | Sortable columns: date, title, duration, participants, folder, tags, action-item count, processing status. Multi-select → Ask about selection, export, move, tag (Granola's checkbox multi-select into chat) |
| **Calendar** | Planning and recall by time | Week or month grid merging EventKit events with captured meetings; click an empty slot to create a note; click an event to prep |
| **Board** | Action Items, triage | Columns by status (Open, Waiting, Done), owner, or due date; cards link to source spans |
| **Graph** (People, Folders, a single entity) | Relationships | Neighborhood of people, projects, topics, decisions from the context graph; click a node to filter the list |

Not every mode applies to every section; for example Board is for Action Items, and Graph is for People and the Graph section. Remember the last mode per section.

### 6.4 Detail column (one meeting or note)
- Header: title (editable), date, duration, attendee chips, folder and tags, recording control (Record, Pause, Stop, Resume), Share/Export, and a template picker beside Summary.
- Tabs: **Notes** (mine), **Summary** (AI, versioned, regenerate), **Transcript** (speaker blocks, timestamps, click-to-play, write mode). Add **Media** for snapshots and attachments when present.
- **Split mode** (the default while recording): Notes editor on the left, live transcript on the right, and in-meeting AI chips at the bottom ("Catch me up," "Suggest questions," "Action items so far").
- Bottom chat bar (Granola style, ⌘J) or the inspector Ask tab, always scoped to this item.
- Pending agent edits appear as a banner with a diff review (anarlog).
- **Focus mode** hides the sidebar and inspector (⌃⌘F-style full-screen editor).

### 6.5 Floating surfaces outside the main window
- **Floating bar** (shared with dictation): idle, dictating, meeting-recording (timer, Me/Them meters, pause, stop, hide, "catch me up," open note), and processing (transcribing or summarizing progress).
- **Detection notification:** "Zoom is using your mic. Start notes?", with actions Start, Start and join calendar note, Ignore, and Never for this app.
- **Menu bar extra:** status, recent meetings, record toggle, and a dictation history entry point.

### 6.6 Keyboard map (proposal; follow macOS conventions; all global hotkeys configurable)
| Action | Shortcut | Basis |
|---|---|---|
| Command palette (go to, run recipe, switch model, new from template) | ⌘K | Granola |
| Ask / chat panel for current scope | ⌘J | Granola |
| Global search (all content) | ⌘⇧F; ⌘F = find in current note or transcript | Muesli ⌘F, macOS convention |
| New note / new meeting note | ⌘N / ⌘⇧N | macOS convention |
| Start or stop meeting recording (global, configurable) | ⌥⌘R (suggested) | Avoid collisions (anarlog v2.0.2 lesson) |
| Pause or resume recording | ⌥⌘P (in app) | |
| Toggle sidebar / inspector | ⌃⌘S / ⌥⌘I | macOS `NavigationSplitView` default; common inspector convention |
| Switch sidebar section | ⌘1 to ⌘8 | Common in Mac apps |
| Switch view mode | ⌥⌘1 to ⌥⌘5 | |
| Detail tabs Notes / Summary / Transcript | ⌃1 / ⌃2 / ⌃3 (or ⌘[ ⌘] to cycle) | Avoid a clash with ⌘1 to ⌘8 |
| Regenerate summary / pick template | ⌘⇧⏎ / `/` in the notes editor | Granola `/` |
| Recipes in chat; mention a meeting or person | `/` and `@` in the chat field | Granola, Muesli |
| List navigation; open; Quick Look preview | ↑↓ (and J/K optional), ⏎, Space | Mail/Finder conventions |
| Mark highlight in live transcript ("bookmark this moment") | ⌘B while recording | Common pattern (Otter-style highlights) |
| Dictation (global) | fn hold / double-tap for hands-free (configurable) | Granola, Wispr |
| Cancel dictation or close chat | Esc | Granola, anarlog |

### 6.7 Data model sketch (aligns with the context graph)
`Meeting` (calendar link, platform, times, status) → `Recording` (per-track files, retention) → `TranscriptSegment` (channel, speakerId, start, end, words, confidence). `Note` (memo with a pre-meeting snapshot) and `Summary` (versioned; template id; model id; citations → segment spans). `ActionItem` (text, owner → Person, due, status, source span). `Person` and `Organization` (from attendees and the graph; optional voiceprint, opt-in). `Folder` (nested), `Tag`, `Template`, `Recipe`, `ChatThread` (scope), `Proposal` (diff, status), `Dictation` (app, text, audio for retry), `Snapshot`. The graph layer turns People, Orgs, Projects, Topics, Decisions, and ActionItems into nodes, with provenance edges back to segments, so every agent answer can cite.

---

## 7. Risks and open questions

- **System audio permission has no public preflight.** Options: private TCC SPI (AudioCap or anarlog approach; may break, and is App Store-hostile) or a functional test tap. Decision needed: Mac App Store distribution, or Developer ID plus notarization? The private SPI and Accessibility-heavy features push toward Developer ID.
- **Ducking versus AEC tradeoff** on built-in speakers needs a qualification matrix covering Bluetooth, USB, AirPods mode switches, and input switching. anarlog itself has not finished this.
- **Compute contention:** streaming ASR on two tracks, plus diarization, plus an LLM for in-meeting "catch me up" on the same GPU and ANE. Fine on an M4 Max with 48 GB; needs a degraded mode on 8 to 16 GB Macs (Wispr reportedly used about 1 GB RAM, L).
- **Voiceprints and consent law** (BIPA, two-party consent states, GDPR). These need product decisions and disclaimers.
- **Granola-style AX speaker tags** may be fragile (anarlog says no app exposes a speaking signal). Verify with a spike before promising it.
- **Copying code:** anarlog and Muesli are MIT, and FluidAudio and speech-swift are Apache-2.0, so these are safe with attribution. The anarlog files ported from Char were GPL; Fastrepl relicensed them on 2026-11-19, but keep provenance. audiotee has no license, so study it only.
- **Repo hygiene (from the user request):** the user asked for a CLAUDE.md and a README that stay up to date. As of this research the Halo repo contains only `openspec/` and `docs/research/`, with no CLAUDE.md or README.md. This research step was restricted to writing this report, so whoever runs implementation should create both and keep them current.

---

## 8. Sources

Primary code and READMEs (read 2026-11-30):
- anarlog (formerly Hyprnote): https://github.com/fastrepl/anarlog (README; `tools/meeting-capture/README.md` and `Sources/CaptureCore/CallAudio.swift`; `crates/detect`; `crates/tcc/swift-lib/src/lib.swift`; `crates/voiceprint`; `crates/template-app/assets/*.jinja`; `crates/audio-device/src/macos.rs`; `crates/transcribe-soniqo/swift-lib/Package.swift`; `apps/desktop-gpui/src/workspace/{navigation,sidebar,timeline}.rs`); releases via `gh release list -R fastrepl/anarlog`
- anarlog docs: https://docs.anarlog.so/llms.txt, /meetings.md, /notes.md, /customize-summaries.md, /offline.md, /automatic-capture.md, /chat.md, /dictation.md, /calendar.md, /automations.md, /agents/mcp.md, /reference/mcp.md; changelog https://anarlog.so/changelog, https://anarlog.so/changelog/desktop/2.0.2/
- Meetily: https://github.com/Zackriya-Solutions/meetily (README, docs/architecture.md, `frontend/src-tauri/src/audio/capture/core_audio.rs`, v0.5.0 release notes)
- Muesli: https://github.com/Muesli-HQ/muesli (README, `native/MuesliNative/Sources/MuesliNativeApp/SidebarOrder.swift`, `SidebarView.swift`)
- meeting-transcriber: https://github.com/pasrom/meeting-transcriber
- FluidAudio: https://github.com/FluidInference/FluidAudio ; speech-swift: https://github.com/soniqo/speech-swift ; AudioCap: https://github.com/insidegui/AudioCap ; audiotee: https://github.com/makeusabrew/audiotee

Apple:
- Core Audio taps sample: https://developer.apple.com/documentation/coreaudio/capturing-system-audio-with-core-audio-taps
- Forum (June 2026, Apple engineer recommends taps): https://developer.apple.com/forums/thread/832345 ; permission thread: https://developer.apple.com/forums/thread/771864
- Notes audio recording (macOS 27 page): https://support.apple.com/en-au/guide/notes/apdb5106e334/4.13/mac/27
- macOS 27: https://techradar.com/computing/mac-os/macos-27-golden-gate-announced-at-wwdc-2026-heres-everything-you-need-to-know

Granola:
- Updates: https://www.granola.ai/updates ; docs index: https://docs.granola.ai/llms.txt
- https://docs.granola.ai/help-center/taking-notes/transcription.md ; /speaker-attribution.md ; /speaker-attribution-zoom.md ; /speaker-attribution-google-meet.md ; /ai-enhanced-notes.md ; /customise-notes-with-templates.md ; /pre-meeting-briefs.md ; /capture-shared-screens.md
- https://docs.granola.ai/help-center/getting-more-from-your-notes/chatting-with-your-meetings.md ; /recipes.md
- https://docs.granola.ai/help-center/getting-started/granola-101.md ; /sharing/folders/spaces-and-folders.md ; /people-and-companies.md ; /customising-granola/agent-brief.md ; /voice-typing/intro.md
- Transcript search API: https://docs.granola.ai/api-reference/search-transcripts.md
- Voice Typing launch date (secondary): https://mrktcorrect.com/blog/granola-voice-typing

Others:
- Wispr Notetaker: https://wisprflow.ai/post/wispr-flow-notetaker ; https://9to5mac.com/2026/08/05/wispr-flow-takes-on-ai-meeting-assistants-with-notetaker-its-first-product-beyond-dictation/ ; review (competitor): https://tldv.io/ko/blog/wispr-flow-notetaker-review/
- Otter: https://techcrunch.com/2026/04/28/otters-new-feature-lets-users-search-across-their-enterprise-tools ; BIPA: https://idtechwire.com/otter-ai-must-face-voiceprint-claims-under-illinois-biometric-law/ ; https://www.sheppard.com/insights/blogs/when-ai-takes-notes-court-allows-privacy-claims-against-otterai-to-proceed
- Fireflies: https://guide.fireflies.ai/articles/6666374717-how-to-record-meetings-without-a-bot-on-the-fireflies-desktop-app ; https://fireflies.ai/blog/fireflies-launches-live-assist-and-desktop-app/ ; https://techcrunch.com/2026/09/29/fireflies-adds-dictation-to-its-desktop-notetaking-apps/
- Notion: https://www.notion.com/help/ai-meeting-notes ; https://techcrunch.com/2025/05/13/notion-takes-on-ai-notetakers-like-granola-with-its-own-transcription-feature
- Krisp: https://apps.apple.com/us/app/krisp-ai-meeting-note-taker/id6740535865 ; https://krisp.ai/?p=13091
- Talat: https://techcrunch.com/2026/03/24/talats-ai-meeting-notes-stay-on-your-machine-not-in-the-cloud/ ; https://www.weekinvoiceai.com/p/how-talat-built-a-local-first-stack
- Zoom My Notes: https://news.zoom.com/my-notes-on-mobile/
- Limitless and Meta: https://www.techcrunch.com/2025/12/05/meta-acquires-ai-device-startup-limitless/
- Jamie: https://www.meetjamie.ai/blog/best-bot-free-ai-note-taker ; https://intercom.help/meetjamie/en/articles/6655552-what-is-jamie
- Local roundups (vendor, low confidence): https://humla.team/blog/best-local-ai-meeting-notetakers-mac ; https://timingapp.com/blog/ai-meeting-note-taker-mac/
- Permissions (third party): https://docs.recall.ai/docs/macos-permissions

---

## Independent verification

Adversarial re-check done 2026-11-30 by a separate agent. It used primary sources where possible: macOS 26.0 SDK headers (Xcode 26.0.1 on the dev machine), Apple developer documentation JSON, Apple Developer Forums, GitHub source and release metadata via `gh`, vendor docs downloaded as Markdown, and the CourtListener copy of the Otter court order. Verdicts: Confirmed, Refuted, Outdated, Unverifiable. Confidence in parentheses uses this report's legend.

| # | Claim (short) | Verdict | Evidence | Correction or caveat |
|---|---|---|---|---|
| 1a | Taps need macOS 14.2+ and `NSAudioCaptureUsageDescription`; prompt appears the first time a tapped aggregate device starts | Confirmed (H) | Apple sample text ([doc](https://developer.apple.com/documentation/coreaudio/capturing-system-audio-with-core-audio-taps)); SDK `AudioHardwareTapping.h` marks `AudioHardwareCreateProcessTap` as `API_AVAILABLE(macos(14.2))` | The sample page metadata now lists macOS 26.0 and Xcode 26.0, so the sample has been refreshed; use the current download. |
| 1b | In June 2026 an Apple engineer "recommended taps over ScreenCaptureKit" for audio-only capture | Refuted (overstated) | [Thread 832345](https://developer.apple.com/forums/thread/832345): the only Apple reply (Media Engineer, Jun 2026) says "Core Audio also offers a direct system audio capture API on macOS" and links the sample | It is a pointer to an alternative, not a comparative recommendation. Taps are still the right choice on technical grounds (no Screen Recording permission, per-process scope), not because Apple ranked them. |
| 2 | No public preflight; a denied tap yields silence; anarlog uses `TCCAccessPreflight("kTCCServiceAudioCapture")` adapted from AudioCap (BSD-2) | Confirmed (H for code; M for silence) | Apple staff, [forum 756783](https://developer.apple.com/forums/thread/756783) (Jun 2024): "There is no API to determine whether an app still has permission to capture system audio," and suggests watching for silent buffers. [Forum 771864](https://developer.apple.com/forums/thread/771864) (developer, May 2025) reports silence. `crates/tcc/swift-lib/src/lib.swift` cites AudioCap commit 93881a4; AudioCap license is BSD-2-Clause. No public API in MacOSX26.0.sdk headers | Thread 756783 (Apple staff) is the stronger source; thread 771864 contains no Apple statement about silence. |
| 3 | anarlog helper taps the call app's process tree or the whole Mac minus itself; two 48 kHz mono tracks on one host clock; rebuild on device change; 3 s stall watchdog | Confirmed (H) | `tools/meeting-capture/README.md`; `CallAudio.swift` (`tapPlan` walks parent PIDs via `KERN_PROC_PID`; `monoGlobalTapButExcludeProcesses`; `stallSeconds = 3.0`; a stall counts only if the tap delivered before and `kAudioProcessPropertyIsRunningOutput` shows a process playing) | Release builds do not bundle the helper yet; it needs macOS 15+ and never prompts for permission. |
| 4 | Voice processing ducks the call (8 dB on built-in speakers); no public way to turn ducking off; alternative is raw mic plus your own AEC | Confirmed (M: single vendor measurement) | anarlog README (8 dB at Apple's Minimum level with `automatic` and `voice-advanced-ducking`). SDK `AVAudioVoiceProcessingOtherAudioDuckingLevel` (macOS 14+) has only Default, Min, Mid, Max, with no Off. meeting-transcriber offers optional AEC, off by default | FluidAudio's README marks LocalVQE as Beta: 16 kHz only and "Not yet exercised in production call pipelines." Treat it as a spike candidate, not a settled choice. |
| 5 | Separate tracks give Me/Them for free; Granola labels mic Me and system Them when tags are off; Meetily mixes before ASR and charges for speaker ID | Confirmed (H) | Granola [transcription.md](https://docs.granola.ai/help-center/taking-notes/transcription.md) and speaker-attribution.md; Meetily `docs/architecture.md` ("buffers samples for mixing"; mixed audio feeds both recorder and VAD); Meetily README (Pro $10/user/month, includes speaker identification) | "Free and exact" holds only on headphones or with working AEC. On speakers the mic track carries echo of remote voices, which is why meeting-transcriber ships echo-bleed detection. The idea that Meetily sells speaker ID *because* it mixes is the report's inference. |
| 6 | Hyprnote is now anarlog (MIT plus commercial `enterprise/`); desktop_v2.0.4 2026-11-30 and v1.4.36 2026-11-25; v2 is native Rust/GPUI; Char GPL code relicensed to MIT 2026-11-19 | Confirmed (H) | `gh api repos/fastrepl/hyprnote` resolves to fastrepl/anarlog; release API (v2.0.4 published 2026-11-30T14:39Z, not a prerelease); `LICENSING.md` (path-based: `enterprise/**` commercial, rest MIT); 7 `PROVENANCE.md` files carry the 2026-11-19 authorization | GitHub's "Latest" flag is still on v1.4.36, so v2 may not be the default download yet. `fastrepl/char` returns 404, so the upstream GPL text cannot be inspected; the relicense rests on Fastrepl's own statement as copyright holder. |
| 7 | Granola model: private notes enhanced from transcript, notes, calendar and profile via templates; summary lines link to quotes; chat scoped to the view; Recipes via `/`; ⌘K, ⌘J, ⌘S | Confirmed (H) | ai-enhanced-notes.md (four inputs, magnifying-glass quotes, ⌘J); chatting-with-your-meetings.md ("automatically searches the meetings in your current view"); recipes.md (`/` in chat bar; Single or Multiple meetings); people-and-companies.md (⌘K); spaces-and-folders.md (⌘S) | Granola's own UI is a My notes / Enhanced toggle plus a transcript panel, not three tabs. The Memos, Summary, Transcript triad comes from anarlog. |
| 8 | Detection via `DeviceIsRunningSomewhere` plus process list, power assertions, calendar, AX; apps notify rather than auto-record; auto-stop misfires, including merged back-to-back calls | Confirmed, with an exception (H) | anarlog `crates/detect/src/mic/macos/{device,mod}.rs` (`DEVICE_IS_RUNNING_SOMEWHERE`, 1 s app poll); [automatic-capture.md](https://docs.anarlog.so/automatic-capture.md) ("a reminder; it does not start recording by itself"); meeting-transcriber README (power assertions); Granola transcription.md (call-app state, scheduled end, 15 min without audio, sleep, back-to-back merge) | Counterexample: meeting-transcriber records detected Teams, Zoom and Webex calls automatically once "watching" is on. Only its browser path asks for consent, and its opt-in mic path records without a prompt. anarlog Pro "Start when meeting begins" also auto-starts calendar notes. |
| 9 | Convergence: Wispr Notetaker 2026-08-05; anarlog dictation v1.4.25 2026-09-20; Fireflies Talk 2026-09-29; Granola Voice Typing about 2026-10-29; Muesli (MIT Swift) combines both locally | Confirmed (H/M) | Wispr post and [What's New](https://wisprflow.ai/whats-new) (Aug 5, 2026); release `desktop_v1.4.25` published 2026-09-20 plus changelog; TechCrunch (Sep 29, 2026, Ivan Mehta); [Digital Trends](https://digitaltrends.com/computing/granolas-new-voice-typing-feature-lets-you-ditch-the-keyboard) (Oct 29, 2026) embeds Granola's dated post; Muesli README | The report body gives Wispr Notetaker on Windows as 2026-09-17; Wispr's What's New and [notetaker-on-windows](https://wisprflow.ai/post/notetaker-on-windows) give **2026-09-15**. Wispr shipped Notetaker on iOS 2026-11-19. anarlog dictation is a Pro (paid) feature. Wispr's 2026-10-30 note about "improved audio uploads" confirms cloud processing. |
| 10 | anarlog local MCP (stdio, opens no port): `list_meetings`, `get_meeting`, paged `get_meeting_transcript` (200 default, 500 max), `propose_summary_edit`, `propose_memo_edit`; proposals reviewed as a diff | Confirmed (H) | [reference/mcp.md](https://docs.anarlog.so/reference/mcp.md); agents/mcp.md ("It opens no port"); notes.md (pending edit banner, unified diff, apply or decline) | It also exposes `get_proposal`, `import_recording` and `get_recording_import` (local only), plus a read-only hosted Cloud MCP over OAuth (`api.anarlog.so/mcp`). It targets MCP protocol revision 2026-07-28. |
| 11 | Aug 2026 ruling let Illinois BIPA voiceprint claims against Otter proceed; pleading stage, not merits | Confirmed (H) | [Order Granting Motion to Dismiss in Part](https://storage.courtlistener.com/recap/gov.uscourts.cand.454675/gov.uscourts.cand.454675.68.0.pdf), In re Otter.AI Privacy Litigation, No. 5:25-cv-06911-EKL (N.D. Cal.), ECF 68, dated 2026-08-13. BIPA Counts 15 and 16 survive ("DENIED in all other respects"). idtechwire 2026-08-20 agrees | The federal wiretap and California Invasion of Privacy Act claims also survived; CFAA and CDAFA counts were dismissed with leave to amend. The consent risk is broader than voiceprints. |
| 12 | Muesli silences only the meeting's mic track during dictation and keeps system audio; anarlog pauses dictation while a meeting records | Confirmed (H) | Muesli README ("The meeting's local microphone track is silenced... Meetings that are recording continue to capture system audio"); anarlog [dictation.md](https://docs.anarlog.so/dictation.md) ("pauses while Anarlog records a meeting") | None. |

### Missed or under-weighted items

1. **macOS 26 tap additions.** The MacOSX26.0.sdk `CATapDescription.h` adds `bundleIDs` and `processRestoreEnabled` (both `API_AVAILABLE(macos(26.0))`); the latter "save[s] tapped processes by bundle ID when they exit, and restore[s] them to the tap when they start up again." Halo targets macOS 26, so this may replace part of the PID-tree rebuild logic. Helper processes have their own bundle IDs (`com.google.Chrome.helper`), so list them explicitly. Spike before relying on it. (H for existence; behavior untested)
2. **Possible public-API permission probe.** A developer in [forum 756783](https://developer.apple.com/forums/thread/756783) (Dec 2024) reports that setting `kAudioTapPropertyDescription` returns `kAudioDevicePermissionsError` when System Audio Recording is off. If this holds on macOS 26, it avoids the private TCC SPI and is friendlier to the App Store. Unverified. (L)
3. **No buffers versus zero buffers.** anarlog's `CallAudio.swift` notes that "A tap receives no buffers at all while its processes are silent." Silent-tap detection should check `kAudioProcessPropertyIsRunningOutput` and tell an idle tap (no buffers) apart from a denied one (zero-filled buffers, per Apple staff). (H)
4. **Ducking control.** `AVAudioVoiceProcessingOtherAudioDuckingConfiguration` (macOS 14+) lets Halo choose Min ducking and switch advanced ducking on or off. anarlog still measured 8 dB at Min. (H, SDK header)
5. **LocalVQE maturity** is beta (row 4). The section 4.1 checklist and P1 item 17 should carry that caveat.
6. **Otter ruling scope** (row 11). The court's third-party-eavesdropper reasoning relied partly on Otter allegedly retaining and training on data. A local-only app is in a different position, but users in all-party-consent states still need consent tooling.
7. **Auto-record exceptions** (row 8) and **Wispr dates and iOS** (row 9).
8. **anarlog MCP extras and hosted MCP** (row 10).
9. **Repo hygiene.** The relayed user request asks for a CLAUDE.md and a README.md that stay up to date. This verification step was limited to appending to this report, so it did not create them. The section 7 note still stands: implementation must add both and keep them current.

**Overall reliability: high.** All 12 decision-critical claims hold up against primary sources. The corrections are one overstated attribution (1b), one date off by two days (Wispr Notetaker on Windows), and missing caveats: LocalVQE is beta, some apps do auto-record, the Otter ruling covers more than BIPA, and macOS 26 added tap APIs.
