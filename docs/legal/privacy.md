# Privacy Policy
Effective date: 2026-12-13

This policy covers this build of Halo, and this website as it works today. This build keeps your dictations and their audio in an encrypted library on your Mac for as long as you choose in Settings, 30 days unless you change it, and keeps your dictionary and snippets there until you delete them. It keeps the meetings you record there too: your side's audio for 30 days and the call's audio for 7 days unless you change them, and their transcripts until you delete them. It keeps your Ask chats and their attachments there until you delete them, unless you choose a shorter time in Settings › Ask. It stores dictation settings in UserDefaults and keeps the last transcript, with the words as you spoke them, in memory until you quit Halo. There is no recovery-key screen. Halo and this website are published by CSK Venture Holdings, Inc. ("we", "us").

## Summary

This build of Halo is a Mac app for dictation, for recording meetings and for asking questions about your library. It runs on your Mac.

- There is no Halo account. You never sign in to use Halo.
- Halo has no telemetry, no analytics and no advertising, and we never sell or share your data.
- We do not receive what you dictate or record. This build keeps your dictations, your meetings and their audio in the encrypted library on your Mac, keeps the last transcript in memory, and stores dictation settings in UserDefaults.
- Speech recognition and cleanup run on your Mac. Cleanup never sends your words anywhere.
- Your dictionary, your snippets and the spellings Halo learns stay in the encrypted library on your Mac. Names and text Halo reads on screen are used for that dictation only; nothing it reads is kept unless it ends up in your dictated text, you add it, or Halo learns a spelling from it as described below.
- Ask answers from your library on your Mac. Your chats and their attachments stay in the encrypted library.
- Model downloads and optional public web searches in Ask, which are off until you choose a provider, are described in [What leaves your Mac](privacy.md#what-leaves-your-mac). Offline in Settings › Privacy pauses managed model downloads and stops Ask web searches.

## What Halo stores on your Mac

This build keeps your dictation history in an encrypted library on your Mac: the words of each dictation, its audio, and the details shown with it (when you dictated, the app you dictated into, the language, and the speech model and how long it took). It also keeps the meetings you record there, as described below, stores dictation and meeting settings in UserDefaults and keeps the last transcript in memory. A later release is designed to keep more in that library:

- audio while Halo is recording in the background;
- meeting notes, summaries, decisions and next steps;
- your notes and their version history;
- the knowledge graph Halo builds from them: the people, projects, decisions and dates it finds, and the links between them;
- the record of changes Halo's agent makes for you, so they can be undone;
- if you connect them, events from your calendars (including the past 12 months) and names, organizations, job titles and email addresses from your contacts.

**Dictations.** Halo writes each dictation into the encrypted library while you speak. Its audio is sealed in encrypted pieces of about one second as it arrives, so if Halo quits unexpectedly during a dictation, about the last second of audio is lost, and if your Mac loses power, about the last ten seconds. The next time Halo opens, it transcribes a dictation that was cut off, on your Mac, tells you once that it recovered it, and keeps it in Dictations. Halo never types recovered words into an app. In Dictations you can search your dictations, play their audio, and transcribe one again with another speech model on your Mac; Halo keeps the earlier text, so a retry does not lose words. The last transcript is also kept in memory until you quit Halo, for Paste Last Transcript, and it is not written into a note.

**Meetings.** Halo records a meeting only when you start it: with the record shortcut, from the menu, or with Record when Halo offers to record a call. It records two tracks on your Mac and never mixes them: your microphone, and, if you allow Meeting audio, the sound other apps play, such as the other side of a call. If you mark a meeting as in person, Halo records your microphone only. Both tracks are sealed in encrypted pieces of about one second as they arrive, so if Halo quits unexpectedly about the last second is lost; the next time Halo opens it finishes the transcript and tells you once that it recovered the meeting. When you dictate during a meeting, Halo leaves your dictated words out of the meeting's microphone track. The library keeps each meeting's title, when it started and how long it ran, the name of the call app, its language, its live captions and its final transcript, and, if you allow Calendar, the title and identifier of the calendar event it happened during. Halo does not store attendees.

**Ask.** When you send a message in Ask or Quick Ask, Halo saves it, its replies and the excerpts each reply cites in the encrypted library on your Mac. Files and pasted text you attach are saved once each as encrypted files beside the library, each with its own key, and are shared by the messages that use them. Ask searches your library and writes its reply with a language model on your Mac; your questions, chats and attachments are never sent anywhere. A web search runs only when you have chosen a provider and approved the exact public query; its results, public citations and the replies that use them are kept in memory for the session only. Ask does not post system notifications: an answer that finishes while you are elsewhere shows a notice in Halo and on the notch or floating bar, without the chat's words. Ask's writes to your library and the agent are not in this build.

**Dictionary and snippets.** This build keeps your dictionary in the encrypted library: the words you add, import or teach Halo, the ways they sound or get misspelled ("sounds like"), which words you starred, how often each one was used, and the spellings Halo learned, with how it learned each one. It also keeps your snippets (the phrase you say, the text Halo types, and how often you used it), the spelling changes Halo is still waiting to see a second time, and the replacements you told Halo to stop making. With each dictation it keeps the replacements Halo made in it (the words it heard and the words it wrote) and your corrected text if you corrected it. Every change to your dictionary and snippets is recorded in the library, including the words of the entry before and after the change, so that you can undo it.

**This build.** Dictation and meeting settings, including the Learning switches, and the view each library section last used, are stored in UserDefaults. Dictations and meetings are kept in an encrypted library in your user Library, dictations with the words as you spoke them and the cleaned text, and their audio in separate encrypted files beside it, each with its own key. The last transcript, and the words as you spoke them before cleanup, are also kept in memory. Its key is kept in the login keychain. A recovery file is written beside the library, and this build has no recovery-key screen. Downloaded speech, cleanup, word boosting, meeting and language models are separate files in your user Library. After a speech or cleanup model downloads, and again after a macOS or Halo update, Halo checks that it runs on your Mac with a fixed sentence (spoken by a macOS voice for a speech model), without the microphone and without saving audio, and stores the result in UserDefaults: the model, whether it passed, how long it took, and the macOS and Halo versions it ran on. You can delete those model files in Settings. After Halo downloads a language model, it checks on your Mac that the model runs and how fast. Those check and speed results stay on this Mac, in Halo's preferences, and contain no text you wrote or said.

**Backups.** The encrypted library, which holds the words of your dictations and meetings, and its recovery file can be included in your Mac's own backups. Dictation and meeting audio, including audio that is still being recorded, is excluded from backups. Preferences, which is where UserDefaults is stored, can be included too. The copy of the last transcript in memory is not in a backup.

**Spotlight.** This build does not add dictated text or meeting transcripts to Spotlight.

## How Halo processes your data

Speech recognition and cleanup for dictation, for a recovered dictation and for a retry run on your Mac. So does everything Halo does with a meeting: live captions, the final transcript, finding where people speak, and removing the echo of the call when you use speakers. The keyword search over your dictations and meetings also runs on your Mac. Ask's search and reply generation run on your Mac. Summaries, semantic search, a knowledge graph, an agent and an external engine are not in this build.

**Cleanup.** When Clean up dictation is on, Halo removes filler words, applies corrections you speak and fixes punctuation and capitals before it types. For English dictations of up to 40 words it uses S1-mini by Superwhisper, a small model that runs on your Mac's processor inside Halo's speech service. For longer dictations, for German, French, Spanish, Portuguese, Italian and Dutch, in Low Power Mode, and in terminals, code editors and the apps in Keep my wording in, Halo uses its own language rules instead. Nothing is sent off your Mac. Halo keeps the words as you spoke them next to the cleaned text, so you can choose Paste Last Transcript as Spoken or Copy Last Transcript as Spoken in the Halo menu (hold Option), and, in Dictations, Undo AI Edit to show and paste the words as you spoke them. A retry in Dictations cleans the new words again. You can turn cleanup off in Settings.

For some languages, or while Halo's own speech model is not available, Halo can use Apple's on-device speech recognizer, which is part of macOS. Halo uses it only for languages whose speech assets are already installed on your Mac, and never asks macOS to fetch them.

**Dictionary and snippets.** Halo spells the words in your dictionary your way: after speech recognition, it compares the words it heard with your dictionary and with names on screen, and writes your spelling when they match closely. When the word boosting model is downloaded and your dictionary has words, Halo also gives up to 50 words, from your dictionary and the names on screen, to its own speech service on your Mac for each English dictation, so it listens for them while it transcribes. That list stays in memory in the speech service for that dictation and is never written to a log. When you say a snippet's phrase, Halo types the text you saved for it. All of this runs on your Mac; nothing is sent off your Mac, and your dictionary and screen text are never given to the cleanup model.

**Learning.** With Learn from my corrections on (Settings, Dictation), Halo learns a spelling when you correct a dictation in Dictations, and when you dictate into the same field again after fixing a word Halo typed there. Teach Halo and Add to Halo Dictionary add a word whenever you choose them. Halo never watches you type. A spelling it learns from the same field is kept as a suggestion until Halo sees the same change twice; then Halo learns it and tells you, with Undo. Every learned spelling is listed in Settings, Dictionary, Learned, where you can remove it.

This build has no Halo switch for Writing Tools, Look Up or Translate. Halo adds one item to the Services menu, Add to Halo Dictionary, which hands Halo the text you selected only when you choose it.

## What leaves your Mac

Nothing you record or write is sent to us. These are the only ways data leaves your Mac through Halo.

### Update checks

Not in this build.

### Only when you act

- **Model search.** Not in this build. This build has no model browser, so a search is not sent anywhere.
- **Model downloads.** Halo downloads speech, cleanup, meeting and language models from huggingface.co and its download network when you set it up or when you choose Download, Resume or Re-download. You can download a language model for Ask in Settings › Models or from Ask's Get Model… button. The word boosting model (about 103 MB) is downloaded only when you choose Download in Settings, Dictionary or check it in Settings, Models. Halo shows the size before you download. Hugging Face sees each request and your IP address, under the Hugging Face Privacy Policy. Each model is pinned to an exact version and checked before use.
- **Ask web search.** Web search is off (None) until you set up a SearXNG instance or add your own Exa API key in Settings › Ask. Before sending a search, Ask shows the recipient and the exact public query you entered. The recipient receives that query and your IP address. Exa also receives your API key for authentication and may charge usage to your account. Other chat text, dictations, attachments and local search results stay on your Mac. Halo stores the Exa key in your macOS Keychain and keeps results, citations and Web-informed replies in memory for the session. Each provider or instance operator has its own handling and retention practices.
- **Tools and servers you add.** Not in this build.
- **An external engine.** Not in this build.
- **Calendar and Contacts changes.** Not in this build.
- **Apple text features.** Not in this build. Halo has no switch that sends its text to Apple.
- **Sharing with other assistants.** Not in this build.
- **Links and remote images.** Halo does not load a web page or a remote image by itself. If you click a link in Halo, your Mac opens that page in your browser, and the control says so.

Offline in Settings › Privacy prevents managed model downloads from starting, pauses active downloads and cancels outstanding Ask web searches. Halo keeps the downloaded files. After you turn Offline off, choose Resume or Download to continue a download, or review a new public query in Ask to search.

### Files you write out

**Export**, **Export everything**, **Mirror to folder** and a sealed scheduled export are not in this build. This build does not write the library out to a folder you pick, and it has no recovery-key screen. If you choose **Export diagnostics**, Halo writes a report to a file you pick. What you do with that file is up to you.

## Permissions Halo asks for

macOS asks for your permission before Halo can use these. Every permission can be declined, and Halo keeps working with what you allow.

- **Microphone:** to hear you while you dictate and while you record a meeting.
- **Accessibility** (called Device Control and Data Access, or System & App Protection Override, in some versions of macOS): to type text into other apps, and for the context read described below. Without it, Halo puts your text on the clipboard so you can paste it.
- **Input Monitoring:** to notice the Fn key and your shortcuts. Halo only listens for them; it does not record your typing.
- **Meeting audio** (System Audio Recording, in Privacy & Security, Screen & System Audio Recording, System Audio Recording Only): to hear the other side of a call while you record a meeting. Halo asks the first time you record a meeting. Without it, meetings record your microphone only.
- **Calendar:** to name a meeting after the calendar event it happens during and to stop recording when the event ends. Halo reads your calendar when a meeting starts and when an app starts using the microphone. Settings › Meetings only checks whether access is allowed; it does not read your calendar. What Halo reads stays on your Mac. Halo does not keep what it read to decide whether a call started.
- **Contacts** and **Notifications** are not in this build. Halo does not ask for them.

Halo never asks for Screen Recording or Full Disk Access, and never takes screenshots.

**Context read.** Halo stores the name of the app you dictated into with each dictation. When Halo types, it reads the field's type so it can refuse a password field, and it reads the field back to check that the text arrived. It does not keep what it read. When Halo can see that the field you dictate toward is a password field, your words are not typed and not kept: Halo deletes that dictation and its audio from the library, does not keep it as the last transcript and does not learn from it. Halo can see this only in an app it may type into. If you have not allowed Halo to type, or you allowed it only in chosen apps and this app is not one of them, Halo cannot tell a password field from any other field, so it copies your words and keeps that dictation like any other it could not type. If Halo quits unexpectedly before it finishes that dictation, it may be recovered like any other cut-off dictation, and you can delete it in Dictations.

When you start dictating, Halo can read once from the field you are dictating into, and never more than once per dictation. When Clean up dictation and Match the text around the cursor are both on, that read takes up to 16 characters before and 8 after the cursor, so the cleaned text fits the sentence it lands in (for example, no capital letter in the middle of a sentence). It does not take them over selected text or in an app in Keep my wording in. Halo keeps those characters in memory for that dictation only, and never saves them or sends them anywhere, not even to its own speech service. Only if you allowed Halo to control that app, the same read can also take more. With Use names on screen on (Settings, Dictation), it reads the window title, up to about 2,000 characters around your cursor and, in Mail, Messages, Slack and Teams, the names in the conversation on screen, and uses the names it finds to spell names in that dictation. With Learn from my corrections on, when you dictate again into the field Halo typed into within the last 10 minutes, it reads up to 4,000 characters before and after the cursor in that field and compares them with what it typed, to see whether you fixed a word. It never reads a password field, a terminal, or a web browser's address or search bar. Nothing it reads is kept unless it ends up in your dictated text or Halo learns a spelling from it as described above.

**Teach Halo.** When you choose Teach Halo (its shortcut or the menu bar item), Halo reads the text you selected in the frontmost app once. In an app Halo cannot read, it reads the text on the clipboard once instead and asks before it adds anything. Add to Halo Dictionary in the Services menu hands Halo your selection without reading anything else.

**Clipboard.** Halo usually types by pasting. It puts your text on the clipboard marked as concealed and transient, so that clipboard managers that honor those marks skip it and Universal Clipboard does not offer it to your other devices. Halo pastes, checks that the text arrived, and then puts back what was on your clipboard before, unless something else changed the clipboard in the meantime. If a macOS clipboard privacy setting stops Halo from reading the clipboard, Halo does not save or restore it. If Halo cannot type the text, it leaves your text on the clipboard so you can paste it. Halo also reads the clipboard's plain text once when a snippet you say contains `{clipboard}`, and when you use Teach Halo in an app it cannot read; it skips clipboard text marked as concealed or transient. When you press Copy yourself, the text is copied normally and can reach your other devices through Universal Clipboard.

## Meetings and consent

Halo never records a meeting on its own. When a call app starts using the microphone, Halo can ask whether to record it, and it records only after you choose Record; you can turn the question off in Settings, Meetings. To notice a call, Halo checks which apps on your Mac use the microphone and the speakers; it does not listen to them or keep that list. The first time you record a meeting, Halo reminds you that some places require everyone's consent before a call is recorded, and each later recording starts with a short reminder unless you turn it off. While a meeting records, the floating bar and the menu bar say Recording.

Dictation uses the microphone while you dictate, and keeps the audio of each dictation in the encrypted library for as long as your audio setting allows.

You are responsible for following the recording and privacy laws that apply where you are. See [Recording and consent](terms.md#recording-and-consent) in the Terms of Service.

## Keeping and deleting data

Dictation settings stay in UserDefaults. Reset Settings returns the dictation, shortcut, cleanup, learning, Always-on, dictation history and Ask choices to their defaults, sets web search to None and removes a saved SearXNG address and Exa key; it does not delete your dictionary, snippets or chats. The last transcript and the words as you spoke them stay in memory until you quit Halo. The encrypted library stays on disk, and this build has no recovery-key screen.

**Dictation history.** In Settings, Privacy, **Keep dictations** is 30 days unless you choose 24 hours, 7 days, Forever or Don't keep. **Keep dictation audio** is Same as dictations unless you choose Until transcribed, 24 hours, 7 days or 30 days, and audio is never kept longer than its dictation. A dictation that has not been transcribed yet keeps its audio, because that audio is the only copy of its words. With Don't keep, Halo still writes each dictation into the library while you speak, so a crash cannot lose it, and deletes it when the dictation ends. A dictation recovered after a crash, and one whose words could not be transcribed, keeps its audio and is kept for 24 hours so that you can see it and transcribe it again. Dictations from the 24 hours before you choose Don't keep also stay until they are 24 hours old. When a shorter choice would delete dictations or audio you already have, Halo tells you how many and asks first; while it cannot open the library to count them, it keeps your current choice. Halo applies these choices when it opens, when you change them, when your Mac wakes and every hour.

**Meetings.** Halo keeps your side of a meeting (your microphone) and the call (other people's voices) as separate audio, each for its own time. In Settings, Privacy, **Keep my meeting audio** is 30 days and **Keep call audio** is 7 days unless you choose Until transcribed, 7 days, 30 days, 90 days or Forever for either. Titles and transcripts are kept until you delete the meeting. Halo does not remove a meeting's audio while its final transcript is still being written, unless the meeting is in Trash. If writing the final transcript fails, Halo keeps the audio for at least 7 days after the meeting ended so you can try again, and the meeting shows the day the audio will be deleted. When a shorter choice would erase audio you already have, Halo tells you how many meetings and asks first. **Delete All Meeting Audio** erases the audio of every meeting that is not still recording or waiting for its final transcript outside Trash, and keeps the transcripts.

**Deleting a meeting.** Deleting a meeting moves it to Trash with its title, transcript and audio. Its audio stays encrypted and can still be played, and **Restore** puts the whole meeting back. Keep my meeting audio and Keep call audio still apply while a meeting is in Trash: when a window ends, Halo deletes that audio right away, and Restore puts the meeting back without it. Trash keeps a meeting for 30 days and then deletes it for good: its title, transcript and search index entries, and its audio, for which Halo deletes the keys from the library and then deletes the audio files. In Trash, **Delete Now** does this for one meeting at once, and **Empty Trash** for every meeting in Trash. Neither can be undone.

**Ask conversations.** Chats are kept until you delete them, unless you choose 1 year, 90 days or 30 days in Settings › Ask › Keep chats; Halo then deletes chats whose last message is older, with their attachments, when it opens and every hour. When a shorter choice would delete chats you already have, Halo tells you how many and asks first. Moving a chat to Trash keeps it, its attachments and its excerpts for 30 days, so you can put it back; **Delete All Chats…** moves every chat to Trash unless you choose Erase Immediately. When a dictation or meeting a reply cited is deleted, Halo also removes the excerpt the reply saved from it.

**Deleting dictations.** You can delete one dictation in Dictations, or every dictation with **Delete All Dictations** in Settings, Privacy. Deleting a dictation deletes its record and the key to its audio from the library, removes its words from the search index, and then deletes its audio file. macOS can keep local snapshots of your disk for up to 24 hours, and a backup of your Mac can keep older copies; a deleted dictation in such a copy stays encrypted, and Halo cannot remove it from there.

The defaults below describe a later release, not this build:

- **Meeting notes and summaries** would be kept until you delete them.
- **Version history** would keep every version for 24 hours, then one an hour for 30 days, then one a day, within a storage cap. Changes Ask makes to a library would be kept for 12 months so they can be undone, unless you delete the item for good.
- **Calendar and Contacts changes by Ask:** not in this build. Halo does not keep a copy of calendar or contact fields.
- **Trash** would also keep deleted notes for 30 days, then remove them.

**Forget this source**, **Redact** and **Remove from history** are not in this build.

Reset Settings writes the default dictation choices back into UserDefaults. Quitting Halo drops the last transcript from memory; your dictations stay in the library until their time is up or you delete them. The encrypted library and its recovery file stay on disk, and a backup of your Mac can still hold them and the preferences file. Halo does not promise that a copy you made yourself is gone.

**Dictionary and snippets.** Your dictionary, snippets and learned spellings are kept until you delete them. In Settings, Dictionary you can remove a word, remove every learned word with **Clear Learned Words**, or remove every word with **Delete All Words**; in Settings, Snippets you can remove a snippet. Each of these can be undone with Edit, Undo, so the record of the change, including the removed words, stays in the encrypted library; this build has no control that removes that record. Deleting a dictation also deletes the replacements recorded with it and its corrected text.

Moving the Halo app to the Trash does not delete the encrypted library, your dictations, your meetings and their audio, downloaded models or the dictation settings in UserDefaults. The library and downloaded models stay in your user Library folder until you delete them. Dictation settings stay in preferences until you remove those preferences.

## Diagnostics

Halo sends no crash reports, logs or usage data. Its logs stay on your Mac and never contain what you said or wrote. If you choose **Export diagnostics**, Halo writes a report to a file you pick; what you do with that file is up to you.

## Children

Halo is not directed to children under 13. Halo does not send us personal information from anyone, including children. If you contact us through GitHub issues, we see your GitHub account and what you post, so children should not post there.

## This website

This website is served by Amazon Web Services (Amazon CloudFront and Amazon S3) for CSK Venture Holdings, Inc. We turn on no access logs for it, it sets no cookies and it runs no analytics scripts or tracking. AWS also shows us aggregate reports about the site's traffic, such as request counts, the most requested pages, the sites that link to it, and visitors' countries, browsers and operating systems; they are totals, not a record of individual visits. The reports by page, linking site, country, browser and operating system cover at most the last 60 days; request counts, data transferred and error rates stay available longer, as hourly metrics for up to 15 months and as totals by region on AWS bills. To deliver the pages, AWS processes visitors' IP addresses and other request data on our behalf, and under the AWS Privacy Notice for any purposes of its own; it may process this data in the United States and other countries. Fonts and images are served from the site itself; links to the source code and the issues page take you to GitHub, where the GitHub Privacy Statement applies.

## Changes to this policy

When this policy changes, we publish the new version here with a new effective date. Every change is also visible in the history of the [Halo repository](https://github.com/camkeith/halo).

## Contact

For questions about this policy, open an issue on the [Halo issues page](https://github.com/camkeith/halo/issues). Issues are public, so please do not include private information in them.
