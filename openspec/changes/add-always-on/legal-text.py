"""Always-on's legal text (add-always-on D15, D21): the edits to docs/legal/ and their copies in the app.

NOT APPLIED. An independent auditor approves these sentences and `AlwaysOnConsentText` first. The change that empties
`AlwaysOnOffer.missing` then runs this once, sets both effective dates to the release date and deletes this file.

    /usr/bin/python3 -I openspec/changes/add-always-on/legal-text.py --check   every anchor still stands, once
    /usr/bin/python3 -I openspec/changes/add-always-on/legal-text.py --apply   write the four files, then read git diff

Each edit names the words it replaces or follows, so another change to the same paragraph does not break it. An anchor
that is gone or ambiguous stops everything: read the paragraph again and move the edit by hand.
"""

import sys
from pathlib import Path

ROOT = Path(__file__).resolve().parents[3]

STORED = (
    "**Always-on.** Always-on is off until you turn it on and agree to its notice. While it is on and your Mac is "
    "awake and unlocked, Halo listens through your microphone for speech. When someone speaks, it records the sound, "
    "including other people nearby, a phone on speaker and a television, until it has been quiet for a while. It "
    "seals the audio in encrypted pieces as it arrives, writes the transcript on your Mac when the conversation ends, "
    "and then keeps both in the encrypted library. Pauses shorter than about half a minute inside a conversation are "
    "kept with it; other sound without speech is held only in memory, for up to about a minute, and is never written. "
    "If Halo finds no words in a conversation, it deletes it and its audio at once. Halo pauses Always-on while you "
    "record a meeting, while a call plays through your speakers, while your Mac is locked or asleep, while its lid is "
    "closed and you use its built-in microphone, and while an app has secure typing on, as password fields do. It "
    "also pauses, and says so, when it cannot or should not use the microphone, when speech recognition is not ready, "
    "or when space or battery runs low. It does not keep what you dictate, or a voice command, a second time, unless "
    "Halo quits, stops unexpectedly or runs out of disk space before it has finished removing it. The menu bar shows "
    "when it records, and the floating bar does too unless you hide it. Only you can turn it on: Ask and other "
    "features cannot."
)
DELETING = (
    "**Always-on.** Deleting a conversation moves it to Trash with its audio for up to 30 days, so you can put it "
    "back. Your two choices keep applying in Trash, so Halo can erase its words or audio sooner. **Delete Now**, "
    "**Empty Trash** and **Erase Immediately** erase them at once and for good. Halo applies the choices when it "
    "opens, when you change them, when your Mac wakes and every hour; while Halo is not running it cannot delete, so "
    "it catches up when it next opens. When a shorter choice would erase conversations or audio you already have, "
    "Halo tells you how many and asks first."
)

