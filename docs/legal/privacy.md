# Privacy Policy
Effective date: 2026-12-04

Halo is not yet available. This policy describes the Halo app as it is designed to work when it is released, and this website as it works today. Halo and this website are published by the Halo project ("we", "us").

## Summary

Halo is a Mac app for dictation, meetings and notes, with a local agent. It runs on your Mac.

- There is no Halo account. You never sign in to use Halo.
- Halo has no telemetry, no analytics and no advertising, and we never sell or share your data.
- We do not receive your recordings, transcripts, dictations, notes or questions. They are processed and stored on your Mac, except in the cases listed in What leaves your Mac.
- A few things can leave your Mac, such as update checks, model downloads and tools you connect. Each one is listed in [What leaves your Mac](privacy.md#what-leaves-your-mac), and an **Offline** switch blocks the network connections Halo itself makes; that section also says what Offline does not cover.

## What Halo stores on your Mac

Halo keeps what it records and what you write in a library on your Mac:

- audio while Halo is recording, meeting recordings, and dictation audio kept so you can replay or retry a dictation;
- transcripts of dictations and meetings, and your dictation history;
- meeting notes, summaries, decisions and next steps;
- your notes and their version history;
- the knowledge graph Halo builds from them: the people, projects, decisions and dates it finds, and the links between them;
- your conversations with Ask, Halo's agent, and the record of the changes it made for you, so that they can be undone;
- your dictionary, snippets and settings;
- if you connect them, events from your calendars (including the past 12 months) and names, organizations, job titles and email addresses from your contacts.

Dictations you make into other apps are kept in your dictation history. They are not added to your notes or your knowledge graph unless you turn that on for an app or add a dictation yourself. A dictation made when no text field is focused is saved to your dictation history and, unless you turn this off, added to your Today note, where it becomes part of that note.

**Encryption.** The library is an encrypted database in a protected folder in your user Library. Its key is kept in your Mac's keychain and is usable only on that Mac. Audio is encrypted separately for each recording, and attachments for each file. When you set Halo up you keep a **recovery key**: it opens your library on another Mac or after you restore from a backup, and Halo asks you to confirm it once before your first note or import. If you lose both your Mac's key and your recovery key, your library cannot be opened, by you or by anyone else, including us. Halo warns you once if FileVault, the Mac's disk encryption, is off.

**Backups.** Time Machine backs up the encrypted database and attachments, so a backup holds encrypted copies that only your recovery key opens. Audio, recordings in progress and downloaded models are left out of backups.

**Spotlight.** Halo's data folder is excluded from Spotlight. If you turn on Spotlight search for Halo, only titles are added to the Mac's search index.

## How Halo processes your data

Speech recognition, cleanup of your dictated text, summaries, search, the knowledge graph and the agent all run on your Mac's own processors, unless you turn on an external engine (see [What leaves your Mac](privacy.md#what-leaves-your-mac)).

For some languages, or while Halo's own speech model is not available, Halo can use Apple's on-device speech recognizer, which is part of macOS. Halo uses it only for languages whose speech assets are already installed on your Mac, and never asks macOS to fetch them.

Apple features in Halo's text views, such as Writing Tools, Look Up, Translate and Services, are off unless you turn them on (see below).

## What leaves your Mac

Nothing you record or write is sent to us. These are the only ways data leaves your Mac through Halo.

### Automatic unless you turn it off

**Update checks.** Once Halo's update feature ships, Halo checks for updates by reading a small update feed hosted on GitHub. This is on by default, and you can turn it off in Settings. GitHub sees the request, including your IP address and the version of Halo making it, under the GitHub Privacy Statement. Updates you install are downloaded from Halo's releases on GitHub.

### Only when you act

- **Model search.** When you search for models in Halo's model browser, your search words are sent to huggingface.co.
- **Model downloads.** Halo downloads its speech and language models from huggingface.co when you set it up, and any other model when you choose it. Halo shows the size before you download. Hugging Face sees each request and your IP address, under the Hugging Face Privacy Policy. Each model is pinned to an exact version and checked before use.
- **Tools and servers you add.** If you connect MCP servers or other remote tools to Ask, data the agent sends to them goes where those tools send it, under their own terms. When you install a server through Halo, Halo downloads the server's package from where it is published. Halo labels anything that would leave your Mac with "leaves this Mac" and where it would go, and by default asks before a tool sends something to a new destination in a conversation.
- **An external engine.** If you turn on a model server on your Mac as an external engine for notes, Ask or the knowledge graph, Halo cannot verify where that server runs its model, so Halo treats it as leaving your Mac and labels its answers that way.
- **Calendar and Contacts changes.** If you let Ask create or change calendar events or contacts, your calendar and contacts accounts sync those changes, and an invitation or update can reach the people in it. Halo always asks before deleting or moving an event that has other attendees. Other changes follow your autonomy setting; by default Halo asks once per calendar or account in a conversation.
- **Apple text features.** If you turn on Writing Tools, Translate or a similar Apple feature in Halo's text views, the text you use it on may be sent to Apple or another provider under that feature's terms, and Services pass it to the app that provides the service.
- **Sharing with other assistants.** Halo can let other apps read your library through a read-only MCP server, the `halo` command-line tool and Shortcuts actions. These are off by default. If you turn one on, an assistant you connect can read the content you allow, and if that assistant runs in the cloud, that content leaves your Mac. Your dictation history is never shared this way; a dictation added to a note is part of that note.
- **Links and remote images.** Halo never loads a web page or a remote image by itself. If you click a link, or choose to load a remote image in a note or an answer, your Mac contacts that site.

The **Offline** switch blocks the network items in this part and the update checks above, including clicks on links and remote images, and turns the Apple text features off. It does not affect files you write out. It also does not turn off sharing with other assistants, and it does not stop changes Ask made to your calendars and contacts from syncing through your accounts; turn those off in Settings.

### Files you write out

**Export**, **Export everything** and **Mirror to folder** write plain, unencrypted copies of your notes, meetings and other library content to a folder you pick, outside the encrypted library. Halo tells you what will be written in plain text before it writes. If that folder syncs, for example with iCloud Drive, or is backed up somewhere else, those copies leave your Mac with it. Spotlight can index the full text of these files unless the folder's name ends in .noindex, which Mirror uses by default. Mirror never includes your dictation history, and includes transcripts only after you confirm a notice about other people's speech.

If you turn on the optional scheduled export, the export is sealed so that only your recovery key can open it. Halo can write it but cannot read it.

## Permissions Halo asks for

macOS asks for your permission before Halo can use these. Every permission can be declined, and Halo keeps working with what you allow.

- **Microphone:** to hear you while you dictate, and your side of a meeting.
- **Accessibility** (called Device Control and Data Access, or System & App Protection Override, in some versions of macOS): to type text into other apps, and for the context read described below. Without it, Halo puts your text on the clipboard so you can paste it.
- **Input Monitoring:** to notice the Fn key and your shortcuts. Halo only listens for them; it does not record your typing.
- **Meeting audio**, the macOS permission to record system audio: to hear the other side of a call. Halo asks the first time you record a meeting.
- **Calendar** and **Contacts:** only when you connect them, to name meetings and the people in them, and, if you allow it, to let Ask add or change events and contacts.
- **Notifications:** for alerts such as a call starting. Notifications never contain what you said or wrote.

Halo never asks for Screen Recording or Full Disk Access, and never takes screenshots.

**Context read.** To make a dictation fit where you are typing, Halo can look once at the text field you are in. This happens only when context is turned on, the app is not one Halo leaves out (such as password managers, banking apps and Halo itself) and macOS lets Halo read that app, once per dictation, when you press the dictation key. Halo reads the field's type, the selected text, the text before the cursor, the window title and, in a web browser, the page address. Halo uses this for that dictation, and to notice corrections you made to its last dictation in the same field. It does not store what it reads, with two exceptions: word corrections it learns, which it keeps in your dictionary once you accept one or after it sees the same correction twice, and a record of the replacements made in each dictation. If you press the Teach Halo shortcut, Halo also reads the text you have selected at that moment or, in an app Halo is not allowed to read, the text you have just copied. Halo never reads other apps' text or windows in the background, and never reads what is in a password field; it refuses to type into one. To offer meeting notes, Halo notices which apps are using the microphone, without reading what is in them. Separately, each time Halo types, it reads the field's type so it can refuse password fields, and then reads the field back to check that your text arrived. This happens whether or not context is on, and Halo does not store what it reads.

**Clipboard.** Halo usually types by pasting. It puts your text on the clipboard marked as concealed and transient, so that clipboard managers that honor those marks skip it and Universal Clipboard does not offer it to your other devices. Halo pastes, checks that the text arrived, and then puts back what was on your clipboard before, unless something else changed the clipboard in the meantime. If a macOS clipboard privacy setting stops Halo from reading the clipboard, Halo does not save or restore it. If Halo cannot type the text, it leaves your text on the clipboard so you can paste it. When you press Copy yourself, the text is copied normally and can reach your other devices through Universal Clipboard.

## Meetings and consent

Halo records your microphone and the call's audio as two separate tracks on your Mac. It never joins a call and never records on its own: when a call starts it can offer to take notes, and you decide. For as long as Halo records, it shows that it is recording, in the bar or, while the bar is hidden (for example while you present), with a dot in the menu bar.

You are responsible for telling the people in a meeting that you are recording and for getting their consent where the law requires it. See [Recording and consent](terms.md#recording-and-consent) in the Terms of Service.

## Keeping and deleting data

You can delete anything in your library. These are the defaults, and you can change the retention settings:

- **Dictation history** is kept for 30 days.
- **Dictation audio** is kept for as long as your audio setting allows, so you can replay or retry a dictation; you can choose a short period or not to keep it at all.
- **Meeting audio** is kept for 30 days; the transcript, notes and summary are kept until you delete them.
- **Ask conversations** are kept until you delete them; you can choose 1 year, 90 days or 30 days instead.
- **Version history** keeps every version for 24 hours, then one an hour for 30 days, then one a day, within a storage cap. Changes Ask makes to your library are kept for 12 months so they can be undone, unless you delete the item for good.
- **Calendar and Contacts changes by Ask:** Halo keeps an encrypted copy of the fields it changed for 30 days so you can undo the change; undoing cannot recall an invitation or update that others have already received.
- **Trash** keeps deleted items for 30 days, then removes them.

**Delete now** skips the Trash. Deleting for good, by Delete now, by emptying the Trash or when an item expires, also removes what Halo built from it: search entries, links in the knowledge graph, earlier versions and quotes in Ask conversations, which are replaced by a deleted marker. Deleting a meeting destroys the keys to its audio at once, so the audio can no longer be decrypted. **Forget this source**, **Redact** and **Remove from history** work the same way.

Some copies are outside Halo's reach. macOS local snapshots can hold encrypted copies of your library for up to 24 hours. Time Machine backups keep encrypted copies of deleted items, readable with your recovery key, until those backups expire. Deleting a note removes its Mirror file, but not copies in exports you made earlier. For these reasons Halo does not promise that deleted data cannot be recovered from every copy.

When you delete a learned word or undo a replacement, Halo keeps a record of that word so that it does not learn or apply it again.

Moving the Halo app to the Trash does not delete your library or your downloaded models. They stay in your user Library folder until you delete them.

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
