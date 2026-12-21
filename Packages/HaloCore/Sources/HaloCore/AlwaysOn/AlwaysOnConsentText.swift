/// The text of Always-on's consent sheet (add-always-on D10), with the two keep windows and the On/Off chord filled
/// in. `version` names the template: the sheet shows on the first turn-on and again only when `version` changes,
/// never because a filled-in value changed. Raise `version` with any change to the words.
public struct AlwaysOnConsentText: Equatable, Sendable {
    public static let version = 1
    public static let title = "Turn on Always-on?"
    public static let cancelButton = "Cancel"
    public static let acceptButton = "Turn On Always-on"

    /// How long the words are kept, as Settings names it ("90 days"); nil keeps them forever.
    public var wordsKept: String?
    /// How long the audio is kept, as Settings names it ("24 hours").
    public var audioKept: String
    /// The On/Off chord as the shortcut recorder shows it ("⌃⇧⌘O"); nil when the owner cleared it.
    public var chord: String?

    public init(wordsKept: String? = "90 days", audioKept: String = "24 hours", chord: String? = "⌃⇧⌘O") {
        self.wordsKept = wordsKept
        self.audioKept = audioKept
        self.chord = chord
    }

    /// True when the sheet must show before turning on: never agreed, or agreed to another version.
    public static func needsSheet(storedVersion: Int?) -> Bool {
        storedVersion != version
    }

    /// The paragraphs under the title, in sheet order.
    public var paragraphs: [String] {
        let words = wordsKept.map { "for \($0)" } ?? "forever"
        var last = "Halo always shows when it is recording."
        if let chord { last += " Turn it on or off with \(chord)." }
        return [
            "Halo will record and transcribe the people it hears around your Mac whenever your Mac is awake and "
                + "unlocked. People nearby can't see that Halo is recording.",
            "It stays encrypted on this Mac. Nothing Halo hears leaves it. Halo keeps the words \(words) and the "
                + "audio for \(audioKept); you can change both in Settings. Mac backups include the words, not the "
                + "audio.",
            "Many places require everyone's consent to record a conversation, and recording one you are not part of "
                + "is against the law almost everywhere. Pause it or turn it off around people who have not agreed. "
                + "At work, your employer's rules may apply.",
            last,
        ]
    }

    /// The title and every paragraph, one per line: what the sheet shows.
    public var fullText: String {
        ([Self.title] + paragraphs).joined(separator: "\n")
    }
}
