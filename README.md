<p align="center"><img src="Design/Brand/logo/halo-banner.png" alt="Halo" width="640"></p>

# Halo

Halo is a native macOS app for speaking into your Mac. It is planned to do two jobs, fully on your Mac:

1. **Dictation everywhere.** Hold a key, speak, let go, and clean text appears in whatever app you are typing in. It is planned to match Wispr Flow's dictation features without sending your voice anywhere.
2. **Meetings and notes.** Record any call without a bot joining it. Halo writes the transcript, the summary and the action items on your Mac, then lets you ask a local assistant about everything you have said and heard.

> **Development preview.** Halo now includes local system-wide dictation with on-device cleanup, a floating bar, and a notch island for dictation on a notched Mac (Show Halo in: Automatic, Notch, or Floating bar). Meetings and always-on stay on the floating bar. The main window is your library: Home, Ask, Notes, Meetings and Dictations, with Timeline, List and Calendar views, search with operators, and a Command-K palette. Notes are Markdown with links, backlinks, properties, daily notes, templates and a version for every save, and a dictation with no text field also lands in today's note. Ask answers questions about your dictations with a language model on your Mac and cites what it used; Quick Ask (⌃⌘K) asks from any app. Model downloads, guided setup, diagnostics, an encrypted Dictations history with replay, retry and crash recovery, and a personal dictionary with learning, snippets and word boosting are included. Meeting capture records calls and in-person conversations on your Mac as two tracks, with live captions and a final transcript; telling the voices on a call apart and summaries are still to come. Real-app insertion, real-call meeting checks and on-device notch checks are still in progress. See [the notch checklist](openspec/changes/add-notch-island/tasks.md) and [the product roadmap](docs/research/00-synthesis.md).

## What exists today

