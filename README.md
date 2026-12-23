<picture>
  <source media="(max-width: 600px) and (prefers-color-scheme: dark)" srcset="Design/Brand/logo/halo-banner-phone-dark.png">
  <source media="(max-width: 600px)" srcset="Design/Brand/logo/halo-banner-phone-light.png">
  <source media="(prefers-color-scheme: dark)" srcset="Design/Brand/logo/halo-banner-dark.png">
  <img src="Design/Brand/logo/halo-banner-light.png" alt="Halo. Say it once. Your Mac remembers. A dictated sentence, an answer that cites a meeting, a note and that dictation, and a map of the people in them." width="830">
</picture>

# Halo

Halo is a Mac app that types what you say in any app, keeps your meetings, notes and people, and answers questions about them. Speech recognition and answers run on your Mac.

<!-- PENDING the 0.1.0 disk image: once v0.1.0 is public, the lead points this line, docs/features.md and
     website/src/site.ts (address, version and SHA-256 together) at it, with its size (docs/releasing.md). -->
**[Download Halo 0.0.2 for Mac](https://github.com/camkeith/halo/releases/download/v0.0.2/Halo-0.0.2.dmg)** (51 MB, notarized by Apple). Open it and drag Halo to Applications. [What’s new, and what Halo can’t do yet](https://github.com/camkeith/halo/releases/tag/v0.0.2)

<!-- Task 8.3: the demo goes here (docs/launch.md, shot 1). -->

## Type by voice, in any app

Hold Fn, speak, and let go. Halo types the words where your cursor is. It leaves out the “um” and follows you when you change your mind: say “um can you send Jon the deck on Thursday no wait Friday” and it types “Can you send Jon the deck on Friday?”

- **It learns your words.** Correct a name once, or read a few sentences aloud to teach it several.
- **Short titles, off until you turn them on.** With a language model already loaded, longer dictations can get a short title, written on your Mac.
- **It writes to fit where you are.** A text to a friend loses its final period, an email in English gets its greeting and sign-off on lines of their own, and each app can have its own language.
- **Nothing gets lost.** With no text field in front of you, the words wait in your library. Undo any of Halo’s edits there.
- **Change text by voice.** Select text in a note or in another app, hold Fn with Control and say “make this friendlier”. Halo shows the result first and replaces your selection only when you press Return or click Replace, and you can undo it.
- **93.7% word accuracy** on 10,276 short public English recordings, before cleanup. That is 100 minus the word error rate of 6.33%. Your voice, room and microphone will differ. [How it was measured](docs/benchmarks/methodology.md)

<!-- Task 8.3: screenshot, shot 2. -->

## Meetings, without a bot in the call

Press Option-Command-R to record a call or a conversation. Halo records your microphone and the call’s sound as two separate tracks, shows captions while people talk, and writes a more accurate transcript when you stop. With an optional 22 MB download, it also tells the people on a call apart by their voices, on your Mac, and you can name them. While it records, a small dot beside the notch and the menu bar's timer show it; click the notch to pause, stop or open the meeting. On a Mac without a notch, or when Halo shows on the floating bar (Show Halo in: Floating bar, or the pointer on another display when the meeting starts), the floating bar shows it instead. Press Option-Command-B to mark a moment while it records, and the transcript shows the mark before the words said then. Turn on live captions to read the last words said in a small card by the notch or the bar. On a Mac with 24 GB of memory or more, it can then write a short summary with suggested action items. Every line links to the words it came from. Halo misses many decisions and can miss or misread a task, so you add the tasks you want. You can play a meeting back while its audio is kept: 30 days for your side and 7 for the call, unless you change it.

<!-- Task 8.3: screenshot, shot 3. -->

## Notes you can ask questions about

Write Markdown notes with links, tags and version history, or bring in an Obsidian vault. Then ask: Halo answers from your notes, meetings and dictations, and numbers every source so you can open it and check. With an optional 347 MB download, search also finds what you meant when the words differ. Add the people and companies you work with, and the Graph shows what connects them, and what did at an earlier date.

In a note, hold Fn and Control and say what to do, such as “make a table of who does what by when”. Halo shows the result first, and the note changes only when you press Return or click Insert.

<!-- Task 8.3: screenshots, shots 4 and 5. -->

[Everything Halo does, and what is planned](docs/features.md)

## Private by design

- **Your voice never leaves your Mac**, and nothing you record or write is sent to us.
- **No account and no telemetry.** The library is encrypted, and its key is in your Mac’s keychain.
- **You decide what uses the internet:** model downloads, web images in a note, and web search in Ask, which is off until you set it up and sends only the search you approve.

The [Privacy Policy](docs/legal/privacy.md) has the details.

## What you need

A Mac with Apple silicon and macOS 26 or later.

| For | Memory | Download |
|---|---|---|
| Dictation and meetings | 8 GB | about 1.1 GB during setup |
| Answers in Ask, voice commands | 16 GB or more recommended | 3 to 31 GB more, by your Mac’s memory |
| Voice commands that write new text | 24 GB or more, with Qwen3.5-9B or the 4-bit Qwen4 | the same model as Ask |
| Meeting summaries | 24 GB or more | the same model as Ask |

## More

[Build and test](docs/building.md) · [Benchmarks](docs/benchmarks/methodology.md) · [Design](DESIGN.md) · [Contributing](CONTRIBUTING.md) · [Terms of Service](docs/legal/terms.md)

## License

CSK Venture Holdings, Inc. licenses Halo’s own code under the [PolyForm Small Business License 1.0.0](LICENSE). Organizations qualify for free use with fewer than 100 employees and independent contractors and less than 1,000,000 USD (2019) in revenue in the prior tax year. The [Terms of Service](docs/legal/terms.md) separately allow personal use of the app. Organizations at or above either threshold need a commercial license. [Licensing](LICENSING.md) explains how to request one and lists the third-party licenses. Halo is source-available. The project accepts issues until it publishes a contributor license agreement. See [Contributing](CONTRIBUTING.md).
