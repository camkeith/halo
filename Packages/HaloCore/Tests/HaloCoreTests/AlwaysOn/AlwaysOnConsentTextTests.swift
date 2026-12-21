import CryptoKit
import Foundation
import HaloCore
import Testing

@Suite struct AlwaysOnConsentTextTests {
    /// The SHA-256 of the default text of every version that shipped. A change to the words changes the hash: raise
    /// `AlwaysOnConsentText.version` and add a row, never edit one, so everyone who agreed sees the sheet again.
    static let shippedTexts: [Int: String] = [
        1: "6fa015631989bc62b9b31aeaa9a601dfaeeb13c0f6635aae92ee08bab438042c"
    ]

    static func sha256(_ text: String) -> String {
        SHA256.hash(data: Data(text.utf8)).map { String(format: "%02x", $0) }.joined()
    }

    @Test func theDefaultTextIsPinned() {
        let text = AlwaysOnConsentText()
        #expect(AlwaysOnConsentText.version == 1)
        #expect(
            text.fullText == """
                Turn on Always-on?
                Halo will record and transcribe the people it hears around your Mac whenever your Mac is awake and \
                unlocked. People nearby can't see that Halo is recording.
                It stays encrypted on this Mac. Nothing Halo hears leaves it. Halo keeps the words for 90 days and \
                the audio for 24 hours; you can change both in Settings. Mac backups include the words, not the audio.
                Many places require everyone's consent to record a conversation, and recording one you are not part \
                of is against the law almost everywhere. Pause it or turn it off around people who have not agreed. \
                At work, your employer's rules may apply.
                Halo always shows when it is recording. Turn it on or off with ⌃⇧⌘O.
                """)
        #expect(AlwaysOnConsentText.cancelButton == "Cancel")
        #expect(AlwaysOnConsentText.acceptButton == "Turn On Always-on")
    }

    @Test func changingTheTextNeedsANewVersion() {
        let hash = Self.sha256(AlwaysOnConsentText().fullText)
        #expect(
            Self.shippedTexts[AlwaysOnConsentText.version] == hash,
            "The consent text changed: raise AlwaysOnConsentText.version and add \(hash) as its row.")
        #expect(Set(Self.shippedTexts.values).count == Self.shippedTexts.count)
    }

    @Test func theWindowsAreFilledIn() {
        let short = AlwaysOnConsentText(wordsKept: "30 days", audioKept: "6 hours")
        #expect(short.paragraphs[1].contains("Halo keeps the words for 30 days and the audio for 6 hours;"))
        let forever = AlwaysOnConsentText(wordsKept: nil, audioKept: "1 hour")
        #expect(forever.paragraphs[1].contains("Halo keeps the words forever and the audio for 1 hour;"))
    }

    @Test func theChordSentenceIsLeftOutWithoutAChord() {
        #expect(AlwaysOnConsentText(chord: nil).paragraphs.last == "Halo always shows when it is recording.")
        #expect(
            AlwaysOnConsentText(chord: "⌥⌘1").paragraphs.last
                == "Halo always shows when it is recording. Turn it on or off with ⌥⌘1.")
    }

    @Test func aChangedWindowNeverAsksAgainButAnotherVersionDoes() {
        #expect(!AlwaysOnConsentText.needsSheet(storedVersion: AlwaysOnConsentText.version))
        #expect(AlwaysOnConsentText.needsSheet(storedVersion: nil))
        #expect(AlwaysOnConsentText.needsSheet(storedVersion: AlwaysOnConsentText.version - 1))
        #expect(AlwaysOnConsentText.needsSheet(storedVersion: AlwaysOnConsentText.version + 1))
    }

    @Test func noStringHasAnEmDash() {
        for words in ["30 days", "90 days", "1 year", nil] {
            for chord in ["⌃⇧⌘O", nil] {
                #expect(!AlwaysOnConsentText(wordsKept: words, chord: chord).fullText.contains("\u{2014}"))
            }
        }
    }
}
