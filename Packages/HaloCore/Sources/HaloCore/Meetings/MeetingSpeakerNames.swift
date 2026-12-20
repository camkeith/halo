import Foundation

/// The label a meeting's transcript shows for each line (add-meeting-speakers task 1.10). Pure: the speakers the
/// final pass told apart in, the call label and the in-person flag; out, the label and the speaker the line belongs to
/// after joins. A turn in the page breaks where that speaker changes.
public enum MeetingSpeakerNames {
    /// One stored speaker, as the page needs it.
    public struct Speaker: Equatable, Sendable {
        public var id: String
        public var track: MeetingTrack
        /// 1 for the first to speak.
        public var ordinal: Int
        public var name: String?
        /// The linked person's name (slice 2).
        public var personName: String?
        /// The owner, in a meeting in person (slice 2).
        public var isOwner: Bool
        /// The speaker this one was joined into (slice 2).
        public var mergedInto: String?

        public init(
            id: String, track: MeetingTrack, ordinal: Int, name: String? = nil, personName: String? = nil,
            isOwner: Bool = false, mergedInto: String? = nil
        ) {
            self.id = id
            self.track = track
            self.ordinal = ordinal
            self.name = name
            self.personName = personName
            self.isOwner = isOwner
            self.mergedInto = mergedInto
        }
    }

    public struct Label: Equatable, Sendable {
        public var text: String
        /// The speaker the line shows after joins; nil where the track's own label shows.
        public var speakerID: String?

        public init(text: String, speakerID: String?) {
            self.text = text
            self.speakerID = speakerID
        }
    }

    public static let me = "Me"
    public static let others = "Others"
    public static let inTheRoom = "In the room"

    /// "Speaker 2".
    public static func numbered(_ ordinal: Int) -> String { "Speaker \(ordinal)" }

    /// What a typed name becomes (add-meeting-speakers D9).
    public enum TypedName: Equatable, Sendable {
        /// Empty or only spaces: the speaker goes back to "Speaker 2".
        case none
        /// The name to store.
        case name(String)
        /// Nothing in it draws a letter, digit, punctuation or symbol.
        case invisible
        /// It reads as one of the transcript's own labels ("Me", "Others", "In the room", "Speaker 2"); the text as
        /// cleaned.
        case label(String)
    }

    /// The one name rule for the Speakers sheet and the store. Only the owner names their speakers, so a name that
    /// merely looks like a label deceives nobody; the rule only keeps a name from being taken for one of the
    /// transcript's labels, and keeps it one visible line. Characters that draw nothing go: format, control and other
    /// default-ignorable characters; tag characters outside an emoji flag; a joiner or selector with nothing before
    /// it (at the start, or after a space); and a joiner at the end. The Mongolian vowel separator and the free
    /// variation selectors stay after a letter. The braille blank and the blank Hangul and Khitan fillers are spaces,
    /// and spaces collapse to one. The name keeps the letters as typed (canonical composition only); it is a label
    /// when, in compatibility form and without case, it is exactly "me", "others", "in the room" or "speaker"
    /// followed by a number (with or without the space). Accents and other scripts are never folded, so "Mẹ" and "Με" stay names.
    public static func typedName(_ text: String) -> TypedName {
        if text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { return .none }
        var kept: [Unicode.Scalar] = []
        for scalar in text.precomposedStringWithCanonicalMapping.unicodeScalars {
            let value = scalar.value
            if blanks.contains(value) || scalar.properties.isWhitespace {
                kept.append(" ")
                continue
            }
            let base = kept.last.flatMap { $0 == " " ? nil : $0 }
            if isTag(value) {
                if let base, base.value == 0x1F3F4 || isTag(base.value) { kept.append(scalar) }
                continue
            }
            if isModifier(value) {
                if base != nil { kept.append(scalar) }
                continue
            }
            if scalar.properties.isDefaultIgnorableCodePoint { continue }
            switch scalar.properties.generalCategory {
            case .format, .control, .unassigned, .surrogate: continue
            default: kept.append(scalar)
            }
        }
        var words = String(String.UnicodeScalarView(kept)).split(separator: " ").joined(separator: " ").unicodeScalars
            .map { $0 }
        while let last = words.last, endsNothing(last, after: words.dropLast().last) { words.removeLast() }
        let name = String(String.UnicodeScalarView(words))
        guard words.contains(where: drawsGlyph) else { return .invisible }
        let plain = String(String.UnicodeScalarView(words.filter { !isModifier($0.value) && !isTag($0.value) }))
        let folded = plain.precomposedStringWithCompatibilityMapping.folding(options: .caseInsensitive, locale: nil)
        if ["me", "others", "in the room"].contains(folded) { return .label(name) }
        if folded.hasPrefix("speaker") {
            let rest = folded.dropFirst("speaker".count)
            let number = rest.first == " " ? rest.dropFirst() : rest
            if !number.isEmpty, number.allSatisfy(\.isNumber) { return .label(name) }
        }
        return .name(name)
    }

    /// The name stored for typed `text`: the name of `typedName`, nil otherwise.
    public static func storedName(_ text: String) -> String? {
        if case .name(let name) = typedName(text) { name } else { nil }
    }