- A native Swift app (AppKit lifecycle, SwiftUI views) with a menu bar item and a library window (below) in the Touchstone design language.
- Two embedded XPC services, `HaloSpeech` and `HaloLLM`, that answer a health ping. `HaloSpeech` hosts speech recognition and the cleanup model (below); `HaloLLM` hosts local language models (below).
- A speech recognition service in `HaloSpeech`, built on [FluidAudio](https://github.com/FluidInference/FluidAudio) 0.18.5:
  - Parakeet Ultra loaded on the CPU and Neural Engine (never the GPU) when the app starts, then kept ready for as long as Halo runs. The service checks every model file's SHA-256 again just before it loads it.
  - English falls back to Parakeet v2 when it is installed, then to Apple's on-device speech recognizer. Japanese and Mandarin go to Apple's recognizer when its language is already installed on the Mac. The service never downloads anything.
  - Batch transcription for up to 15 seconds of speech and a sliding window for longer dictation, a key-down prewarm, and a scheduler that puts dictation ahead of background work on the Neural Engine.
  - An explicit language for every dictation: 25 European languages, plus Japanese and Mandarin. Only English, German, French, Spanish, Portuguese, Italian and Dutch are not marked beta; the other eighteen European languages, Japanese and Mandarin are marked beta. There is no automatic language detection.
  - Onboarding's Try it step feeds it a few seconds from the microphone, and a Debug launch argument feeds it audio from a file (see [Build from source](#build-from-source)). Settings remembers the dictation language between sessions.
- A local language model service in `HaloLLM`, built on [mlx-swift](https://github.com/ml-explore/mlx-swift) 0.31.4 and [mlx-swift-lm](https://github.com/ml-explore/mlx-swift-lm) 3.31.4. Ask is its first user; the meeting notes and Command Mode changes will follow.
  - The tier default language models are pinned by commit and SHA-256: Qwen3.5-4B (16 GB Macs), Qwen3.5-9B (32 GB) and Qwen3.6-35B-A3B (48 GB and up), all MLX 4-bit, Apache-2.0.
  - Halo loads a model with its own loader: it checks the files first, reads only the tensors the text model needs, in small chunks that pause while you dictate, and keeps one main model in memory.
  - Before it loads or runs anything, it checks that the work fits in free memory. Interactive requests go ahead of background work, which is paused at the next step and resumed after. While you hold the dictation key, and for 1 s after your words land, the service starts no GPU work.
  - Under memory pressure it clears its cache and pauses background work; at critical pressure it cancels its work, unloads the model and exits, and loads the model again on the next request.
  - After a language model is downloaded, Halo checks on this Mac that it loads and answers correctly and measures its speed. Those results stay on this Mac and contain no text.
  - A bundled catalog holds Halo's own lab results for the tier defaults (Ask and notes tests in `Evals/llm-gate/`), so Halo can name the best main model for each Mac.
- A model store: a registry that pins Parakeet Ultra (Core ML) and s1-mini (Q4_K_M GGUF) to a Hugging Face commit, a size and a SHA-256 for every file; downloads through [swift-huggingface](https://github.com/huggingface/swift-huggingface) 1.0.1 that resume after an interruption; a SHA-256 check of every file at download; at each launch a check of every installed model against a stamp of its last full SHA-256 check (size, inode and modification time), with a full SHA-256 only when the stamp is missing or no longer matches (Verify Now in Settings always hashes); and readiness tracking per model (missing, downloading, verifying, ready, failed). The registry also pins Parakeet v2 (Core ML, English) as an optional fallback. It is an unchecked checkbox, not part of the recommended download. It also pins Parakeet CTC 110M (Core ML, 103 MB, CC BY 4.0) for word boosting, which onboarding never offers; Settings › Dictionary and Settings › Models download it when you ask. The speech service uses Parakeet Ultra (and v2 when installed) for speech and s1-mini for cleanup. The registry also pins the three tier default language models, which are not part of onboarding. Language model downloads run one at a time and can be paused and resumed; thanks to the stamp, a 20 GB model is not hashed again at launch unless its files changed. Onboarding starts the download of Ultra and s1-mini with your consent; Debug builds also have launch arguments for it (see [Build from source](#build-from-source)).
- First-run onboarding in its own window, with no account and no sign-in:
  - **Microphone**, where the Halo mark fills with your voice and one line tells you whether to speak up, move back, or keep going (“Sounds good.”), the input device's name, a notice when the input is a Bluetooth headset (it drops to call quality), and a clear state when no microphone is connected.
  - **Typing into apps** and the **Fn key**, named the way your macOS names them: Accessibility on macOS 26, Device Control and Data Access on 27.0 to 27.2, and Input Monitoring plus System & App Protection Override on 27.3 and later, where Halo also detects whether you allowed all apps or only chosen ones. Each step says in one line what Halo does and does not do with the permission, opens the exact System Settings pane with a small guide panel beside it, and notices the change within a second without a relaunch. If macOS only applies a change after a restart, the step offers Quit and Reopen. Every step can be skipped (without typing permission, Halo copies your words and you press ⌘V) and fixed later.
  - **The model download** lists models that are not on this Mac yet as checkbox rows. Parakeet Ultra and s1-mini start checked. The line is "Recommended for this Mac." and it hides after you change a check. The button names the checked download, for example "Download 2 models (1.1 GB)". There is no assistant checkbox. The download runs in the background while you grant permissions, from huggingface.co. Rows then show bytes, rate and time left, and a hallmark with the verified SHA-256. Download Later skips it; the same button, or the one on Try it, starts the checked download whenever you want. You can finish setup before it ends: the download keeps going, and if Halo quits first it resumes at the next launch.
  - **The model check.** Once a model's files check out, Halo proves the model runs on this Mac before you reach Try it. Speech models transcribe a fixed sentence spoken by a macOS voice into memory (no microphone, nothing recorded or saved); s1-mini cleans a fixed short sentence. All of it runs on your Mac, in the background, and never while you dictate or use Try it. While a model waits its turn its row shows a still track; while it loads and runs (the first load after an install or a macOS update compiles the model, about 11 s for Parakeet Ultra), a graphite segment travels the track and, after 3 s, the elapsed time counts up. A passed row reads `ready · 0.07 s`, the measured time on this Mac, beside the SHA-256 hallmark. A model that fails says so in one sentence with Check Again; if Parakeet Ultra fails, dictation uses the next engine that passed (Parakeet TDT v2, then Apple Speech) and the row says which, or offers "Use Parakeet TDT v2" or "Use Apple Speech". If s1-mini fails, dictation uses Halo's rules until it passes; a busy Mac that makes s1-mini miss the check's time limit only delays the check. A check cut short because the speech engine stopped or took too long to start runs again at the next launch. If no macOS voice can speak the sentence (none is English, or it fails three times), the check accepts the ready model without a time. After setup, a model you chose that fails its check shows one toast, "Parakeet Ultra didn't pass its check on this Mac.", with Settings, which opens Settings › Models. The check runs again once after a macOS or Halo update. If you dictate while that first load after a macOS update is still running, Halo types with the next engine that is ready, and after a second of writing the bar says "Getting ready after the macOS update". If a model's files are damaged, Halo never downloads it again on its own: one toast names the model, the download size and huggingface.co, with Repair and Not Now.
  - **Try it** lets you dictate inside Halo using the chosen key or the on-screen button. It needs microphone access. The result shows the engine and the time from the end of speech to text. On first use, Halo starts with Fn unless the Globe key has a system action or the attached keyboards lack an Fn key. In those cases it starts with Control and Option. The mark fills while you speak and shows the writing streak while Halo prepares the text. It uses the engine that passed its check, and waits, naming the engine, while that check runs.
  - **Shortcuts** lets you choose Fn, Right Option, Right Command, or Control and Option. Practice holding to talk, locking hands-free, pausing, cancelling, and pasting or copying the last transcript. The practice shows a demo without recording or pasting. A conflict identifies the affected chord and offers a key change or a path to the relevant settings. **Any app** then lets you try dictation in another app.
  - Open **Help › Keyboard Shortcuts** (Command-/) to see your current keys after setup. The menu bar menu shows the active chords, and **Settings › Dictation › Show All Shortcuts…** opens the same list. VoiceOver uses Control and Option, so while it runs Home, the notch, the menu bar menu, Diagnostics, this list and setup's shortcut list say so instead of telling you to hold them. If Fn is your key and Control and Option is only the extra chord, Halo tells you to hold Fn instead. Your choice is kept, Start Dictation and Dictate still work, Settings does not say the reserved chord still works, and the usual instructions return when VoiceOver turns off.
  - Closing the window keeps your place; the menu bar item's "Finish Setting Up Halo…" or a Dock click resumes it.
- **Dictation anywhere.** Hold Fn to talk and release to insert. Double-tap to lock hands-free, enable Fn + Space as a lock shortcut, or select toggle mode. You can pause and resume within a session of up to 60 minutes. Esc cancels insertion and keeps the words available through **Paste Last Transcript** or **Copy Last Transcript** in the menu bar. The idle event tap listens only for modifier changes. Dictation runs on this Mac without network access.
- **Cleanup, on this Mac.** Before Halo types, it removes filler words, applies spoken corrections such as "scratch that" and "actually", formats spoken punctuation (and, with the model, lists of three or more items), and matches capitals and spaces to the text around the cursor. English dictations of up to 40 words go through S1-mini by Superwhisper, run on the CPU inside `HaloSpeech` from a llama.cpp build compiled from source (CPU only, linked statically), with a 250 ms deadline. Halo checks every model answer and falls back to its own rules when an answer adds, drops or rewrites words. Longer dictations, German, French, Spanish, Portuguese, Italian and Dutch (each with its own rules), the other Parakeet Ultra languages (repeated words and spacing), Japanese and Chinese (spacing only), Low Power Mode, terminals and code editors use rules only, so the model never rewrites what you say there. The raw words are one Option-click away: hold Option in the menu bar menu for **Paste Last Transcript as Spoken** and **Copy Last Transcript as Spoken**, or choose **Undo AI Edit** on the dictation in Dictations. Settings › Dictation has the Cleanup section (on or off, Standard, Casual or Very casual, Format lists, Match the text around the cursor, and the Keep my wording in app list), and onboarding's Try it shows the cleaned text, the words as spoken and its hallmark.
- Halo writes directly to supported native fields and pastes in other apps. It checks the result when the focused field permits read-back. Clipboard restoration depends on clipboard access, size and whether another app changed the clipboard. A focus change can leave the transcript waiting for Paste Last. When macOS refuses Halo's clipboard write, Halo sends no Paste, says so, and keeps the transcript for Paste Last; it puts your earlier clipboard back only when clipboard access still allows it and nothing newer was copied.
- **Settings › Dictation** lets you choose the key, shortcuts, language and microphone, with a live level meter. **Settings › General** controls opening Halo at login.
- Dictation, onboarding's Microphone step and Try it, and the Settings level meter share one microphone input. It runs only while something is listening, so the orange microphone indicator is off otherwise. Each listener gets its own audio from the moment it starts, never earlier (a second Try it attempt never resends the first), and the input level is measured every audio cycle (about 11 ms) instead of every 100 ms. The end of a dictation no longer waits a fixed 100 ms for the last audio: Halo keeps the audio up to the instant you release the key, normally within one audio cycle, and Try it keeps its last word the same way. Pausing a dictation turns the input off when nothing else uses it. The input follows the microphone chosen for dictation and is rebuilt after a device change, sleep and wake, or a restart of the system audio service. An in-process paired check against the old capture path shows no slower dictation; the same check on the real microphone and in real apps is still pending.
- **The library window.** The main window opens on your library, everything on this Mac and nothing from the network:
  - A brain-first sidebar. Each section appears only once the feature behind it is built, so there are no placeholder screens: today that is **Home** (⌘1), **Ask** (⌘2), **Notes** (⌘3), **Meetings** (⌘4) and **Dictations** (⌘5), with Folders and Tags below them, and **Trash** while it holds a deleted note, chat or meeting. People, Graph, Action items and Inbox join in their order as they ship, and ⌘1 to ⌘9 follow their position (Ask, Notes and Meetings moved Dictations from ⌘2 to ⌘5). The footer names the installed speech model "On this Mac" and opens Settings › Models; with no model it is a Get a speech model button.
  - View modes in the toolbar and the View menu on Home: **Timeline** (⌥⌘1), a day-by-day ledger with times in a mono gutter; **List** (⌥⌘2), a sortable table with multi-select; and **Calendar** (⌥⌘3) on Home, with Week and Month grids you can move through from the keyboard. Halo remembers the mode for each section.
  - Home's **Timeline** reads the way time does: older above, newer below, on a thin rail with one mark per item (a filled dot for a dictation; notes and meetings will get a square and a ring when they ship, so the shape, not the color, names the kind). It opens on now: a now line with the current time sits in the middle of the window, and scrolling up loads older days as you go, with the day you are reading pinned under the Lens bar. More than two hours between two items of one day shows a quiet "3 hours later" marker. Times read the way your Mac writes them ("2:18 PM", or "14:18" on a 24-hour clock), and long titles wrap in full. The now line turns gold only while Halo is listening. A new dictation draws in above the now line (the rail extends, the dot appears, then the words) in under 400 ms; scrolling never animates, and with Reduce Motion everything appears at once. Once the now line is out of view, **Now** appears in the Lens bar (and Scroll to Now in the Command-K palette) to bring you back; Back from an item returns to the rows you were reading. VoiceOver reads the items in time order and the now line as "Now" with the time.
  - The **Calendar** header puts the previous arrow, **Today** and the next arrow before the week or month title, and the Week and Month switch on the trailing edge.
  - The **Lens** above Timeline and List: one range (All time, Today, This week, This month or a custom range) that filters Home's views and search the same way (the Dictations list always shows every dictation). When it hides everything, the window says what range is empty and offers Show All Time.
  - Dictation rows read as the first line of what you said, with the app, length and any marker (Recovered, Not transcribed) under it, as in Dictations; a search hit shows the matching passage instead. Click once or press Return to open a dictation, ⌘[ goes back, and ⌘C (or Copy in the row's menu) copies the selected dictations' text. Copy is a normal copy you ask for, and VoiceOver says "Copied". Edit › Undo says so when a change can no longer be undone.
  - **Search** (⌘⇧F) in the toolbar, full text over the encrypted library, with operators: words, `"exact phrases"`, `OR`, `-word`, parentheses, `content:`, `type:`, `after:2026-12-01`, `before:`, and `has:audio`. Results are grouped by kind with the matching words set in semibold, follow the Lens range, and arrive in under 100 ms (p95) on a 10,000-item library on an M4 Max. An operator Halo can't use yet says so under the field instead of quietly matching nothing.
  - The **Command-K palette** (⌘K): go to a section, switch the view, search, open Settings or Diagnostics, page the Calendar, Copy Last Transcript while one exists, New Chat, Quick Ask and Stop All while a reply writes, ranked as you type. Its last row, Ask Halo "{what you typed}", opens a new chat with your words in the field; Return sends them.
  - Every row and calendar day has a VoiceOver label, and the whole window works from the keyboard. The dictation shortcut recorder in Settings refuses a chord the library's menus use.
  - Notes, folders, nested tags (such as `#project/halo`), the Trash view (Restore, Delete Now, Empty Trash), Move to Trash (⌘⌫), ⌘O Open Quickly (type a title that does not exist yet for **Create note**), and the `file:`, `tag:` and `path:` search operators. Home and search list notes; templates stay out of both.
- **Notes, on this Mac.** Markdown notes like Obsidian, kept in the encrypted library:
  - **Writing.** New Note (⌘N) opens an Untitled note in the selected folder (an empty one is discarded when you leave it). The editor shows the Markdown with its syntax dimmed, never hidden; **View › Reading View** (⇧⌘E) renders it with tables, task boxes, callouts, footnotes, images, PDFs, and other notes or single blocks embedded with `![[Note]]` or `![[Note#^id]]`. `[[`, `#` and `^` complete note titles, headings, blocks and tags, `@` completes notes and dates (today, tomorrow, yesterday), `/` opens slash commands, and the **Format** menu wraps the selection in Markdown (Bold ⌘B, Italic ⌘I, Strikethrough, Highlight, Inline Code, Headings, Checklist, Link ⌘K). Edit › Find finds and replaces, ⌘+, ⌘− and ⌘0 change the text size, and Halo makes no automatic text changes (no autocorrect, smart quotes or predictions). Titles are unique among notes outside Trash.
  - **Links.** ⌘-click (or ⌘Return) follows a `[[link]]` in the editor and a click follows it in the Reading view, to a heading or a block when the link names one; a link to a note that does not exist yet creates it. Renaming a note rewrites every link to it in one step you can undo. The inspector (⌥⌘I) shows Properties (typed: text, list, number, checkbox, date, link), Links (backlinks with their lines, outgoing and not-created-yet links, and unlinked mentions of the title or its `aliases` with Link and Link All), Outline, and History.
  - **History.** Every save is a version: Halo saves 2 seconds after you stop typing, at least every 10 seconds while you keep typing, and whenever you leave the note. History lists them with a line diff, Restore This Version, Open As Of (the note and its links as they were then) and Remove from History; **File › Save Version…** (⌥⌘S) names a version so thinning never drops it. Edit › Undo covers changes Halo made outside the editor too, such as a rename's link rewrites or a dictation added to Today.
  - **Today.** ⌘T, **Open Today** in the menu bar item, or an optional global shortcut you record in Settings › Notes opens today's note, created from your daily template. A dictation with no text field is added to it under the time you said it, in your Mac's 12- or 24-hour clock (Settings › Dictation › **Also add to Today**, on unless Keep dictations is Don't keep), and the Today note keeps those words until you delete them. **Templates** are notes too (`{{title}}`, `{{date}}`, `{{time}}` and date formats); New Note from Template… and Edit › Insert Template… use them.
  - **Dictating into a note.** With a note focused, a dictation goes straight into it at the cursor, with no clipboard use. The note toolbar's Dictate item starts and stops a hands-free dictation.
  - **Where text came from.** Text you paste or drop from another app is marked as not written in Halo (a thin margin rule, and a VoiceOver rotor "Text from outside Halo"); Edit › Mark as My Own Writing clears it. Pasted web pages become Markdown (Paste and Match Style ⌥⇧⌘V keeps plain text). Pasted or dropped images and PDFs (up to 100 MB) are stored encrypted with the note.
  - **Settings › Notes** has the daily note title format (with a live preview) and template, the Open Today shortcut and Keep formatting when pasting. **Settings › Privacy** can allow Writing Tools, Look Up, Translate and Services in Halo's text; they are off by default because they can send text to Apple.
- Health checks at launch, on wake and when Halo becomes active. **Help › Halo Diagnostics** (also in the menu bar item) lists each permission with its regime and scope, the Fn and Globe key settings, secure input, clipboard access, the code signature, the models and the speech engine, each with what it means and one fix. Copy Report copies a plain-text report of codes and states, including the key listener's state, with no transcript, audio, file paths or names, and its button reads "Copied" for a moment. When something Halo needs stops working after setup, including a key listener macOS refused, the menu bar item leads with "Halo Needs Attention".
- A floating bar while you dictate. It does not take focus. Listening fills an hourglass from the bottom as you speak, under a liquid edge that laps with your voice and goes flat when you stop. Writing shows a dark hourglass with one gold streak. When the text lands, the lower half fills and the mark turns once. Paused freezes and shows a pause badge. Pause is on the bar; Hide for an hour, until next launch, or while you present is still planned.
- **The notch.** On a Mac with a notch, the capture wings wrap the notch and show the elapsed time while you dictate. They spring open on hover; choose click instead in Settings › Dictation. As the pointer approaches, the notch's lower edge swells gently toward it and leans your way, with no bounce; clicks beside and below the notch still reach the menu bar and the app underneath, and Reduce Motion or On click turns it off. The dial's icon tools let you pause, copy the last transcript, choose a microphone or open Dictations, with an optional shelf of recent dictations. Meetings and always-on capture are not built yet.
- **Notices as toasts.** Halo shows its own notices (a dictation that could not be typed, recovered dictations, dictionary updates, Library and import results, and meeting outcomes) as a small toast in the current Halo window, or in a panel that never takes focus from the app you are typing in. Each toast keeps its one action, such as Paste, Open or Undo, which runs once. If the notch is showing something when a toast appears, its outline brightens once in a neutral tone and fades. Settings › General › Notices controls attention and background notices and how long notices stay visible. Screen sharing can capture the notch and toasts. Choose **Hide While Presenting** in Halo's menu or press **⌃⇧⌘H** before sharing.
- An encrypted library on this Mac. Halo keeps dictations, meetings, notes and audio in one SQLCipher database under `~/Library/Application Support/<bundle id>/HaloData.noindex`. The key stays in the login keychain and never leaves the app. Audio is sealed in one-second frames, and deleting a recording destroys the key that opens it. Halo stores note history and Undo with each note, including Trash retention and Delete now, and stores folders and nested tags for notes with Undo as well, and note attachments as separately encrypted files next to the database. The recovery screen is not built. The Trash view lists deleted notes and meetings with Restore and Delete Now. A Debug launch with `-HaloSeedStore YES` writes one known row and one silent second so the file can be checked from a script. Losing the login keychain before the recovery screen exists loses the library, because the secret has not been shown.
- **Dictations.** Every dictation is kept in the encrypted library, written while you speak, so a crash or force quit loses at most about the last second (about ten seconds if the Mac loses power). At the next launch Halo transcribes a cut-off dictation on your Mac, never types it, and says once "Recovered 1 dictation." with Open. The Dictations section lists your dictations by day, and the toolbar search field searches them with the same operators as Home. Click once or press Return to open one. Each one shows its text, a hallmark (on this Mac, the model, the time it took), a fineness line (how much of the text is your own words, such as "92% your words, 8% cleaned up"), a player for its audio (a picture of the recording with an elapsed-time ruler that stays at the top while you scroll, the words turning darker as they play, click a word to start there, and speeds from 0.5× to 3× with the pitch kept; Halo remembers your speed), Retry with another installed speech model (the new words get your current dictionary and are cleaned again, and the previous text is kept, so Restore or Edit › Undo and Redo can go back), Copy and Delete. When cleanup changed a dictation, Undo AI Edit shows the words as spoken, and for the most recent dictation Paste Last Transcript then pastes them; Redo AI Edit goes back to the cleaned text. A recovered dictation is cleaned too. A dictation of only filler words types nothing and is kept with the words as spoken. With no text field, a toast says where the words went: "Saved to Dictations." with Open in Dictations, "Saved to Dictations and Today." or "Saved to Today." with Open Today, and "Copied. Press ⌘V to paste." when neither keeps them (see Notes above). A dictation aimed at a password field in an app Halo may type into is not typed and not kept (no Dictations entry, no audio, and it does not replace the last transcript), and Halo says "Not typed into a password field, and not kept." Where Halo may not type (typing not allowed, or an app outside Chosen apps only), it cannot see the field, so such a dictation is copied and kept like any other it could not type. Home lists each dictation by its first words and opens it in Dictations. **Settings › Privacy** chooses how long dictations (30 days by default; 24 hours, 7 days, Forever or Don't keep) and their audio (7 days by default, or Until transcribed, 24 hours, 30 days or Same as dictations) are kept, asks before a shorter choice (or Reset Settings) deletes anything, and has Delete All Dictations. With Don't keep, a dictation recovered after a crash or one that could not be transcribed keeps its audio for 24 hours so it can be transcribed. **Settings › Advanced** can hide the fineness line. Each dictation also keeps how long you spoke, how many words you said and your time zone at the time, for speaking insights later; no figure is shown yet.
- **Ask.** Ask questions about your dictations and meetings in the Ask section or in **Quick Ask** (⌃⌘K from any app, a small panel above the Dock that never takes over the app you are in). Halo searches your encrypted library, writes the answer with the language model on your Mac and puts a numbered citation after each claim; hover or focus a citation to see the passage, play the dictation or open it. With no language model yet, Ask shows the passages it found and offers Get Model…. Attach files or paste long text (kept as encrypted files beside the library) and click a card to preview it, edit a sent message and switch between versions, branch a chat into a new one, stop a reply, or queue a follow-up while one writes. Several chats can write at once; **Ask › Stop All** stops them. If the model does not fit in free memory right now, Ask offers a smaller installed model for that one reply. Rename a chat from All Chats. **Ask About This** (⌘J) opens Ask scoped to the section you are in. Chats are in the encrypted library, searchable from the toolbar, and Move to Trash keeps them 30 days with Undo; Empty Trash erases them with any trashed notes and meetings after saying how many of each. Quitting waits only while a reply is writing or still being saved, and if a reply cannot be saved Halo offers Quit Anyway, so logging out or restarting never waits on Ask. When an answer finishes while you are elsewhere, Halo shows an "Answer ready" toast with Open (or "Ask could not finish a reply" if it failed), never naming the chat and never as a system notification, and after 30 seconds of work a small ring with the number of chats working sits beside the closed notch. The notch dial has Quick Ask too. The menu bar item has Ask Halo…, Continue the last Quick Ask chat, and the running count. **Settings › Ask** chooses the model (Same as main model, or any installed model that passed its check), the Quick Ask shortcut, when Quick Ask starts a new chat (15 minutes by default), how long chats are kept (Forever by default; 1 year, 90 days or 30 days, asking first with the count), shows how much space chats use, and has Delete All Chats… (to Trash with Undo, or Erase Immediately). **Web search** is None by default; with a SearXNG instance or your own Exa key (kept in your Keychain), Ask shows each public query and sends it only after you approve it, labelled as leaving this Mac. Reset Settings turns it off and removes the address and the key.
- **Meetings.** Press Option-Cmd-R anywhere (or choose Record Meeting in the menu bar item) to record a call or a conversation. Halo records your microphone and the call's audio as two separate tracks on this Mac, never mixed and never sent anywhere, labelled Me and Others. A meeting started while no other app uses the microphone counts as in person: Halo records only the microphone, labels it "In the room" and never turns stray system audio into "Others"; the In person switch in the meeting's header changes it. Each meeting opens in the main window's Meetings section, from its list, the bar or Open Meeting in the menu bar item; with no meetings yet, Meetings offers Record Now, and search finds meetings by their title and by what was said. Live captions appear there while people talk (Japanese and Mandarin get their transcript after the meeting); when you stop, Halo writes a more accurate final transcript on your Mac with a hallmark, and **Redo Final Transcript** runs it again, for example in another language. When Zoom, Teams, Webex, Slack, FaceTime, Discord or a browser starts using the microphone, the floating bar asks, for example "Zoom is using your mic." with Record and Not now; Halo never starts recording on its own. The first meeting shows one consent sentence before any audio is recorded, then the **Meeting audio** permission (macOS calls it System Audio Recording; the row reads Allowed only after a silent self-test reads real audio) and optional **Calendar** access, which names the meeting after the event and stops recording when the event ends. Later meetings show a short reminder to tell people you're recording, with Copy Message; other notices wait until it has been on screen for its full time. While recording, the menu bar item shows the meeting's time beside the Halo mark, even during a dictation and while the bar is hidden for presenting, and the floating bar fills its hourglass with the louder side's voice and shows a gold dot, "Recording" and the time, with Pause and Stop (Option-Cmd-P pauses while the meeting's window is in front). Dictating during a meeting still works, and the meeting keeps "You dictated here" instead of your dictated words. Halo stops on its own when the call or the calendar event ends, after 15 minutes without speech, at sleep or when the disk is nearly full, and a toast says why, with Resume where it can (and Delete, to Trash with Undo, when no one spoke), while the meeting's page keeps Resume for 2 minutes; those buttons only ever act on that stop, never on a later meeting or one already deleted. Every meeting notice except the call offer is a toast. Audio is written in one-second encrypted pieces, so after a crash Halo says "Recovered 1 meeting." and finishes the transcript; if a piece cannot be written (for example a full disk), recording stops and every piece written before it is kept. Your side's audio is kept for 30 days and the call's audio for 7 days by default (**Settings › Privacy** has Keep my meeting audio, Keep call audio and Delete All Meeting Audio; transcripts stay). If the final transcript fails, the audio is kept at least 7 days after the meeting so you can try again, and the meeting names the day it goes. A deleted meeting waits in **Trash** for 30 days with its title, transcript and audio (still encrypted, still playable), and Restore puts all of it back, finishing the final transcript if the meeting was deleted before it was written; the audio windows keep running in Trash (audio past its window is erased there too, and Restore returns the meeting without it), and Delete Now, Empty Trash or the 30-day purge erase the meeting with its audio. Meeting audio is stored as 16-bit PCM, about 32 KB a second per track. **Settings › Meetings** has the shortcut, the call offers, the silence stop, the reminder, both permissions, Set Up Meetings… and two small optional models, a voice detector for the silence stop and an echo remover for calls on speakers (20.7 MB together, downloaded from huggingface.co when you choose). Speaker diarization is not built yet: everyone you hear through your Mac is one "Others" track. Checks on real Zoom and Meet calls are still pending.
- **Your words, spelled your way.** Settings › Dictionary lists the names and terms Halo should spell your way, in every app: add, search, star ("listened for first"), give a word "sounds like" spellings, remove, and import a word list (plain text, CSV or TSV, up to 1,000 rows). After speech recognition Halo compares what it heard with your dictionary and writes your spelling when they match closely, while leaving ordinary words alone ("the sentry at the gate" stays as it is with "Sentry" in the dictionary). When you start dictating, it can also use the names on screen (the window title, the text around your cursor and, in Mail, Messages, Slack and Teams, the names in the conversation) for that dictation only. Every edit can be undone with Edit › Undo. On the Earnings-22 benchmark of real earnings calls, Halo's spelling pass raised the share of spoken names written correctly from 58.6% to 71.6%, and 85.8% with word boosting.
- **Word boosting.** With the 103 MB Parakeet CTC 110M model downloaded (Settings › Dictionary shows the line and the Download button, which says it leaves this Mac), Halo also listens for up to 50 of your words while it transcribes an English dictation, on the CPU and Neural Engine of your Mac.
- **Halo learns from you, never by watching you type.** Correct a dictation in Dictations (Correct…, ⌘E) and Halo learns the spelling at once, with "Halo will write “Siobhan” for “Shivon”." and Undo. Fix a word Halo typed and dictate into the same field again: after it sees the same fix twice, Halo learns it and says so on the bar, with Undo. Select a word in any app and use Teach Halo (a shortcut you record in Settings › Dictation, or the menu bar item), or choose Services › Add to Halo Dictionary. Settings › Dictionary › Learned lists what Halo learned and the fixes it has seen once, to add or dismiss. Learn from my corrections and Use names on screen are switches in Settings › Dictation.
- **Every change is visible.** In Dictations each word Halo replaced has a dotted underline; click it to see why ("from your dictionary", "a name on screen", "a word Halo learned", "the snippet …") and undo it, which also stops Halo from making that replacement again. The Changes list under the text does the same from the keyboard.
- **Snippets.** Settings › Snippets saves text you type often under a phrase you say, such as an address or a link. Snippets can include `{date}`, `{time}` and `{clipboard}`, show a live preview while you edit them, work in every app and language, and import from plain text, CSV, TSV or macOS Text Replacements. In terminals a snippet is pasted on one line and never runs.
- Build, lint, test and docs checks through `make`, and GitHub Actions CI. `make lint` includes an offline contrast check of the Touchstone palette (`Scripts/design-contrast/check.py`): it keeps the colors in `DESIGN.md` and `Design/System/tokens.json` in agreement and checks every declared text, control and graphic pairing against its WCAG floor (4.5:1 for text, 3:1 for graphics) in light, dark and both High Contrast appearances. It measures token values, not rendered glass.

## Planned features

### Dictation (planned)

- Always-on capture: the separate, opt-in background recording source proposed for the local library. It is not a dictation mode. See [always-on capture and time views](docs/research/15-always-on-timeline.md).
- Per-app writing styles, and the `{cursor}` and `{selection}` snippet variables.
- Command Mode and Transforms: edit selected text by voice, with a preview of the change before it is applied (16 GB Macs and up).

### Meetings and notes (planned)

- Speaker diarization: a label for each voice on a call, worked out on your Mac after the meeting, applied to new and stored meetings and named from the calendar's attendees. It needs a newer Xcode toolchain first.
- Summaries from templates: TL;DR, decisions with quotes, and action items with owners and due dates, each linked back to the moment in the transcript.
- Reminders before calendar meetings, and export to Markdown and PDF.
- More of the library: Calendar Year and Day views, a Board for action items, a Graph view, People pages, search by meaning alongside full-text search, and `person:` in search.
- More of the second brain: a live preview that hides Markdown syntax off the cursor line, import of Markdown folders and Obsidian vaults, export with a git history, hover previews, bookmarks, Smart collections and side-by-side notes, and a knowledge graph of your notes, meetings, people and decisions over time, with a graph view you can filter by timeline.

### Local assistant (planned)

- Ask questions across your meetings, notes and dictations, with citations.
- Built-in tools plus your own [MCP](https://modelcontextprotocol.io) servers. Edits inside Halo run on their own, each recorded with Undo, unless they follow instructions found in text from other people, which asks first; anything that leaves your Mac (sending, posting, changing a remote service or files outside Halo) asks first by default, with a per-tool setting.
- Swap in other models from Hugging Face. Halo tests each model on your Mac before it is used for a job.
- Optional read-only access for other assistants through a local MCP server, off by default.

## Privacy and local-first

Halo is designed so your voice and your words never leave your Mac.

- Speech recognition and cleanup run on your Mac today, in the `HaloSpeech` service, which never downloads anything and never writes what you said to a log. Your notes, every version of them and their attachments stay in the encrypted library on your Mac. Library search runs on your Mac over the encrypted library, and Halo never logs what you searched for or what it found. The language model service runs on your Mac too and never downloads anything itself. Summaries and the assistant are planned to run on your Mac. There is no account, no cloud processing and no telemetry.
- The library is encrypted on disk (SQLCipher, with the key in the macOS login keychain), and deleting a recording destroys its key. Deleting a dictation deletes its record and its audio key, removes its words from the search index and deletes its audio file; macOS local snapshots (up to 24 hours) and your own backups can still hold an encrypted copy. The recovery screen is not built yet. Until it is, the recovery secret stays in the login keychain and is not shown, so losing that keychain loses the library.
- The only planned network traffic is downloading models you choose, update checks you can turn off, tools you connect yourself, a separate model server you enable (Halo cannot verify where it runs), and remote images or links in notes that load only when you click them. An Offline switch blocks all of it, including those clicks.
- Today the only network traffic is the model download you start in onboarding (Get Started, or Download in the model list later) or in Settings (Models, or the word boosting Download in Dictionary), the meeting models you download in Settings › Meetings or the first meeting's setup window, or that a developer starts with a launch argument (below), sent to `huggingface.co` without any token, and a remote image in a note that you click Load image (or Load All) on. That request goes only to the image's `https` address, which the placeholder names, without cookies, a cache or a referrer; an `http` image is only a link. A web link in a note opens in your browser on a click and is marked "Opens in your browser"; a mail link opens Mail, and any other kind of link asks first. Offline in Settings › Privacy stops model downloads and remote images in notes. Halo makes no other request; builds from this repository have no update feed, so they never check for updates. The microphone runs during system-wide dictation, while a meeting records, while the onboarding Microphone or Try it step is on screen, and while Settings is the key window, Microphone is allowed and no dictation is listening, paused or finishing. That Settings capture feeds the Dictation level meter. It stops when Settings is no longer the key window, a dictation starts, or Microphone is no longer allowed, and it keeps only the live level. While the input runs, Halo holds at most the last 30 seconds of it in memory and erases that when the input stops. Onboarding and Settings audio and its text stay in memory and are never written to disk or a log; a dictation and its audio are written only to the encrypted library, never to a log.
- While a meeting records with Meeting audio allowed, Halo also records the sound other apps play (every app except Halo itself) as the meeting's second track. Both tracks and the transcript are written only to the encrypted library, never to a log. With Calendar allowed, Halo reads your calendar only when a meeting starts, when an app starts using the microphone and when you open Settings › Meetings; it keeps the event's title and series on the meeting, never its attendees, and nothing leaves your Mac.
- When Halo can type into the focused app, insertion reads that element's role, subrole and whether selected text is settable, then the whole accessibility value and the caret, to check that the words landed. With cleanup and Match the text around the cursor on, Halo also reads up to 16 characters before and 8 after the cursor once, when a dictation starts, to fit capitals and spaces; it never does in a password field, over a selection, in a terminal or in a Keep my wording in app, keeps those characters in memory for that dictation only and never sends them to another process. When a dictation starts in an app you allowed Halo to control, that same one read, within 60 ms, can also take the window title, about 2,000 characters around the cursor and, in Mail, Messages, Slack and Teams, the names in the conversation (Use names on screen), and, when you dictate again into the field it just typed into, that field around the cursor (Learn from my corrections). It never reads a password field, a terminal or a browser's address bar. Names on screen are used for that dictation only; nothing it reads is kept unless it ends up in your dictated text or becomes a learned spelling you can see and remove. Your dictionary and snippets stay in the encrypted library; up to 50 words go to Halo's own speech service for word boosting, on your Mac, and the cleanup model never sees them. It never takes screenshots and never records the screen.

Details and sources: [Privacy model](docs/research/00-synthesis.md#8-privacy-model).

## System requirements

Today's build targets macOS 26.0 on Apple silicon (arm64 only). The memory, disk and model figures below are for the planned features.

| | Requirement |
|---|---|
| macOS | 26.0 or later (26.2 or later recommended for assistant features). macOS 27 supported. |
| Mac | Apple silicon (M1 or later). Intel Macs are not supported. |
| Memory | 8 GB works for dictation and meetings; 16 GB or more recommended for the assistant and Command Mode. |
| Disk | about 1.7 GB for speech and cleanup models; 3 to 21 GB more for an assistant model, depending on your Mac's memory. |

Speech and cleanup start checked on every Mac. Assistant models are not a checkbox. Planned assistant defaults:

| Memory | Speech | Cleanup | Assistant and summaries |
|---|---|---|---|
| 8 GB | Parakeet Ultra (Core ML) | s1-mini | Qwen3.5-4B for notes after calls; assistant off by default |
| 16 GB | Parakeet Ultra | s1-mini | Qwen3.5-4B |
| 32 GB | Parakeet Ultra | s1-mini | Qwen3.5-9B |
| 48 GB or more | Parakeet Ultra | s1-mini | Qwen3.6-35B-A3B |

Models download on first run and are never bundled with the app. About lists each model's license and attribution, including "S1-mini by Superwhisper" (Apache-2.0 with its naming term).

Halo › Settings… has General, Dictation, Dictionary, Snippets, Meetings (once the library is open), Notes, Models, Privacy, Advanced and About. The microphone meter runs only while the Dictation pane is showing. Help › Acknowledgements opens About at its Acknowledgements section. Models lists the speech and cleanup models on this Mac. Its This Mac line shows how much memory Halo can use for language models (on an 8 GB Mac, how much to free), and installed language models appear as rows with their role, whether they are in memory, whether they fit this Mac, size, revision, the SHA-256 hallmark, Verify Now, Show in Finder and Remove… buttons. About names Halo’s own license and lists the libraries the language model service ships with and their licenses. The language model Download row, Best for this Mac and Use as Main Model… are built but stay off until the first feature that uses a language model ships. A model that is not downloaded yet is a checkbox row. Recommended speech and cleanup start checked, with "Recommended for this Mac." until a check changes (and only while a recommended model is still to download), and the button under the list names the checked download. A paused, failed or too-large download keeps its checkbox and says what happened, with Verify Now, Remove or Discard. A model you remove stays removed: Halo does not download it again at launch until you ask. Storage counts every model on this Mac, language models included, and a stopped language model download can be discarded there. An installed model shows its size, revision and a SHA-256 hallmark once the files check out, then "Ready" with the time its check measured on this Mac (for example `0.07 s on this Mac`), or the check's failure sentence with Check Again, which reruns the check (Verify Now only re-hashes the files). Privacy Policy and Terms open inside Halo. A button that leaves the Mac, such as View source on GitHub, opens in your browser and says so. Welcome says that continuing agrees to the Terms.

## Build from source

Requirements: an Apple silicon Mac on macOS 26.0 or later with **Xcode 26.0.1** selected (`xcode-select -p`). Python 3 from macOS is used by the design token generator.

```sh
git clone https://github.com/camkeith/halo.git
cd halo
make bootstrap     # checks the Xcode version, installs the Metal Toolchain and the pinned XcodeGen, generates Halo.xcodeproj
make dev-signing   # optional, recommended: a local signing identity so macOS permissions survive rebuilds
make build         # builds the Debug app into build/DerivedData
make run           # builds and opens Halo
```

`make dev-signing` creates a self-signed code-signing identity ("Halo Local Development") in its own keychain under `~/Library/Developer/HaloDevSigning/`, with a random password in a file only you can read there. It needs no Apple account and no admin rights, never changes your login keychain or trust settings, and adds that keychain to the end of your keychain search list (it prints the list before and after). From then on `make build`, `make run` and `make test` sign Debug builds with that identity, so macOS privacy permissions (Microphone, Accessibility and so on) keep applying after a rebuild. Without it, builds are signed ad hoc and macOS treats every rebuild as a new app. Running it again is safe; `make dev-signing-remove` restores the search list and deletes the keychain and its folder.

Debug builds identify as `io.github.camkeith.halo.dev` (services `.dev.speech` and `.dev.llm`); Release builds keep `io.github.camkeith.halo`. Build and run through `make`: builds started from the Xcode window are signed ad hoc and do not keep permissions. Things to know:

- The first Debug launch after the switch to the `.dev` ids compiles the speech model for the Neural Engine once (about 10 s on an M4 Max); later launches use the cache. The old cache folder `~/Library/Caches/io.github.camkeith.halo.speech` that earlier Debug builds created may be deleted.
- Debug and Release share one model store, so installed models are not downloaded again.
- The certificate is valid until 2036. When it expires, or when you remove and recreate the identity, Debug builds need their macOS permissions granted again once.

At launch Halo pings both services and logs the round trip (subsystem `io.github.camkeith.halo`), and logs one health line of codes (for example `health regime=accessibility mic=granted typing=full hotkey=ready ...`, never a device name or path).

The first launch opens onboarding. To see it again in a Debug build, quit Halo and run `defaults delete io.github.camkeith.halo.dev` (this removes all Debug defaults).

To check which permissions macOS has granted the Debug app without opening System Settings, launch it with `-HaloPermissionProbe <absolute file>`. It writes a JSON object (`microphone`, `accessibilityTrusted`, `listenEventPreflight`, `postEventPreflight`) to that file, prints `probe done` (or `probe failed: <reason>`) and quits, before any service or window starts. It requests nothing. Launch it through `open`, so macOS attributes it to Halo and not to your terminal:

```sh
open -W -n build/DerivedData/Build/Products/Debug/Halo.app --stdout /tmp/probe.log --args -HaloPermissionProbe /tmp/probe.json
cat /tmp/probe.log /tmp/probe.json
```

To run the model check on every installed model without the onboarding window, launch the Debug app with `-HaloSelfTestProbe <absolute file>`. It uses the real speech service, keeps its results in memory (the stored results are untouched), appends one JSON line per model with codes and milliseconds (for example `{"model":"<id>","ok":true,"engine":"ultra","ms":74,"loadMs":1330}`) and quits:

```sh
open -W -n build/DerivedData/Build/Products/Debug/Halo.app --args -HaloSelfTestProbe /tmp/selftest.jsonl
cat /tmp/selftest.jsonl
```

Release builds have no such argument.

`-HaloTapProbe <absolute file>` does the same for Meeting audio: it runs the silent self-test once (a muted tap on Halo's own process), writes `{"buffers":n,"verdict":"granted"}` or `"notGranted"` to that file and quits. On first use it can raise macOS's System Audio Recording prompt. Launch it through `open` in the same way. Release builds have no such argument.

To download the onboarding models (Parakeet Ultra, then s1-mini, about 1.12 GB; keep at least 3 GB free) in a Debug build:

```sh
open build/DerivedData/Build/Products/Debug/Halo.app --args -HaloInstallOnboardingModels YES
log stream --predicate 'subsystem == "io.github.camkeith.halo" AND category == "models"'
```

Models go to `~/Library/Application Support/io.github.camkeith.halo/Models` (interim; they move to the app group container in a later change), excluded from Time Machine. An interrupted download resumes when you run the command again, and every launch re-checks the installed files. Release builds have no such argument. To remove the models, quit Halo and delete that folder.

To write one encrypted library row and one silent second of audio (Debug builds only; Release builds have no such argument):

```sh
open build/DerivedData/Build/Products/Debug/Halo.app --args -HaloSeedStore YES
log stream --predicate 'subsystem == "io.github.camkeith.halo" AND category == "store"'
```

The log line `store opened` names the cipher and the cache cap. It does not name the marker text. The database is under `~/Library/Application Support/io.github.camkeith.halo.dev/HaloData.noindex`. Quit without granting a permission if onboarding appears.

To download Parakeet v2, the optional English fallback (464 MB), in a Debug build:

```sh
open build/DerivedData/Build/Products/Debug/Halo.app --args -HaloInstallModel parakeet-tdt-v2-coreml
```

The same argument installs the meeting models, `silero-vad-coreml` (the voice detector, 1.1 MB) and `localvqe-coreml` (the echo remover, 19.6 MB).

To try the language model service in a Debug build (Release builds have none of these arguments), install a tier default through Halo's store, then send it a prompt. Each run logs ids, milliseconds, rates and byte counts only (category `llm`); the prompt and the reply go only to the output file:

```sh
open build/DerivedData/Build/Products/Debug/Halo.app --args -HaloInstallModel mlx-community/Qwen3.5-4B-MLX-4bit
open -W -n build/DerivedData/Build/Products/Debug/Halo.app --args -HaloLLMPrompt "Reply with exactly the word OK" -HaloLLMOutput /tmp/llm.json
log stream --predicate 'subsystem == "io.github.camkeith.halo" AND category == "llm"'
```

`-HaloLLMModel <id>` picks another installed model. `-HaloLLMDemo preemption` runs a 16k-token background request and, 1 s later, an interactive one, and logs the preemption and the resume. `-HaloLLMPressure warning` or `critical` makes the service run its memory-pressure handler. `-HaloLLMLoad background-prefill`, `switch-loop` or `load-loop` runs a GPU load until Halo quits, for the dictation-under-load check.

To try the speech service on a recording (Debug builds only; Release builds have none of these arguments), make a 16 kHz mono WAV file and pass it at launch. Halo streams it to `HaloSpeech` at real-time pace, cleans the transcript with the app's cleanup settings and writes the cleaned text next to the file as `<file>.txt`:

```sh
say -o /tmp/u.wav --file-format=WAVE --data-format=LEF32@16000 "The quick brown fox jumps over the lazy dog. Please move the design review to Tuesday at three."
open build/DerivedData/Build/Products/Debug/Halo.app --args -HaloTranscribeFile /tmp/u.wav
log stream --predicate 'subsystem == "io.github.camkeith.halo" AND category == "speech"'
```

`-HaloTranscribeLanguage <code>` picks the language (default `en`; for example `de`, `ja`), and `-HaloTranscribeRepeat <n>` repeats the run, waiting 12 s before each repetition. The log shows which engine served it and one `endOfSpeechToText ms=` line per run, never the text.

Measured end of speech to final text on the dev Mac (Apple M4 Max, 48 GB, macOS 26.1 build 25B78, on AC; an optimized Debug-configuration build, `make build BUILD_SETTINGS='SWIFT_OPTIMIZATION_LEVEL=-O'`; 12 s idle before each run, then the key-down prewarm; n = 20 each):

| Utterance | p50 | p95 |
|---|---|---|
| 6.3 s | 79 ms | 82 ms |
| 2.8 s | 68 ms | 139 ms |

The budget is length-aware ([synthesis section 7](docs/research/00-synthesis.md#7-performance-budgets)): p50 at most 70 ms up to 3 s and at most 85 ms up to 6.5 s, p95 at most 160 ms up to 15 s, on an M4 Max. Methods and conditions are in `openspec/changes/add-speech-service/design.md` (D13).

`make test` never touches the network or that folder. Two opt-in suites check the real Hugging Face downloads and the registry pins (about 4.3 MB, never in CI):

```sh
HALO_NETWORK_TESTS=1 swift test --package-path Packages/HaloModels --filter 'HubNetworkTests|RegistryPinTests'
```

An opt-in suite runs the installed speech models on audio made with `say` (it needs Parakeet Ultra installed; its meeting cases also time the final pass on a 10-minute recording and run the voice detector and the echo remover when they are installed; it reads the store without writing to it and never downloads; never in CI):

```sh
TEST_RUNNER_HALO_MODEL_TESTS=1 make test
```

With s1-mini installed, the same run also sends the 83 cleanup cases in [Evals/cleanup](Evals/cleanup/README.md) through the cleanup model for each style, checks the gates and writes `build/cleanup-harness/<style>.jsonl`. Add `TEST_RUNNER_HALO_CLEANUP_LATENCY=1` (on AC power, nothing else heavy running, ideally with `BUILD_SETTINGS='SWIFT_OPTIMIZATION_LEVEL=-O'`) to also check cleanup latency. `make test-core` runs the same cases on the rules route, with no model. The same run also checks that Parakeet Ultra passes the model check's sentence, spoken by this Mac's voice into memory.

The model check's real speech synthesis has its own opt-in test (it uses this Mac's system voice and keeps the audio in memory; never in CI): `HALO_SYNTH_TESTS=1 swift test --package-path Packages/HaloPlatform --filter SelfTestSpeechSampleTests`, or `TEST_RUNNER_HALO_SYNTH_TESTS=1 make test`.

Two opt-in suites time library search (p95 under 100 ms over 10,000 seeded items) and the palette's title ranking (p95 under 16 ms per keystroke over 10,000 titles) in temporary stores; CI never runs them:

```sh
HALO_PERF_TESTS=1 swift test --package-path Packages/HaloData --filter SearchPerformanceTests
HALO_PERF_TESTS=1 swift test --package-path Packages/HaloUI --filter TitleMatcherPerformanceTests
```

Three more time the notes editor on a 50,000-word note in optimized builds: a full parse (p95 under 150 ms), typing (p95 under 16 ms per keystroke) and the moment the editor is read-only while Halo writes a note (p95 under 200 ms). CI never runs them:

```sh
HALO_PERF_TESTS=1 swift test -c release --package-path Packages/HaloNotes --filter ParsePerformanceTests
HALO_PERF_TESTS=1 swift test -c release --package-path Packages/HaloUI --filter EditorTypingPerformanceTests
TEST_RUNNER_HALO_PERF_TESTS=1 make test BUILD_SETTINGS='SWIFT_OPTIMIZATION_LEVEL=-O'
```

Two more opt-in suites cover the language model service (never in CI). The first loads the installed language models (Qwen3.5-4B required; it reads the store without writing to it and never downloads); the second checks that MLX wraps Halo's page-aligned buffers on the GPU without a copy:

```sh
TEST_RUNNER_HALO_LLM_MODEL_TESTS=1 make test
TEST_RUNNER_HALO_GPU_TESTS=1 make test
```

Maintainers rebuild the bundled language model catalog with `make catalog`. It builds with `-O`, runs Halo's gate (load, protocol, Ask and notes tests from `Evals/llm-gate/`, and the speed check) on every installed tier default through the Debug `HaloLLM` service, writes `App/Resources/ModelCatalog.json` and lints it. It takes minutes per model and uses the GPU, so run it on an otherwise idle Mac, never during a latency measurement and never in CI.

`make test` also includes a main-window capture test that needs an awake, unlocked GUI session (CI skips it). If your session cannot have one, skip that test locally:

```sh
TEST_RUNNER_HALO_SKIP_CAPTURE_TESTS=1 make test
```

The app tests do not need Halo to be the frontmost app, so you can keep working in another app while they run: the test host gives itself the state of the frontmost app (`AppTests/TestHostFocus.swift`). Its windows appear briefly, also over an app in full screen, and a test that opens one of Halo's own windows can still take the keyboard for a moment. If a test window still leaves the active Space, the window capture and VoiceOver tree checks report a known issue instead of failing.

The Debug file-transcription harness accepts `-HaloTranscribeInsert YES` with `-HaloTranscribeInsertBundle <expected bundle id>` to exercise insertion into a dedicated test document. The package harness runs as `swift run --package-path Packages/HaloPlatform insbench <command>`. Use `layouts` to inspect paste-key mappings or `fixture` to create a disposable target for insertion tests. `capture --hub` and `capture --paired` time the shared microphone input on a real input device (a few seconds of microphone from your terminal, codes and timings only), and `capture --verdict-real-app <hub.log> <legacy.log>` turns the app's logs from launches with and without `-HaloLegacyCapture YES` into the real-app verdict. The paired dictation check on a synthetic input runs only when asked, never in CI:

```sh
HALO_PAIRED_CAPTURE=1 HALO_PAIRED_OUT=/tmp/paired.jsonl swift test --package-path Packages/HaloPlatform -c release -Xswiftc -enable-testing --filter PairedCaptureCheck
```

A Debug launch with `-HaloLegacyCapture YES` runs dictation on the old capture path for paired real-app measurements; Release builds have no such argument.

The personalization term-recall harness (`add-personalization`) is opt-in and never runs in CI. It needs [uv](https://docs.astral.sh/uv/) (`brew install uv`), Parakeet Ultra and Parakeet CTC 110M installed (Settings › Dictionary, or `-HaloInstallModel parakeet-ctc-110m-coreml` in a Debug build), and about 46 MB of the Earnings-22 dev split from Hugging Face. See [Evals/personalization/README.md](Evals/personalization/README.md):

```sh
make personalization-eval-data                     # downloads and prepares build/eval/earnings22-dev/
TEST_RUNNER_HALO_MODEL_TESTS=1 make test           # stage 1: hypotheses with and without boosting
HALO_MODEL_TESTS=1 swift test --package-path Packages/HaloPlatform --filter PersonalizationRecallScoreTests   # stage 2: scores and gates
```

Window snapshots (Debug): `make snapshots` builds Debug and writes `build/snapshots/<window>-light.png` and `build/snapshots/<window>-dark.png` for every registered window (the main window, every onboarding step and state, the guide panels, Settings including every language model state, Diagnostics, the Privacy Policy, the Terms, the floating bar and its meeting mode and call offer, the meeting toasts, the live mark family window, the library windows, Dictations, every notes screen and meeting pages with fixed sample data, the no-text-field toasts that name Today, the meeting setup window and Settings › Meetings, the Dictionary and Snippets panes with their sheets and alerts, the replacement markers and the personalization toasts and notch fixtures, the notch island states, the About license and acknowledgements, the Terms license excerpt, the Shortcuts step and reference window, including their VoiceOver-reserved states, the model check states, the macOS update note, the damaged model and failed check toasts, the Distribution-only Updates rows and Sparkle notice, and the transcript player's states and the notch membrane's states: 1072 PNGs), rendered as macOS composites them, glass included. It captures only Halo's own windows and needs no Screen Recording permission. Each appearance is set on the window, not the system. A snapshot shows one key state and none of the system accessibility settings, hover states or the desktop behind the window. The underlying argument is `-HaloSnapshotWindows <absolute folder>`. `make snapshots ONLY=<prefix>[,<prefix>...]` (for example `ONLY=settings-about`) renders only the entries whose name starts with one of the prefixes, through `-HaloSnapshotOnly`; a filter that matches no entry fails the run. A capture that fails (ScreenCaptureKit's `SCStreamErrorDomain` -3811 can come back now and then while other apps capture or take focus) is retried twice after bringing the window back to the front, each retry printing a `snapshot retry` line; a retry that finds the entry's sheet, popover or child window gone (a transient popover closes when Halo loses focus) fails that entry at once instead of capturing the window without it; if every attempt fails, the run stops with `snapshot failed: <entry>-<light|dark>.png: <error> after 3 attempts`. The target launches the app through LaunchServices so its windows are key (active glass, colored traffic lights, graphite selection), prints each file's `key=` state (`key=panel` for a non-activating panel (the Settings guide and the floating bar), which never becomes key by design), asks again for up to 15 seconds when a window is not key, and fails if any window was not key or the run did not finish; run it again without switching apps. One run at a time takes the Mac: a run in another worktree waits for the lock. Snapshots have no window shadow; outside the rounded corners is transparent. Pixels are sRGB, so they compare directly with the design tokens. Capture needs an awake, unlocked GUI session. Release builds have none of it.
Other targets:

| Command | What it does |
|---|---|
| `make dev-signing` | create or reuse the local Debug signing identity and add its keychain to the search list (idempotent) |
| `make dev-signing-remove` | remove the local signing identity, its keychain and folder, and restore the keychain search list |
| `make generate` | regenerate `Halo.xcodeproj` from `project.yml` |
| `make resolve` | create or update the Swift package pins in `Package.resolved` |
| `make test` | run the full test suite through `xcodebuild` |
| `make test-tsan` | same suite with ThreadSanitizer enabled |
| `make snapshots` | render every registered window in light and dark to `build/snapshots/` (Debug only); `ONLY=<prefix>[,<prefix>...]` renders only the matching entries |
| `make test-core` | run the `HaloCore` package tests with SwiftPM (fast, no Xcode project) |
| `make smoke` | structural checks of the built app: embedded services, bundle ids, signatures, Hardened Runtime, fonts, icon, microphone entitlement and usage string, the meeting usage strings and the calendar entitlement (run it before `make test`) |
| `make lint` | swift-format lint, design token check, brand color check, the Touchstone contrast check and the repository's source guards |
| `make format` | format Swift sources in place |
| `make design` | regenerate the Swift design tokens and accent color from `Design/System/tokens.json` |
| `make docs-check` | check that README.md and CLAUDE.md match the repository |
| `make catalog` | maintainers: run Halo's language model gate on the installed tier defaults with an optimized build and rewrite the bundled catalog (Debug only, needs the models installed) |
| `make bench-data` | download pinned public sets from huggingface.co and prepare local clips (network, opt-in) |
| `make bench` | transcribe the selected prepared sets with installed models and score the run (opt-in) |
| `make bench-check` | run offline scoring and publication checks on fixtures (CI) |
| `make bench-publish` | validate a completed run and write aggregate results locally |
| `make bench-golden` | regenerate scorer parity fixtures with regex and kaldialign from PyPI through uv (network, opt-in) |
| `make bench-latency` | measure end of speech to insertion in a scratch TextEdit document (opt-in) |
| `make g0` | the dictation-under-load gate: builds an optimized Debug app, makes three spoken fixtures with `say`, runs `G0_PAIRS` (default 200) idle and `G0_LOAD` (default `spin`) dictations in ABBA order into Halo's own test window, and prints the gate report from `build/g0/g0.jsonl`; it takes the screen for about 30 minutes |
| `make g0-check` | self-test of the `make g0` report and gate (`Evals/dictation-load/g0.py selftest`), no app needed; CI runs it |
| `make design-contrast-check` | the contrast checker's own fixture tests (`Scripts/design-contrast/test_check.py`), no app needed; CI runs it |
| `make personalization-eval-data` | opt-in: download and prepare the Earnings-22 dev split for the term-recall harness (needs `uv`; never in CI) |
| `make release-local` | lead only: build Release, sign it with Developer ID, notarize and staple the app and a DMG in `build/release-local/` (needs `TEAM_ID`, `SIGN_IDENTITY` and `NOTARY_PROFILE`; publishes nothing) |
| `make clean` | remove `build/` |

### Release pipeline

Debug builds are signed with the local identity once `make dev-signing` has run; `make build` signs every other build ad hoc and needs no credentials. `make release-local` is the one command that signs with Developer ID: the maintainer runs it on their own Mac, and it notarizes and staples a plain Release build and its disk image (`build/release-local/Halo-<version>.dmg`) without publishing anything. That build has no updater, so it never checks for updates.

The automatic lane (`add-release-pipeline`: a Distribution build with Sparkle updates, signed in CI) waits for the owner's provisioning profiles, protected environments and feed keys (tasks 7.1 and 7.2). Until then each of its commands that would sign, notarize or publish refuses before it runs a tool. Its credential-free parts exist:

- A `Distribution` scheme and configuration that archive the `HaloDistribution` app target, the only target that links Sparkle 2.10.1. `make release-lane-archive` archives it unsigned (`CODE_SIGNING_ALLOWED=NO`). A Distribution build compiles out the anonymous XPC endpoints, so the app and both services admit only each other's exact Developer ID requirement, and it exits before its window opens until the protected storage location is approved and wired.
- Update checks: a Distribution build that carries the strict signed-feed keys asks once, before any request, whether to check GitHub for updates (Check Automatically or Turn Off). It never installs without asking, sends no system profile, downloads no release notes, and makes no request while Offline is on. Settings › General shows the choice, Check Now and the destination; **Halo › Check for Updates…** asks first if you have not chosen. Builds without the keys have none of this.
- Staged storage relocation and model relocation, run only by fixtures: an encrypted copy of the library is staged, verified and activated once with a receipt, and the original is left untouched. Live relocation waits for the storage topology decision.
- `make release-fixtures SUITE=<suite>` runs the headless release fixture suites (CI runs `make release-fixtures-ci`). `make notices` writes the third-party license texts that every build bundles and Settings › About opens (`App/Resources/Legal/ThirdPartyNotices.txt`), and `make notices-check` (run by CI after the build) fails when they are out of date; run `make notices` after changing a package pin. `make release-notices` writes the same text for a disk image or for review, and `make release-dmg-rehearsal RELEASE_APP=<Halo.app> RELEASE_NOTICES=<file> REHEARSAL_DIR=<new folder>` builds an unsigned disk image that can never be promoted and reads it back mounted.
- `.github/workflows/release.yml` runs by hand only. It always runs the credential-free fixtures; its signing and publishing jobs run only from `main` after the owner adds the release configuration, inside protected environments, and still refuse until the authorized lanes exist.

The task list in `openspec/changes/add-release-pipeline/tasks.md` records what each step verified and what remains for the owner.

## Benchmarks

Halo measures speech recognition accuracy before and after cleanup on AMI meetings, Earnings-22 calls, Monsoon Indian-English conversations and VoxPopuli speeches. The published results record the test Mac and date. Idle-Mac throughput and end-of-speech insertion latency are pending. To reproduce the accuracy run, prepare the package cache with `make build`, install the models, run `make bench-data`, then run `make bench` once per set as shown in the operator guide. The opt-in download is about 4 GB and the prepared clips need another 2 GB. [Methodology](docs/benchmarks/methodology.md) · [Operator guide](Evals/asr-bench/README.md)

## Website

Halo's website is a static Astro site in `website/`: one page that shows Halo's features, a Privacy Policy and Terms of Service rendered from [docs/legal/privacy.md](docs/legal/privacy.md) and [docs/legal/terms.md](docs/legal/terms.md), and a 404 page. It makes no third-party requests, sets no cookies and runs no analytics: fonts are self-hosted, and its colors, type and motion come from `website/src/styles/tokens.css`, which `make design` generates from `Design/System/tokens.json`. It is served from a private S3 bucket through Amazon CloudFront (Terraform in `infra/website/`), with no access logs. Until Halo has its own domain, the address is the CloudFront URL printed by `terraform output` (`distribution_domain`).

It needs Node 22 (the version in `website/.nvmrc`); npm installs exactly what `website/package-lock.json` pins.

| Command | What it does |
|---|---|
| `make site` | edit the site with a live dev server at `http://127.0.0.1:8787/` |
| `make site-preview` | build the site and serve the build at `http://127.0.0.1:8787/` with the production Content Security Policy |
| `make site-check` | run before a pull request: the token check, the build, `astro check`, then `Scripts/site-check.py` (addresses, alt text, links, em dashes, colors, the Content Security Policy, page and JavaScript budgets) |
| `make infra-check` | format and validate the Terraform in `infra/website/` with the pinned Terraform, without touching AWS |
| `make site-deploy` | maintainers only: build with the CloudFront address, upload to S3 and invalidate CloudFront; refuses to run with uncommitted changes or before the infrastructure exists |

## Project documents

- [Licensing](LICENSING.md) explains who may use Halo for free and how to request a commercial license. See the [license text](LICENSE).
- [Contributing](CONTRIBUTING.md) explains how to report issues and the policy on pull requests.
- [Research synthesis and v1 plan](docs/research/00-synthesis.md): decisions, Wispr Flow parity checklist, budgets, risks and the ordered build plan.
- [Design system (Touchstone)](DESIGN.md)
- [Developer and agent guide](CLAUDE.md)
- [Privacy Policy](docs/legal/privacy.md) and [Terms of Service](docs/legal/terms.md)
- OpenSpec changes: [`openspec/changes/`](openspec/changes/)

### Research reports

| Report | Topic |
|---|---|
| [01](docs/research/01-wispr-flow.md) | Wispr Flow feature inventory |
| [02](docs/research/02-dictation-competitors.md) | Dictation app competitors |
| [03](docs/research/03-meeting-notes.md) | Meeting notes apps and information architecture |
| [04](docs/research/04-asr-models.md) | Speech recognition models |
| [05](docs/research/05-local-llm-hf.md) | Local LLMs and Hugging Face integration |
| [06](docs/research/06-agent-graph.md) | Agent, MCP and context graph |
| [07](docs/research/07-macos-integration.md) | macOS integration |
| [08](docs/research/08-build-ship.md) | Build, test and ship |
| [09](docs/research/09-benchmark.md) | Hands-on ASR benchmark |
| [10](docs/research/10-architecture-language.md) | Architecture and language choice |
| [11](docs/research/11-inference-engines.md) | Inference engines |
| [12](docs/research/12-rust-asr-audio.md) | Rust ASR and audio stacks |
| [13](docs/research/13-notch-island.md) | Notch island |
| [14](docs/research/14-second-brain.md) | Second brain: notes, history, temporal graph and the writing agent |
| [15](docs/research/15-always-on-timeline.md) | Proposed always-on source, timeline, forgetting and future connected devices |
| [16](docs/research/16-model-selection.md) | Proposed Settings and Ask model selection, qualification and discovery |

Follow-up studies (`docs/research/gap-*.md`) cover macOS 27.3 permissions, the cleanup model, agent and summary quality, process layout, real meeting audio, data protection, model qualification, MCP hosting, memory budgets, dependency integration, the context graph, personalization, text insertion, long dictation, Command Mode, languages and external access. The synthesis indexes all of them.

## License

CSK Venture Holdings, Inc. licenses Halo’s own code under the [PolyForm Small Business License 1.0.0](LICENSE). Organizations qualify for free use with fewer than 100 employees and independent contractors and less than 1,000,000 USD (2019) in revenue in the prior tax year. The [Terms of Service](docs/legal/terms.md) separately allow personal use of the app. Organizations at or above either threshold need a commercial license. [Licensing](LICENSING.md) explains how to request one and lists the third-party licenses. Halo is source-available. The project accepts issues until it publishes a contributor license agreement. See [Contributing](CONTRIBUTING.md).
