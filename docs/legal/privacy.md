# Privacy Policy
Effective date: 2026-12-08

This policy covers this build of Halo, and this website as it works today. This build keeps your dictations and their audio in an encrypted library on your Mac for as long as you choose in Settings, 30 days unless you change it, and keeps your notes, their versions and the images and PDFs you add to them in the same library until you delete them. It stores dictation and notes settings in UserDefaults and keeps the last transcript, with the words as you spoke them, in memory until you quit Halo. There is no recovery-key screen and no Offline switch. Halo and this website are published by the Halo project ("we", "us").

## Summary

This build of Halo is a Mac app for dictation and notes. It runs on your Mac.

- There is no Halo account. You never sign in to use Halo.
- Halo has no telemetry, no analytics and no advertising, and we never sell or share your data.
- We do not receive what you dictate or write. This build keeps your dictations and their audio, and your notes with their history and attachments, in the encrypted library on your Mac, keeps the last transcript in memory, and stores dictation and notes settings in UserDefaults.
- Speech recognition and cleanup run on your Mac. Cleanup never sends your words anywhere.
- A model download from huggingface.co, and a remote image in a note when you click Load, can leave your Mac when you choose them. Both are listed in [What leaves your Mac](privacy.md#what-leaves-your-mac). This build has no Offline switch, and nothing in Settings blocks Halo's network.

## What Halo stores on your Mac

This build keeps your dictation history and your notes in an encrypted library on your Mac: the words of each dictation, its audio, and the details shown with it (when you dictated, the app you dictated into, the language, and the speech model and how long it took); and each note with its versions and attachments, described below. It also stores dictation and notes settings in UserDefaults and keeps the last transcript in memory. A later release is designed to keep more in that library:

- audio while Halo is recording in the background, and meeting recordings;
- transcripts of meetings;
- meeting notes, summaries, decisions and next steps;
- the knowledge graph Halo builds from them: the people, projects, decisions and dates it finds, and the links between them;
- your conversations with Ask, Halo's agent, and the record of the changes it made for you, so that they can be undone;
- your dictionary, snippets and settings;
- if you connect them, events from your calendars (including the past 12 months) and names, organizations, job titles and email addresses from your contacts.

**Dictations.** Halo writes each dictation into the encrypted library while you speak. Its audio is sealed in encrypted pieces of about one second as it arrives, so if Halo quits unexpectedly during a dictation, about the last second of audio is lost, and if your Mac loses power, about the last ten seconds. The next time Halo opens, it transcribes a dictation that was cut off, on your Mac, tells you once that it recovered it, and keeps it in Dictations. Halo never types recovered words into an app. In Dictations you can search your dictations, play their audio, and transcribe one again with another speech model on your Mac; Halo keeps the earlier text, so a retry does not lose words. The last transcript is also kept in memory until you quit Halo, for Paste Last Transcript. Halo writes a dictation into a note only when you dictate into the note, or as described in Today's note below.

**Notes.** Your notes are kept in the encrypted library until you delete them: the title and text of each note, its tags and properties, the links between notes (so Halo can show which notes link to a note and which mention it), and which parts of the text came from outside Halo, such as pasted or dropped text, so Halo can mark them. Every save is kept as a version, so you can compare a note with an earlier version, restore one, and see the note as it was at a time you choose. Images and PDFs you paste or drop into a note are kept as attachments: each is an encrypted file beside the library, with its own key in the library. Halo decrypts an attachment in memory to show it, never to a file.

**Today's note.** When **Also add to Today** is on (Settings, Dictation) and you dictate where there is no text field to type into, Halo also adds the words, with the time, to today's note, as well as keeping the dictation in Dictations as usual. The note keeps those words until you delete them, whatever Keep dictations says, and deleting the dictation does not remove them from the note. Also add to Today is on unless you turn it off, except that it is off while Keep dictations is Don't keep, unless you have turned it on yourself.

**This build.** Dictation and notes settings (including which template a new daily note uses), the text size of notes, and the view each library section last used are stored in UserDefaults. Dictations are kept in an encrypted library in your user Library, with the words as you spoke them and the cleaned text, and their audio in separate encrypted files beside it, each with its own key. Notes and their versions are kept in the same library, and note attachments in separate encrypted files beside it, each with its own key. The last transcript, and the words as you spoke them before cleanup, are also kept in memory. Its key is kept in the login keychain. A recovery file is written beside the library, and this build has no recovery-key screen. Downloaded speech and cleanup models are separate files in your user Library. You can delete those model files in Settings.

**Backups.** The encrypted library, which holds the words of your dictations and your notes, and its recovery file can be included in your Mac's own backups. Note attachments can be included too. Because an attachment's key is in the library, an attachment you delete can still be opened from an older backup that holds both, until that backup expires. Dictation audio, including audio that is still being recorded, is excluded from backups. Preferences, which is where UserDefaults is stored, can be included too. The copy of the last transcript in memory is not in a backup.

**Spotlight.** This build does not add dictated text or notes to Spotlight.

## How Halo processes your data

Speech recognition and cleanup for dictation, for a recovered dictation and for a retry run on your Mac, and so do the keyword search over your dictations and notes and the links, backlinks and mentions between notes. Summaries, semantic search, Ask, a knowledge graph, an agent and an external engine are not in this build.

**Cleanup.** When Clean up dictation is on, Halo removes filler words, applies corrections you speak and fixes punctuation and capitals before it types. For English dictations of up to 40 words it uses S1-mini by Superwhisper, a small model that runs on your Mac's processor inside Halo's speech service. For longer dictations, for German, French, Spanish, Portuguese, Italian and Dutch, in Low Power Mode, and in terminals, code editors and the apps in Keep my wording in, Halo uses its own language rules instead. Nothing is sent off your Mac. Halo keeps the words as you spoke them next to the cleaned text, so you can choose Paste Last Transcript as Spoken or Copy Last Transcript as Spoken in the Halo menu (hold Option), and, in Dictations, Undo AI Edit to show and paste the words as you spoke them. A retry in Dictations cleans the new words again. You can turn cleanup off in Settings.

For some languages, or while Halo's own speech model is not available, Halo can use Apple's on-device speech recognizer, which is part of macOS. Halo uses it only for languages whose speech assets are already installed on your Mac, and never asks macOS to fetch them.

**Apple text services.** In Halo's own text, such as your notes, Writing Tools, Look Up, Translate, Services, Search With and Share are off, because they can send text to Apple or hand it to another app. **Allow Writing Tools, Look Up, Translate and Services in Halo's text** in Settings, Privacy turns them on; it is off unless you turn it on. With it on, what those features do with the text you use them on is up to Apple, or the app you choose, under their terms.

## What leaves your Mac

Nothing you record or write is sent to us. These are the only ways data leaves your Mac through Halo.

### Update checks

Not in this build. There is no update check and no Offline switch.

### Only when you act

- **Model search.** Not in this build. This build has no model browser, so a search is not sent anywhere.
- **Model downloads.** Halo downloads speech and cleanup models from huggingface.co when you set it up or when you choose Download or Re-download. Halo shows the size before you download. Hugging Face sees each request and your IP address, under the Hugging Face Privacy Policy. Each model is pinned to an exact version and checked before use.
- **Tools and servers you add.** Not in this build.
- **An external engine.** Not in this build.
- **Calendar and Contacts changes.** Not in this build.
- **Apple text features.** Off in Halo's own text unless you turn on Allow Writing Tools, Look Up, Translate and Services in Halo's text in Settings, Privacy. With it on, a feature such as Writing Tools or Translate can send the text you use it on to Apple, under Apple's terms.
- **Sharing with other assistants.** Not in this build.
- **Links and remote images.** Halo does not load a web page or a remote image by itself. A remote image in a note shows Load image and "Leaves this Mac" with the site's name. Only when you click Load, or Load All, does Halo fetch it, once, over https, with no cookies, no cache and no referrer; that request tells the site your IP address and that the note was opened. Halo asks before loading an image that sits in text from outside Halo. An image at an http address is never loaded; it is only offered as a link. If you click a web link in Halo, including a link in a PDF in a note, your Mac opens that page in your browser, and the control says so; an email link opens Mail, and any other kind of link asks first.

This build has no Offline switch. Nothing in Settings blocks Halo's network. The network connections this build makes are the model download above, only when you set Halo up or choose Download or Re-download, and a remote image in a note, only when you click Load or Load All.

### Files you write out

**Export**, **Export everything**, **Mirror to folder** and a sealed scheduled export are not in this build. This build does not write the library out to a folder you pick, and it has no recovery-key screen. If you choose **Export diagnostics**, Halo writes a report to a file you pick. What you do with that file is up to you.

## Permissions Halo asks for

macOS asks for your permission before Halo can use these. Every permission can be declined, and Halo keeps working with what you allow.

- **Microphone:** to hear you while you dictate.
- **Accessibility** (called Device Control and Data Access, or System & App Protection Override, in some versions of macOS): to type text into other apps, and for the context read described below. Without it, Halo puts your text on the clipboard so you can paste it.
- **Input Monitoring:** to notice the Fn key and your shortcuts. Halo only listens for them; it does not record your typing.
- **Meeting audio**, **Calendar**, **Contacts** and **Notifications** are not in this build. Halo does not ask for them.

Halo never asks for Screen Recording or Full Disk Access, and never takes screenshots.

**Context read.** This build does not keep a dictionary, and it does not store text from other apps. It stores the name of the app you dictated into with each dictation. It does not read a window title or a page address. When Halo types, it reads the field's type so it can refuse a password field, and it reads the field back to check that the text arrived. It does not keep what it read.

When Clean up dictation and Match the text around the cursor are both on, Halo reads up to 16 characters before and 8 after the cursor, once, at the start of a dictation, so the cleaned text fits the sentence it lands in (for example, no capital letter in the middle of a sentence). It does not read a password field, selected text, a terminal or an app in Keep my wording in. Halo keeps those characters in memory for that dictation only, and never saves them or sends them anywhere, not even to its own speech service.

**Clipboard.** Halo usually types by pasting. It puts your text on the clipboard marked as concealed and transient, so that clipboard managers that honor those marks skip it and Universal Clipboard does not offer it to your other devices. Halo pastes, checks that the text arrived, and then puts back what was on your clipboard before, unless something else changed the clipboard in the meantime. If a macOS clipboard privacy setting stops Halo from reading the clipboard, Halo does not save or restore it. If Halo cannot type the text, it leaves your text on the clipboard so you can paste it. When you press Copy yourself, the text is copied normally and can reach your other devices through Universal Clipboard. When Halo copies a transcript, or text from a note, it adds a private marker beside the text so that, when you paste it into a note, Halo can tell your own words from text that came from outside Halo. The marker holds a random value that changes each time Halo opens and, for note text, which parts came from outside Halo; it holds nothing else.

## Meetings and consent

Meetings are not in this build. Halo does not record call audio. Dictation uses the microphone while you dictate, and keeps the audio of each dictation in the encrypted library for as long as your audio setting allows.

You are responsible for following the recording and privacy laws that apply where you are. See [Recording and consent](terms.md#recording-and-consent) in the Terms of Service.

## Keeping and deleting data

Dictation settings stay in UserDefaults. Reset Settings returns the dictation, cleanup and dictation history choices to their defaults. The last transcript and the words as you spoke them stay in memory until you quit Halo. The encrypted library stays on disk, and this build has no recovery-key screen.

**Dictation history.** In Settings, Privacy, **Keep dictations** is 30 days unless you choose 24 hours, 7 days, Forever or Don't keep. **Keep dictation audio** is Same as dictations unless you choose Until transcribed, 24 hours, 7 days or 30 days, and audio is never kept longer than its dictation. A dictation that has not been transcribed yet keeps its audio, because that audio is the only copy of its words. With Don't keep, Halo still writes each dictation into the library while you speak, so a crash cannot lose it, and deletes it when the dictation ends. A dictation recovered after a crash, and one whose words could not be transcribed, keeps its audio and is kept for 24 hours so that you can see it and transcribe it again. Dictations from the 24 hours before you choose Don't keep also stay until they are 24 hours old. When a shorter choice would delete dictations or audio you already have, Halo tells you how many and asks first. Halo applies these choices when it opens, when you change them, when your Mac wakes and every hour.

**Deleting dictations.** You can delete one dictation in Dictations, or every dictation with **Delete All Dictations** in Settings, Privacy. Deleting a dictation deletes its record and the key to its audio from the library, removes its words from the search index, and then deletes its audio file. macOS can keep local snapshots of your disk for up to 24 hours, and a backup of your Mac can keep older copies; a deleted dictation in such a copy stays encrypted, and Halo cannot remove it from there.

**Notes.** Notes are kept until you delete them. **Move to Trash** keeps a note in Trash for 30 days, then Halo erases it; **Delete Now** and **Empty Trash** erase it at once. Erasing a note deletes its text, every version, its links and its attachments from the library, removes it from the search index, and then deletes its attachment files. As with dictations, a local snapshot or a backup of your Mac can keep older copies, which stay encrypted, and Halo cannot remove them from there.

**Version history.** Halo keeps every version of a note for 24 hours, then one an hour for 30 days, then one a day, and if a library's history grows past 2 GB it drops the oldest versions first. The current version is always kept, and a version you name with **Save Version** is kept until you delete the note or remove it from history. Halo applies this each time it opens. **Remove from history**, in a note's History, removes its earlier versions for good and keeps the current text; images and PDFs that only those versions use are deleted too.

The defaults below describe a later release, not this build:

- **Meeting audio** would be kept for 30 days; the transcript, notes and summary would be kept until you delete them.
- **Ask conversations** would be kept until you delete them; you could choose 1 year, 90 days or 30 days instead.
- **Changes Ask makes** to a library would be kept for 12 months so they can be undone, unless you delete the item for good.
- **Calendar and Contacts changes by Ask:** not in this build. Halo does not keep a copy of calendar or contact fields.

**Forget this source** and **Redact** are not in this build. This build has no meeting audio.

Reset Settings writes the default dictation choices back into UserDefaults. Quitting Halo drops the last transcript from memory; your dictations stay in the library until their time is up or you delete them. The encrypted library and its recovery file stay on disk, and a backup of your Mac can still hold them and the preferences file. Halo does not promise that a copy you made yourself is gone.

This build does not keep a dictionary of learned words.

Moving the Halo app to the Trash does not delete the encrypted library, your dictations and their audio, your notes and their attachments, downloaded models or the dictation settings in UserDefaults. The library and downloaded models stay in your user Library folder until you delete them. Dictation and notes settings stay in preferences until you remove those preferences.

## Diagnostics

Halo sends no crash reports, logs or usage data. Its logs stay on your Mac and never contain what you said or wrote. If you choose **Export diagnostics**, Halo writes a report to a file you pick; what you do with that file is up to you.

## Children

Halo is not directed to children under 13. Halo does not send us personal information from anyone, including children. If you contact us through GitHub issues, we see your GitHub account and what you post, so children should not post there.

## This website

This website is served by Amazon Web Services (Amazon CloudFront and Amazon S3) for the Halo project. We turn on no access logs for it, it sets no cookies and it runs no analytics scripts or tracking. AWS also shows us aggregate reports about the site's traffic, such as request counts, the most requested pages, the sites that link to it, and visitors' countries, browsers and operating systems; they are totals, not a record of individual visits. The reports by page, linking site, country, browser and operating system cover at most the last 60 days; request counts, data transferred and error rates stay available longer, as hourly metrics for up to 15 months and as totals by region on AWS bills. To deliver the pages, AWS processes visitors' IP addresses and other request data on our behalf, and under the AWS Privacy Notice for any purposes of its own; it may process this data in the United States and other countries. Fonts and images are served from the site itself; links to the source code and the issues page take you to GitHub, where the GitHub Privacy Statement applies.

## Changes to this policy

When this policy changes, we publish the new version here with a new effective date. Every change is also visible in the history of the [Halo repository](https://github.com/camkeith/halo).

## Contact

For questions about this policy, open an issue on the [Halo issues page](https://github.com/camkeith/halo/issues). Issues are public, so please do not include private information in them.
