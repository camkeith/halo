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
