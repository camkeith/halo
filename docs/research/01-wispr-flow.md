# 01: Wispr Flow complete feature inventory (as of 2026-11-30)

Research for **Halo** (native macOS dictation + meetings + local LLM agent + adaptive context graph, fully offline).

- **Researched:** 2026-11-30 (the most recent Wispr release note seen is dated 2026-11-27).
- **Subject:** Wispr Flow by Wispr AI (wisprflow.ai). Desktop (macOS first, Windows noted), plus desktop-relevant iOS and Android behavior.
- **Method:** I downloaded and read all 153 public Help Center articles at docs.wisprflow.ai (8 collections), plus the official "What's new" page (entries from 2026-02 to 2026-11-27), the pricing, features, data-controls, privacy and research pages, 16 archived changelog entries from 2024 to 2026 (via the Wayback Machine, because the old roadmap.wisprflow.ai changelog now redirects), funding coverage, an independent forensic write-up, Hacker News threads (via the Algolia API) and review sites.
- **Confidence legend:** **H** = stated in official Wispr docs or release notes (so it is the vendor's description, not independently tested); **M** = official but inconsistent across pages, or a credible third-party source; **L** = anecdotal, competitor-authored, or inferred. "Marketing" marks vendor claims I could not verify.
- **Source keys** such as [H-shortcuts] are listed in full in section 13. Help Center content was read on 2026-11-30. Help articles have no visible publish dates, so "current" means current as of that day.
- **Caveat:** Wispr's own pages contradict each other in several places (data storage, HIPAA plus Notetaker, local audio retention, Notetaker language count, Canto launch date). I list the contradictions in section 12 rather than resolving them silently.

---

## 0. TL;DR for Halo design decisions

1. **Wispr Flow is cloud-only for transcription and AI formatting.** "Transcription always occurs on the cloud" [DC]. "Transcription requires an internet connection" [H-what]. When offline, desktop saves the audio and offers to retry later [H-handsfree]. No mode does on-device ASR. (H)
2. **Wispr now runs its own ASR model.** Canto went live for everyone on 2026-09-17, and Canto-2 started rolling out on 2026-11-24 (Americas first) [WN][CANTO][CANTO2]. Before Canto, Flow "ran several speech recognizers on each dictation and used the best result" [CANTO1]. An LLM formatting pass runs on top, and some of it uses third-party providers under zero-data-retention agreements [DC]. (H)
3. **Their latency budget is under 700 ms** from end of speech to text on screen, covering ASR, formatting, OS and network. Internal targets are about 200 ms for ASR, 200 ms for the LLM and 200 ms for the network [TECH][CANTO1]. Since Canto, dictations slower than 1 s are down 54% on desktop (vendor metric) [CANTO1]. This is the bar Halo's local pipeline has to meet or beat. (H, vendor claim)
4. **The core interaction model** is hold-to-talk (Fn on Mac), a hands-free toggle (Fn+Space, or double-tap Fn), Esc to cancel, a floating "Flow Bar" pill with resting, recording and processing states, and **text insertion through the clipboard plus a synthetic paste, after which the previous clipboard is restored** [H-first][H-handsfree][H-bar]. (H)
5. **The editing pipeline** has Auto Cleanup levels (None, Light (default), Medium), backtracking ("actually", "scratch that"), spoken punctuation, automatic lists and paragraphs, per-app-category Styles (Formal, Casual, Very casual, Excited), context-aware casing and spacing read through the macOS Accessibility API, a dictionary with corrections and auto-learning, and voice snippets [H-format][H-cleanup][H-styles][H-context][H-dict][H-snip]. (H)
6. **Selection-based AI editing is split across two features.** Command Mode (Fn+Ctrl, paid only, experimental, off by default) edits a selection or drafts text from a spoken instruction. Transforms (Opt+1 Polish, Opt+2 Prompt Engineer, plus up to 8 custom prompts) applies saved rewrites to selected text [H-command][H-transforms]. (H)
7. **Meetings shipped in 2026 as "Notetaker":** Mac on 2026-08-05, Windows on 2026-09-15, iOS on 2026-11-19. It records system audio plus the mic with no bot, shows a live transcript, writes summaries (TL;DR, Next Steps with owners, Decisions Made), supports "Ask Wispr" chat across meetings, Markdown "skills", "Wispr Memory", Gmail draft and send, and a remote **MCP server** that exposes meetings (not dictations) to Claude, ChatGPT, Gemini and Cursor [WN][H-summary][H-ask][H-mcp]. Meeting transcripts are always stored in Wispr's cloud, with no opt-out [H-data]. (H)
8. **The biggest openings for Halo** are offline and on-device processing (privacy is Wispr's most repeated criticism; see section 11), no word caps or session caps, a swappable LLM, an agent that can *use* tools rather than only expose data over MCP, a real knowledge graph (Wispr's "Memory" covers stated preferences only), a lightweight native app (Wispr's desktop app is reported to be Electron with a Swift helper [WU], M), and dynamic snippets (Wispr's snippets are static text [H-snip]).

---

## 1. Product overview and architecture facts

| Item | Detail | Conf. | Source |
|---|---|---|---|
| Company | Wispr AI, founded 2021 by Tanay Kothari (CEO) and Sahaj Garg (CTO). It started out building a wearable and pivoted to Flow in 2024. | M | [WIKI] |
| Products | "Wispr Flow Dictation" and "Wispr Flow Notetaker", sold together in one subscription | H | [HOME][PR] |
| Platforms | Mac (macOS 12+, Apple Silicon or Intel), Windows 10/11 x64 (no ARM), iPhone (iOS 18.3+, keyboard extension), Android 13+ (floating bubble). No Linux, iPad, Chromebook, VM or remote-desktop install. | H | [H-req] |
| Desktop tech | Reported as an **Electron app with a Swift helper**, built with Xcode 26.0.1 and observed at v1.4.752 (2026-04-03). It uses a system-wide **CGEventTap** for hotkeys and streams Opus audio over gRPC to a Baseten inference endpoint. Telemetry goes to PostHog, Sentry, Segment and Datadog. | M (one independent forensic write-up based on logs, strings and the local DB, without network interception) | [WU] |
| ASR | Canto (in-house; post-trained with SFT plus GRPO reinforcement learning, starting from a model pretrained on "millions of hours"), live for everyone from 2026-09-17. Canto-2 (about 10x Canto-1's scale) rolling out from 2026-11-24. Dictionary terms are passed in as context. | H (vendor) | [CANTO][CANTO2][WN] |
| Pre-Canto ASR | Several third-party recognizers ran in parallel and the best result was kept. This was dropped after Canto because waiting for the slowest recognizer added latency. | H | [CANTO1] |
| LLM layer | "Personalized LLMs with token level formatting control". Some third-party AI providers run under ZDR agreements; Notetaker "briefs" use providers without ZDR, though not for training. | H | [TECH][DC] |
| Data location | Processed and stored in the United States. No on-prem option, no customer-managed keys. Encrypted in transit and at rest, but not end-to-end encrypted. | H | [H-security] |
| Scale claims | 1B words per month (Sep 2025) [TECH]; more than 60B words written in total (Aug 2026) [SERIESB] | Marketing | |
| Funding | $30M Series A (2025-06), $25M extension (2025-11, $81M total), **$280M Series B at a $2B valuation, led by Menlo, announced 2026-08-17** | H | [SERIESB][TC-B][WIKI] |
| Version numbers seen | Desktop 1.4.661 (2026-03), 1.5.x (2026-04 to 06), 1.6.x (2026-07 to 11; 1.6.1324 is the latest referenced). iOS 2.0.5 (2026-11). Android 2.3.2 (2026-09). | H | [WN] |

---

## 2. Pricing and tiers (as of 2026-11-30)

| Plan | Price (US card) | Dictation | Notetaker | Notable inclusions | Source |
|---|---|---|---|---|---|
| **Free** ("Basic") | $0 | Mac and Windows: **2,000-word weekly allowance**, after which Flow slows down; **5,000-word hard cap**, after which dictation is blocked; resets Sunday 12 a.m. PT. Mobile is pooled separately (resets Sunday 23:45 UTC). | 30-day note history; weekly recording cap (default 50 recordings; only meetings of 5 minutes or more count) | Dictionary, snippets, styles, vibe-coding features, calendar sync, speaker ID, ask across meetings | [H-plans][H-freecap][H-nt-start][PR] |
| **Pro** | $15/user/month, or $144/year ($12/month) | Unlimited | Unlimited history | **MCP plus Gmail, Slack and Notion connectors**, Command Mode, Experimental features, early access, priority support, team invites, shared dictionary and snippets, centralized billing | [H-plans][PR][H-command] |
| **Growth, Dictation only** | $23/month or $216/year ($18/month) | Unlimited | None | SAML SSO, multiple domains, individual usage reporting, org-wide privacy and HIPAA controls, department management | [H-plans] |
| **Growth with Notetaker** ("Full seat") | $33/month or $312/year ($26/month) | Unlimited | Yes | Everything above plus Notetaker | [H-plans] |
| **Enterprise** | Custom, annual | Unlimited | Add-on | SCIM, audit logs, MDM, free IT-admin seats, model training locked off, IP allowlist, Meetings API, premium support and CSM | [H-plans][PR][H-network] |

- Trials: 14 days by default, 30 days via referral, 90 days for students. There is a 3-day grace period after a trial ends [H-plans]. Students get 50% off and educators 40% off; non-profits get an unspecified discount [PR]. There are fixed prices in 24 currencies [H-plans]. (H)
- **Model training is always off on Growth and Enterprise** (since 2026-10-02) [WN][H-plans]. (H)
- Feature-level gating that matters for parity: **Command Mode and "Experimental" settings (such as Pause music) require a paid plan or an active trial** [H-command][H-mute]. Personal snippets and vibe-coding features are explicitly "every plan" [H-snip][H-ide]. The pricing table marks "Note sharing, Scratchpad, transcript retention" as Pro and above [PR] (M, because the table's column alignment was hard to parse).

---

## 3. Feature inventory: dictation (desktop, macOS-first)

### 3.1 Activation, hotkeys and modes

| Action | Mac default | Mac without Fn key | Windows default | Notes | Source |
|---|---|---|---|---|---|
| **Push to talk** (hold) | `Fn` | `Ctrl+Opt` | `Ctrl+Win` | Hold, speak, release, and text is inserted into whatever field has focus *at release*. A tap shorter than 0.5 s does not paste; if no second press follows, Flow cancels after another 0.5 s. Pressing any other app shortcut within 1 s of starting cancels. | [H-first] |
| **Hands-free** (toggle) | `Fn+Space` | `Ctrl+Opt+Space` | `Ctrl+Win+Space` | Optional binding; if you remove it, it stays removed. **Double-tapping the push-to-talk key within 0.5 s also enters hands-free.** Pressing again within 0.5 s of starting cancels. A third rapid tap also cancels. Stop with the shortcut or the ■ button on the Flow Bar. | [H-handsfree][WN 2026-08-21] |
| Cancel dictation | `Esc` (rebindable since 2026-03-31) | same | `Esc` | The cancel notice offers **Undo**, which retries and pastes. On Mac, Escape is withheld from other apps only while dictating. | [H-handsfree][H-shortcuts][WN] |
| **Paste last transcript** | `Ctrl+Cmd+V` | | `Alt+Shift+Z` | Re-pastes the last result. Cancelled, failed or unformatted transcripts are retried from audio first. Also in the menu bar and Flow Bar menus. | [H-handsfree][H-term] |
| Copy last transcript | `Ctrl+Cmd+C` | | `Alt+Shift+X` | Copies plain text without pasting | [H-term] |
| **Command Mode** | `Fn+Ctrl` | `Cmd+Ctrl+Opt` | `Ctrl+Win+Alt` | Hold while speaking the instruction, release to run (3.6) | [H-command] |
| Polish (Transform) | `Opt+1` | | `Win+Alt+1` | (3.7) | [H-transforms] |
| Prompt Engineer | `Opt+2` | | `Win+Alt+2` | | [H-transforms] |
| Transform view changes | `Opt+O` | | `Win+Alt+O` | Shows a diff of original vs rewrite | [H-transforms] |
| Open Scratchpad | `Opt+S` | | `Win+Alt+S` | A tap shows or hides; holding or double-tapping dictates into a new tab | [H-scratch] |
| Start Notetaker / join meeting | `Opt+M`, or **triple-tap the dictation key** | | `Win+Alt+M` | | [H-nt-settings] |
| Settings / Feedback | `Cmd+,` / `Cmd+/` | | | | [H-a11y][H-mute] |
| "Enter" action | bindable to a key or mouse button | | | "Rebind Enter" (2026-03-31). A mouse button can send Enter, so you can dictate and send with the mouse alone. Normal dictation appears to honor a spoken "press enter" (Command Mode explicitly does not). | [WN][H-command] (M) |

**Shortcut rules** [H-shortcuts] (H):
- Up to **4 bindings per action**; Cancel allows only 1. Bindings save immediately, on key release or mouse press. Shortcuts are **per device and are not synced**.
- At most 3 keys, and a modifier (or valid mouse button) is required. Standalone letters, digits and punctuation are rejected, as is using both sides of the same modifier. A modifier on its own is valid, and **Caps Lock alone is allowed for push-to-talk or hands-free**.
- There is a long list of reserved OS combinations (for example Cmd+C/V/X/Z/A/..., Cmd+Tab and Ctrl+A/E/K on Mac).
- If a hands-free combination is contained in a push-to-talk combination, Flow shows a 5-second conflict warning.
- Stuck-key auto-recovery takes about 10 to 15 s.
- **On Mac, another app's Secure Keyboard Entry (1Password, password fields) blocks key shortcuts, but Fn-only holds still work.**
- **Mouse Flow** (2026-03-31): any non-primary mouse button (middle, Mouse 4/5, and on Mac Mouse 6 to 10) can be push-to-talk or toggle. There is a guided walkthrough when an eligible mouse is detected, and specific guidance for Logitech MX side buttons [WN][H-shortcuts].
- **Session length:** desktop warns at 19 minutes and stops at 20, then transcribes rather than discards (raised from 5 minutes on 2026-03-31). A hard stop at about 21 minutes follows if needed. Mobile is limited to 5 minutes [H-handsfree][WN].
- On Mac, hotkeys need **Input Monitoring + Accessibility**. Text insertion needs Accessibility [H-handsfree][H-req].
- Back-to-back dictations queue: if a previous dictation is still processing, the new recording waits its turn [H-accuracy].

### 3.2 The Flow Bar (floating HUD) and its states

| Aspect | Behavior | Source |
|---|---|---|
| Form | A "small floating bubble showing your dictation status: resting, recording, or processing". Shown once sign-in and setup are complete. Not shown for IT-admin accounts. | [H-bar] |
| Position | Drag it to the **bottom (default), left or right** screen edge; a full-screen overlay shows the drop zones. The position is remembered. It follows **the display your cursor is on**, not the focused window. On Mac it avoids the menu bar and Dock, sits at the edge in full-screen Spaces, and stays put across Spaces and Cmd+Tab. Draggable since 2026-07-09. | [H-bar][WN] |
| Click | **Left-click starts hands-free.** On the original 2024 bar, right-click opened common settings (language, mic) [CL-bar]. Today the right-click menu (available only at rest) has **Hide for 1 hour**, Paste last transcript and Transcript history. Its rows cannot be reached by keyboard. | [H-bar][H-a11y][H-rdp] |
| Hover affordances | **Language picker** (when several languages are selected; since 2026-03-31), **mic switcher**, **wand icon to run Transforms on the selection**, optional **Scratchpad button** (hidden by default), and the triple-tap Notetaker hint | [WN][H-transforms][H-scratch][H-nt-settings] |
| Recording states | Push-to-talk shows **no** stop or cancel buttons. Hands-free shows ■ stop and X cancel. Then a processing state. Error and toast cards appear one at a time, and errors replace other cards. | [H-first][H-handsfree][H-notif] |
| Notetaker | During meetings the bar becomes a recording pill with a **live meeting panel**; clicking the body opens the meeting note. Recording continues "behind the Flow Bar pill" if the notepad window is closed. | [H-nt-start][H-nt-dictate] |
| Visibility | Settings → System → "Show Flow Bar at all times" (off hides it indefinitely), or hide for 1 hour. While hidden, clicks pass through. An active meeting forces it visible. | [H-bar][H-bartrouble] |
| Screen capture | An option excludes the Notepad and the Flow Bar from screen shares and screenshots *while Notetaker is recording* (macOS sharing exclusion; Windows 10 2004+). | [H-bar][H-nt-settings] |
| Lock screen | At the macOS login window, the bar shows dictation, toasts and reminders at full size | [H-bar] |

### 3.3 Text insertion mechanics (important for Halo's insertion engine)

- **Paste via clipboard.** Flow saves the current clipboard, writes the transcript, sends a paste, and restores the old clipboard **about 0.5 s after the target app reads it**. On Mac it waits up to 1 s to snapshot the existing clipboard. If an app is slow to provide specialized formats (an Office object, Illustrator art), Flow restores only text, rich text, links, files and one image. If nothing could be saved in time, the dictation stays on the clipboard (in Chrome for up to about 7 s) [H-first][H-accuracy][H-term]. (H)
- **Windows per-app delays:** about 0.5 s by default, 3 s for Outlook, Word and WhatsApp, and 5 s for remote-desktop viewers. Windows pastes with **Shift+Insert** in Cursor, VS Code and Windsurf. Flow's clipboard writes are marked sensitive so they stay out of clipboard history and cloud clipboard, and on Mac they are marked concealed for clipboard managers (since 2025-06-03) [H-first][H-ide][H-rdp][CL-notes]. (H)
- **Long dictations into the Claude Code and Codex CLIs are pasted as plain-text chunks** so they are not collapsed into "[Pasted N lines]" (2026-05-01) [WN][H-ide]. (H)
- **Failure recovery:** "Select a textbox first, then dictate". The failed-paste notice includes a **Copy** button (at most once per dictation). Paste last transcript is the fallback. If there is no focused field, a Command Mode result goes to a notification plus the clipboard. Dictating with no field focused can open Scratchpad with the text [H-handsfree][H-command][H-scratch]. (H)
- Windows: "Update admin settings to paste!" appears when the target app runs elevated, so Flow must also run as admin [H-term]. WSL, Linux VMs and SSH sessions: no direct paste; use Paste last transcript [H-term]. Remote desktops: Flow runs locally and relies on clipboard redirection [H-rdp]. (H)
- **Recover after a crash or quit:** audio is saved and can be recovered from History (2026-05-01). Offline dictations save their audio for retry. If the mic disconnects mid-dictation, an **Insert** action pastes what was captured up to that point [WN][H-handsfree][H-firstwords]. (H)

### 3.4 Auto-editing: cleanup, punctuation, lists, backtracking, capitalization

| Feature | Exact behavior | Default | Settings | Source |
|---|---|---|---|---|
| **Auto Cleanup** (beta; replaced "Smart Formatting" on 2026-04-24) | **None**: raw transcript including fillers and false starts (turns AI formatting off). **Light**: removes filler words and fixes grammar. **Medium**: Light plus rewording for clarity and concision. "High" and "Full" are retired and map to Medium. One level for all apps; follows your account across devices. | Light | Hub → Style → Auto Cleanup (example cards) | [H-cleanup][WN] |
| **Undo AI edit** | History row menu → "Undo AI edit" shows the raw text; "Redo AI edit" restores the cleaned version. Plain Cmd+Z right after pasting reverts the paste. | | | [H-cleanup][H-format] |
| Transcription format | "Apply AI formatting", "Casual messaging" or "All lowercase" (applies when cleanup is on) | | | [H-format] |
| **Backtrack / course correction** | Trigger phrases such as "actually", "scratch that" and "never mind", or simply restating. Uses the whole dictation as context, removes the **entire abandoned attempt**, and keeps phrases like "I actually enjoyed..." when they are not corrections. Example: "coffee at 2 actually 3" becomes "coffee at 3". Part of Smart Formatting; with formatting off, corrections stay in the text. | On | | [H-format][H-caps] |
| Filler removal | "um", "uh", "like" and repetitions are removed and counted as "words corrected" in Insights | On (Light) | | [FEAT][H-usage] |
| **Spoken punctuation** | "period"/"full stop", "comma", "question mark", "exclamation point", "colon", "semicolon". "new line"/"next line"/"line break"/"skip a line". "new paragraph". Spoken marks override automatic ones. Talking *about* a mark ("remove the comma") keeps the words. **Flow avoids inserting em dashes automatically.** Line and paragraph commands work even with formatting off. | | | [H-format] |
| Auto punctuation and paragraphs | Inferred from pauses and tone; paragraph breaks are inserted at topic shifts | | | [H-format][FEAT] |
| **Lists** | "one... two..." or "first... second..." become a numbered or bulleted list with the spoken markers removed, set apart from surrounding text. Rich formatting on Mac, Windows and iOS; plain "- " and "1." on Android. | | | [H-format] |
| URLs, emails, file names | Pasted exactly as said, with no spaces inserted and casing kept ("whisperflow.com/ava" becomes wisprflow.com/ava). Brand corrections still apply in prose ("cloud code" becomes Claude Code). | | | [H-cleanup] |
| **Context-aware casing and spacing** | Reads the current line or selection through the Accessibility API. Lowercases a mid-sentence start unless the word is a proper noun. Adds or removes leading spaces and strips trailing . ! ? when the text after the cursor continues the sentence. Protects capitals for "I", ALL-CAPS words, German nouns, names on screen, your own name and dictionary words. Handles CJK spacing. Treats placeholder text as an empty field. | On | Requires Accessibility on Mac | [H-context][H-caps] |
| **Trailing period by style** | Formal keeps it. Casual drops it for up to 10 sentences. Very casual drops it at any length. With no style set, messaging apps drop it for 1 to 2 sentences. Only applies when nothing is selected and the current line has no . ! ? already. | | | [H-format][H-context] |
| French spacing | Narrow no-break spaces before ; : ? ! », except in coding apps | | | [H-lang] |
| Where formatting is skipped | Command Mode, "No AI formatting", and **dictation into AI apps and coding-agent terminals use unformatted text**. If formatting fails, the raw transcript is pasted. | | | [H-format][H-cleanup] |

### 3.5 Styles (tone per app category)

- **Categories:** Personal messages (iMessage, WhatsApp, Telegram, Instagram, Discord, Signal), Work messages (Slack, Teams, LinkedIn), Email (Gmail, Outlook, Superhuman, Missive), and Other (Docs, Notes, ChatGPT, terminals). Context awareness recognizes six internal categories in priority order: AI, Email, Work messaging, Personal messaging, Document, Other. In browsers, the **website** decides the category; site recognition covers 13 Mac browsers, including Chrome, Safari, Arc, Dia, Brave, Edge, Firefox and Zen [H-styles][H-context][CL-styles][WN 2026-03-31]. (H)
- **Styles:** Formal (caps plus full punctuation), Casual (caps, less punctuation, fewer commas and salutation line breaks), Very casual (no caps, less punctuation; Personal only), Excited (more exclamation marks; Work, Email and Other). On desktop every category defaults to Formal; set them up through a guided "Make Flow sound like you" flow. **English only.** Styles change casing and punctuation, not word choice [H-styles][CL-styles]. (H)
- Launched 2025-10-29 [CL-styles]. iOS 26.4 removed per-app detection for keyboards, so iOS now uses one "default sound" plus a style pill above the keyboard that lasts 15 minutes [WN][H-styles]. (H)

### 3.6 Command Mode (voice editing and asking)

- **Behavior:** Hold the Command Mode shortcut (`Fn+Ctrl`), speak an instruction, release. **With text selected**, the result replaces the selection ("make this more concise", "turn this into bullet points", "translate this into Spanish", "reply saying I can do Thursday"). **With nothing selected**, it drafts new text at the cursor. **Questions or searches open Perplexity in the default browser**, with the selected text appended. No wake word is needed. It skips dictation formatting and ignores a spoken "press enter". Cancel with Esc. Failed commands are not retried [H-command]. (H)
- **Legacy trigger:** dictations starting with "Hey Flow" or "ask perplexity" still run as commands when Command Mode is on. On iOS, spoken phrases ("ask", "search" or "hey" plus Perplexity, Google, ChatGPT or Claude) open a web search, and in-place editing is "not currently working" [H-command]. Command Mode first launched 2024-08-28 as "say 'Flow' followed by..." [CL-command]. (H)
- **Settings:** off by default; Settings → Experimental. Up to 4 shortcuts. **Tier: paid personal subscription (Pro), an active trial, or Enterprise.** On Free the shortcut silently does nothing [H-command]. (H)
- **Data:** it sends the selected text plus the text box contents and surrounding text [H-context][DC]. (H)
- **"Instruct" mode:** History rows can carry a sparkle badge marked "Instruct", screen readers announce "Instruct", there is an "Instruct chat", and sign-out wipes "instruction chats". None of this is documented as a user feature. It is probably the internal name for Command Mode or Ask results [H-format][H-a11y][H-notif][H-delete]. (L)

### 3.7 Transforms (selection rewrite with saved prompts), beta since 2026-05-01

- **Built in:** **Polish** (`Opt+1`; five toggleable rules: make more concise, reword for clarity, reorder for readability, add structure, maintain your tone; plus unlimited custom rules and up to 5 writing samples of 50 to 500 words) and **Prompt Engineer** (`Opt+2`; turns rambling speech into a structured AI prompt). Re-transform options include Turn to list, Translate to English and Empathize [H-transforms]. (H)
- **Custom transforms:** up to **8**, each with a name, prompt, shortcut and optional writing samples. Input is limited to 1 to 3,000 words. With no selection, Flow uses the text box contents, or the last dictation if it was within 60 s [H-transforms]. (H)
- **Review:** after a rewrite, a diff view (`Opt+O`), Retry, Undo (most recent only), Copy and thumbs up/down. "Your text looks good!" means nothing changed. With auto-paste off, results open in Scratchpad [H-transforms]. (H)
- **Auto Apply After Dictation:** runs the chosen transform on every dictation before pasting [H-transforms][WN]. (H)
- Admins can disable it org-wide. Custom prompts sync across devices unless "Improve the model" is off [H-transforms]. Tier: not stated, so it appears to be available on all plans (M).

### 3.8 Whisper / quiet speech

- **History:** "Whispering mode (beta)" with a toggle in Hub → Settings, 2024-08-05 [CL-whisper]. **There is no dedicated whisper toggle in the current docs.** Quiet speech is now handled by the models: Canto was evaluated on "whispered or far-field speech" and "tied for the lowest WER on low-volume speech" [CANTO]. Marketing says Flow "works when you're whispering" [FEAT]. (H for current status; the docs do not mention a toggle)
- **Guidance:** put the mic close to your mouth. Built-in or wired mics are recommended over Bluetooth, and AirPods are explicitly discouraged ("slow to start and produce more dictation errors"). Flow warns about AirPods in the mic picker. A "Microphone guide" page recommends lavalier, boom (ModMic), podcast (Shure MV7+) and gooseneck mics. Turn off sounds for discretion [H-mic]. (H)
- The CTO lists "sub-audible speech (subvocalization)" as an open research problem, with a higher error rate [TECH]. iOS onboarding includes a "whispered phrase" practice step [H-setup]. (H)

### 3.9 Personal dictionary (manual, corrections, auto-learned, team)

- **Manual words:** up to 60 characters each. Duplicates are blocked. Searchable. **Star** important words so they are prioritized (2026-03-31). Sorted by usage. **Import** up to 1,000 items or 3 MB per file [H-dict][WN]. (H)
- **Corrections ("Correct a misspelling"):** a wrong-to-right replacement with whole-word, case-insensitive matching. The output keeps the saved casing. The longer phrase wins. "n't" contractions are left alone; possessives are corrected. Replacements are literal and not language-aware [H-dict]. Word replacements such as "c30" → "calendly.com/call/30-mins" have existed since 2025-05-09 [CL-home2]. (H)
- **Auto-learn ("Smart Dictionary", 2025-01-14; setting "Auto-add to Dictionary"):** Flow **monitors the text box it pasted into, detects your edits to transcribed words, and adds respelled words automatically** (Settings → Personalization; can be turned off). There are also "learned-word prompts" [DC][CL-dict][H-notif]. (H)
- The ASR uses dictionary terms as context. Canto-2 recognizes 69% of the "hardest" dictionary terms (vs 41% for Canto-1) and 92% of easier terms even with 1,000 saved [CANTO2]. Free-form and custom-prompt requests run without the dictionary [H-dict]. (H, vendor numbers)
- **Team dictionary** (2025-08-19). Entries can be shared to the whole org or a department (2026-09-04). Admins can restrict sharing [CL-teams][WN]. Syncs across devices; a desktop refresh button is available [H-dict]. (H)

### 3.10 Snippets (text expansion by voice)

- **Behavior:** say a trigger phrase on its own or inside a sentence, and the saved expansion replaces it. Matching is case-insensitive. The longest match wins. Triggers cannot touch letters or digits. Multi-word, non-Latin and emoji triggers work [H-snip]. (H)
- **Limits:** trigger up to 60 characters; expansion up to 4,000 characters on desktop. **Rich text** (bold, italic, lists, links) since 2026-07-29; mobile pastes plain text. Import up to 1,000 items or 3 MB [H-snip][WN]. (H)
- **No dynamic variables** (no date or time placeholders) on desktop. Angle-bracket placeholders stay literal [H-snip]. (H)
- **Tier:** personal snippets work on every plan. Team snippets (2025-08-19) are Pro and above [H-snip][CL-teams]. (H)

### 3.11 Context awareness (what it reads from screen and apps)

| What | Detail | Source |
|---|---|---|
| Default | On (Mac and Windows). On Mac it requires the Accessibility permission. | [H-context] |
| Read | App name, bundle ID and category; website **domain** (full path for meet.google.com, zoom.us, discord.com); window title (the last app's name, address and window title are retained); **on-screen text, conversation text and participants**; the focused area's content and formatting; image descriptions (not URLs); coding variable and file names; text before and after a highlight. Slack context and coding file names can be reused in later dictations. | [H-context] |
| **Screenshots** | A separate "screen-capture option", **off by default**. With it and Context Awareness both on, Flow "takes and sends a screenshot during dictation to read names". Screenshots and extracted words can stay in local history. | [H-context] |
| Proper nouns | On-screen names are extracted (forensic logs show LLM-extracted proper nouns sent alongside the audio [WU]) and used for spelling and casing | [H-context][WU] |
| Exclusions | Standard password fields (custom web password fields on Mac may still be read), sensitive and numeric-only fields, URL bars, placeholder text, **banking and financial apps** (50+ apps on Android), Flow's own windows; on Windows also Google Docs | [H-context][WN] |
| When off | Flow still reads text right around the cursor **locally** for casing and spacing (not sent). App identity, your name, dictionary words, languages and styles are still sent. Command Mode and Polish still send the text being edited. | [H-context] |
| Org control | Enterprise only: "Disabled for everyone" (Growth cannot enforce it) | [H-context] |

### 3.12 Developer and IDE features ("Vibe coding", all plans)

- **Variable recognition** (2025-08-28): recognizes visible variable, function and class names in Cursor, Windsurf and standard VS Code (not VS Code Insiders). **You must turn on the IDE's "Screen Reader Optimized" mode** so Flow can read it through accessibility. Handles camelCase and snake_case, preserves spacing, and understands CLI jargon [H-ide][CL-varrec]. (H)
- **File tagging** (2025-07-31): in **Cursor and Windsurf AI chat panels only**, saying a filename with its extension ("check index dot ts"), or "tag", "at" or "@" plus a base name, inserts an @-mention for a visible file. On by default (Settings → Vibe coding). It does not apply when a dictionary or snippet substitution happened in the same dictation. In terminals, "@filename" is pasted as plain text [H-ide][CL-filetag]. (H)
- Terminals: no allow-list. Context-aware formatting still applies there and "can transform shell commands unexpectedly". Plain-text chunked paste for the Claude Code and Codex CLIs. Warp announced native Wispr voice support on 2025-02-12 [H-term][H-ide][VIBE]. (H)

### 3.13 Languages, auto-detection and translation

- **100+ dictation languages** (Wikipedia says 104). **One language per dictation, not per word**; with mixed speech, the language spoken longest wins. Selecting languages narrows the choice; selecting exactly one forces it. Auto-detect is available on Mac, Windows and iOS (not Android) [H-lang][H-accuracy][WIKI]. (H)
- **Only 23 languages can be identified from speech** (Arabic, Cantonese, Chinese, Danish, Dutch, English, Finnish, French, German, Hindi, Indonesian, Italian, Japanese, Korean, Polish, Portuguese, Russian, Spanish, Swedish, Tagalog, Thai, Turkish, Vietnamese). Others (Urdu, Hebrew, Ukrainian, Czech, Greek, ...) must be selected explicitly, and you should select only one such language at a time. Extra checks run for Hindi vs Urdu and Russian vs Ukrainian. Hard languages "can take about a second longer" [H-lang]. (H)
- **Full punctuation and capitalization in 33 languages**; lighter formatting elsewhere [H-accuracy]. Variants: English UK and Canadian (with a Canada Day nudge, 2026-07-09), Swiss German (ss instead of ß), Simplified and Traditional Chinese, Cantonese, **Hinglish** (romanized Hindi; select it explicitly) [H-lang][WN]. (H)
- **Flow Bar language picker** (2026-03-31). A "Speaking a different language?" card (2026-09-28). An offer to add a detected language (2026-10-09) [WN]. (H)
- **Translation:** dictation has no live translate mode. It happens through Command Mode ("translate this into Spanish"), the Transforms "Translate to English" re-transform, or a custom instruction. Cleanup keeps mixed-language text as spoken ("Text is translated only if you ask for it in a custom instruction") [H-command][H-transforms][H-accuracy]. Notetaker has **live transcript translation** and summary regeneration in another language (2026-10-06 and 2026-11-27) [H-nt-lang][WN]. (H)
- Hub UI localization: English, German, Spanish, Italian, Portuguese (2026-06-10) [WN]. (H)

### 3.14 History, transcript log, retry and audio

- Hub **Home** shows dictation history grouped by date, searchable, with copy, flag and report on hover, plus word count, shortcut and stats widgets [H-nav]. (H)
- The row menu has: Copy, **Undo/Redo AI edit**, **Retry transcript**, **Play audio** (last 14 days; since 2026-08-05), **Extract audio** (WAV download), Delete transcript, and Report. Failed rows show **Recover** or **Retry**. Audio expires after 14 days; the text is kept [H-firstwords][H-cleanup][WN]. (H)
- **History is per device.** Dictation history does not sync between devices (dictionary, snippets, styles and languages do) [H-sync]. Sign-out wipes local transcripts, notes, dictionary cache, meetings and more [H-delete]. (H)
- Retention: "Store data locally" (default), "Auto-delete local data every 24 hrs", or "Never store data locally" (which shows "History disabled") [H-delete]. (H)
- Keyboard navigation of history (j/k, Enter to copy, Cmd+F or / to search) [H-a11y]. (H)

### 3.15 Insights and stats (desktop only; launched 2026-04-24)

- **Your usage:** words per minute (with a "Top X%" ranking against other users), Fixes made by Flow (words corrected plus dictionary and snippet fixes), lifetime Total Words Dictated (desktop and mobile), desktop usage by category (personal, work, email, AI prompts, documents, other) with Power, Moderate or Light badges, and an **activity heatmap with current and longest streaks** (bands of 0, 1 to 249, 250 to 499, 500 to 749, and 750+ words per day). WPM is measured on speech duration excluding silence [H-usage][WN]. (H)
- **Your Voice:** an AI "communication profile" (archetype, catchphrase, most-corrected word, peak hours). It unlocks at 2,000 desktop words and regenerates at milestones (12k, 37k, 87k ... 662k words). Generating it sends locally stored dictations to the server [H-voice][WN]. (H)
- **Leaderboard:** weekly and all-time, with a top-three podium. Enterprise first, Pro teams since 2026-07-29 [WN]. All tabs produce shareable social cards [WN]. Milestone notifications cover word counts, streaks and referrals [H-notif]. (H)
- Marketing figures: Flow 220 wpm vs keyboard 45 wpm, "4x faster than typing" [HOME]. (Marketing)

### 3.16 Sounds and notifications

- **"Dictation and notification sounds"** (Settings → System → Sound; on by default): start, stop, paste, **hands-free lock**, achievement, and success, error and alert sounds. Turning the setting back on plays the start sound. iOS has "Interaction sounds"; on Android sounds cannot be turned off [H-mic]. (H)
- Start sound plays "once your microphone is recording", which tells the user when to start speaking [H-handsfree]. (H)
- **Notification categories** (per device): Suggestions, Announcements, Milestones, Team updates, Team leaderboard updates. Access, billing, dictation and Notetaker errors cannot be muted. Only one card shows at a time [H-notif][WN 2026-03-31]. (H)

### 3.17 Microphone selection

- Settings → General → Microphone (or the Flow Bar mic switcher). Options: **Auto-detect** (follows the system), Built-in mic (recommended), or a specific device. A live level meter appears for the selected mic, and the picker doubles as a mic test that blocks dictation while open [H-mic][H-firstwords]. (H)
- **Ranking and auto-select** (2026-06-24): rank mics once and Flow uses the top available one; if the mic is unplugged mid-dictation, Flow falls back to the next. **Clamshell mode:** with the lid closed, Flow switches to the top external mic and warns if the muffled built-in mic is in use [WN][H-firstwords]. (H)
- **Virtual and routing devices** (Krisp, NVIDIA Broadcast, BlackHole, VDI) live behind "Show other devices" and are never auto-selected (2026-08-21) [WN]. Since 2024, Flow defaults to the built-in mic when headphones connect, "for much better latency and accuracy" [CL-bar]. (H)
- Warnings: no-sound warning at dictation start (2026-10-09), "Is your microphone muted?", "We couldn't hear you", "Microphone disconnected" (with Insert), mic-in-use, and permission errors with fixes (2026-05-01) [WN][H-firstwords]. (H)
- Notetaker always uses Auto-detect, not the dictation mic [H-nt-lang]. (H)

### 3.18 Audio ducking, muting and pausing media

- **"Mute all audio while dictating":** **off by default on Mac, on by default on Windows.** On Mac it mutes the entire default output device, or sets the volume to 0 and restores it, only if playback is detected at dictation start. Audio is restored at stop [H-mute]. (H)
- **"Pause music while dictating"** (Experimental, paid, off by default) pauses supported players and resumes only what it paused. It is mutually exclusive with mute. Zoom, Teams and Slack do not trigger it [H-mute]. (H)
- Admins can require muting for everyone [H-mute]. History: AirPods music pause and fade in 2024-08 [CL-command]; mute re-engineered in 2025-05 [CL-home2]. (H)

### 3.19 Privacy mode, data controls and retention

| Control (current name; former name) | Default | Effect | Source |
|---|---|---|---|
| **Improve the model for everyone** (formerly "Privacy Mode", with the polarity flipped) | **On** for Free and Pro (chosen during onboarding); **off and locked** for Growth and Enterprise | Controls whether audio, transcripts and edits are used to train or evaluate Wispr models. When off, Wispr keeps only metadata (word count, duration, app, URL, timestamp, version, mic, language, edit stats). **Reported transcripts are always retained and can be used for training.** | [H-data][H-security][DC] |
| **Dictation cloud storage** (formerly "Cloud Sync", split out on 2026-06-17) | On | Stores transcripts, audio and history on Wispr's servers for cross-device features. **The docs disagree:** one article says it currently changes nothing about what Wispr stores [H-security]. Notetaker storage is not governed by it. | [H-data][H-security][WN] |
| **Local data storage** | Store | Store, auto-delete after 24 hours, or never store | [H-delete] |
| **Context awareness** | On | See 3.11 | [H-context] |
| Screen-capture context | Off | Screenshots during dictation | [H-context] |
| HIPAA BAA | n/a | Self-serve personal BAA (since 2025-08-07, all plans at the time). Org BAA on Growth and Enterprise. Locks training and cloud storage off. | [CL-hipaa][H-data] |
| Download / Delete your data | n/a | ZIP export up to 2 GB, available for 30 days. Content deletion (type DELETE) takes up to 30 minutes. | [H-security] |

- Notetaker: **transcripts and summaries are always stored in Wispr's cloud**, with no opt-out. Uploaded meeting audio is kept for 7 days [H-data][H-security]. (H)
- Compliance: SOC 2 Type II (period 2025-02-15 to 2025-05-15, prepared via the Delve platform ecosystem) and ISO 27001:2022 cover dictation only, not Notetaker [H-security]. After the March 2026 "Delve fake compliance" allegations, Wispr engaged Drata and A-LIGN for a fresh audit [TC-DELVE][AUDIT] (M).

### 3.20 Offline behavior

- **Dictation: online only.** When the network is down, desktop still records, warns "Is your internet connected?", and saves the audio for retry [H-handsfree][H-accuracy]. Android blocks starting offline [H-handsfree]. If the connection drops near the end of a long dictation, the leftover audio is transcribed after reconnecting [H-accuracy]. (H)
- **Notetaker:** records offline to local disk and transcribes after reconnecting ("Record offline"). Files over 500 MB cannot upload. Uploads retry automatically every 24 hours [H-nt-offline]. iOS Notetaker also records offline [WN 2026-11-19]. (H)
- Scratchpad notes save locally offline and sync later [H-scratch]. (H)

### 3.21 Onboarding and permissions flow (macOS)

1. Download, drag to /Applications (it must stay at the top level), launch, and the icon appears in the menu bar [H-setup][H-req].
2. **Sign in via browser** (Google, Apple, Microsoft, SSO or email), using a hand-off page with a 5-minute window [H-setup].
3. Setup questions, then the **Privacy screen** (data preference) [H-setup].
4. **Permissions:** Accessibility and Microphone (Input Monitoring for hotkeys per [H-handsfree]). Screen Recording is optional. MDM can pre-approve Accessibility but not the mic [H-req].
5. **Mic test** with Change microphone, and an AirPods warning [H-setup].
6. **Shortcut test** (press the displayed keys). Macs without an Fn key get Ctrl+Opt [H-setup].
7. **Language selection** [H-setup].
8. **Practice** holding the shortcut, with app demos (for example a simulated Gmail exercise, each skippable) and possibly a hands-free lesson. Setup ends when the Flow Hub opens [H-setup].
9. Later: "Make Flow sound like you" style personalization, guided product tours, and a Notetaker tour. Onboarding can be product-aware (Dictation, Notetaker or both) [H-styles][H-nt-start]. A redesigned sign-in screen with motion slides arrived 2026-08-21 [WN]. (H)

### 3.22 Notes and scratchpad

- **Scratchpad** (beta, 2026-05-01; replaced "Flow Notes" from 2025-06-03): a floating rich-text notepad opened with `Opt+S`. Tabs (5 per window, tear-off windows), a notes sidebar, search, pinning, **version history (50 versions)**, images (10 per note, 5 MB each), links, to-dos and inline code. Dictate inside it with the mic button or push-to-talk. It syncs to iPhone (where it is plain text called "Notes"). Open behavior can be: resume last note, new tab, or last pinned note [H-scratch][WN][CL-notes]. (H)
- Used as the fallback destination for Transforms (with auto-paste off) and for dictation when no text field is focused [H-transforms][H-scratch]. Exposed through MCP [H-mcp]. (H)
- iOS has "Quick Dictation to Notes" on the Action Button [WN 2026-04-24]. (H)

### 3.23 Integrations (dictation side)

- Works in "any app" with no plugins, through accessibility and paste [HOME]. Named compatibility includes Gmail, Slack, iMessage, Notion, terminals, code editors, ChatGPT, Claude and Cursor [HOME]. Outlook, browser address bars and notification reply boxes have dedicated help articles [Help Center index]. (H)
- **Warp** terminal native integration (2025-02-12) [VIBE]. A Cursor marketplace listing exists for the MCP server [H-mcp]. iOS Shortcuts, Action Button, Control Center and Lock Screen widgets are covered under mobile [H-a11y][WN]. (H)

---

## 4. Feature inventory: Notetaker (meetings), Mac 2026-08-05, Windows 2026-09-15, iOS 2026-11-19

| Area | Behavior | Source |
|---|---|---|
| Capture | Records the **mic plus system audio on the device, with no bot**. Works with Zoom, Google Meet, Teams, Slack huddles and in-person meetings. On macOS 14.4+ it needs the "System Audio Recording Only" permission; on 13.0 to 14.3 it needs Screen Recording plus a restart; macOS 12 cannot capture system audio. Windows captures up to 16 output devices. | [WN][H-req][H-nt-start] |
| Detection | "Automatically detect any call" (on) shows a "Meeting detected" card with a **10-second auto-start countdown** when auto-start is on (off by default; offered after 3 kept meetings). Reminder 15 s before calendar meetings. Next meeting and countdown shown in the Mac menu bar. "Stop Notetaker when a call ends" (on). Max length 30 min, 1 h, **2 h (default)** or 3 h. **Mac sleep ends the recording.** | [H-nt-settings][H-summary] |
| Notepad | "My thoughts" typed notes (fed into the summary, excluded from shares), live transcript (on by default), Summary and Transcript tabs. View options: hidden, open, or **side by side with the meeting window**. @-mentions of people and hover contact cards (2026-10-09). | [H-nt-start][H-nt-settings][WN] |
| Speaker ID | Names come from calendar invites and the user's profile, plus dictionary terms. Speaker detection works in Teams gallery view and Meet presenting (2026-10-09). Diarization runs after the meeting on the full recording. | [WN][H-summary] |
| Summary | Generated automatically if more than 5 minutes of audio, within about 5 to 20 minutes. TL;DR (1 to 2 sentences, outcome first), thematic points, **Next Steps** (verb-first, grouped by owner, "(Everyone)" for groups), and **Decisions Made**. Follows the dominant spoken language. Editable, with Update Summary after resuming. Can be regenerated in another language (2026-11-27). | [H-summary][WN] |
| Ask Wispr | Chat per meeting or across the hub, with cited sources, "What did I miss?" catch-up, date and attendee queries, and answers kept under about 250 words. **Reusable skills** (built-in or custom Markdown; 2026-10-30). **Wispr Memory** saves stated preferences and facts. **Gmail draft and send** with a 5-second Undo. Treats content as information, not instructions (prompt-injection posture). | [H-ask][WN] |
| Drafting | Turn meetings into follow-up emails, project updates or briefs | [WN 2026-09-15] |
| Languages | 21 languages (22 per a 2026-10-06 note), auto-detected; live transcript translation | [H-nt-lang][RB] |
| Consent | An optional automatic **consent notice posted in the meeting chat**; admins can require it. Screen-capture exclusion. | [H-nt-settings] |
| Sharing | Private, team, or anyone-with-link links (transcripts go only to email invitees). Auto-share to attendees or a domain. notes.wisprflow.ai. | [H-nt-settings][H-network] |
| Imports | Granola (CSV/ZIP), Otter (bulk TXT ZIP), Fireflies (account connect). Text only, 50 MB maximum. | [H-upload][WN] |
| Offline | Records locally and processes later | [H-nt-offline] |
| Dictation during meetings | The mic is handed off between Notetaker and dictation; a "Dictated" marker is added to the transcript; your dictated words are not added to the meeting transcript | [H-nt-dictate] |
| Retention | Uploaded audio: 7 days. Local audio: 14 days (or 7, per another article), and 30 days if unprocessed. Transcripts are kept in the cloud. | [H-nt-start][H-summary] |
| Requirements | macOS 13+; Windows Notetaker needs 16 GB RAM and 2 GB free; about 300 MB of disk per hour | [H-req] |

---

## 5. Feature inventory: integrations, MCP and connectors

- **Remote MCP server** at `https://api.wisprflow.ai/connect/mcp` with OAuth browser authorization and one-click setup for Claude, ChatGPT, Gemini (added 2026-09-15) and Cursor. It is **read access to meetings** (summaries, notes, transcripts, attendees), calendar events, shared notes and **Scratchpad notes; never dictations**. Assistant-written note changes are possible. There is no in-app disconnect, and Flow remembers at most 20 clients. Organizations can turn MCP off; a BAA blocks it [H-mcp][WN]. (H) **Tier: Pro and above** [PR] (M).
- **Connectors** (Settings → Connectors): Google Calendar and Outlook Calendar (reminders, attendees, speaker names), **Gmail** (email context for summaries plus sending), **Slack** (message context), **Notion**. Each can be blocked by the organization [H-connectors][H-mcp]. (H)
- **Meetings API** (Enterprise) [PR]. Public API transcript access is mentioned [H-nt-start]. (M)
- Note that Wispr is a **provider** of context to other AIs over MCP. Its own chat can only act on Gmail. There is no user-configurable tool use or bring-your-own MCP servers inside Wispr (L; no doc describes adding MCP *clients' tools* to Wispr).

---

## 6. Feature inventory: teams, admin and enterprise

- **Admin portal** (admin.wisprflow.ai): members, invites (bulk, invite links, domain auto-add), team and department assignment, billing, cost centers, IT-admin seats (free on Enterprise), CSV export of words dictated, usage dashboards (basic on Pro, advanced on Enterprise), and a daily new-joiner digest [WN][H-plans][Help Center index]. (H)
- **Policies:** context awareness, mute audio, local data storage (minimum deletion or always-store), cloud storage, training (locked off on Growth and Enterprise), Transforms on/off, Scratchpad on/off, Notetaker (org-wide or full seats only), MCP and connectors, consent notice, blocked meeting domains, snippet and dictionary sharing policy, **IP allowlist** (Enterprise, up to 64 CIDRs), SSO/SAML (Growth+), SCIM and audit logs including note access through MCP (Enterprise), MDM deployment and auto-update policy (Enterprise) [H-context][H-mute][H-delete][H-network][WN]. (H)

---

## 7. App shell and settings map (desktop)

- **Hub sidebar:** Home/Dictation, Notetaker, Dictionary, Snippets, Style, Transforms, Scratchpad, Insights, then Settings and Help at the bottom [H-nav][H-scratch][H-transforms]. (H)
- **Settings sections:** General (Shortcuts, Microphone, My languages, App language), System (launch at login, Flow Bar, notifications, Sound, **Show app in dock (Mac only)**, Scratchpad open behavior), Theme (the docs do not say which section it sits in), Personalization (Auto-add to Dictionary), Vibe coding, **Experimental** (Command Mode, Pause music), Account, Plans and Billing, Data and Privacy, Notetaker, Connectors, MCP, Team [H-nav][H-command][H-ide][DC][H-mcp]. (H)
- **Dark mode** (Dark, Light (default) or System; 2026-10-19). Localization in 5 languages. Respects Reduce Motion. Screen-reader support tested with VoiceOver, NVDA, JAWS and TalkBack. Opt+↑/↓ moves between sidebar pages [WN][H-a11y]. (H)
- **Updates** are held until the user is idle (2026-09-04). A sync button for subscription status. A status page at status.wisprflow.ai. In-app "Report an issue" attaches logs, settings and (for transcript reports) audio [WN][H-handsfree]. (H)
- The menu bar and tray icon menu has Open Wispr Flow, Paste last transcript, Help center and Talk to support [H-nav][H-term]. (H)

---

## 8. Desktop-relevant iOS and Android behavior

- **iOS:** a custom keyboard (Full Access required) that records inside the keyboard. Sessions are capped at 5 minutes. A **Live Activity and Dynamic Island timer**; a **Lock Screen and Control Center "Toggle Flow" widget**; the Action Button. Style pill; text-replacement expansion (2.0.5); auto-switchback to the host app (iOS 26.4 broke the quick swipe-back); interruption notifications with a "Tap to retry"; "Disable Flow after" (session timeout, "Flow Sessions"); a Built-in mic toggle that ignores AirPods by default; a Notetaker tab for in-person recording (it cannot record calls) [WN][H-nav][H-mic][WIKI]. (H)
- **Android** (2026-02-23): a floating **Flow Bubble** that is not a keyboard and uses Accessibility. Tap for hands-free, hold for push-to-talk. Auto-shrinks after 5 s; opacity 20 to 100%. Snooze for 10 minutes and **shake to un-snooze**. Hidden in banking apps and password fields. A "Copy last" notification [WN][H-handsfree]. (H)
- Lessons for Halo: the "recording continues while the UI is hidden" pattern, live timers, and interruption recovery notifications all carry over well to a desktop HUD.

---

## 9. Latency and accuracy claims (vendor vs independent)

| Claim | Type | Source |
|---|---|---|
| Under 700 ms end of speech to text, including network; targets ASR <200 ms, LLM <200 ms, network <200 ms | Vendor engineering target | [TECH][CANTO1] |
| Dictation latency down 30% since the start of 2026 (as of 2026-07-09) | Vendor | [WN] |
| After Canto-1: dictations slower than 1 s down 54% on desktop and 37% on mobile; desktop edit rate down 13%; words per day up 7% | Vendor | [CANTO1] |
| Canto: lowest WER on 9.8 to 10 hours of real Flow dictations from 2,300+ speakers, vs Google, OpenAI, AssemblyAI and Deepgram; second behind Gemini 3.1 Pro on a hard-audio set (best among real-time models) | Vendor benchmark on its own data | [CANTO][WN] |
| Canto-2: 14-language average error down from 9.9% to 6.3%; "lowest Hindi error rate of any multilingual model on Hugging Face's open benchmark"; more than 15% fewer English errors than Canto-1 | Vendor | [CANTO2][WN] |
| Series B preview: noisy-condition WER falls from 30%+ to 5 to 10% | Vendor | [SERIESB] |
| **Voice Arena Dictation Bench: #1 of 10 Mac apps, 79.4% "ready to send", 0.40% characters edited (AMEND) vs 0.93% for the next best** (tested on Canto-1, 2026-11-12) | Third-party benchmark, reported by Wispr; I did not verify Voice Arena's methodology | [ARENA] |
| 220 wpm with Flow vs 45 wpm typing; "4x faster" | Marketing | [HOME] |
| 99.9% dictation uptime "over the past few weeks" (2026-07-09), after the May to June outages | Vendor | [WN] |

---

## 10. Timeline of notable releases (2024 to 2026)

| Date | Release | Source |
|---|---|---|
| 2024-08-05 | Whispering mode (beta toggle) | [CL-whisper] |
| 2024-08-28 | Command mode ("Flow ..."), smarter text insertion (context casing and spacing), AirPods music pause | [CL-command] |
| 2024-09-24 / 09-30 | New Flow Bar (click for hands-free, right-click for settings), Flow Pro paid plan, Fn+Space hands-free, out of beta | [CL-bar] |
| 2025-01-14 | Smart Dictionary auto-learns words from edits | [CL-dict] |
| 2025-03-12 | Windows launch | [CL-win] |
| 2025-03-18 / 06-03 | iOS keyboard (Pro early access, then public; TechCrunch 2025-06-03) | [CL-ios][WIKI] |
| 2025-05-09 | Home 2.0: history on Home, dictionary replacements, mute audio returns, customizable paste-last | [CL-home2] |
| 2025-06-03 | Flow Notes on desktop and iPhone; clipboard-manager hygiene | [CL-notes] |
| 2025-07-31 | File tagging in Cursor and Windsurf | [CL-filetag] |
| 2025-08-07 | Self-serve HIPAA BAA | [CL-hipaa] |
| 2025-08-19 | Team dictionary and team snippets | [CL-teams] |
| 2025-08-28 | Variable recognition | [CL-varrec] |
| 2025-10-29 | Personalized Styles | [CL-styles] |
| 2025-11-07 | Pro for teams with 14-day trials | [CL-teams2] |
| 2026-02-23 | Android early access | [CL-android] |
| 2026-03-31 | Flow Bar language picker, 20-minute sessions, Mouse Flow, starred and ranked dictionary words, rebindable cancel and Enter, notification categories | [WN] |
| 2026-04-24 | Insights, Auto Cleanup levels, local storage options, team invite links | [WN] |
| 2026-05-01 | Scratchpad (beta), Transforms (beta), CLI paste fix, crash recovery, status page | [WN] |
| 2026-05 to 06 | Outages and accuracy regressions publicly acknowledged; Cloud Sync split from Privacy Mode (06-17); mic ranking and clamshell handling (06-24) | [WN] |
| 2026-07-09 | Draggable Flow Bar | [WN] |
| 2026-07-29 | Rich-text snippets, Pro team leaderboard | [WN] |
| 2026-08-05 | **Notetaker (Mac)**, audio playback in history | [WN] |
| 2026-08-17 | $280M Series B at $2B; Canto preview | [SERIESB] |
| 2026-08-21 | Virtual mics, simplified hands-free | [WN] |
| 2026-08-28 | Self-serve Growth plan | [WN] |
| 2026-09-15 | Notetaker on Windows, Gemini MCP, 21 languages, Outlook calendar | [WN] |
| 2026-09-17 | **Canto live for all** | [WN][CANTO] |
| 2026-10-19 | Desktop dark mode | [WN] |
| 2026-10-30 | Markdown skills in Ask Wispr | [WN] |
| 2026-11-19 | Notetaker on iOS | [WN] |
| 2026-11-24 | **Canto-2** | [WN][CANTO2] |
| 2026-11-27 | Summaries regenerated in another language | [WN] |

---

## 11. Known complaints and limitations, and the Halo opportunity in each

| # | Complaint or limitation | Evidence (confidence) | Halo opportunity |
|---|---|---|---|
| 1 | **Cloud-only; no offline dictation** | Official docs (H) [DC][H-what]. A Show HN for a free alternative got 277 points and 132 comments (2026-02-16), and a "non-cloud alternative?" thread followed (2026-09-22) [HN-1][HN-2] | Fully local Parakeet-class ASR via MLX plus a local LLM; works on a plane |
| 2 | **Privacy and surveillance concerns:** context reads on-screen text, URLs and window titles; an optional screenshot mode; a system-wide keyboard event tap; 1,183 analytics events; metadata uploads even with sharing off | Official context docs (H) [H-context]. Forensic write-up (M) [WU]. HN thread "Wispr Flow Is Tracking Every App/URL You Visit and Taking Screenshots" (2026-04-15) [HN-3]. A reported 2025 incident where a user was banned after reporting screenshot uploads, followed by a CTO apology (L; competitor blogs only) [VOIBE] | All context stays on device; show the user exactly what context was captured; no telemetry by default; event tap only for configured hotkeys |
| 3 | **Meeting data always in the vendor cloud** (no opt-out); US-only storage; no customer-managed keys; not E2E | Official (H) [H-data][H-security] | Local meeting capture, transcription and summaries |
| 4 | **Reliability:** multi-week outages and backend instability (2026-05 to 06), accuracy regressions from an overly aggressive Auto Cleanup and older models, "No Model Available" errors | Official admissions (H) [WN 2026-06-04, 06-10, 06-17, 06-24][H-modelerr] | No server dependency; deterministic local models; version-pinned model swaps |
| 5 | **Resource usage and startup:** an Electron shell reportedly idles around 800 MB RAM and about 8% CPU (mostly Windows reports), launch takes about 10 s, and early versions added themselves to startup without asking | Anecdotal, from review aggregators (L) [EESEL][WIKI citing How-To Geek] | Native Swift and SwiftUI, a tiny idle footprint, instant HUD |
| 6 | **Hard caps:** Free tier 2,000 words a week (blocked at 5,000); dictation sessions capped at 20 minutes (5 minutes before 2026-03-31; 5 minutes on mobile); meetings capped at 3 h maximum; free tier gets 50 meetings a week and 30-day history | Official (H) [H-plans][H-handsfree][H-nt-settings] | No caps; sessions limited only by RAM and disk; streaming chunked ASR |
| 7 | **Subscription cost** ($15/month; $33/seat with meetings); HN commenters prefer one-time licenses | Official pricing (H); HN sentiment (L) [HN-1] | A local app has no per-word server cost |
| 8 | **LLM not swappable;** no bring-your-own model or API key; no local LLM | No such option in any doc (H by absence) | Any Hugging Face LLM, hot-swappable |
| 9 | **The agent is closed:** Ask Wispr acts only on Gmail; MCP only *exposes* meetings (not dictations) to other AIs; Memory holds stated preferences only | Official (H) [H-ask][H-mcp] | User-supplied MCP tools for the local agent; a context graph over dictations, meetings and notes |
| 10 | **Clipboard side effects:** paste-based insertion can clobber or lose clipboard formats (files, PDF, RTF on Windows); dictation lingers on the clipboard in slow apps | Official caveats (H) [H-first][H-rdp] | Prefer AX value insertion or CGEvent unicode typing where safe; clipboard fallback with full format snapshot |
| 11 | **Terminals and code:** formatting mangles shell commands; variable recognition needs the IDE's screen-reader mode; file tagging only in Cursor and Windsurf chat; no direct paste into WSL, VMs or SSH | Official (H) [H-term][H-ide] | Per-app "raw mode" profiles; code-aware formatting; no IDE setting required (read the AX tree or LSP symbols locally) |
| 12 | **Secure Keyboard Entry** blocks hotkeys (1Password, password fields) | Official (H) [H-shortcuts][H-a11y] | Detect secure input and tell the user which app holds it (Wispr says it "does not show a notice naming the blocking app") |
| 13 | **Language limits:** one language per dictation; only 23 auto-detectable languages; full formatting in only 33; Styles English-only | Official (H) [H-lang][H-accuracy][H-styles] | Per-segment language ID; multilingual local models |
| 14 | **Bluetooth and AirPods** degrade accuracy and clip first words | Official (H) [H-mic][H-firstwords] | Pre-roll audio buffer (always-armed ring buffer) to avoid losing first words; Bluetooth codec warnings |
| 15 | **Command Mode is paywalled, experimental and off by default;** search sends text to Perplexity; iOS editing is broken | Official (H) [H-command] | Local command mode on by default; local or agent search |
| 16 | **Static snippets** (no variables); 8 custom transforms; 3,000-word transform limit | Official (H) [H-snip][H-transforms] | Templated snippets (date, clipboard, selection), unlimited transforms |
| 17 | **History not synced across devices;** sign-out wipes local data; no audio-file upload or transcription | Official (H) [H-sync][H-delete][H-upload] | Local, searchable, durable history; file import transcription |
| 18 | **Notetaker platform limits:** Mac sleep ends recording; macOS 13+ required; Windows needs 16 GB RAM | Official (H) [H-summary][H-req] | Use power assertions to stay awake during meetings |
| 19 | **Compliance trust:** SOC 2 obtained through Delve, later accused of "fake compliance"; re-audit under way | TechCrunch plus Wispr docs (M) [TC-DELVE][AUDIT] | Local-first reduces the compliance surface |
| 20 | **Support and quality sentiment:** Trustpilot profile removed as of 2026-11-30 (earlier score reportedly 2.5/5 with "buggy, unresponsive support, getting worse" reviews); NYT Magazine column (2026-08-19, headline "Everyone's Using This A.I. Dictation App That I Want to Murder With a Hammer") | Trustpilot page check (H for removal; L for the old score); NYT text not read (L) [TP][NYT] | Quality of craft, transparent behavior |
| 21 | **Overlapping concepts** (Polish vs Transforms vs Command Mode vs Auto Cleanup vs Styles), which Wispr itself admits it is "still refining" | Official (H) [WN 2026-04-24, 05-01] | One coherent "rewrite" model with clear levels |

### 11b. Parity checklist derived from this inventory (my synthesis, for Halo planning)

- **P0 (users will expect these from day one):** hold-to-talk on Fn plus hands-free double-tap and toggle; Esc to cancel; a floating HUD with resting, recording and processing states (draggable to an edge, follows the cursor's display, hide for 1 hour); paste into any app with clipboard restore; Paste last transcript and Copy last transcript; filler removal and backtracking; spoken punctuation and lists; context-aware casing and spacing through Accessibility; a dictionary with corrections and auto-learning from edits; voice snippets; mic picker with ranking and AirPods warning; start and stop sounds; history with raw vs cleaned text, audio replay and retry; crash recovery of audio; multilingual output with a quick language switcher; onboarding with permission checks, mic test and shortcut test.
- **P1 (strong differentiators Wispr already has):** per-app Styles; Command Mode on a selection; Transforms (Polish and Prompt Engineer) with a diff view; IDE file tagging and variable recognition; audio ducking and media pause; Insights (WPM, streaks); Scratchpad; meeting capture of system audio plus mic with a live transcript, summaries (TL;DR, Next Steps with owners, Decisions) and chat across meetings; meeting detection; an MCP server exposing notes.
- **P2 (can wait):** team, admin and SSO features; leaderboards and shareable cards; consent-notice automation; imports from Granola, Otter and Fireflies.

---

## 12. Contradictions found in Wispr's own materials

1. **Dictation cloud storage:** "Stores dictation transcripts, audio and history on Wispr's servers" [H-data] vs "doesn't currently change what Wispr stores" [H-security].
2. **HIPAA plus Notetaker:** the pricing page says "On BAA accounts, Notetaker and Scratchpad are disabled" [PR], but the help docs say Notetaker works alongside a BAA [H-security][H-summary].
3. **Local meeting audio retention:** 14 days [H-nt-start][H-nt-dictate] vs a default of 7 days [H-summary].
4. **Notetaker languages:** 21 [H-nt-lang] vs 22 (2026-10-06 note via releasebot) [RB].
5. **Canto launch date:** what's new and the research post say 2026-09-17 [WN][CANTO], but the Canto-1 results post says "launched on September 3" [CANTO1].
6. **The home page banner** still reads "Wispr raises $81M to build the Voice OS" (the pre-Series-B total) [HOME], even though the $280M round was announced on 2026-08-17 [SERIESB].
7. **SOC 2 scope:** the pricing page lists it "on every plan" and also as an Enterprise feature [PR].

---

## 13. Sources

All URLs were retrieved on 2026-11-30 unless noted.

**Official: release notes, pricing and marketing**
- [WN] What's new: https://wisprflow.ai/whats-new
- [PR] Pricing: https://wisprflow.ai/pricing
- [HOME] Home: https://wisprflow.ai
- [FEAT] Features: https://wisprflow.ai/features
- [DC] Data Controls (last updated 2026-08-18): https://wisprflow.ai/data-controls
- [VIBE] Vibe coding: https://wisprflow.ai/vibe-coding
- [CANTO] Canto research post (2026-09-17): https://wisprflow.ai/canto
- [CANTO1] Canto-1 results (2026-11-09): https://wisprflow.ai/canto-1-results
- [CANTO2] Introducing Canto-2 (2026-11-24): https://wisprflow.ai/post/introducing-canto-2
- [ARENA] Voice Arena Dictation Bench post (2026-11-12): https://wisprflow.ai/research/voice-arena
- [TECH] Technical challenges, CTO (2025-09-26): https://wisprflow.ai/research/technical-challenges
- [SERIESB] Series B post (2026-08-17): https://wisprflow.ai/post/series-b
- [AUDIT] New independent audit: https://wisprflow.ai/post/new-independent-audit (seen via search result only)

**Official Help Center** (prefix https://docs.wisprflow.ai/articles/)
- [H-what] 2772472373-what-is-flow
- [H-setup] 3152211871-setup-guide
- [H-req] 1036674442-supported-devices-and-system-requirements
- [H-first] 6409258247-starting-your-first-dictation
- [H-handsfree] 6391241694-use-flow-hands-free
- [H-shortcuts] 2612050838-supported-unsupported-keyboard-hotkey-shortcuts
- [H-bar] 1790396454-move-and-dock-the-flow-bar-on-desktop
- [H-bartrouble] 5002934560-why-is-the-wispr-bar-is-not-appearing-or-disappearing
- [H-format] 5373093536-how-do-i-use-smart-formatting-and-backtrack
- [H-cleanup] 4283510616-auto-cleanup-control-how-much-flow-edits-your-dictation-beta
- [H-caps] 4518230910-why-flow-capitalizes-words-mid-sentence-and-how-to-control-it
- [H-styles] 2368263928-how-to-setup-flow-styles
- [H-command] 4816967992-how-to-use-command-mode
- [H-transforms] 8068950331-how-to-use-transforms-beta
- [H-mic] 9192039587-using-wispr-flow-discreetly-microphone-guide
- [H-firstwords] 3566082841-fix-missing-first-words-in-transcriptions
- [H-dict] 4052411709-teach-flow-your-words-with-the-dictionary
- [H-snip] 5784437944-create-and-use-snippets
- [H-context] 4678293671-feature-context-awareness
- [H-ide] 6434410694-use-flow-with-cursor-vs-code-and-other-ides
- [H-term] 6478598909-using-flow-with-linux-wsl-and-terminal-applications
- [H-rdp] 7336156466-use-flow-with-remote-desktops-citrix-rdp-vdi
- [H-lang] 3191899797-use-flow-with-multiple-languages
- [H-accuracy] 4048537120-what-to-expect-from-flow-accuracy-and-known-limitations
- [H-usage] 8760230576-your-usage-tab-track-your-dictation-stats-in-wispr-flow
- [H-voice] 7470830521-voice-profile-updates-when-the-update-your-voice-profile-notification-appears
- [H-notif] 2250194357-customize-notification-preferences-by-category
- [H-mute] 7231650589-auto-mute-music-while-dictating-on-macos-how-audio-detection-works
- [H-data] 9609615338-private-cloud-sync-and-data-sharing-preferences-in-wispr-flow
- [H-security] 3467817258-security-and-compliance-faq
- [H-delete] 4465314211-delete-transcripts-and-history-in-wispr-flow
- [H-network] 2021284475-configure-your-network-for-wispr-flow
- [H-upload] 7689167034-can-i-upload-audio-files-to-wispr-flow-for-transcription
- [H-nav] 5096240724-navigating-the-wispr-flow-app-desktop-ios-and-android
- [H-sync] 5284722493-sync-flow-across-your-devices
- [H-a11y] 3941699399-keyboard-and-screen-reader-accessibility-in-wispr-flow
- [H-scratch] 9618237082-using-the-scratchpad-to-save-and-edit-notes
- [H-mcp] 9551372685-connect-an-mcp-client-to-wispr-flow-remote-mcp-server
- [H-connectors] 9962971864-connectors-in-wispr-flow-connect-disconnect-and-organization-blocked-connectors
- [H-modelerr] 3155947051-troubleshooting-guide-for-no-model-available-error
- [H-plans] 9559327591-flow-plans-and-what-s-included
- [H-freecap] 4760791189-free-tier-weekly-word-cap-and-bonus-words-remove-desktop-trial-experiment
- [H-nt-start] 3665250541-getting-started-with-notetaker-beta
- [H-nt-settings] 9319084321-notetaker-settings-explained-beta
- [H-nt-offline] 5810080970-offline-meeting-recording-in-notetaker
- [H-nt-dictate] 8175153619-dictating-during-a-meeting-with-notetaker-beta
- [H-nt-lang] 3512887047-use-notetaker-with-multiple-languages
- [H-summary] 1422535682-flow-summaries-in-notetaker-beta
- [H-ask] 5694642921-ask-wispr-chat-with-your-meetings-and-notes-beta
- Help Center index: https://docs.wisprflow.ai (8 collections, 153 articles)

**Official archived changelog** (Wayback Machine snapshots of roadmap.wisprflow.ai/changelog/...)
- [CL-whisper] https://web.archive.org/web/20250321074754/https://roadmap.wisprflow.ai/changelog/ocean-use-flow-everywhere-with-whispering-mode-in-beta (2024-08-05)
- [CL-command] https://web.archive.org/web/20250321072446/https://roadmap.wisprflow.ai/changelog/pray-command-mode-and-smarter-text-insertion-in-beta (2024-08-28)
- [CL-bar] https://web.archive.org/web/20250321070350/https://roadmap.wisprflow.ai/changelog/pointup2-new-flow-bar-flow-pro (2024-09-24)
- [CL-dict] https://web.archive.org/web/20250321072023/https://roadmap.wisprflow.ai/changelog/with-smart-dictionary-beta-flow-now-learns-your-words (2025-01-14)
- [CL-win] https://web.archive.org/web/20250321080320/https://roadmap.wisprflow.ai/changelog/flow-for-windows-is-live (2025-03-12)
- [CL-ios] https://web.archive.org/web/20250429164822/https://roadmap.wisprflow.ai/changelog/pro-users-enjoy-early-access-to-flow-for-ios-sparkles (2025-03-18)
- [CL-home2] https://web.archive.org/web/20250521041130/https://roadmap.wisprflow.ai/changelog/sparkles-introducing-flow-home-20-sparkles (2025-05-09)
- [CL-notes] https://web.archive.org/web/20251008092032/https://roadmap.wisprflow.ai/changelog/your-thoughts-now-organized-across-devices-thoughtballoon (2025-06-03)
- [CL-filetag] https://web.archive.org/web/20251008090121/https://roadmap.wisprflow.ai/changelog/introducing-file-tagging-with-flow-in-cursor-tada (2025-07-31)
- [CL-hipaa] https://web.archive.org/web/20251008095059/https://roadmap.wisprflow.ai/changelog/hipaa-ready-security-for-everyone-hospital (2025-08-07)
- [CL-teams] https://web.archive.org/web/20251008103031/https://roadmap.wisprflow.ai/changelog/upgrades-for-teams-shared-dictionaries-voice-snippets-enterprise-grade-security (2025-08-19)
- [CL-varrec] https://web.archive.org/web/20251008104459/https://roadmap.wisprflow.ai/changelog/variable-recognition-for-developers-with-file-tagging-already-built-in (2025-08-28)
- [CL-styles] https://web.archive.org/web/20260210183317/https://roadmap.wisprflow.ai/changelog/personalized-styles-make-wispr-flow-sound-more-like-you (2025-10-29)
- [CL-teams2] https://web.archive.org/web/20260210175414/https://roadmap.wisprflow.ai/changelog/flow-pro-is-now-for-teams-too-with-free-14 (2025-11-07)
- [CL-android] https://web.archive.org/web/20260306021032/https://roadmap.wisprflow.ai/changelog/wispr-flow-is-now-live-on-android-robotrocket (2026-02-23)

**Third-party**
- [TC-B] TechCrunch, Series B (2026-08-17): https://techcrunch.com/2026/08/17/wispr-raises-280m-at-2b-valuation-as-it-looks-beyond-dictation/
- [WIKI] Wikipedia: https://en.wikipedia.org/wiki/Wispr_Flow
- [WU] Wensen Wu forensic investigation (v1.4.752, logs from 2026-04-03 and 04-04): https://wensenwu.com/thoughts/wispr-flow-investigation
- [HN-1] Show HN FreeFlow (2026-02-16): https://news.ycombinator.com/item?id=47040375
- [HN-2] Non-cloud alternative thread (2026-09-22): https://news.ycombinator.com/item?id=49809670
- [HN-3] Tracking and screenshots thread (2026-04-15): https://news.ycombinator.com/item?id=47781148
- [NYT] NYT Magazine column (2026-08-19; not read directly, headline via a repost): https://www.nytimes.com/2026/08/19/magazine/ai-dictation-app-wispr.html
- [TC-DELVE] TechCrunch on the Delve allegations: https://techcrunch.com/2026/03/22/delve-accused-of-misleading-customers-with-fake-compliance/ (date per the URL; via a competitor's citation)
- [VOIBE] Competitor blog listing incidents (biased): https://www.getvoibe.com/resources/is-wispr-flow-safe/
- [EESEL] Review aggregator (resource-usage anecdotes): https://www.eesel.ai/blog/wispr-flow-pricing
- [TP] Trustpilot (profile removed): https://www.trustpilot.com/review/wisprflow.ai
- [RB] Releasebot mirror of release notes: https://releasebot.io/updates/wispr-flow

---

## Independent verification

- **Verifier:** adversarial re-check on 2026-11-30 (US time; some server timestamps read 2026-12-01 UTC). I did not rely on the report's own reading of any source.
- **Method:** I re-downloaded every cited primary page with curl and read the raw text: the docs.wisprflow.ai articles, wisprflow.ai Data Controls, Pricing, What's new, the 2025-09-26 and 2026-11-09 research posts, the Series B post, TechCrunch, and the Wensen Wu write-up. I also ran fresh web searches and checked the PricingSaaS pricing-page tracker, a GitHub issue that quotes Wispr docs, and HTTP redirects on retired help articles. Help Center "last updated" ages are relative to 2026-11-30.
- **Verdict key:** Confirmed means a primary source says it today. Outdated means a newer dated source supersedes it. Refuted means a primary source contradicts it. Unverifiable means no primary source was found.
- **Overall:** all 10 decision-critical claims hold up against primary sources. No claim is refuted. The corrections are nuances, plus several pricing and packaging details that changed in November 2026 and that the body has not caught up with (see the missed items).

### Verdicts

| # | Claim (short) | Verdict | Evidence (primary source and what it says) | Correction or nuance |
|---|---|---|---|---|
| 1 | Dictation is cloud-only with no offline mode; desktop records offline and offers a retry | **Confirmed** for desktop (H) | Data Controls (last updated 2026-08-18): "Transcription always occurs on the cloud." What is Flow: "transcription requires an internet connection" and "retry the saved audio when Flow offers that option". Use Flow hands-free: "Being offline does not block or stop desktop dictation; Flow warns and saves audio for retry if transcription fails." | The retry is manual (Retry or Recover in History, or Retry on the error notice) and only works within the 14-day audio window; it does not happen automatically on reconnect. Android blocks starting offline ("No internet. Try again later."). iOS had an on-device draft fallback called "Turtle Mode" (missed item 1), so the TL;DR line "No mode does on-device ASR" is too absolute for iOS. The desktop claim stands. |
| 2 | Latency budget under 700 ms; targets of about 200 ms each for ASR, LLM and network; 54% fewer desktop dictations over 1 s after Canto-1 | **Confirmed** (H, vendor claim) | Technical challenges (2025-09-26): "within 700ms of when they stop speaking ... E2E ASR inference in <200ms, E2E LLM inference in <200ms, and have a maximum networking budget of 200ms". Canto-1 results (2026-11-09): "latency budget of under 700 milliseconds ... covers speech recognition, formatting, OS latency, and network latency"; "dictations that take longer than a second to appear have dropped by 54% on desktop and 37% on mobile". | Everything here is self-reported, with no methodology and no absolute p50 or p95 numbers. The 2025 post presents 700 ms as what users expect and the 200 ms figures as goals ("We need to optimize..."), not as measured results. The same post says "most personalization data must live on a user's device". |
| 3 | Default macOS bindings, binding rules and the 20-minute session cap | **Confirmed** (H) | Hands-free article (updated about 4 days earlier): Fn and Fn+Space; Ctrl+Opt and Ctrl+Opt+Space on Macs without Fn; "double-tapping your push-to-talk shortcut within half a second"; Esc is "the remappable default"; "warns at 19 minutes and stops at 20". Shortcuts article: "up to four shortcuts and Cancel supports one"; "3 or fewer keys"; Middle Click and Mouse 4/5 (Mac also Mouse 6 to 10). Terminal article: Ctrl+Cmd+V and Ctrl+Cmd+C. Command Mode article: Fn+Ctrl. Transforms: Opt+1 and Opt+2. Scratchpad: Opt+S. Notetaker settings: "Mac: Option + M", and triple tap is on by default. | The 20-minute cap applies to desktop. Android is capped at 5 minutes, and desktop has a hard stop at about 21 minutes. Opt+S is assigned only when Scratchpad is enabled and those keys are unused. Shortcuts are per device and do not sync. |
| 4 | Clipboard paste with restore; up to 1 s to snapshot; restore about 0.5 s after the app reads it; some formats lost; chunked plain-text paste into the Claude Code and Codex CLIs | **Confirmed** (H) | Starting your first dictation: "waits up to one second for the app to hand over your existing clipboard" and "A saved clipboard is restored about half a second after an app takes the text"; Office and Illustrator objects fall back to text, links, files and one image. IDE article: "Mac CLIs: Flow pastes long dictations into Claude Code and Codex CLIs in plain-text parts". | Chunked CLI paste is documented for Mac only. Wispr's docs contradict each other on a copy you make during the restore window: the first-dictation article says it "can be overwritten", while the accuracy and terminal articles say Flow restores "never overwriting something you copied in the meantime". In busy apps the dictation can stay on the clipboard for about 7 s. |
| 5 | Flow Bar: states, buttons, docking, display follow, hiding, hover controls, capture exclusion | **Confirmed** (H) | Flow Bar article (updated about 2 days earlier): "resting, recording, or processing"; "bottom, left, and right drop zones" with bottom as the default; "follows your cursor's display, not the focused window"; "Hide for 1 hour" on right-click, and "Show Flow Bar at all times" off hides it indefinitely. First dictation: "plain Push to talk has no stop or cancel button". What's new: hover language picker (2026-03-31), wand icon for Transforms, "the mic switcher on the Flow bar" (2026-08-21). Scratchpad article: the button "is hidden by default". | Screen-capture exclusion is a Notetaker setting. It excludes the Flow Bar only while a meeting is recording or reconnecting, and excludes an open Notepad at all times once enabled. The main window and Settings are never excluded. The docs do not say the mic switcher appears only on hover. The right-click menu opens only at rest. |
| 6 | Auto Cleanup levels, backtracking, spoken punctuation, no automatic em dashes, Accessibility-based casing, English-only Styles | **Confirmed** (H) | Auto Cleanup (updated about 17 days earlier): None, Light ("When no level is set"; "Removes filler words and fixes grammar") and Medium ("may reword phrases for clarity and conciseness"). Smart Formatting and Backtrack: "Flow removes the whole abandoned attempt"; "Flow avoids inserting em dashes automatically". Context Awareness: Mac requires Accessibility; Flow matches capitalization, spacing and punctuation to surrounding text. Styles: Formal, Casual, very casual and Excited; "Style formatting applies in English only." | Styles are set per app **category** (Personal, Work, Email, Other), not per individual app. Very casual is Personal-only, and Excited is limited to Work, Email and Other. Mac and Windows default every category to Formal. Windows needs no permission for context reading. |
| 7 | Context Awareness payload, with screenshots off by default; forensic report of Electron plus a Swift helper, a CGEventTap, Opus over gRPC to Baseten, and metadata uploads with sharing off | **Confirmed**; docs H, forensic M (one source) | Context Awareness (updated about 6 days earlier): "on by default on Mac and Windows"; "app information, on-screen text, conversation text and participants, and coding variable and file names"; only the domain is sent, except paths for meet.google.com, discord.com and zoom.us; the screen-capture option "is off by default". Wu write-up (dated 2026-04-04, Flow 1.4.752): `Identifier=com.electron.wispr-flow`; a Swift helper "built with Xcode 26.0.1"; a CGEventTap; "Initialized OPUS encoder"; "grpcBaseten at model-v31pl413.grpc.api.baseten.co"; "Usage data sharing is off, only uploading metadata". | Wu worked from the app's own logs, its local database, codesign output and binary strings, and states that "No network traffic interception" was used. The build analyzed is from April 2026, while desktop is now on 1.6.x. I found no newer teardown, so the Electron finding may be stale. One third-party site claims a Swift rewrite, but that is unverified and conflicts with Wu. Wispr discloses the metadata upload itself: its Data and Privacy article says word count, duration, app, URL, timestamp and similar details still upload with training off. Wu's stuck-key incident used a custom Option+Space binding. I found no public response from Wispr. |
| 8 | Dictionary features; static snippets; Command Mode (paid only, experimental, off by default, Perplexity search); Transforms with 8 custom prompts and a 3,000-word limit | **Confirmed**, with one correction (H) | Dictionary article: "Correct a misspelling", 60 characters per entry, import up to 1,000 items or 3 MB. What's new (2026-03-31): "Star important words ... Flow prioritizes them". Data Controls: Auto-add to Dictionary "monitors the text box where it pastes text". Snippets: "On desktop, the text is static; dynamic variables such as today's date aren't supported." Command Mode: "off by default", in Settings, Experimental; "Searches open Perplexity in your default browser". Transforms: "You can add eight custom prompts"; desktop transforms accept 1 to 3,000 words. | Command Mode is **not strictly paid-only**. It also works on "free personal trials with days remaining", on Enterprise, and on past-due paid subscriptions. Without one of those, the shortcut silently does nothing. The current Dictionary article mentions neither starring nor auto-learning; those come from What's new and Data Controls. |
| 9 | Notetaker launch dates, bot-free capture, summary structure, Ask Wispr (skills, Memory, Gmail), MCP for meetings but not dictations, transcripts always in the cloud, Mac sleep ends a recording | **Confirmed** (H) | What's new: Notetaker on Mac 2026-08-05, Windows 2026-09-15 and iOS 2026-11-19; skills 2026-10-30 (Flow 1.6.1324 or later). Summaries article: a TL;DR, Next Steps "grouped by owner", "Decisions Made"; "By default, Mac sleep ends recording at the sleep boundary". Ask Wispr: Wispr Memory; Gmail send with "about five seconds for Undo". MCP article: reads meeting summaries, notes, transcripts, attendees, calendar data, shared notes and Scratchpad notes, and not dictations. Data and Privacy: "Notetaker transcripts and summaries are stored in Wispr's cloud, with no setting to opt out." | On Windows, sleep does not end the recording; gaps are marked instead. iOS Notetaker records in-person conversations only, not calls. Data Controls says "You can configure notetaker transcript retention in Settings > Data and Privacy", so you can change how long transcripts are kept but not whether they go to the cloud. If an org policy blocks Notetaker sync, the audio stays on the device and no transcript or summary is produced, because there is no local transcription fallback. Gmail sending needs an explicit confirmation. |
| 10 | Pricing tiers; $280M Series B at $2B on 2026-08-17 | **Confirmed**, with caveats (H; tracker data M) | Plans article: Free gets a "2,000-word allowance; 5,000-word maximum" on Mac and Windows; Pro is "$15/user/month or $144/user/year"; Growth is $23 or $33 a month ($18 or $26 a month billed annually); Enterprise is "Custom". Pricing-page comparison table: MCP and the Gmail, Slack and Notion connectors are ticked only for Pro and for full seats. Series B post and TechCrunch (both 2026-08-17): "$280 million in Series B funding at a $2 billion valuation, led by ... Menlo Ventures". | (a) According to PricingSaaS, the pricing page has shown no exact free word count since about 2026-11-01; it now says "Limited words per week". The free-cap article says allowances differ "by platform and account", so 2,000 and 5,000 are the documented desktop defaults, not a guarantee. (b) The pricing-page FAQ says the Free plan includes "MCP access so your notes work in Claude, ChatGPT, and other AI tools", which contradicts the page's own table. The MCP help article names no tier. Treat "MCP is Pro and above" as contested (M). (c) Growth seats are called "Collaboration seat" ($23 a month), "Limited seat" ($18 a month billed annually) and "Full seat". The pricing table gives every Growth seat Notetaker, with 30-day history on Limited seats, while the Plans article calls the cheaper seat "Dictation only". (d) Notable Capital, NEA and others also took part in the Series B. |

### Important things the report missed or now has outdated

1. **iOS "Turtle Mode", an on-device fallback (M that it existed, L on its current status).** A Help Center article titled "Turtle Mode on iOS: on-device drafts and tap-to-insert" (https://docs.wisprflow.ai/articles/2752539613-turtle-mode-on-ios-on-device-drafts-and-tap-to-insert) described an on-device rough draft made only when the cloud is unreachable. A GitHub issue created 2026-11-28 quotes it (https://github.com/CodyBontecou/vox.md/issues/215). As of 2026-12-01 04:15 UTC, that URL returns HTTP 301 to "Retry and recover a failed transcription" (https://docs.wisprflow.ai/articles/2503460374-retry-failed-transcriptions). The new article says "Retry needs a connection" and does not mention Turtle Mode, which suggests the feature was retired. So Wispr has shipped at least one on-device speech path, on iOS. For Halo: even a cloud-first vendor decided a local fallback was worth shipping.
2. **Free Notetaker meetings are now unlimited on the pricing page (outdated in the body).** The comparison table shows "Meetings recorded: Unlimited*" for every plan, with the footnote "Meeting recording is subject to abuse limits" and 30-day note history on Free. PricingSaaS dates the change 2026-11-21 to 2026-11-22. The Getting Started with Notetaker article still says "The default cap is 50 recordings weekly", and the pricing FAQ still mentions a weekly meeting limit. The "50 meetings a week" in section 2 and in section 11 row 6 is therefore probably outdated, and Wispr's materials disagree with each other.
3. **HIPAA and Notetaker (contradiction #2 in section 12 has moved).** The pricing page now says "HIPAA-ready dictation and Notetaker with a signed BAA on Growth and Enterprise. Scratchpad is disabled on BAA accounts." The Plans article says the BAA "covers dictation and Notetaker". PricingSaaS dates this change 2026-11-07. Only the table footnote ("On BAA accounts, Notetaker and Scratchpad are disabled") and an admin-portal tooltip described in the Data and Privacy article still say otherwise. The weight of current evidence is that Notetaker is covered.
4. **Trials may no longer start automatically (L to M).** PricingSaaS reports that the pricing page dropped the automatic 14-day Pro trial on signup in the week of 2026-08-03. The URL slug of the free-cap article also mentions a "remove desktop trial experiment". The Plans article still says "Default trials last 14 days", so the 14-day default in section 2 is uncertain.
5. **Free mobile limits changed, and the docs disagree.** PricingSaaS (M) reports that Android free dictation went from unlimited to 1,000 words a week on 2026-09-21, and that the mobile number disappeared from the pricing page in 2026-10. The free-cap article describes "one shared total" across devices, including the iOS keyboard. The Plans article says mobile is pooled separately with its own reset (Sunday 23:45 UTC). That is a contradiction section 12 does not list.
6. **A contradiction about clipboard restore** that section 12 does not list (see claim 4).
7. **iOS Pro can be billed weekly** through the App Store (Plans article). Minor.
8. **The CTO post (2025-09-26) also says** "privacy constraints (most personalization data must live on a user's device)" and plans a hardware device for "late 2026 (at the earliest)". This supports Halo's on-device context-graph direction.
9. **Engineering lesson from the Wu write-up (my synthesis).** Wispr used an active `kCGEventTapOptionDefault` tap that hands events to another process over asynchronous IPC. A missed key-up left Right Option "stuck", and the app swallowed 145 spacebar presses in about 10 minutes. For Halo:
   - Keep hotkey state inside the tap callback, in the same process.
   - Suppress events only for the exact configured chord.
   - Reconcile modifier state against `CGEventSource.flagsState(.combinedSessionState)` instead of trusting an internal key-down set.
   - Re-enable the tap on `kCGEventTapDisabledByTimeout`.

### Sources added by this verification (retrieved 2026-11-30)

- PricingSaaS tracker for Wispr Flow (third party, M): https://pricingsaas.com/companies/wisprflow and https://pricingsaas.com/companies/wisprflow/diffs/2026D323
- Retry and recover a failed transcription (target of the Turtle Mode redirect): https://docs.wisprflow.ai/articles/2503460374-retry-failed-transcriptions
- GitHub issue quoting the Turtle Mode article (2026-11-28): https://github.com/CodyBontecou/vox.md/issues/215
- All other evidence above comes from URLs already listed in section 13: [DC], [H-what], [H-handsfree], [TECH], [CANTO1], [H-shortcuts], [H-command], [H-transforms], [H-scratch], [H-nt-settings], [H-first], [H-term], [H-ide], [H-accuracy], [H-bar], [WN], [H-cleanup], [H-format], [H-styles], [H-context], [WU], [H-dict], [H-snip], [H-summary], [H-ask], [H-mcp], [H-data], [H-security], [H-plans], [H-freecap], [H-nt-start], [H-nt-offline], [PR], [SERIESB] and [TC-B].