    /// The braille blank, the Hangul and half-width Hangul fillers and the Khitan filler: they draw a blank.
    private static let blanks: Set<UInt32> = [0x2800, 0x3164, 0xFFA0, 0x16FE4]

    /// Joiners, variation selectors, and the Mongolian free variation selectors and vowel separator: they draw nothing
    /// alone and change the letter or emoji they follow.
    private static func isModifier(_ value: UInt32) -> Bool {
        switch value {
        case 0x200C, 0x200D, 0xFE00...0xFE0F, 0xE0100...0xE01EF, 0x180B...0x180F: true
        default: false
        }
    }

    /// The tag characters that spell a subdivision flag after U+1F3F4.
    private static func isTag(_ value: UInt32) -> Bool { (0xE0020...0xE007F).contains(value) }

    /// A last character that changes nothing: a joiner or the vowel separator, or an emoji presentation selector after
    /// a letter that is not an emoji. Other selectors pick the form of the letter they follow and stay.
    private static func endsNothing(_ scalar: Unicode.Scalar, after base: Unicode.Scalar?) -> Bool {
        switch scalar.value {
        case 0x200C, 0x200D, 0x180E: return true
        case 0xFE0E, 0xFE0F: return !(base.map { $0.properties.isEmoji && $0.value > 0x7F } ?? false)
        default: return false
        }
    }

    /// A letter, digit, punctuation or symbol, other than the object replacement character and the null notehead.
    private static func drawsGlyph(_ scalar: Unicode.Scalar) -> Bool {
        guard scalar.value != 0xFFFC, scalar.value != 0x1D159 else { return false }
        switch scalar.properties.generalCategory {
        case .uppercaseLetter, .lowercaseLetter, .titlecaseLetter, .modifierLetter, .otherLetter, .decimalNumber,
            .letterNumber, .otherNumber, .connectorPunctuation, .dashPunctuation, .openPunctuation,
            .closePunctuation, .initialPunctuation, .finalPunctuation, .otherPunctuation, .mathSymbol,
            .currencySymbol, .modifierSymbol, .otherSymbol:
            return true
        default:
            return false
        }
    }

    /// The label of a line of `track` that belongs to `speakerID`. Me lines read "Me" whenever the meeting is not in
    /// person, also if it was when it was separated. A line without a speaker, or a track with one speaker and no
    /// name, keeps the track's label: the call label (`callLabel`, "Others" when nil or blank) or "In the room". Once
    /// the call audio has speakers, its renamed label could stand for just one of them and can no longer be changed
    /// (Rename Call Audio… is hidden), so those lines read "Others" and the Speakers sheet names the people.
    public static func label(
        speakerID: String?, track: MeetingTrack, speakers: [Speaker], callLabel: String?, inPerson: Bool
    ) -> Label {
        if track == .me, !inPerson { return Label(text: me, speakerID: nil) }
        let separated = speakers.contains { $0.track == track }
        let call =
            separated
            ? nil : callLabel.flatMap { $0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? nil : $0 }
        let trackLabel = Label(text: track == .me ? inTheRoom : call ?? others, speakerID: nil)
        let byID = index(speakers)
        guard let speakerID, let speaker = shown(byID[speakerID], in: byID), speaker.track == track else {
            return trackLabel
        }
        let named = name(of: speaker)
        if named == nil, listed(speakers, track: track).count <= 1 { return trackLabel }
        return Label(text: named ?? numbered(speaker.ordinal), speakerID: speaker.id)
    }

    /// The name the owner gave: the person's, then the typed one, then "Me" for the owner. Nil for none.
    public static func name(of speaker: Speaker) -> String? {
        func filled(_ text: String?) -> String? {
            text.flatMap { $0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? nil : $0 }
        }
        return filled(speaker.personName) ?? filled(speaker.name) ?? (speaker.isOwner ? me : nil)
    }

    /// The speaker a line of `speakerID` shows after joins; nil for an id the meeting does not have.
    public static func resolve(_ speakerID: String, in speakers: [Speaker]) -> Speaker? {
        let byID = index(speakers)
        return shown(byID[speakerID], in: byID)
    }

    /// The speakers of `track` that lines show, the ones joined into another left out, in the order given.
    public static func listed(_ speakers: [Speaker], track: MeetingTrack) -> [Speaker] {
        let byID = index(speakers)
        return speakers.filter { $0.track == track && shown($0, in: byID)?.id == $0.id }
    }

    private static func index(_ speakers: [Speaker]) -> [String: Speaker] {
        Dictionary(speakers.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
    }

    /// Follows joins to the speaker a line shows. A join that leaves the track or the meeting stops where it is; a
    /// join that loops is ignored, so every speaker in the loop shows itself.
    private static func shown(_ speaker: Speaker?, in byID: [String: Speaker]) -> Speaker? {
        guard let speaker else { return nil }
        var current = speaker
        var seen: Set<String> = [current.id]
        while let target = current.mergedInto, let next = byID[target], next.track == current.track {
            guard seen.insert(next.id).inserted else { return speaker }
            current = next
        }
        return current
    }
}