# (words to find, words to put in their place)
REPLACE = {
    "privacy.md": [
        # Where it is kept.
        (
            "So is the one choice in the Always-on pane of Settings, how long to keep background audio; this build "
            "does not record in the background, so that choice has nothing to delete yet.",
            "So are your Always-on choices: whether it is on or paused, whether Halo last quit normally while it was "
            "on, how long to keep what it heard, and when you agreed to its notice and to which version.",
        ),
        # Backups.
        (
            "which holds the words of your dictations and meetings, your notes",
            "which holds the words of your dictations, meetings and Always-on conversations, your notes",
        ),
        ("Halo marks dictation and meeting audio, including", "Halo marks dictation, meeting and Always-on audio, including"),
        # What leaves your Mac: the voice detector's download.
        (
            "setup never downloads a meeting model. Halo downloads any other speech, cleanup or meeting model only",
            "setup never downloads a meeting model. When you agree to Always-on's notice, which shows the first time "
            "you turn it on, Halo first downloads the voice detector (1 MB) if it is not on your Mac. Halo downloads "
            "any other speech, cleanup or meeting model only",
        ),
        # Permissions, Microphone.
        (
            "while you record a meeting, and while you read aloud in Teach Halo Your Words.",
            "while you record a meeting, while you read aloud in Teach Halo Your Words, and, while Always-on is on, to "
            "listen for speech around your Mac.",
        ),
        # Voice and biometric data.
        (
            "Halo checks moment by moment whether there is speech, and keeps no summary of how anyone sounds.",
            "Halo checks moment by moment whether there is speech, and keeps no summary of how anyone sounds. "
            "Always-on makes the same check for speech and creates no voiceprints. Its audio can hold the voices of "
            "people near you.",
        ),
        # Keeping and deleting data.
        (
            "- **Anything in Trash (dictations, meetings, notes,",
            "- **Anything in Trash (dictations, meetings, Always-on conversations, notes,",
        ),
        (
            "It does not change Keep my meeting audio or Keep call audio,",
            "It does not change Keep my meeting audio or Keep call audio, does not turn Always-on on or off or change "
            "how long it keeps what it heard,",
        ),
        (
            "does not delete the encrypted library, your dictations, meetings, notes",
            "does not delete the encrypted library, your dictations, meetings, Always-on conversations, notes",
        ),
        ("(with your meetings, notes, chats,", "(with your meetings, Always-on conversations, notes, chats,"),
        (
            "the audio of your dictations and meetings, the attachments of your notes and chats, the library's recovery",
            "the audio of your dictations, meetings and Always-on conversations, the attachments of your notes and "
            "chats, the library's recovery",
        ),
        # Planned for later releases.
        ("- audio while Halo is recording in the background;\n", ""),
    ],
    "terms.md": [
        (
            "Background recording (Settings has an Always-on pane, but in this build it only stores how long "
            "background audio would be kept), voice recognition, and an agent that acts for you are not in this build.",
            "It can also record the speech around your Mac while you have Always-on turned on. Voice recognition and "
            "an agent that acts for you are not in this build.",
        ),
        (
            "Halo is designed to record only after you turn it on, to show that it is recording, and to let you pause "
            "it or turn it off at any time. Background recording",
            "Halo records only after you turn it on and agree to its notice, shows that it is recording, and lets you "
            "pause it or turn it off at any time. Background recording",
        ),
    ],
}

# (how a line begins, what follows that line)
AFTER = {
    "privacy.md": [
        (
            "- This build can tell the speakers in one meeting apart",
            "\n- Always-on is off until you turn it on and agree. While it is on, Halo records and transcribes the "
            "speech your microphone picks up, including other people's, and keeps it only on your Mac.",
        ),
        ("**Meetings.** Halo records a meeting only when you start it", "\n\n" + STORED),
        (
            "- whether sound plays through speakers or headphones,",
            "\n- while Always-on is on, whether your Mac is locked, asleep or in use by another account, whether its "
            "display is asleep and its lid is closed, whether an app has secure typing on, its free disk space, its "
            "battery charge and whether it is running very hot, to pause Always-on and to go on again;",
        ),
        (
            "Halo never records a meeting on its own.",
            "\n\nAlways-on records people who may not know that Halo is running. Turn it on only where you may "
            "lawfully record everyone it can hear, and pause it or turn it off when someone has not agreed. You can "
            "delete a conversation, or redact one line of it, at any time.",
        ),
        (
            "- **Meeting summaries, decisions and action items:**",
            "\n- **Always-on words:** 90 days unless you choose 30 days, 1 year or Forever.\n- **Always-on audio:** 24 "
            "hours unless you choose 1 hour, 6 hours, 3 days or 7 days. Halo then deletes it even if it has not "
            "finished the transcript.",
        ),
        ("**Redacting part of a meeting.**", "\n\n" + DELETING),
    ]
}


def once(count, words):
    if count != 1:
        sys.exit(f"found {count} times, wanted once: {words[:90]!r}")


def edited(name, text):
    for old, new in REPLACE[name]:
        once(text.count(old), old)
        text = text.replace(old, new)
    for start, added in AFTER.get(name, []):
        lines = [line for line in text.split("\n") if line.startswith(start)]
        once(len(lines), start)
        text = text.replace(lines[0], lines[0] + added)
    if name == "privacy.md":
        start, end = "### Background recording\n", "### Retention in later releases\n"
        once(text.count(start), start)
        once(text.count(end), end)
        text = text[: text.index(start)] + text[text.index(end) :]
    return text


def main():
    if sys.argv[1:] not in (["--check"], ["--apply"]):
        sys.exit(__doc__)
    results = {name: edited(name, (ROOT / "docs/legal" / name).read_text()) for name in REPLACE}
    if sys.argv[1] == "--apply":
        for name, text in results.items():
            for folder in ("docs/legal", "App/Resources/Legal"):
                (ROOT / folder / name).write_text(text)
    print("ok legal-text: every anchor stands once")


main()
