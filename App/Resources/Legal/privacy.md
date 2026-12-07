# Privacy Policy
Effective date: 2026-12-07

This policy covers this build of Halo, and this website as it works today. This build stores dictation settings in UserDefaults and keeps the last transcript, with the words as you spoke them, in memory until you quit Halo. It also opens an encrypted library on your Mac. Dictation text is not written into that library. There is no recovery-key screen and no Offline switch. Halo and this website are published by the Halo project ("we", "us").

## Summary

This build of Halo is a Mac app for dictation. It runs on your Mac.

- There is no Halo account. You never sign in to use Halo.
- Halo has no telemetry, no analytics and no advertising, and we never sell or share your data.
- We do not receive what you dictate. This build keeps the last transcript in memory and stores dictation settings in UserDefaults.
- Speech recognition and cleanup run on your Mac. Cleanup never sends your words anywhere.
- A model download from huggingface.co can leave your Mac when you choose it. That download is listed in [What leaves your Mac](privacy.md#what-leaves-your-mac). This build has no Offline switch, and nothing in Settings blocks Halo's network.

## What Halo stores on your Mac

This build stores dictation settings in UserDefaults and keeps the last transcript in memory. It also opens an encrypted library on your Mac. Dictation text is not written into that library. A later release is designed to keep more in that library:

- audio while Halo is recording, meeting recordings, and dictation audio kept so you can replay or retry a dictation;
- transcripts of dictations and meetings, and your dictation history;
- meeting notes, summaries, decisions and next steps;
- your notes and their version history;
- the knowledge graph Halo builds from them: the people, projects, decisions and dates it finds, and the links between them;
- your conversations with Ask, Halo's agent, and the record of the changes it made for you, so that they can be undone;
- your dictionary, snippets and settings;
- if you connect them, events from your calendars (including the past 12 months) and names, organizations, job titles and email addresses from your contacts.

This build does not keep a dictation history. The last transcript stays in memory until you quit Halo, and it is not written into a note.

**This build.** Dictation settings are stored in UserDefaults. The last transcript, and the words as you spoke them before cleanup, are kept in memory and are not written into the library. Halo opens an encrypted library in your user Library. Its key is kept in the login keychain. A recovery file is written beside the library, and this build has no recovery-key screen. Downloaded speech and cleanup models are separate files in your user Library. You can delete those model files in Settings.

**Backups.** The encrypted library and its recovery file can be included in your Mac's own backups. Preferences, which is where UserDefaults is stored, can be included too. The last transcript is only in memory, so a backup does not include it.

**Spotlight.** This build does not add dictated text to Spotlight.

## How Halo processes your data

Speech recognition and cleanup for dictation run on your Mac. Summaries, search, a knowledge graph, an agent and an external engine are not in this build.

**Cleanup.** When Clean up dictation is on, Halo removes filler words, applies corrections you speak and fixes punctuation and capitals before it types. For English dictations of up to 40 words it uses S1-mini by Superwhisper, a small model that runs on your Mac's processor inside Halo's speech service. For longer dictations, for German, French, Spanish, Portuguese, Italian and Dutch, in Low Power Mode, and in terminals, code editors and the apps in Keep my wording in, Halo uses its own language rules instead. Nothing is sent off your Mac. Halo keeps the words as you spoke them next to the cleaned text, so you can choose Paste Last Transcript as Spoken or Copy Last Transcript as Spoken in the Halo menu (hold Option). You can turn cleanup off in Settings.

For some languages, or while Halo's own speech model is not available, Halo can use Apple's on-device speech recognizer, which is part of macOS. Halo uses it only for languages whose speech assets are already installed on your Mac, and never asks macOS to fetch them.

This build has no Halo switch for Writing Tools, Look Up, Translate or Services.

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
- **Apple text features.** Not in this build. Halo has no switch that sends its text to Apple.
- **Sharing with other assistants.** Not in this build.
- **Links and remote images.** Halo does not load a web page or a remote image by itself. If you click a link in Halo, your Mac opens that page in your browser, and the control says so.

This build has no Offline switch. Nothing in Settings blocks Halo's network. The network connection this build makes is the model download above, and only when you set Halo up or choose Download or Re-download.

### Files you write out

**Export**, **Export everything**, **Mirror to folder** and a sealed scheduled export are not in this build. This build does not write the library out to a folder you pick, and it has no recovery-key screen. If you choose **Export diagnostics**, Halo writes a report to a file you pick. What you do with that file is up to you.

## Permissions Halo asks for

macOS asks for your permission before Halo can use these. Every permission can be declined, and Halo keeps working with what you allow.

- **Microphone:** to hear you while you dictate.
- **Accessibility** (called Device Control and Data Access, or System & App Protection Override, in some versions of macOS): to type text into other apps, and for the context read described below. Without it, Halo puts your text on the clipboard so you can paste it.
- **Input Monitoring:** to notice the Fn key and your shortcuts. Halo only listens for them; it does not record your typing.
- **Meeting audio**, **Calendar**, **Contacts** and **Notifications** are not in this build. Halo does not ask for them.

Halo never asks for Screen Recording or Full Disk Access, and never takes screenshots.

**Context read.** This build does not keep a dictionary, and it does not store text from other apps. It does not read a window title or a page address. When Halo types, it reads the field's type so it can refuse a password field, and it reads the field back to check that the text arrived. It does not keep what it read.

When Clean up dictation and Match the text around the cursor are both on, Halo reads up to 16 characters before and 8 after the cursor, once, at the start of a dictation, so the cleaned text fits the sentence it lands in (for example, no capital letter in the middle of a sentence). It does not read a password field, selected text, a terminal or an app in Keep my wording in. Halo keeps those characters in memory for that dictation only, and never saves them or sends them anywhere, not even to its own speech service.

**Clipboard.** Halo usually types by pasting. It puts your text on the clipboard marked as concealed and transient, so that clipboard managers that honor those marks skip it and Universal Clipboard does not offer it to your other devices. Halo pastes, checks that the text arrived, and then puts back what was on your clipboard before, unless something else changed the clipboard in the meantime. If a macOS clipboard privacy setting stops Halo from reading the clipboard, Halo does not save or restore it. If Halo cannot type the text, it leaves your text on the clipboard so you can paste it. When you press Copy yourself, the text is copied normally and can reach your other devices through Universal Clipboard.

## Meetings and consent

Meetings are not in this build. Halo does not record call audio. Dictation uses the microphone while you dictate and does not keep that audio.

You are responsible for following the recording and privacy laws that apply where you are. See [Recording and consent](terms.md#recording-and-consent) in the Terms of Service.

## Keeping and deleting data

Dictation settings stay in UserDefaults. Reset Settings returns the dictation choices to their defaults. The last transcript and the words as you spoke them stay in memory until you quit Halo. The encrypted library stays on disk, and this build has no recovery-key screen. The defaults below describe a later release, not this build:

- **Dictation history** would be kept for 30 days.
- **Dictation audio** would be kept for as long as your audio setting allows, so you can replay or retry a dictation; you could choose a short period or not to keep it at all.
- **Meeting audio** would be kept for 30 days; the transcript, notes and summary would be kept until you delete them.
- **Ask conversations** would be kept until you delete them; you could choose 1 year, 90 days or 30 days instead.
- **Version history** would keep every version for 24 hours, then one an hour for 30 days, then one a day, within a storage cap. Changes Ask makes to a library would be kept for 12 months so they can be undone, unless you delete the item for good.
- **Calendar and Contacts changes by Ask:** not in this build. Halo does not keep a copy of calendar or contact fields.
- **Trash** would keep deleted items for 30 days, then remove them.

**Delete now**, Trash, **Forget this source**, **Redact** and **Remove from history** are not in this build. This build has no meeting audio.

Reset Settings writes the default dictation choices back into UserDefaults. Quitting Halo drops the last transcript from memory. The encrypted library and its recovery file stay on disk, and a backup of your Mac can still hold them and the preferences file. Halo does not promise that a copy you made yourself is gone.

This build does not keep a dictionary of learned words.

Moving the Halo app to the Trash does not delete the encrypted library, downloaded models or the dictation settings in UserDefaults. The library and downloaded models stay in your user Library folder until you delete them. Dictation settings stay in preferences until you remove those preferences.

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
