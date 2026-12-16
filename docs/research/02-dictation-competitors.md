# 02. Dictation competitors and open-source implementations

| Field | Value |
| --- | --- |
| Topic | Dictation app competitors, feature matrix vs Wispr Flow, and implementation techniques from open-source code |
| Research date | 2026-11-30 (all "latest" facts are as of this date) |
| Dev target | Apple M4 Max, macOS 26.1, Xcode 26.0.1, Swift 6.2 |
| Method | Vendor sites, docs and changelogs (WebFetch), press and review coverage (WebSearch), GitHub metadata via `gh api`, Hugging Face model APIs, and shallow clones of 8 open-source repos read file by file |
| Confidence legend | **(H)** verified in source code, official docs, or a primary API; **(M)** single credible secondary source or vendor claim that looks plausible; **(L)** unverified, conflicting sources, or third-party SEO/competitor content |
| Status | Living document. Re-verify prices, versions and macOS permission behavior before each Halo milestone. |

Repos read at these commits (all cloned 2026-11-30):

| Repo | Commit | License |
| --- | --- | --- |
| [Beingpax/VoiceInk](https://github.com/Beingpax/VoiceInk) | `12a93f5cfa22545808f189e0bd2ec9595e666162` (2026-11-29) | GPL-3.0 (study only, do not copy) |
| [cjpais/Handy](https://github.com/cjpais/Handy) | `e95d488805ed95268f5f0e7482b806c4d9851d51` (2026-11-27) | MIT |
| [altic-dev/FluidVoice](https://github.com/altic-dev/FluidVoice) | `e40db323da79b5b34f1cfcfb3890ec72e31a7344` (2026-11-28) | GPL-3.0 (study only); its "Fluid Intelligence" runtime is closed source |
| [zachlatta/freeflow](https://github.com/zachlatta/freeflow) | `37786464bb2422c58313d7456fe7191d115d0d18` (2026-11-05) | MIT |
| [kitlangton/Hex](https://github.com/kitlangton/Hex) (legacy Swift, archived) | `3e300721b8784ea19ede0359d8fbcca94cfb6a04` (2026-10-14) | MIT |
| [anomalyco/hex](https://github.com/anomalyco/hex) (current Hex, Rust) | `272b99a392d381a0e321b954708d2740d77aeda7` (2026-12-01 UTC) | MIT |
| [opennookorg/betterwispr](https://github.com/opennookorg/betterwispr) | `097376c980fd34a6f457843fcc6a0b312ebe2627` (2026-11-13) | Apache-2.0 |
| [OpenWhispr/openwhispr](https://github.com/OpenWhispr/openwhispr) | `3e66bd21004471bd41209bc27c8ba8bc5676215b` (2026-11-30) | MIT |

---

## TL;DR (the findings Halo design should hinge on)

1. **Every serious competitor converged on the same product shape in 2026: dictation + meetings + agent hooks.** Wispr Flow shipped Notetaker (Aug 5, 2026) with MCP export; Superwhisper 3.0 added Meetings (Oct 15, 2026); Aqua, Spokenly, Monologue, MacWhisper, FluidVoice, BetterWispr, OpenWhispr and Hex all now record meetings without a bot, and at least five expose MCP, a CLI or a local API. Halo's "dictation + meetings + agent + knowledge graph" is the category direction, not a niche. (H)
2. **Local-first is now table stakes among the open-source and indie apps, and the default local ASR is a Parakeet-family model.** VoiceInk, Handy, Hex, FluidVoice, Spokenly, Monologue, MacWhisper and Superwhisper all ship Parakeet TDT v2/v3; the newest defaults are NVIDIA Parakeet Unified English 0.6B (HF, 2026-04-07, native streaming) and Parakeet-v3 derivatives (Moondream "Parakeet Ultra", 2026-09-22; FluidVoice "Fluid Speech Pro", Nov 2026). Hex downloads Parakeet Unified as its English default, and Handy's curated catalog ranks it first as "Best all-around choice for English dictation". (H)
3. **The cleanup LLM is splitting off into a tiny, task-specific fine-tune** separate from any chat/agent model: VoiceInk Refine V1 (Qwen3.5-2B, 4-bit MLX, HF 2026-08-01), Superwhisper S1-mini (Qwen3-0.6B, open weights, HF 2026-08-12), FluidVoice Fluid 1.1 Ripple/Splash (closed, ~600 to 750 MB). Halo should have a fast cleanup model distinct from its swappable agent LLM. (H)
4. **The hard engineering is not ASR; it is input/output plumbing.** VoiceInk spends ~1,060 lines on its shortcut monitor and ~490 on paste; Handy built a receipt-sequenced clipboard transaction; FluidVoice restores the original focus target before insertion. The best-known technique (used independently by VoiceInk and Handy) is a **lazy clipboard promise**: the transcript is published via `NSPasteboardItemDataProvider` / `declareTypes:owner:` so the app learns whether the target actually read the paste, and only then restores the user's clipboard. (H)
5. **macOS permissions are changing under everyone's feet.** In macOS 27.0 to 27.2 the Accessibility pane is labeled "Device Control and Data Access"; macOS 27.3 (beta 2, Nov 16, 2026) splits it into "System & App Protection Override" plus "Accessibility", apps can no longer prompt for it, users can grant "Choose Apps" only, and a blue menu-bar indicator appears when one app controls another. VoiceInk found that a "Choose Apps" grant still passes `AXIsProcessTrusted()` but macOS silently drops posted keystrokes and the event tap receives nothing. Halo's onboarding and health checks must be designed for this from day one. (H for VoiceInk code and Apple's post; M for exact 27.3 behavior since it is still beta)
6. **Cold-start latency clips first words and users notice.** Superwhisper users report ~1 s from key to recording; Handy measured ~500 ms mic init on macOS 26.3.1 and fixed it to ~80 ms; Hex keeps a warm engine with a 0.45 s pre-roll ring buffer; VoiceInk prepares (but does not start) an AUHAL unit. Halo needs a pre-armed audio path. (H)
7. **Biggest user complaints to exploit:** cloud privacy (Wispr Flow's context screenshots backlash, Feb 2026), resource use (Wispr ~800 MB idle reports, ~1 GB while recording meetings), over-aggressive cleanup changing words (Wispr fixed "Auto Cleanup" Jul 2026; Typeless "summarizes instead of transcribing"), overlay covering app controls (Wispr made the bar movable Jul 29, 2026), paywalled local models (Superwhisper Parakeet), and wrong-clipboard pastes (Handy #502). (M)
8. **No mainstream competitor has a "pause" button on the floating bar.** Wispr's Flow Bar has stop and cancel only; FluidVoice has "hold Space to mute" mid-dictation. Halo's requested pause/hide bar is a real differentiator. (M)
9. **Apple is closing the gap at the low end.** macOS 27 dictation uses an on-device Apple Intelligence model to fix spelling/punctuation/capitalization on M3+ Macs with 12 GB+; Gemini for Mac added "intelligent dictation" (Aug 25, 2026). Apple's `SpeechAnalyzer` (macOS 26) is a free, fast local ASR baseline Halo can offer as a zero-download option. (M)
10. **License reality:** the two most feature-complete native Swift references (VoiceInk, FluidVoice) and TypeWhisper are GPL-3.0; Halo can learn from them but must not copy code. MIT/Apache Swift references with good code: Hex legacy (hotkey state machine, warm capture), FreeFlow (shortcut reducer, original-field AX insertion), BetterWispr (Core Audio process tap, stdio MCP server, correction watcher), OpenSuperWhisper, plus libraries FluidAudio (Apache-2.0) and transcribe.cpp (MIT). (H)

---

## 1. Landscape snapshot (Nov 2026)

| Product | Type | Local ASR | Cloud | Main stack (if known) | Latest version seen |
| --- | --- | --- | --- | --- | --- |
| Wispr Flow | Commercial | No | Yes (own "Canto 1" ASR + cleanup LLM) | Reported Electron by an automated scan (L) | Notetaker Aug 2026 |
| Superwhisper | Commercial | Yes | Yes | Native Mac (unverified) | 3.5.1 (2026-11-30) |
| VoiceInk | Paid binary, GPL source | Yes | BYOK | Swift/SwiftUI | 2.27 (2026-11-11) |
| MacWhisper | Commercial | Yes | BYOK | Swift | 15.2 (2026-09-23) and later 15.x |
| Aqua Voice | Commercial | No | Yes (Avalon) | Unknown | Avalon 1.5 on free tier |
| Willow Voice | Commercial | "Offline mode" claimed | Yes | Unknown | Site dated 2026-11-30 |
| Spokenly | Commercial (free local tier) | Yes | Yes | Proprietary | n/a |
| Monologue (Every) | Commercial | Yes (Parakeet v3) | Formatting is cloud | Unknown | Mac v1.5.4 (2026-11-17) |
| Apple Dictation | OS feature | Yes on supported HW | Partly | OS | macOS 27 adds AI cleanup on M3+/12 GB |
| Typeless | Commercial | No | Yes | Unknown | n/a |
| Handy | OSS MIT | Yes | Optional LLM | Rust + Tauri | v0.10.2 (2026-11-24) |
| FluidVoice | OSS GPL-3.0 | Yes | Optional | Swift | v1.6.13 (2026-11-13) |
| OpenWhispr | OSS MIT | Yes | Optional | Electron + Swift helpers | 1.12.2 (2026-11-25) |
| Hex (anomalyco) | OSS MIT | Yes | No | Rust + native | 3.5.2 (2026-11-27) |

Sources: see per-product sections.

---

## 2. Commercial competitors

### 2.1 Wispr Flow (the baseline Halo is measured against)

**What it is.** Cloud dictation in any app on Mac, Windows, iPhone and Android, plus (since Aug 2026) a bot-free meeting Notetaker. (H) [pricing](https://wisprflow.ai/pricing), [features](https://wisprflow.ai/features)

**Models and latency.** Cleanup historically ran on fine-tuned Llama models served by Baseten with a p99 end-to-end target under 700 ms and an LLM budget of 100+ tokens in under 250 ms ([Baseten case study](https://baseten.co/customers/wispr-flow), [Wispr technical post](https://wisprflow.ai/research/technical-challenges)). Wispr launched its own real-time ASR model **Canto 1** on Sep 3, 2026; after two months it reports dictations over 1 s dropped 54% on desktop and Desktop Dictation Edit Rate fell 13%; no numeric WER published; deployment (cloud vs device) not stated ([Canto 1 results, 2026](https://wisprflow.ai/canto-1-results)). (M, vendor)

**Pricing (official page, Nov 2026).** Free with a weekly word allowance (number not published); Pro $15/mo or $12/mo billed annually; Growth $18 to $26/seat annual; Enterprise custom. Free tier includes Notetaker with 30-day history and MCP access. (H) [pricing](https://wisprflow.ai/pricing)

**Features.**
- Push-to-talk on `Fn` (Mac), hands-free `Fn+Space`, double-tap push-to-talk within 0.5 s starts hands-free; pressing again within 0.5 s of start cancels; warns at 19 min and stops at 20 min; up to 3-key shortcuts, mouse buttons supported. (H) [hands-free doc](https://docs.wisprflow.ai/articles/6391241694-use-flow-hands-free), [UX reference](https://cdn.jsdelivr.net/npm/@agent-native/core@0.124.6/corpus/templates/clips/desktop/design-refs/wispr-ux.md)
- **Command Mode** (`Fn+Ctrl`, beta, paid, off by default): spoken instruction rewrites selected text, drafts text if nothing is selected, or opens a Perplexity search; "press enter" command sends. (H) [Command Mode doc](https://docs.wisprflow.ai/articles/4816967992-how-to-use-command-mode)
- Auto edits: Backtrack (mid-sentence self-correction), filler removal, numbered lists, auto punctuation; Dictionary that auto-learns corrected spellings; Snippets; Styles (English, desktop only); Whisper mode for quiet speech; developer features (file tagging in Cursor/Windsurf, camelCase/snake_case awareness). (H) [features](https://wisprflow.ai/features)
- **Flow Bar**: bottom-center pill with live volume bars; stop (■) and cancel (X / Esc); no pause control documented; movable and remembers position since Jul 29, 2026; "Hide for 1 hour"; option to hide the bar from screen capture during meetings. (H) [Flow Bar troubleshooting](https://docs.wisprflow.ai/articles/5002934560-why-is-the-wispr-bar-is-not-appearing-or-disappearing), [Digital Trends, Jul 2026](https://www.digitaltrends.com/computing/wispr-flow-asked-its-haters-what-was-wrong-and-more-than-700-people-answered/)
- Paste: inserted once on release (no streaming), capitalization and spacing adjusted to cursor position, trailing periods dropped in messaging apps. (M) [UX reference](https://cdn.jsdelivr.net/npm/@agent-native/core@0.124.6/corpus/templates/clips/desktop/design-refs/wispr-ux.md)
- **Notetaker** (Aug 5, 2026): on-device audio capture (no bot), names participants, uses the dictation dictionary, pre-meeting briefs, "What did I miss?", MCP export to Claude/ChatGPT; audio auto-deleted after a period. (M) [9to5Mac](https://9to5mac.com/2026/08/05/wispr-flow-takes-on-ai-meeting-assistants-with-notetaker-its-first-product-beyond-dictation/), [Wispr post](https://wisprflow.ai/post/wispr-flow-notetaker)

**Standout UX ideas.** One `Fn` key for everything with double-tap escalation; Backtrack; per-context Styles; messaging-app punctuation rules; "hide for 1 hour"; hide overlay from screen capture.

**Complaints.** Context feature uploaded active-window screenshots to the cloud (Reddit backlash Feb 2026; policy updated) (M) [eesel review](https://eesel.ai/blog/wispr-flow-review); ~800 MB idle memory reports and ~1 GB while recording meetings (L to M, community/one tester) [tl;dv review](https://tldv.io/uk/blog/wispr-flow-notetaker-review/); outages and accuracy; Flow Bar covering Gmail send and the Dock; overly aggressive Auto Cleanup changing unrequested words (fixed Jul 2026) (M) [Digital Trends](https://www.digitaltrends.com/computing/wispr-flow-asked-its-haters-what-was-wrong-and-more-than-700-people-answered/); Trustpilot 2.7/5 (Apr 2026) (L). Requires account and internet.

**Benchmark note.** Voice Arena's Dictation Bench (761 recordings, 87 speakers, 10 Mac apps, US English) is reported with Wispr Flow first at 79.4% zero-edit drafts (Wispr's write-up) while Aqua's site cites a version ranking Aqua first at 80.5% vs Wispr 79.3% of 14 apps. Treat both as vendor framing. (L) [Wispr post](https://wisprflow.ai/research/voice-arena), [Aqua](https://aquavoice.com)

### 2.2 Superwhisper

**Local vs cloud.** Both. Local Whisper (all free since 2.18.2, Aug 26, 2026), Parakeet V2/V3 and Parakeet Realtime (Pro), Cohere Transcribe (GA Jul 29, 2026); cloud S1-Voice, S1 Realtime (English, Nov 19, 2026), ElevenLabs Scribe v2, BYOK LLMs. (H) [changelog](https://superwhisper.com/changelog)

**S1 family.** S1-mini is an **open-weights 0.6B transcript-cleanup model** (fine-tune of Qwen3-0.6B, English v1), published on HF 2026-08-12 as `superwhisper/s1-mini` (+ GGUF), Apache-2.0 with an additional term that any product must identify it as "S1-mini" by "Superwhisper". Input is a fixed system prompt plus a control line `[Styling: casual|semi-casual|semi-formal|...] [Structure: prose|lists] [Context: ...]` then the raw transcript; ~1,000-token recommended input; 94.8% token accuracy on 7,519 held-out cases (vendor). (H) [HF model card](https://huggingface.co/superwhisper/s1-mini), [S1 blog](https://superwhisper.com/blog/s1)

**Pricing.** Free (local Whisper, Meetings on Mac); Pro widely reported as $8.49/mo, $84.99/yr, $249.99 lifetime; 3,000-word Pro trial; 14-day refund. (M; official page layout ambiguous) [pricing](https://superwhisper.com/pricing), [Voibe](https://www.getvoibe.com/resources/superwhisper-pricing/)

**Notable 2025 to 2026 features (from changelog).** Modes with per-mode model/prompt and app/site activation (2.13.0, Apr 24, 2026); per-mode push-to-talk and toggle shortcuts (2.12.0); mouse-button shortcuts and selected-text context in all apps (2.6.0, Oct 15, 2025); number-key mode switching (2.7.0); deep links to start/stop recording (2.16.3); **Muffle**: low-pass filter other apps' audio instead of pausing (2.19.0, Oct 2, 2026); silence removal on by default; clipboard preserved after dictation by default (2.18.3); Meetings with speaker ID and FaceTime/Calendar detection (3.0.0 to 3.2.0, Oct to Nov 2026); import vocabulary/history from Wispr Flow, Aqua, Typeless, Willow (3.2.0); missed dictations kept on clipboard (3.2.0); double-tap shortcuts and a Send shortcut (3.4.0); Agent action with CLI agents (3.5.1, Nov 30, 2026). (H) [changelog](https://superwhisper.com/changelog)

**Standout UX ideas.** Muffle; competitor data import as an acquisition funnel; "Voice Model Active Duration" setting trading RAM vs reload latency; deep links for automation.

**Complaints.** ~1 s delay from toggle to recording start clipping speech (Jan 2026 board post); slow first dictation after launch (model load); spinner that never inserts; Parakeet behind paywall. (M) [feedback board](https://superwhisper.userjot.com/board/p/reduce-1-sec-latency-between-toggle-key-press-and-recording-start), [board](https://superwhisper.userjot.com/board/p/superwhisper-is-very-very-slow)

### 2.3 VoiceInk (commercial binary, GPL-3.0 source)

**Local vs cloud.** Local-first with optional BYOK cloud. Local ASR registry (`VoiceInk/Features/ModelLibrary/Models/TranscriptionModelRegistry.swift`): Apple Speech (macOS 26), Parakeet V2/V3/Ultra/Unified and Nemotron Latin/Multilingual via FluidAudio (Core ML), Cohere Transcribe and SenseVoice Small via transcribe.cpp GGUF (pinned `handy-computer/*-gguf` repos), and whisper.cpp ggml models. Cloud: OpenAI, Groq, Deepgram, ElevenLabs, AssemblyAI, Soniox, Speechmatics, Mistral, Gemini, xAI, Cartesia, Zoom Scribe, OpenRouter, custom. (H)

**Local LLM.** "VoiceInk Refine" (added in 2.11, Aug 12, 2026): `beingpax/VoiceInk-Refine-V1`, a fine-tune of **Qwen3.5-2B**, 4-bit MLX, ~1.06 GB safetensors, run with `mlx-swift-lm` inside a separate **XPC service** (`VoiceInkRefineXPC/`). Also Ollama and "local CLI" providers that shell out to `claude -p`, `codex exec`, Copilot or Pi (`Infrastructure/Providers/Enhancement/LocalCLI/LocalCLIService.swift`). (H) [HF card](https://huggingface.co/beingpax/VoiceInk-Refine-V1)

**Pricing.** One-time: $25 (1 Mac), $39 (2), $49 (3), $159 (10), lifetime updates, 7-day trial. (H) [tryvoiceink.com](https://tryvoiceink.com)

**Features.** Recording modes toggle / push-to-talk / hybrid / double-tap; mouse shortcuts (2.20); mini recorder and notch recorder; realtime streaming for Parakeet/Nemotron and cloud streaming providers; **Modes** (formerly "Power Mode"; storage keys still `powerModeConfigurationsV2`) auto-selected by app bundle ID or browser URL with trigger words; context from selected text, clipboard and screen OCR; Dictionary with word replacements, phonetic vocabulary matching and **Auto Learn** from post-paste edits (2.20, reworked 2.25); Smart Punctuation, Direct Typing and Remote Desktop Typing paste methods (2.25, Nov 3, 2026); per-mode Auto Send; "Respond" output (assistant) and "Custom Command" output (pipe to shell); media pause / system mute during recording; audio file transcription; App Intents. (H) [release notes in repo](https://github.com/Beingpax/VoiceInk/tree/main/release-notes)

**Standout UX ideas.** Notch recorder; mode quick-switch with number keys while the recorder is visible; "Copied to clipboard" fallback toast when the paste was not received; GitHub-star prompt; dashboard with time saved and peak hours.

**Complaints / gaps (from top-reacted issues).** No system-audio/meeting capture (most requested historically), no CLI for agents (open issue, Jul 2026), diarization requests, Mac only. Not accepting PRs. (H) [issues](https://github.com/Beingpax/VoiceInk/issues)

### 2.4 MacWhisper (Jordi Bruin)

Primarily a file/meeting transcription app with a system-wide dictation hotkey. Local Whisper, Parakeet (since v13, Jun 2025), Qwen3-ASR (15.2). MacWhisper 15.2 (Sep 23, 2026) added a realtime meeting view, NVIDIA Nemotron 3 diarization up to 8 speakers, folders, and macOS 27 Apple Intelligence integration (Siri/Spotlight/Shortcuts can reference transcripts). Dictation "AI prompts" run on Apple's on-device model for Pro users. Pricing about EUR 59 to 64 one-time on Gumroad (sources conflict); separate App Store edition with subscriptions. (M) [9to5Mac 15.2](https://9to5mac.com/2026/09/23/macwhisper-update-brings-real-time-meeting-transcripts-improved-speaker-recognition-more/), [9to5Mac v13](https://9to5mac.com/2025/06/27/macwhisper-13-supports-nvidia-parakeet-transcription-model/), [TidBITS 15.2](https://tidbits.com/watchlist/macwhisper-15-2/), [Voicy pricing](https://usevoicy.com/blog/macwhisper-pricing/)

Standout idea: exposing transcripts to the OS (App Intents / Spotlight / Siri) so the system assistant can reference them. Complaint: dictation is secondary; pricing editions confusing. (L)

### 2.5 Aqua Voice

Cloud-only (no on-device mode per reviewers) using its own **Avalon** ASR (launched Aug 2025; free tier lists "Avalon 1.5"). Features: dictation with formatting, Edit Mode on selection, Realtime Mode with "send it" (Max), Voice Commands (Max), Notetaker, Dictionary/Replacements/Instructions synced across devices, "Deep Context", MCP, CLI, API, Claude connector and ChatGPT plugin. Platforms Mac, Windows, iPhone (Apr 2026), Android. Pricing (annual): Free 2,000 words and 3 meetings; Pro $10/mo; Max $19/mo; Business $19/seat. Claims 97.4% key-term accuracy on its own AISpeak-10 benchmark (Aug 2025). Wirecutter (Jun 2026): only app that reliably recognized dictated code, but missed text in long sessions and over-applied dictionary words. (M, vendor page) [aquavoice.com](https://aquavoice.com), [Voibe review](https://www.getvoibe.com/resources/aqua-voice-review/)

### 2.6 Willow Voice

Cloud dictation for Mac, Windows, iPhone (Android waitlist). Features: smart formatting, **Willow Scribe** (rough intent to polished text), writing-style memory that learns tone per app, auto-learning dictionary, shortcuts/snippets, whisper mode, 100+ languages, "Offline mode" claimed on the homepage. Claims text appears "in as little as 200ms". Pricing: Basic free (lighter model, 20 Scribe uses/week); Pro $15/mo or $12/mo annual; Business $35 or $28; Enterprise custom. (M, vendor) [willowvoice.com](https://willowvoice.com), [pricing](https://willowvoice.com/pricing)

### 2.7 Spokenly

Proprietary, free local tier with no account. Local models: Whisper (Large v3 Turbo and smaller), Parakeet Ultra/V2/V3/Unified, Nemotron, Cohere Transcribe Q4, Apple SpeechAnalyzer (macOS 26). Cloud: managed Pro or BYOK. Features: modes with AI instructions, word replacements, dictionary, punctuation commands, smart spacing and paragraphs, **Local Only Mode** that blocks all network requests, **Agentic Actions** (voice macOS automation), **MCP voice input** so Claude Code/Codex/Cursor can ask the user a question and get a spoken answer, CLI, bot-free meeting recording (macOS 14.4+), Notch and Capsule recording styles. Platforms: Mac, iOS/iPadOS/watchOS, Windows, Linux, Android, Chrome. Pricing: Local $0; Local+ $39 one-time; Pro $12/mo annual or $15/mo. (H, vendor llms.txt) [spokenly llms.txt](https://spokenly.app/llms.txt)

Standout ideas: "MCP voice input for agents" (agent asks, user answers by voice), Local Only Mode switch, $0 local tier as acquisition.

### 2.8 Monologue (by Every)

Mac (out of beta Sep 2025) and iOS. Local transcription on Mac (Parakeet v3 since v1.0.50, Oct 24, 2025) but **smart formatting and sync need internet**. Features from changelog: per-app/website modes; tap Right Shift while recording then arrows or 1 to 9 to switch modes (Mar 2026); "Blazing Fast" raw-transcript mode for chosen apps such as AI chats (Mar 27, 2026); auto-enter with Right Shift override; paste-latest shortcut that does not touch the clipboard; **Following Cursor** indicator (Jun 2026) and **Dot**, a recorder that sits beside the active text field and follows you between apps (v1.5.0, Aug 24, 2026); Monologue Notes with system audio and speaker separation (Apr 2026); meeting detection and end reminders; Compose (beta). Pricing $15/mo or $144/yr, included in Every subscription. (H for changelog, M for pricing) [changelog](https://www.monologue.to/changelog), [Every launch post](https://every.to/on-every/introducing-monologue-effortless-voice-dictation)

Standout ideas: caret-anchored "Dot" indicator; per-app "raw mode" for prompts to AI tools.

### 2.9 Apple built-in Dictation and Speech APIs

- **macOS 26 Dictation**: press the Microphone key or chosen shortcut (e.g. press Fn twice); auto punctuation; emoji by name; "new line"/"new paragraph"; no length limit, stops after 30 s of silence; typing while dictating on Apple silicon; Keyboard settings state whether processing is on-device. (H) [Apple support, macOS 26](https://support.apple.com/en-au/guide/mac-help/mh40584/26/mac)
- **macOS 27**: Apple Intelligence on-device model improves spelling, punctuation and capitalization, English only, M3 or newer with 12 GB+; no new UI; MacStories found a clear improvement on M4 Max vs M1 Max. iOS 27 got a broader Gemini-based systemwide dictation (WWDC Jun 8, 2026). (M) [MacStories macOS 27 review](https://www.macstories.net/stories/macos-27-the-macstories-review/8/), [TechCrunch WWDC 2026](https://techcrunch.com/2026/06/08/apple-introduces-systemwide-dictation)
- **SpeechAnalyzer / SpeechTranscriber (macOS 26 API)**: on-device, much faster than Whisper in early tests; an independent July 2026 test measured 2.12% WER on clear English vs 3.74% Whisper Small, at about a third of Whisper Small's time; ~30 languages. VoiceInk, Spokenly and FluidVoice already offer it as a model. (M) [MacStories](https://www.macstories.net/stories/hands-on-how-apples-new-speech-apis-outpace-whisper-for-lightning-fast-transcription/), [Gigazine Jul 2026](https://www.gigazine.net/gsc_news/en/20260714-apple-speech-analyzer-benchmark/)
- Complaints: Aqua's cited Voice Arena run puts Apple Dictation last at 34.5% zero-edit (L); no modes, no cleanup beyond punctuation, no per-app behavior.

### 2.10 Notable 2025 to 2026 newcomers (commercial)

| Product | What is new | Local? | Notes |
| --- | --- | --- | --- |
| Typeless | AI rewrite, filler removal, per-app tones, translate, "ask anything" | No, cloud (its own Data Controls page) | Pro $30/mo or $144/yr; criticized for summarizing instead of transcribing (M) [Voicy review](https://usevoicy.com/blog/typeless-review/) |
| Gemini app for Mac "intelligent dictation" | Filler removal, mid-sentence corrections, inserts at cursor in any window | Not stated | Google post Aug 25, 2026 (M) [Google](https://blog.google/innovation-and-ai/products/gemini-app/enable-intelligent-dictation-macos/) |
| Voibe | On-device Whisper dictation, IDE integration | Yes | $7.50/mo, $59/yr, $149 lifetime; author of many SEO comparison pages (L) [Voibe](https://www.getvoibe.com/resources/best-offline-dictation-apps/) |
| Whisper Notes | Mac + iOS for $4.99 | Yes | (L) |
| TypeWhisper | GPL-3.0 Swift, on Mac App Store, plugin system, MDM managed settings | Yes | see section 3 |

---

## 3. Open-source landscape (GitHub, as of 2026-11-30)

| Project | License | Stack | Stars | Created | Latest stable | Local ASR engine | Standout for Halo |
| --- | --- | --- | --- | --- | --- | --- | --- |
| [cjpais/Handy](https://github.com/cjpais/Handy) | MIT | Rust + Tauri | 40.9k | 2025-02-13 | v0.10.2 (2026-11-24) | transcribe.cpp (GGUF); catalog of 76 models, 29 curated | Receipt-sequenced paste, engine child-process isolation with CPU fallback, Secure Input fallback, transcription hook, CLI flags, Apple Foundation Models cleanup |
| [altic-dev/FluidVoice](https://github.com/altic-dev/FluidVoice) | GPL-3.0 | Swift | 13.4k | 2025-09-21 | v1.6.13 (2026-11-13) | FluidAudio (Core ML) + own Fluid Speech models | FluidMeet (SCStream + AEC3), Command/Edit mode, local HTTP API + CLI + agent skill, hold Space to mute, focus restoration |
| [OpenWhispr/openwhispr](https://github.com/OpenWhispr/openwhispr) | MIT | Electron + Swift helpers | 12.5k | 2025-06-19 | 1.12.2 (2026-11-25) | Whisper, Parakeet, Cohere, Orukeet | Closest product analog to Halo (dictation + notes + meetings + agent + MCP), but Electron |
| [anomalyco/hex](https://github.com/anomalyco/hex) | MIT | Rust + native | 9.3k | 2026-07-17 | 3.5.2 (2026-11-27) | transcribe.cpp, Parakeet Unified default | Built-in stdio MCP server over meetings, CLI, TS SDK, per-app output steps, Carbon fallback under Secure Input, virtual mic driver |
| [kitlangton/Hex](https://github.com/kitlangton/Hex) (archived) | MIT | Swift + TCA | 2.9k | 2025-01-27 | archived Oct 2026 | FluidAudio Parakeet + WhisperKit | Clean hotkey state machine with tests; warm capture engine with 0.45 s pre-roll |
| [Starmel/OpenSuperWhisper](https://github.com/Starmel/OpenSuperWhisper) | MIT | Swift | 3.2k | 2025-02-06 | 0.1.0 (2026-03-03) | whisper.cpp + FluidAudio | Single-modifier and mouse-button triggers, Continuity mic selection |
| [zachlatta/freeflow](https://github.com/zachlatta/freeflow) | MIT | Swift | 3.2k | 2026-02-15 | 1.3.1 (2026-10-09) | Cloud by default (Groq), OpenAI-compatible local | Pure shortcut reducer, hold-to-latch, original-field AX insertion with readback, Edit mode, screenshot-to-LLM context |
| [TypeWhisper/typewhisper-mac](https://github.com/TypeWhisper/typewhisper-mac) | GPL-3.0 | Swift | 2.0k | 2026-02-12 | 1.8.2 | Local + plugins | Mac App Store distribution, plugin architecture, MDM profiles, iPhone uses Mac's models |
| [opennookorg/betterwispr](https://github.com/opennookorg/betterwispr) | Apache-2.0 | Swift (SwiftPM) | 546 | 2026-10-07 | 0.1.6 (2026-11-13) | Parakeet, WhisperKit, Cohere, Apple; llama.swift for LLM | Core Audio process-tap meetings, mic-in-use meeting detection, stdio MCP, correction learning, voice commands |
| [EpicenterHQ/epicenter](https://github.com/EpicenterHQ/epicenter) (Whispering) | AGPL-3.0 | Rust/TS | 4.9k | 2023-03-16 | n/a | Local + cloud | Study only |
| [Kieirra/murmure](https://github.com/Kieirra/murmure) | AGPL-3.0 | TS/Tauri | 1.2k | 2025-10-12 | 2.0.3 (2026-10-19) | Local + LLM post-processing | Study only |
| [voquill/voquill](https://github.com/voquill/voquill) | Unclear (NOASSERTION) | TS | 1.0k | 2025-09-23 | n/a | | Check license before reading closely |
| [ideaplexa/voicetypr](https://github.com/ideaplexa/voicetypr) | AGPL-3.0 | Rust/Tauri | 749 | 2025-07-06 | v2.0.13 (2026-11-30) | Local | Study only |
| [kstonekuan/tambourine-voice](https://github.com/kstonekuan/tambourine-voice) | AGPL-3.0 | Rust | 396 | 2025-11-28 | n/a | | Study only |
| [Joelheile/voz](https://github.com/Joelheile/voz) | MIT | Swift | 68 | 2026-10-18 | 0.3.1 (2026-11-09) | Local | TypeScript extensions model |

Key libraries the apps share (all permissive): [FluidInference/FluidAudio](https://github.com/FluidInference/FluidAudio) (Apache-2.0, Core ML ASR/VAD/diarization/TTS, v0.18.5 2026-11-29); [handy-computer/transcribe.cpp](https://github.com/handy-computer/transcribe.cpp) (MIT, ggml inference for 16+ ASR families, v0.5.2 2026-11-29); [argmaxinc/argmax-oss-swift](https://github.com/argmaxinc/argmax-oss-swift) (MIT, formerly WhisperKit); [senstella/parakeet-mlx](https://github.com/senstella/parakeet-mlx) (Apache-2.0); [Neywa-Labs/mlx-audio](https://github.com/Neywa-Labs/mlx-audio) (MIT); [sindresorhus/KeyboardShortcuts](https://github.com/sindresorhus/KeyboardShortcuts) (MIT); [ml-explore/mlx-swift-lm](https://github.com/ml-explore/mlx-swift-lm) (used by VoiceInk for local LLM). (H, `gh api`)

Handy's curated catalog (`src-tauri/src/catalog/catalog.json`) is a useful cross-check of what local ASR models competitors consider "best": English FLEURS error rates and x-realtime speeds measured on a Ryzen 4750U (not Apple Silicon) include Qwen3-ASR-1.7B 3.23% at 4.1x, canary-qwen-2.5b 3.58% at 4.0x, Parakeet Unified en 0.6B 3.99% at 25.3x, whisper-large-v3 4.03% at 2.0x, Parakeet TDT v2 4.11% at 27.4x, Parakeet Ultra 4.26% at 23x, whisper-large-v3-turbo 4.38% at 3.1x. Handy labels Parakeet Unified "Best all-around choice for English dictation". (H for data in repo; hardware differs from Halo's M4 Max, so defer to Halo's own ASR benchmark report)

FluidVoice's own **Fluid Speech Pro** (`FluidVoice-Labs/fluid-speech-pro`, HF repo created 2026-10-30, card says released Nov 2026) is a 0.63B FastConformer-TDT derived from Parakeet TDT 0.6B v3 and Moondream's Parakeet Ultra, CC BY 4.0, 25 European languages with auto-detect, shipped in NeMo/Transformers, ONNX, **MLX**, GGUF and Core ML builds, with an optional "clean mode" that drops repeated and filler words at the ASR stage. It claims #2 open model on the Open ASR Leaderboard (6.06 average WER) and best under 1B parameters. Vendor claim, not independently verified here. (M) [HF card](https://huggingface.co/FluidVoice-Labs/fluid-speech-pro)

---

## 4. Feature matrix vs Wispr Flow

Legend: **Y** yes, **N** no, **P** partial, **?** not verified. "Local" means the feature works fully offline.

### 4.1 Commercial

| Capability | Wispr Flow | Superwhisper | VoiceInk | MacWhisper | Aqua | Willow | Spokenly | Monologue | Apple (macOS 27) |
| --- | --- | --- | --- | --- | --- | --- | --- | --- | --- |
| Local ASR | N | Y | Y | Y | N | P (offline mode claim) | Y | Y | Y (supported HW) |
| Local cleanup LLM | N | Y (S1-mini) | Y (Refine, Ollama) | Y (Apple FM) | N | ? | ? | N | Y (punct/caps only) |
| Push-to-talk | Y | Y | Y | Y | Y | Y | Y | Y | N |
| Toggle / hands-free | Y | Y | Y | ? | Y | ? | Y | Y | Y |
| Double-tap lock | Y | Y (3.4.0) | Y | ? | ? | ? | ? | ? | N |
| Mouse-button trigger | Y | Y | Y | ? | ? | ? | ? | ? | N |
| Floating bar / indicator | Y (Flow Bar) | Y | Y (mini + notch) | Y | Y | Y | Y (notch, capsule) | Y (Dot follows caret) | System UI |
| Pause button on bar | N | ? | N | ? | ? | ? | ? | ? | N |
| Live text while speaking | N | Y (realtime) | Y | Y (meetings) | Y (Max) | ? | ? | ? | Y |
| Selected-text / app context | Y | Y | Y | Y (screen) | Y (Deep Context) | Y | ? | ? | N |
| Screen OCR / screenshot context | Y (cloud) | ? | Y (local OCR) | Y | ? | ? | ? | ? | N |
| Per-app / per-URL modes | P (Styles) | Y | Y | ? | ? | P (style memory) | Y | Y | N |
| Command / edit on selection | Y | Y | Y | ? | Y | Y (Scribe) | Y | Y (Compose) | N |
| Self-correction (Backtrack) | Y | Y (S1-mini) | Y (prompt) | ? | ? | ? | ? | ? | N |
| Spoken punctuation / commands | Y | Y | Y | ? | Y (Max) | ? | Y | ? | Y |
| Auto-send (press Return) | Y | Y | Y | ? | Y | ? | ? | Y | N |
| Dictionary auto-learn | Y | ? | Y | ? | ? | Y | ? | ? | N |
| Snippets / replacements | Y | Y | Y | ? | Y | Y | Y | ? | N |
| Whisper (quiet speech) mode | Y | ? | N | ? | ? | Y | ? | ? | N |
| Media pause / mute | ? | Y (Muffle) | Y | ? | ? | ? | ? | Y | N |
| Meeting capture, no bot | Y | Y | N | Y | Y | N | Y | Y | N |
| Speaker diarization | Y | Y | N (files only via cloud) | Y (8 spk) | ? | N | Y (files) | Y | N |
| MCP / API / CLI | Y (MCP) | P (deep links, agent plugins) | P (App Intents) | P (macOS 27 intents) | Y (MCP, CLI, API) | P (Ent. API) | Y (MCP, CLI) | ? | N |
| Voice agent with tools | P (search) | P (CLI agents) | P (Respond, shell) | N | ? | N | Y (Agentic Actions) | N | Siri |
| Platforms | Mac, Win, iOS, Android | Mac, Win, iOS | Mac | Mac | Mac, Win, iOS, Android | Mac, Win, iOS | Mac, Win, Linux, iOS, Android | Mac, iOS | Apple |
| Price | Free tier; Pro $12 to $15/mo | Free; Pro ~$8.49/mo or $249.99 lifetime | $25 to $159 one-time | ~EUR 59 to 64 one-time | Free; $10 to $19/mo | Free; $12 to $15/mo | Free local; $39 one-time; $12 to $15/mo | $15/mo | Free |
| Open source | N | N | GPL-3.0 | N | N | N | N | N | N |

### 4.2 Open source

| Capability | Handy | FluidVoice | OpenWhispr | Hex (new) | FreeFlow | BetterWispr |
| --- | --- | --- | --- | --- | --- | --- |
| Local ASR | Y | Y | Y | Y | P (via OpenAI-compatible server) | Y |
| Local cleanup LLM | Y (Apple FM, local LLM) | Y (closed Fluid 1.1) | Y | P (OpenCode rewrite) | P | Y (llama.swift, Ollama) |
| PTT / toggle / double-tap | Y / Y / ? | Y / Y / ? | Y / Y / ? | Y / Y / ? | Y / Y / Y (+ latch) | Y / Y / ? |
| Live preview | Y (streaming models) | Y (notch) | ? | Y (Parakeet Unified) | Y (realtime service) | Y |
| Per-app modes | ? | Y (per-app prompts) | ? | Y (per app/site output steps) | ? | Y (modes) |
| Edit selected text | ? | Y (Edit Mode) | Y (assistant hotkey) | ? | Y | Y |
| Meetings | N | Y (FluidMeet) | Y | Y | N | Y |
| MCP / API / CLI | CLI flags, hook | Local HTTP API, CLI, agent skill | MCP, API | MCP, CLI, TS SDK | N | MCP (stdio) |
| Secure Input handling | Y (Carbon fallback) | ? | ? | Y (Carbon fallback) | ? | ? |
| Language | Rust | Swift | Electron | Rust | Swift | Swift |

### 4.3 Halo target vs Wispr Flow (what Halo must match, and where it can win)

| Area | Match Wispr | Beat Wispr |
| --- | --- | --- |
| Shortcuts | `Fn` hold, `Fn+Space` hands-free, double-tap lock, Esc cancel, paste-last | Hold-to-latch, per-mode shortcuts, mouse buttons, Secure Input fallback, number-key mode switch while recording |
| Bar | Live level meter, stop/cancel, movable, hide 1 h, hide from screen capture | **Pause/resume**, live partial text, follow-caret option, notch variant |
| Cleanup | Backtrack, filler removal, lists, spoken punctuation, messaging-app rules | 100% local, user-visible "raw vs cleaned" diff, conservative-by-default mode (avoid Wispr's Auto Cleanup complaint) |
| Learning | Auto-learn dictionary, snippets, styles | Learning feeds Halo's context graph (names, projects) |
| Context | Name spelling from surroundings | Local AX + OCR only, nothing uploaded; graph-backed entity spelling |
| Meetings | Bot-free capture, names, action items, MCP | Fully local diarization and summaries; agent with user-supplied MCP tools; graph linking |
| Footprint | n/a | Native Swift, target well under Wispr's reported ~800 MB idle |

---

## 5. Implementation techniques learned from open-source code

All paths are relative to each repo root at the commits listed at the top. GPL-3.0 projects (VoiceInk, FluidVoice, TypeWhisper) are described for technique only; re-implement from the description and Apple docs, do not copy code or prompt text. MIT/Apache code may be adapted with attribution.

### 5.1 Global hotkeys and recording modes

**VoiceInk (GPL-3.0), `VoiceInk/Features/Shortcuts/Coordination/`** (H)
- `ShortcutEventTapThread.swift`: a dedicated `Thread` (QoS `.userInteractive`) runs its own `CFRunLoop`, kept alive with an `NSMachPort`; `perform` uses `CFRunLoopPerformBlock` + `CFRunLoopWakeUp`; `performAndWait` uses a semaphore. Tap callbacks never wait on the main thread.
- `ShortcutEventTap.swift` (`SystemShortcutEventTap.init`): `CGEvent.tapCreate(tap: .cgSessionEventTap, place: .headInsertEventTap, options: .defaultTap, ...)`; returning `nil` from the callback swallows the event (so the hotkey does not leak into the target app).
- `ShortcutMonitor.swift`: `ShortcutMonitorWorker.installEventTap` re-enables on `.tapDisabledByTimeout` / `.tapDisabledByUserInput`; `recoverEventTap` runs from a 10 s health-check timer and on `NSWorkspace.didWake`, `screensDidWake`, `sessionDidBecomeActive`; a **generation counter** plus per-action revisions (published through an `OSAllocatedUnfairLock` snapshot) invalidate stale queued dispatches after a tap rebuild; `handleCGEvent` ignores `keyboardEventAutorepeat` but still suppresses held repeats; `handleEvent` drops the "globe echo" keycode 179 that an Fn tap produces; `handleModifierOnlyShortcut` implements **standalone modifier** semantics (a modifier-only shortcut fires on release only if no other key was pressed, so `Right Option` alone can be a hotkey without breaking `Option+click`); `handleShortcutInterruptions` cancels a hotkey if another key is pressed within 1.0 s (accidental activation guard).
- `RecordingShortcutManager.swift`: modes `toggle`, `pushToTalk`, `hybrid` (release before 0.5 s means hands-free, after means push-to-talk), `doubleTap` (0.7 s window).
- `UserSessionInputPolicy.swift`: ignores shortcuts while the screen is locked or the user session is inactive.
- `ShortcutDiagnostics.swift`: logs every decision (`input owner=... event=... result=...`) so field bugs are diagnosable.

**Hex legacy (MIT), `HexCore/Sources/HexCore/Logic/HotKeyProcessor.swift`** (H): a value-type state machine (`.idle`, `.pressAndHold(startTime)`, `.doubleTapLock`) with a 0.3 s double-tap threshold, a higher 0.3 s minimum for modifier-only hotkeys, silent discard of mouse clicks within the threshold (Option+click safety), and a "dirty" state that ignores input until full release to prevent "backsliding" into the hotkey. 934 lines of unit tests in `HexCore/Tests/HexCoreTests/HotKeyProcessorTests.swift`. Directly adaptable.

**FreeFlow (MIT), `Sources/ShortcutCore/ShortcutMatcher.swift`** (H): `ShortcutMatcher.reduce(...)` is a pure reducer over `modifierChanged` / `keyChanged(isRepeat:)` / `modifierSnapshot` / `backendReset` events that returns consume/passthrough decisions. README behavior worth copying: if the toggle shortcut extends the hold shortcut, pressing the extra modifier mid-hold **latches** into hands-free without stopping (same idea as Wispr `Fn` then `Fn+Space`).

**Handy (MIT)** (H):
- `src-tauri/src/secure_input.rs`: polls `IsSecureEventInputEnabled()`; when secure input is sustained (password field, Terminal Secure Keyboard Entry, stuck `loginwindow`), CGEventTaps stop receiving KeyDown/KeyUp while FlagsChanged still flows, so keyed shortcuts die silently. Handy shadow-registers keyed bindings through Carbon (`RegisterEventHotKey`, unaffected by secure input) and keeps Escape cancel available. Hex new (`src/suppression/secure_input.rs`) does the same and notes Carbon cannot distinguish modifier sides or hold Fn.
- `src-tauri/src/transcription_coordinator.rs`: 30 ms debounce, 50 ms release grace, and timestamps measured at the sender (`received_at`) so a slow first mic init does not turn a tap into a hold.
- README: Fn/Globe shortcuts only work on Apple keyboards (third-party keyboards handle Fn in firmware). Halo must offer a non-Fn default for external keyboards.

**OpenWhispr (MIT), `resources/macos-globe-listener.swift`** (H): a small Swift helper using `NSEvent.addGlobalMonitorForEvents(matching: .flagsChanged)` and `flags.contains(.function)` for the Globe key, plus a `CGEvent.tapCreate` path.

**Halo takeaways.** Use an active `CGEventTap` on a dedicated run-loop thread (requires the Accessibility/Override permission), with health checks, generation counters and full decision logging; implement the matcher as a pure, unit-tested reducer (adapt Hex/FreeFlow, MIT); add a Carbon fallback while Secure Input is on; support modifier-only, Fn, mouse buttons, hybrid, double-tap and hold-to-latch.

### 5.2 Audio capture and start latency

- **VoiceInk `VoiceInk/Infrastructure/Audio/CoreAudioRecorder.swift`** (GPL, H): AUHAL (`kAudioUnitSubType_HALOutput`) bound to the selected device via `kAudioOutputUnitProperty_CurrentDevice`, so it **never changes the system default input**; `prepare(deviceID:)` creates, configures and initializes the unit without starting capture, and recordings reuse it (`startRecording` only opens a new WAV file). Input channel selection supported.
- **Hex legacy `Hex/Clients/SuperFastCaptureController.swift`** (MIT, H): optional "super-fast" mode keeps an `AVAudioEngine` tap running into a 1.0 s `FloatRingBuffer` and prepends 0.45 s of pre-roll when recording begins; rebuilds the engine on `AVAudioEngineConfigurationChange` while keeping the same output file (device switch mid-recording). Trade-off: the mic-in-use indicator stays on.
- **Handy issue #1283** (H): ~500 ms on-demand mic init on macOS 26.3.1 cut off first syllables; fix brought it to ~80 ms (Jul 2026). [issue](https://github.com/cjpais/Handy/issues/1283)
- **Media**: VoiceInk `Infrastructure/SystemIntegration/Media/PlaybackController.swift` pauses via MediaRemote adapter and only resumes playback it paused itself (ownership token per session); `MediaController.swift` optionally mutes the default output device. Superwhisper's Muffle low-passes other audio instead (2.19.0). Monologue chooses mute vs pause per output device (v1.4.2).
- **Display/sleep**: VoiceInk keeps the display awake during dictation (2.27) and prewarms models on wake.

**Halo takeaways.** Pre-arm AUHAL or `AVAudioEngine` at launch and after wake/device change (prepared, not running) for sub-100 ms start; offer an opt-in "instant" mode with a ~0.5 s pre-roll ring buffer; never alter the system default device; implement owned media pause.

### 5.3 Text insertion into any app

**Lazy clipboard promise with read receipts** (two independent implementations):
- VoiceInk `VoiceInk/Infrastructure/SystemIntegration/Paste/PasteReadWatcher.swift` (GPL, H): writes an `NSPasteboardItem` whose `.string` is provided by `NSPasteboardItemDataProvider`; `pasteboard(_:item:provideDataForType:)` fires only when someone reads; reads before Cmd+V are "unknown" (a clipboard manager), reads after are "read". `waitForVerdict` waits at least 1.0 s and up to 3.0 s, probing app responsiveness with `AXUIElementSetMessagingTimeout(app, 0.1)` + `kAXRoleAttribute` so a frozen app is distinguished from one that ignored the paste.
- Handy `src-tauri/src/paste_tx/mod.rs` and `paste_tx/macos.rs` (MIT, H): `declareTypes:owner:` promise; receipts count only after the chord is injected; restore after a 200 ms quiet period following the **last** receipt (Chromium reads twice), capped at 8 s; restore only while `changeCount` is unchanged.
- Both mark the item with `org.nspasteboard.TransientType`, `org.nspasteboard.AutoGeneratedType` (Handy also `ConcealedType`) so clipboard managers skip it, and VoiceInk adds a private session UTI (`com.VoiceInk.PasteSession`) and `org.nspasteboard.source` to prove ownership before restoring.

**Posting the paste chord.** VoiceInk `CursorPaster.pasteFromClipboard` posts Cmd down, V down, V up, Cmd up from `CGEventSource(stateID: .privateState)` to `.cghidEventTap` with 10 ms gaps, after a 200 ms pre-paste delay; `pasteUsingAppleScript` falls back to `System Events` and uses `key code 9` for "QWERTY ⌘" layouts. Hex legacy uses the Sauce library to resolve the layout-correct keycode for V. (H)

**Direct typing (no clipboard).** VoiceInk `DirectTextTyper.type` sends `keyboardSetUnicodeString` payloads on the space keycode in chunks of 20 UTF-16 units with 10 ms spacing, never splitting surrogate pairs, sending LF/Tab as separate CR/Tab payloads with Shift for soft line breaks, rejecting other control characters, and never retrying partial typing (duplicates). FluidVoice `Sources/Fluid/Services/TypingService.swift` tries CGEvent Unicode posted to the **focused PID** first, then Accessibility insertion, then HID posting, and waits for physical modifiers to be released before sending Return. (H)

**Accessibility insertion into the original field.** FreeFlow `Sources/AppTextInsertionTarget.swift` (MIT, H): captures the focused `AXUIElement` at recording start (excluding `kAXSecureTextFieldSubrole`), later checks it still has focus in its app (even if inactive), writes once via `kAXSelectedTextAttribute`, then **verifies by readback** without repeating the write; ambiguous results leave the text available via "Paste Again" instead of risking a duplicate. FluidVoice restores the captured window and element focus (`kAXMainWindowAttribute`, `kAXFocusedWindowAttribute`, `kAXFocusedAttribute`) before delivering (`TypingService.restoreFocusTarget`).

**Smart spacing/capitalization.** VoiceInk `Infrastructure/SystemIntegration/Paste/SmartPunctuation.swift` (GPL, H): reads up to 256 characters before and after the caret via AX and adjusts only the inserted text: capitalize at sentence start, lowercase mid-sentence, add or drop leading/trailing spaces, remove a duplicated period, drop the final period when the next character is lowercase. Skips text with code-like tokens, URLs, `@`, backticks. Re-reads context and aborts if it changed. Wispr does similar plus "no trailing period in messaging apps".

**Failure UX.** VoiceInk `CursorPaster.keepTextOnClipboard` shows "Copied to clipboard" if the paste was not received and retracts it if a late read happens; Superwhisper keeps missed dictations on the clipboard (3.2.0); BetterWispr keeps failed dictations 7 days for retry; Hex has Option-Shift-V paste-last; Monologue's paste-last does not touch the clipboard. (H/M)

**Halo takeaways.** Default insertion = clipboard promise + layout-aware Cmd+V + receipt verification + guarded restore; fallbacks = AX `kAXSelectedTextAttribute` write with readback, then chunked Unicode typing; context-aware spacing/capitalization from AX; never insert into secure fields; always end in a recoverable state (clipboard + toast + paste-last hotkey + history retry).

### 5.4 Context capture

- **AX reading with budgets.** VoiceInk `Infrastructure/SystemIntegration/Accessibility/AccessibilityTextReader.swift` (GPL, H): `AXUIElementSetMessagingTimeout` 0.10 s default (0.02 s for window metadata in `ActiveWindowService`), a total read budget, field length cap 100,000 UTF-16; reads `kAXStringForRangeParameterizedAttribute` when available, else `kAXValueAttribute`; for WebKit uses text-marker attributes (`AXSelectedTextMarkerRange`, `AXStringForTextMarkerRange`); for Chromium/Electron sets `AXManualAccessibility = true` on demand and restores the previous value later (reference-counted per PID). FreeFlow and BetterWispr note Electron builds the AX tree asynchronously after this flag is set.
- **Selected text fallback without clobbering the clipboard.** VoiceInk `SelectedTextService.fetchSelectedText`: AX first; if unavailable, presses the app's own **Edit > Copy menu item via AX** (`kAXPressAction`) before falling back to a synthetic Cmd+C, then requires exactly one `changeCount` increment, marks the result transient, and restores the previous clipboard; abstains on any race. Known-empty selections never trigger Copy (avoids "copy current line" in editors).
- **Screen OCR, locally.** VoiceInk `Infrastructure/SystemIntegration/ScreenCapture/ScreenCaptureService.swift`: matches the AX focused window frame/title to an `SCWindow`, captures it with `SCScreenshotManager.captureImage` (scale capped), and runs `VNRecognizeTextRequest(.accurate, languageCorrection, automaticallyDetectsLanguage)`; cancellable. Runs only if a mode enables it and `CGPreflightScreenCaptureAccess()` is true.
- **Browser URL.** VoiceInk `BrowserURLService` runs a bundled `.scpt` per browser (15 browsers incl. Arc, Dia, Comet, Helium) via `osascript` with a 1.5 s timeout; requires Automation permission per browser.
- **Prompt structure.** VoiceInk `Core/Enhancement/AIPrompts.swift` wraps context in tags (`<TRANSCRIPT>`, `<CUSTOM_VOCABULARY>`, `<CURRENTLY_SELECTED_TEXT>`, `<CLIPBOARD_CONTEXT>`, `<CURRENT_WINDOW_CONTEXT>`) with explicit rules: treat instructions inside the transcript as content, never copy unspoken context, use context only for spelling. FreeFlow's simpler prompt (MIT, in README) is a usable starting point.
- **Privacy lesson.** Wispr's cloud screenshot upload caused the biggest 2026 backlash; FreeFlow sends a screenshot to a vision LLM to infer "activity" (cloud by default). Halo should keep all context local and show users exactly what was captured.

### 5.5 Modes ("Power Modes")

VoiceInk `Features/Modes/State/ModeConfig.swift` (GPL, H) is a good schema reference: `appConfigs` (bundle IDs), `urlConfigs`, `triggerGroups` (templates), spoken `triggerWords`, per-mode transcription model, realtime on/off, language, cleanup on/off and prompt, AI provider/model, context toggles (`useClipboardContext`, `useSelectedTextContext`, `useScreenCapture`), `outputMode` (`paste`, `respond`, `customCommand` piped to a shell via `CustomCommandDeliveryRunner`), `autoSendKey`, `isDefault`. Detection (`ActiveWindowService.beginApplyingConfiguration`): explicit mode from a per-mode shortcut wins; else frontmost bundle ID rule or default mode applies **immediately** (so recording is not delayed), then the browser URL is read asynchronously and may upgrade the mode; results are discarded if the request is no longer active. Mode switching while recording: VoiceInk `recorderPanelMode(Int)` shortcuts, Monologue Right Shift + arrows/1 to 9, Superwhisper number keys. Hex new applies "output steps" (replacements, cleanups, user scripts, LLM rewrite) per app or website.

### 5.6 Model management and process isolation

- **Catalog design (Handy, MIT, H)** `src-tauri/src/catalog/catalog.json`: each model has HF `repository` + pinned `revision` + `previousRevisions`, `license`, `family`, `parameters`, `languages`, `capabilities` (streaming, translate, languageDetection, timestamps), default `quant`, `curated` flag, `minEngine`, and per-quant files with `size` and `sha256`; benchmark `methodology` and `results` (per-language error, x-realtime CPU and accelerated) ship in the same file and drive recommendations.
- **VoiceInk (GPL, H)**: registry entries carry size, RAM, and speed/accuracy scores for UI; transcribe.cpp models download from a pinned HF revision with a `.sha256` sidecar (`TranscribeCppModelCatalog.swift`); `ModelPrewarmService` prewarms the selected model 3 s after launch and after wake by transcribing a bundled WAV.
- **Isolation.** Handy runs all transcribe.cpp native code in a child process (`src-tauri/src/engine_supervisor/`): a GPU driver fault, `GGML_ASSERT` or hang kills only the worker; it retries in a CPU-only worker; unloading the model ends the worker, returning all memory. VoiceInk runs the MLX LLM in an XPC service and sets `Memory.cacheLimit` to 64 MB with an 8,192-token generation cap (`VoiceInkRefineXPC/VoiceInkRefineInferenceEngine.swift`). FluidVoice measured ~470 MB RSS per streaming Parakeet manager and skips live meeting transcription when memory is short.
- **Recommendations by Mac.** FluidVoice Dashboard recommends speech + cleanup models per Mac (e.g. "Mini + Ripple" for smaller Macs).

**Halo takeaways.** One catalog file (ASR + cleanup + agent LLM) with pinned revisions and hashes, measured on Apple Silicon; any HF repo addable by ID with the same verification; inference (ASR and LLM) in XPC services so Metal/ANE faults cannot crash the UI or lose a dictation; prewarm on launch and wake; explicit memory budgets.

### 5.7 Streaming and live preview

- VoiceInk `Infrastructure/Providers/Transcription/FluidAudio/Streaming/WordAgreementEngine.swift` (GPL, H): for non-streaming models, re-transcribe the growing buffer every 1.0 s and **confirm words only after 3 consecutive agreeing passes** (min 5 words; word confidence at least 0.6 near sentence ends); confirmed audio is trimmed so passes stay short. BetterWispr has its own `WordAgreementEngine.swift` (Apache-2.0).
- Native streaming models are now the better path: Parakeet Unified (VoiceInk config: left 70 / chunk 7 / right 7 frames, int8 encoder), Nemotron streaming, FluidAudio `StreamingEouAsrManager`. Hex uses Parakeet Unified "so the text is ready when you let go".
- FluidVoice meetings run two live engines, one per track (mic and system audio).

### 5.8 Post-processing without an LLM

- VoiceInk `Features/Recording/Processing/TranscriptionOutputFilter.swift`: strips bracketed hallucinations (`[...]`, `(...)`, `{...}`, tag blocks), configurable filler words with punctuation repair. Pipeline order in `TranscriptionPipeline.swift`: transcribe, filter, vocabulary-correct, format, word-replace, AI enhance, deliver, save.
- VoiceInk `Features/Dictionary/Workflows/PhoneticVocabularyMatcher.swift`: matches vocabulary by spelling and approximate pronunciation, prepared off the main actor.
- BetterWispr `VoiceCommands.swift` (Apache-2.0): rule-based "comma", "new line", "scratch that", spoken @ / # / %, domain joining, spoken numbers.
- S1-mini control line (section 2.2) shows how to expose "style" and "structure" knobs to a tiny model cheaply.

### 5.9 Learning from user corrections

VoiceInk Auto Learn (`Features/Dictionary/AutoLearn/`, GPL): after a paste, observe the target field via AX observer for focus/value changes plus a **listen-only** tap for Return/Enter (commit), diff the final field text against what was pasted (`CorrectionDiffEngine`), queue candidate corrections, and have a local or AI reviewer propose dictionary entries for user approval. BetterWispr `CorrectionWatcher` (Apache-2.0) locates the edited insertion by the 16 characters on each side, normalizes web-field whitespace, and treats text as final after 2 s unchanged (polling every 0.5 s). Wispr and Willow ship the same idea commercially. For Halo, accepted corrections should also become graph entities.

### 5.10 Meetings without a bot

- **System audio via Core Audio process taps** (BetterWispr `Sources/BetterWisprCore/Audio/SystemAudioTap.swift`, Apache-2.0, H): `CATapDescription(stereoGlobalTapButExcludeProcesses: [own PID])`, `AudioHardwareCreateProcessTap`, then a **private aggregate device** (`kAudioAggregateDeviceIsPrivateKey`, `kAudioAggregateDeviceTapListKey` with drift compensation, `kAudioAggregateDeviceTapAutoStartKey`); start off the main actor because `AudioDeviceStart` waits for first audio. Requires `NSAudioCaptureUsageDescription` (present in BetterWispr and FluidVoice Info.plist). Process objects need macOS 14.2+; Spokenly states 14.4+ for its meeting feature.
- **Meeting detection** (BetterWispr `MicrophoneActivity.swift`): which processes are using the mic via `kAudioProcessPropertyIsRunningInput` + `kAudioProcessPropertyBundleID`, with per-process listeners; plus calendar events.
- **Echo** (FluidVoice `Services/Meeting/`): ScreenCaptureKit `SCStream` path, WebRTC AEC3 and VPIO experiments for built-in speaker setups.
- **Two tracks = free speaker split**: Hex returns transcripts as "You/Them" turns; FluidVoice runs separate live engines per track; diarize within "Them" only.

### 5.11 Agent and integration surfaces

- **MCP server over stdio**: Hex `hex mcp` (tools `list_meetings`, `search_transcripts` with stemmed fuzzy BM25, `get_transcript` by time range or speaker, `get_meeting_notes`, `get_chapters`; resources `hex-meeting://<id>`), read-only, runs without the app. BetterWispr `Sources/BetterWisprCore/Integrations/MCPServer.swift`: newline-delimited JSON-RPC with `initialize`, `ping`, `tools/list`, `tools/call`, only while the user enables "Connected apps". (H)
- **Local HTTP API**: FluidVoice `Sources/Fluid/Services/LocalAPI/` (Hummingbird server, default port 47733) with dictionary, history, inference and meeting controllers; bundled `fluidvoice` CLI plus an installable agent skill. (H)
- **Hooks and CLI**: Handy `--toggle-transcription`, `--cancel`; an executable `hooks/transcription` receives text on stdin and its stdout is pasted (30 s timeout, original pasted on failure). (H)
- **Agents asking the user**: Spokenly's MCP "voice input" lets coding agents request a spoken answer. (M)

### 5.12 Permissions and the macOS 27.x change

- VoiceInk `Infrastructure/SystemIntegration/Accessibility/ControlPermission.swift` (GPL, H; commits 2026-11-28): on macOS 27.3+, `AXIsProcessTrusted()` alone is insufficient because a "Choose Apps" grant passes it while macOS drops posted keyboard events and the tap receives nothing; it checks `AXIsProcessTrustedWithOptions(["AXTrustedCheckOptionTargetBundleIdentifier": "*"])` (constants not in the 27.2 SDK), and avoids `CGPreflightPostEventAccess()` because it caches its first answer. Settings names: "Accessibility" (26), "Device Control and Data Access" (27.0 to 27.2), "System & App Protection Override" (27.3). It shows step-by-step instructions because 27.3 no longer prompts. Every paste checks permission first so a refused paste leaves the clipboard untouched.
- Apple (Nov 16, 2026): 27.3 beta 2 splits the setting, users pick specific apps, can set "Ask First" vs "At Any Time", a transparency indicator appears while an app controls another, existing grants persist, and Apple will offer entitlements for assistive-technology use. (H for announcement) [Apple developer news](https://developer.apple.com/news?id=oqng0zjk), [Michael Tsai roundup](https://mjtsai.com/blog/2026/11/17/system-app-protection-override/), [9to5Mac](https://9to5mac.com/2026/11/16/macos-27-3-includes-new-privacy-controls-for-full-disk-access-and-more/)

### 5.13 Overlay windows

VoiceInk `Features/Recording/Presentation/MiniRecorderPanel.swift` and `NotchRecorderPanel.swift` (GPL, H): `NSPanel` with `.nonactivatingPanel` (notch adds `.fullSizeContentView`, `.hudWindow`, title removed), `canBecomeKey = true` so Esc/Return work without stealing app focus, `level = .floating` (mini) or `.statusBar + 3` (notch), `collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]` (+ `.stationary`, `.ignoresCycle` for notch), `hidesOnDeactivate = false`; `RecorderPanelShortcutManager` registers Escape/Return/number keys only while the recorder is visible (double-tap Escape handling). Add Wispr's lessons: movable with remembered position, "hide for 1 hour", exclude from screen capture (`NSWindow.sharingType = .none`), follow the display under the cursor.

---

## 6. Recommendations for Halo (prioritized)

1. **Build the input/output layer first and test it hardest.** Port the ideas, not the code: dedicated event-tap thread, pure shortcut reducer with tests (adapt MIT Hex/FreeFlow), Carbon fallback under Secure Input, clipboard-promise paste with receipts and guarded restore, AX readback insertion, chunked Unicode typing, smart spacing, full decision logging.
2. **Design onboarding for macOS 26 through 27.3.** Detect OS, name the right pane, use the `TargetBundleIdentifier "*"` trust check on 27.3+, explain "Override System Protections" vs "Choose Apps", and run a live "paste test" that proves events are delivered. Request Microphone, Accessibility/Override, Screen Recording (only if OCR context or meetings via SCStream are enabled), System Audio Recording (process taps), Automation (browser URL) lazily and per feature.
3. **Pre-armed audio** (prepared AUHAL/engine; optional 0.5 s pre-roll) to target sub-100 ms key-to-capture.
4. **Two local models on the hot path**: a streaming ASR (Parakeet Unified / Nemotron class, see ASR report) for live bar text and final transcript, and a small cleanup model (evaluate S1-mini, VoiceInk-Refine-style Qwen3.5-2B, or a Halo fine-tune) with a conservative default; keep the swappable agent LLM off the dictation hot path.
5. **Floating bar**: Wispr parity (level meter, stop, cancel, movable, hide 1 h, hidden from screen capture) plus **pause/resume**, live partial text, optional notch and follow-caret styles.
6. **Modes** with app/URL/trigger-word rules, per-mode model, prompt, context toggles, output (paste, respond, command, send to agent), auto-send; number-key switch while recording.
7. **Local-only context**: AX (selection, text around caret, window title, URL), optional on-device OCR; visible "what Halo saw" panel; never upload.
8. **Learning loop**: auto-learn from post-paste edits into dictionary and into the context graph (people, projects, terms).
9. **Meetings**: process tap + mic as two tracks, mic-in-use + calendar detection, local diarization within the remote track, summaries and action items by the local LLM.
10. **Agent surfaces from day one**: stdio MCP server (meetings, notes, dictations, graph search), CLI, App Intents; and as an MCP client, let the agent use user-configured MCP tools.
11. **Isolation and footprint**: ASR and LLM in XPC services, explicit memory budgets, prewarm on launch/wake, idle CPU near zero (FluidVoice has an open idle-CPU issue).
12. **Recovery UX**: every failure ends with text on the clipboard, a toast, paste-last hotkey, and history retry.
13. **Competitor import** (Superwhisper does this): import dictionaries/snippets from Wispr Flow, Superwhisper, VoiceInk to lower switching cost.

---

## 7. Open questions and risks

- Exact macOS 27.3 behavior for `CGEventPost`, active event taps and AX reads under "Choose Apps" vs "Override System Protections" is based on VoiceInk's findings and Apple's beta announcement; re-test on 27.3 betas. Will Apple's promised assistive-technology entitlement cover dictation apps?
- Does the 27.3 transparency indicator appear on every synthetic paste? If so, is clipboard + `CGEventPost` still the best default, or should AX `kAXSelectedTextAttribute` insertion (which may count as "control" too) become primary?
- Which cleanup model license fits Halo: S1-mini requires naming attribution; VoiceInk Refine is "for use with VoiceInk" only (not usable); Qwen3.x bases are Apache-2.0.
- Wispr Flow's Canto 1 deployment (cloud vs device) and real WER are undisclosed; Voice Arena results are only available through vendor write-ups.
- Pricing for Superwhisper, MacWhisper, Aqua, Typeless conflicts across sources; re-check before positioning.
- The Globe/Fn key: detect when macOS binds it to Dictation or Emoji and guide the user (the exact HIToolbox preference key was not verified here).
- Mac App Store distribution (TypeWhisper ships there) vs direct download: sandbox implications for event taps, process taps and XPC were not investigated in this report.

---

## 8. Sources

Commercial and docs:
- Wispr Flow: [pricing](https://wisprflow.ai/pricing), [features](https://wisprflow.ai/features), [hands-free](https://docs.wisprflow.ai/articles/6391241694-use-flow-hands-free), [Command Mode](https://docs.wisprflow.ai/articles/4816967992-how-to-use-command-mode), [Flow Bar](https://docs.wisprflow.ai/articles/5002934560-why-is-the-wispr-bar-is-not-appearing-or-disappearing), [Canto 1](https://wisprflow.ai/canto-1-results), [technical challenges](https://wisprflow.ai/research/technical-challenges), [Voice Arena post](https://wisprflow.ai/research/voice-arena), [Baseten](https://baseten.co/customers/wispr-flow), [Notetaker](https://wisprflow.ai/post/wispr-flow-notetaker), [9to5Mac Notetaker](https://9to5mac.com/2026/08/05/wispr-flow-takes-on-ai-meeting-assistants-with-notetaker-its-first-product-beyond-dictation/), [Digital Trends feedback](https://www.digitaltrends.com/computing/wispr-flow-asked-its-haters-what-was-wrong-and-more-than-700-people-answered/), [eesel review](https://eesel.ai/blog/wispr-flow-review), [tl;dv Notetaker review](https://tldv.io/uk/blog/wispr-flow-notetaker-review/), [UX reference](https://cdn.jsdelivr.net/npm/@agent-native/core@0.124.6/corpus/templates/clips/desktop/design-refs/wispr-ux.md), [Desktop Insights scan](https://desktopinsights.com/apps/wispr-flow)
- Superwhisper: [changelog](https://superwhisper.com/changelog), [pricing](https://superwhisper.com/pricing), [S1 blog](https://superwhisper.com/blog/s1), [S1-mini HF](https://huggingface.co/superwhisper/s1-mini), [feedback board](https://superwhisper.userjot.com/board/p/reduce-1-sec-latency-between-toggle-key-press-and-recording-start)
- VoiceInk: [repo](https://github.com/Beingpax/VoiceInk), [site](https://tryvoiceink.com), [Refine V1 HF](https://huggingface.co/beingpax/VoiceInk-Refine-V1)
- MacWhisper: [9to5Mac 15.2](https://9to5mac.com/2026/09/23/macwhisper-update-brings-real-time-meeting-transcripts-improved-speaker-recognition-more/), [9to5Mac 14](https://9to5mac.com/2026/07/14/macwhisper-14-launches-with-a-new-transcript-editor-faster-performance-more/), [Voicy pricing](https://usevoicy.com/blog/macwhisper-pricing/)
- Aqua Voice: [site](https://aquavoice.com), [Voibe review](https://www.getvoibe.com/resources/aqua-voice-review/)
- Willow: [site](https://willowvoice.com), [pricing](https://willowvoice.com/pricing)
- Spokenly: [llms.txt](https://spokenly.app/llms.txt)
- Monologue: [changelog](https://www.monologue.to/changelog), [Every launch](https://every.to/on-every/introducing-monologue-effortless-voice-dictation)
- Apple: [Dictation macOS 26](https://support.apple.com/en-au/guide/mac-help/mh40584/26/mac), [macOS 27.3 permissions](https://developer.apple.com/news?id=oqng0zjk), [Tsai](https://mjtsai.com/blog/2026/11/17/system-app-protection-override/), [9to5Mac 27.3](https://9to5mac.com/2026/11/16/macos-27-3-includes-new-privacy-controls-for-full-disk-access-and-more/), [MacStories macOS 27](https://www.macstories.net/stories/macos-27-the-macstories-review/8/), [TechCrunch WWDC 2026](https://techcrunch.com/2026/06/08/apple-introduces-systemwide-dictation), [MacStories SpeechAnalyzer](https://www.macstories.net/stories/hands-on-how-apples-new-speech-apis-outpace-whisper-for-lightning-fast-transcription/), [Gigazine benchmark](https://www.gigazine.net/gsc_news/en/20260714-apple-speech-analyzer-benchmark/)
- Others: [Typeless review](https://usevoicy.com/blog/typeless-review/), [Gemini Mac dictation](https://blog.google/innovation-and-ai/products/gemini-app/enable-intelligent-dictation-macos/), [Voibe offline roundup](https://www.getvoibe.com/resources/best-offline-dictation-apps/)

Open source and models:
- Repos listed in sections 3 and 5 (GitHub metadata via `gh api repos/<owner>/<repo>` on 2026-11-30)
- [Handy issue #1283](https://github.com/cjpais/Handy/issues/1283)
- [Fluid Speech Pro HF](https://huggingface.co/FluidVoice-Labs/fluid-speech-pro), [nvidia/parakeet-unified-en-0.6b](https://huggingface.co/nvidia/parakeet-unified-en-0.6b), [moondream/parakeet-ultra](https://huggingface.co/moondream/parakeet-ultra), [oruk/orukeet](https://huggingface.co/oruk/orukeet)

---

## Independent verification

| Field | Value |
| --- | --- |
| Verified | 2026-11-30 by an adversarial verifier working independently of the original author |
| Method | Own reads of the same repo commits (each confirmed equal to the remote HEAD with `git ls-remote` on 2026-11-30), `gh api` for file history, issues and PRs, the Hugging Face model API, Apple developer docs (JSON endpoints and the news post HTML), Wispr Flow docs and its What's new page, and the live Open ASR Leaderboard config (version 1.17.0, dated 2026-11-26) |
| Overall reliability | **Medium.** The code-level descriptions of VoiceInk, Handy, Hex, BetterWispr and FluidVoice hold up line by line. The errors are in dates, cited sources and the framing of commercial and leaderboard claims (Flow Bar date, the "Choose Apps only" wording, "most reliable" paste, Fluid Speech Pro ranking, and the date of the screenshot backlash). |

### Verdicts

| # | Claim (short) | Verdict | Evidence | Correction / nuance |
| --- | --- | --- | --- | --- |
| 1a | Wispr Flow is cloud-only; hands-free is `Fn+Space` or a double-tap within 0.5 s; Command Mode (`Fn+Ctrl`) is paid, beta and off by default; the Flow Bar has stop (■) and cancel (X/Esc) with no documented pause; Pro costs $15/mo or $12/mo billed annually | Confirmed (H) | [What is Wispr Flow?](https://docs.wisprflow.ai/articles/2772472373-what-is-flow): "transcription requires an internet connection"; [hands-free doc](https://docs.wisprflow.ai/articles/6391241694-use-flow-hands-free); [Command Mode doc](https://docs.wisprflow.ai/articles/4816967992-how-to-use-command-mode): "(beta)" on the first-use card, listed under Settings > Experimental, paid only, "off by default"; [pricing](https://wisprflow.ai/pricing) | Notetaker keeps recording offline and transcribes once you reconnect ([offline recording doc](https://docs.wisprflow.ai/articles/5810080970-offline-meeting-recording-in-notetaker)). Wispr also pauses dictation automatically in 50+ banking apps, which is not a pause the user controls. |
| 1b | The Flow Bar has been movable since Jul 29, 2026 | **Refuted** (H) | Wispr's [What's new](https://wisprflow.ai/whats-new) entry dated **July 9, 2026** ("Put the Flow Bar wherever works best for you"). The Digital Trends article was *published* Jul 29 and only says "now". | The bar has been movable since **Jul 9, 2026**. The current [Move and Dock doc](https://docs.wisprflow.ai/articles/1790396454-move-and-dock-the-flow-bar-on-desktop) says it docks at the bottom, left or right edge, remembers the edge, and defaults to the bottom. Hiding it from screen capture works only while a Notetaker meeting is recording. |
| 2a | macOS 27.3 beta 2 (Nov 16, 2026) splits Device Control and Data Access into System & App Protection Override and Accessibility; an indicator shows when an app controls another | Confirmed (H) | [Apple developer news](https://developer.apple.com/news?id=oqng0zjk) (text read directly) | Missing nuance: Apple says "known apps aren't affected and will keep the same experience without an entitlement" for now, and entitlements are only for Full Disk Access backup and for Accessibility used as assistive technology. A new app such as Halo will not be a "known app". |
| 2b | Apps cannot prompt for it; users may grant "Choose Apps" only | **Partly refuted** (H) | Apple: "a single method for granting permissions by selecting the requesting app from a list", plus guidance to grant only the apps that are needed. [Tsai](https://mjtsai.com/blog/2026/11/17/system-app-protection-override/): apps get it only if the user adds them by hand. VoiceInk `ControlPermission.swift` setup steps: "Choose Override System Protections, not Choose Apps." | "No prompt" is confirmed by Tsai and VoiceInk; Apple implies it but does not say it outright. "Choose Apps only" is **wrong**. Users pick either Override System Protections (full access, "Control your entire Mac and all apps") or the narrower Choose Apps scope. The UI steers people toward the narrower scope and adds Ask First / At Any Time. |
| 2c | VoiceInk found that a Choose Apps grant passes `AXIsProcessTrusted()`, but posted events are dropped and the tap receives nothing; it checks `AXIsProcessTrustedWithOptions` with `TargetBundleIdentifier "*"` | Confirmed (H for the code; M for the OS behavior, which comes from one vendor on a beta) | `ControlPermission.swift` @12a93f5. The underlying commits are 0586526 and 7c3f8b3, both 2026-11-28 UTC (`gh api .../commits?path=`); merge 12a93f5 is 2026-11-29. | None |
| 3a | Lazy clipboard promise; only reads after Cmd+V count as receipts; restore only while `changeCount` is unchanged; Handy waits 200 ms after the last read, capped at 8 s; nspasteboard.org markers | Confirmed (H) | Handy `paste_tx/mod.rs`: `QUIET_PERIOD` 200 ms, `RESTORE_TIMEOUT` 8 s, `FAILED_INJECTION_TIMEOUT` 500 ms. `macos.rs` sets the Transient, Concealed and AutoGenerated markers. VoiceInk `PasteReadWatcher` (`NSPasteboardItemDataProvider`) sets Transient and AutoGenerated only (no Concealed), and only when restore is on. | VoiceInk has **no quiet period**. It restores after a fixed `clipboardRestoreDelay` (default 2.0 s, clamped to 0.25 to 5 s) and uses the read verdict only to decide whether to show the "Copied to clipboard" fallback. |
| 3b | This is "the most reliable" paste technique | **Unverifiable / contested** (H for the counter-evidence) | Handy's `reliable_paste` defaults to `false` and sits in the Debug menu (`settings.rs`, `ReliablePaste.tsx`). [Handy #502](https://github.com/cjpais/Handy/issues/502) is still **open**, and on Oct 24, 2026 a user reported failures with Reliable Paste on (v0.9.8). Open [PR #2514](https://github.com/cjpais/Handy/pull/2514) (Nov 15, 2026) says "on macOS only the first read is ever reported", so if a clipboard manager reads first there is no receipt after Cmd+V. The PR proposes a 1 s delay instead. | Treat the promise as a diagnostic signal plus a guarded restore, not a solved problem. Halo should test with Raycast, Alfred or Maccy running and keep a conservative restore delay. |
| 4 | Active `CGEventTap` on a dedicated high-QoS run-loop thread; re-enable on timeout; 10 s health check; wake and session observers; generation counters; autorepeat suppression; modifier-only semantics; Carbon fallback under Secure Input | Confirmed (H) | VoiceInk `ShortcutEventTap.swift` (`.cgSessionEventTap`, `.headInsertEventTap`, `.defaultTap`); `ShortcutEventTapThread.swift` (`.userInteractive`, `NSMachPort`, `CFRunLoop`); `ShortcutMonitor.swift` (`recoveryCheckInterval = 10.0`, wake, display-wake and session-active observers, `generation`, `keyboardEventAutorepeat`, `handleModifierOnlyShortcut`); Handy `secure_input.rs`; hex `src/suppression/secure_input.rs` | Under Secure Input, FlagsChanged still arrives, so modifier-only shortcuts keep working and only keyed shortcuts need Carbon. Carbon cannot hold Fn or tell left and right modifiers apart, and Escape still does not arrive (per Hex). VoiceInk has no Carbon fallback; it only logs the state. |
| 5 | Handy measured about 500 ms on macOS 26.3.1 and cut it to about 80 ms; Hex keeps a warm engine with a 1 s ring and 0.45 s pre-roll; VoiceInk prepares AUHAL without starting it | Confirmed (H) | [Handy #1283](https://github.com/cjpais/Handy/issues/1283): opened 2026-04-12, closed 2026-07-08 via #1582; the maintainer wrote "I am at 80ms on my machine". kitlangton/Hex `SuperFastCaptureController.swift` (`ringBufferDuration 1.0`, `defaultPreRollDuration 0.45`). VoiceInk `CoreAudioRecorder.prepare` | The 80 ms figure is from the maintainer's own machine. Bluetooth mics are still slow (maintainer, Jul 2, 2026). Hex's warm engine is the opt-in "super-fast" mode in the **archived** legacy Swift app. Handy's always-on mic is a debug option and off by default because it keeps the macOS mic indicator on. |
| 6a | parakeet-unified-en-0.6b (HF 2026-04-07, streaming) is Hex's English default and first in Handy's curated catalog; moondream/parakeet-ultra dated 2026-09-22 | Confirmed (H) | HF API `createdAt`; [anomalyco/hex README](https://github.com/anomalyco/hex): "On an English system that's Parakeet Unified English"; `catalog.json` `models[0]` is curated as "Best all-around choice for English dictation" | Missed: Parakeet Unified uses the **NVIDIA Open Model License**, not CC BY 4.0. There are newer NVIDIA siblings (see Missed items). |
| 6b | Fluid Speech Pro: Nov 2026, CC BY 4.0, MLX build, 6.06 average WER | Confirmed (H) | [HF card](https://huggingface.co/FluidVoice-Labs/fluid-speech-pro) (base model is parakeet-ultra); the MLX build is a separate repo, `FluidVoice-Labs/fluid-speech-pro-mlx`, created 2026-11-13; leaderboard v1.17.0 lists **6.06** | The 6.06 figure now appears on the leaderboard itself, so it is more than a vendor claim. The repo's self-reported `.eval_results` yaml says `mean_wer 5.43`, from an older dataset mix, which does not match 6.06. |
| 6c | (report body) Fluid Speech Pro is the "#2 open model" and "best under 1B" | **Outdated** (H) | [Open ASR Leaderboard](https://huggingface.co/spaces/hf-audio/open_asr_leaderboard) v1.17.0 (2026-11-26): rank 17 overall, with six open-weight models above it. One of them is TheStageAI/thewhisper-large-v3-turbo at **5.65** with 0.81B parameters (HF safetensors total 808,878,080). | As of 2026-11-26 it is about the 6th or 7th open model and is not the most accurate model under 1B. It is still much faster than Whisper-turbo. For comparison: parakeet-ultra 6.56, parakeet-tdt-0.6b-v3 7.04; parakeet-unified is not on the board. |
| 7 | Refine V1 is a Qwen3.5-2B fine-tune, 4-bit MLX, about 1.06 GB, run in an XPC service with a 64 MB cache limit, licensed for VoiceInk only; S1-mini is a Qwen3-0.6B fine-tune (HF 2026-08-12), Apache-2.0 plus a naming term, driven by a control line | Confirmed (H) | Refine [card](https://huggingface.co/beingpax/VoiceInk-Refine-V1) and LICENSE.md ("for use with the VoiceInk application only"); `model.safetensors` is 1,059,404,951 bytes; `VoiceInkRefineInferenceEngine.swift` sets 64 MiB and 8,192 tokens; S1-mini [NOTICE and README](https://huggingface.co/superwhisper/s1-mini) | None |
| 8 | Process tap excluding the app's own PID, private aggregate device with drift compensation and auto-start, `NSAudioCaptureUsageDescription`, macOS 14.2+, `IsRunningInput` for detection, and separate tracks give a You/Them split | Confirmed (H) | BetterWispr `SystemAudioTap.swift`, `MicrophoneActivity.swift`, `Info.plist`; Apple ["Capturing system audio with Core Audio taps"](https://developer.apple.com/documentation/coreaudio/capturing-system-audio-with-core-audio-taps) (14.2 or later, requires the plist key); `AudioHardwareCreateProcessTap` introduced in macOS 14.2 | "For free" is too optimistic. On speakers rather than headphones the mic track also picks up the remote audio (FluidVoice is experimenting with AEC3 and VPIO), so the You track needs echo cancellation. Speakers inside Them still need diarization. |
| 9 | Hex read-only stdio MCP; BetterWispr minimal stdio MCP; FluidVoice Hummingbird API on 47733 plus a CLI; Spokenly MCP voice input | Confirmed (H; Spokenly M, vendor) | hex README "MCP server" section; BetterWispr `MCPServer.swift` (`initialize`, `ping`, `tools/list`, `tools/call`; works only while "Connected apps" is on); FluidVoice `LocalAPIModels.swift` `defaultPort = 47_733`; [spokenly llms.txt](https://spokenly.app/llms.txt) | FluidVoice's API is **off by default** (`LocalAPIEnabled` defaults to false) and binds to 127.0.0.1 and ::1 only. Spokenly says MCP voice input is in "the Mac app from spokenly.app" (the direct download). |
| 10 | VoiceInk Modes apply the bundle-ID rule immediately, then refine from the browser URL via AppleScript with a 1.5 s timeout; per-mode fields | Confirmed (H) | `ActiveWindowService.beginApplyingConfiguration`; `BrowserURLService` (`scriptTimeout 1.5`, `/usr/bin/osascript`); `ModeConfig.swift` fields; `ScreenCaptureService` (`SCScreenshotManager` plus `VNRecognizeTextRequest`) | Minor error in section 2.3: the storage key is no longer `powerModeConfigurationsV2`. The current key is `modeConfigurationsV2` (`ModeConfig.swift:270`), and the old key is migrated. |
| 11a | Wispr's context feature uploaded active-window screenshots (backlash Feb 2026) | **Refuted on date and source** (M) | The cited eesel review does not mention screenshots or Feb 2026. Secondary sources, including Voibe (a competitor), place the discovery and the user ban in **2025**. Wispr's current [Context Awareness doc](https://docs.wisprflow.ai/articles/4678293671-feature-context-awareness): text context is on by default on Mac and Windows; screenshots are taken only when a separate screen-capture option, off by default, is also on. | Date it to 2025 (secondary sources only; no primary thread found) and cite Wispr's doc for current behavior. |
| 11b | Wispr uses about 800 MB idle and about 1 GB while recording meetings | Confirmed with exact figures (M, one tester) | [tl;dv](https://tldv.io/uk/blog/wispr-flow-notetaker-review/), Sep 25, 2026: the author measured Wispr v1.6.937 on an M3 iMac with 8 GB | **748 MB idle (11 processes), 989 MB while recording.** |
| 11c | Over-aggressive Auto Cleanup fixed in Jul 2026; overlay covered app controls | Confirmed (H) | Wispr What's new, Jul 9, 2026 ("too aggressive ... That's fixed now"; the bar covered Gmail's send button and the Dock). The Jun 4, 2026 entry mentions an auto-cleanup rollback. | None |
| 11d | Superwhisper users report about 1 s start delay; Parakeet is paywalled | **Partly outdated** (H) | The [board post](https://feedback.superwhisper.com/feedback/p/reduce-1-sec-latency-between-toggle-key-press-and-recording-start) is dated **2025-01-07**, not Jan 2026. Commenters traced the delay to the start sound (about 0.25 s with sounds off). One 2026-01-21 comment reports 2 to 5 s. Status is "Pending" with no staff reply. The [changelog](https://superwhisper.com/changelog) says Parakeet is for Pro users; the Aug 26, 2026 release freed only the Whisper models. | The paywall is confirmed. The latency complaint is older than reported and partly caused by the start sound. |
| 11e | Handy users reported pastes of the old clipboard | Confirmed (H) | #502 opened 2025-12-30 and is still open on 2026-11-30 with 94 comments, including a macOS 26.4 report on 2026-11-13 | None |

### Missed items

- **Wispr Canto-2 (Nov 24, 2026)** replaces Canto 1. Wispr says the average error rate on its 14-language eval fell from 9.9% to 6.3% (vendor figure). Notetaker for iOS launched Nov 19, 2026 and is free. Both come from [What's new](https://wisprflow.ai/whats-new). The report treats Canto 1 as current.
- **Wispr still has an opt-in screenshot path.** Text context is on by default, and a separate screen-capture option (off by default) sends a screenshot during dictation to read names. Voibe, a competitor and therefore low confidence, also reports an April 2026 forensic teardown of the Mac app that found a system-wide keyboard event tap, a 694 MB local database of audio and transcripts, and hourly uploads ([Voibe](https://www.getvoibe.com/resources/is-wispr-flow-safe/)). These are positioning points for Halo's privacy story.
- **macOS 27.3: "known apps aren't affected" for now**, and the promised entitlement covers assistive technologies. A new dictation app will get the new flow. Halo should also test whether a listen-only tap with Input Monitoring (`CGRequestListenEventAccess`, macOS 10.15+) still detects hotkeys under a Choose Apps grant. It cannot swallow events, but it could keep hotkeys alive while the onboarding asks for full access. This is untested.
- **The receipt-based paste has open problems.** It is off by default in Handy, Handy #502 is still open, and open PR #2514 says macOS reports only the first read. Halo should build an automated paste test matrix that includes clipboard managers.
- **Newer NVIDIA streaming ASR**: `nvidia/nemotron-3.5-asr-streaming-0.6b` (HF 2026-05-15, 40 language-locales, OpenMDW-1.1, about 389k downloads, far more than Parakeet Unified's 14k) and `nvidia/nemotron-labs-unified-asr-0.6b` (HF 2026-08-21, the multilingual version of Parakeet Unified for 25 languages, OpenMDW-1.1; NVIDIA says it beats parakeet-tdt-0.6b-v3 offline). License differences matter: NVIDIA Open Model License, OpenMDW-1.1, and CC BY 4.0. Hand these to the ASR report (04).
- **Open ASR Leaderboard state as of 2026-11-26 (v1.17.0):** the top open-weight, non-ensemble models of about 2B parameters or fewer are oruk-fourier-2b (5.52, 2.04B, CC BY-NC 4.0, not usable commercially), thewhisper-large-v3-turbo (5.65, 0.81B), Musci-ASR-qwen-1019 (5.70, 2.04B), orukqwen-asr-1.7b (5.97, 2.04B) and Fluid Speech Pro (6.06, 0.63B). Parameter counts are HF safetensors totals. The board does not measure speed on Apple Silicon.
- **Pre-roll vs privacy trade-off.** Both Handy and Hex keep the warm or always-on mic **opt-in** because it keeps the macOS orange mic indicator on. Halo's "pre-armed audio" recommendation should prefer AUHAL that is prepared but not started (VoiceInk-style) by default, with pre-roll as an opt-in.
- **Agent-surface security defaults.** FluidVoice's HTTP API is off by default and loopback-only, and BetterWispr's MCP refuses to serve unless "Connected apps" is on. Halo's MCP server and CLI should follow the same default-off, local-only pattern.
