# Launch page for 0.0.2

Drafts for the GitHub repository page. Nothing here has been applied: the owner approves the text, and the steps below change the public page.

## Description

The text on the page today compares Halo with other products by name. Proposed instead (GitHub allows 350 characters):

> Halo is a Mac app that types what you say in any app, keeps your meetings, notes and people, and answers questions about them. Speech recognition and answers run on your Mac.

Shorter, if it should fit one line in search results:

> Voice typing, meeting capture, notes and answers for Mac. Your voice never leaves your Mac.

## Topics

`macos` `swift` `apple-silicon` `dictation` `speech-to-text` `voice-typing` `transcription` `meeting-notes` `notes` `markdown` `second-brain` `knowledge-graph` `local-first` `on-device-ai` `mlx`

`open-source` is left out on purpose: Halo is source-available.

## Website link

Leave it empty until the site is live (task 8.6). Then use the address the site is published at, and check it while signed out.

## Social preview

[`Design/Brand/logo/halo-social-dark.png`](../Design/Brand/logo/halo-social-dark.png), 1280 x 640 px, drawn by the `banner` step of `Design/Brand/source/make.py` from the same parts as the README's banner. GitHub has no API for it: the owner uploads it under Settings › General › Social preview.

## Applying it

After the owner approves the text, and only then:

```sh
gh repo edit camkeith/halo --description "<the approved text>"
gh repo edit camkeith/halo --add-topic macos,swift,apple-silicon,dictation,speech-to-text,voice-typing,transcription,meeting-notes,notes,markdown,second-brain,knowledge-graph,local-first,on-device-ai,mlx
gh repo edit camkeith/halo --homepage "<the site's address>"     # once the site is live
```

## Sentences to add as features merge

The README says only what this branch's build does. Add these when their branches are in:

- Meeting summaries, after the transcript sentence under Meetings: "Then Halo writes a summary and suggests action items. You add the ones you want, and every line links to the moment it came from."
- Search by meaning, after the Ask sentence under Notes: "With an optional 347 MB download, search also finds what you meant when the words differ."

## Shot list (plan only)

Record from the signed release build, on a clean macOS user account whose library holds only the sample content below. Never use a real library, and never a Debug build.

**Setup for every shot**

- Display at 2x. Halo's window at 1280 x 800 points. Dark and light are both taken, because the README shows each reader their own.
- Focus on, so no notification can appear. Menu bar hidden except Halo's icon. A plain desktop picture, an empty Dock, no other windows.
- “Jon” added in Settings › Dictionary first: speech recognition can write “John”. Cleanup is on, in its Standard style.
- The clock reads 2:02 PM. Use a Monday, so the dates in the samples agree.

### 1. Demo, about 10 seconds

No sound, no cuts, captions under the frame instead of over it. 1600 x 900 pixels, an MP4 under 10 MB, which GitHub plays inline when it is uploaded through an issue or the README editor. Keep a still of second 7 as its poster and as the fallback.

| Second | On screen | Caption |
|---|---|---|
| 0 to 1 | A new message to "Team" in Mail, with the cursor in the empty body | |
| 1 to 5.5 | Fn goes down and the notch opens, its hourglass filling with the voice: "um can you send Jon the deck on Thursday no wait Friday" | Hold Fn and talk |
| 5.5 to 6.5 | Fn comes up. The gold streak runs, then "Can you send Jon the deck on Friday?" lands in one piece | Let go |
| 6.5 to 10 | Nothing moves, so there is time to read it | Typed on this Mac |

The speed must be the real speed: do not shorten the wait between letting go and the text. Say the sentence a few times first, and keep a take only if the typed words are exactly what Halo wrote.

### 2 to 5. Screenshots

| # | Place in the README | Screen | What it must show |
|---|---|---|---|
| 2 | Type by voice | Dictations, with the message from shot 1 open | What was said beside what was typed, and the hallmark |
| 3 | Meetings | The meeting Launch review, with its transcript | Me and Others, three or four lines, the player, the hallmark |
| 4 | Notes you can ask questions about | Ask, with the answer to "What did we decide about the launch?" | Three numbered sources: a meeting, a note and a dictation, and one passage open |
| 5 | The same section, beside 4 | Graph as Strata, with Jon selected | Jon joined to both meetings, the note and Northwind |

Crop to the window and keep its corners. Save as `docs/images/<name>-dark.png` and `-light.png`, at most 1660 px wide and 400 KB each, and use a `<picture>` as the banner does. Each needs alt text that says what it shows.

### Sample content

The same story as the banner and the website, so everything agrees.

- **People:** Cameron (the account) and Jon. First names only. **Company:** Northwind.
- **Meeting, Launch review, Monday 2:02 PM.** Me: "Are we still on for Monday?" Others: "Support needs one more day. Let's launch on Tuesday." Me: "Tuesday works. I'll write to the team."
- **Meeting, Kickoff, ten weeks earlier.** Two lines about the launch idea that name Jon and Northwind.
- **Note, Launch plan.** "Launch on Tuesday. Start with ten percent of people on the first day. Jon reviews the deck before we start." With the tag `#launch` and a link to Launch review.
- **Dictations.** The one from shot 1, "Please move the pricing review to Friday.", and "Remind me to book the room for Tuesday."

Record the meeting from a script read by two people who agreed to it, or from two system voices. Run the question in Ask for real: if the answer differs from the banner's, show what Halo wrote.

### Before publishing

Watch the demo frame by frame and read every screenshot at full size. Look for another person's name, an email address, a file path, a calendar event, a device name, a Wi-Fi name or a notification. Ask someone who did not record them to look too.
