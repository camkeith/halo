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

    /// `label` inside a first strong isolate (FSI ... PDI), for drawing it in a line: a name that mixes directions,
    /// such as a Hebrew name with a number, then keeps its own order and never reorders the words around it.
    public static func isolated(_ label: String) -> String { "\u{2068}\(label)\u{2069}" }

    /// What a typed name becomes (add-meeting-speakers D9).
    public enum TypedName: Equatable, Sendable {
        /// Empty or only White_Space: the speaker goes back to "Speaker 2".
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
    /// transcript's labels, and keeps it one visible line. Every scalar stays as typed (no normalization) except:
    /// - format, control and other default-ignorable characters go, apart from joiners and selectors after a
    ///   character that is not a space, and, in a name with a right-to-left letter, the direction marks (LRM, RLM,
    ///   ALM) and isolates closed by a PDI; a name with no right-to-left letter keeps no mark or isolate, so no mark
    ///   can reorder it (its other right-to-left characters draw ink and make a lookalike at most);
    /// - tag characters go outside a well-formed emoji tag flag (U+1F3F4, one to seven tag letters or digits, U+E007F);
    /// - a joiner or selector with nothing before it (at the start or after a space) goes, and at the end a joiner,
    ///   the Mongolian vowel separator, or a text or emoji selector after a character that is not an emoji goes
    ///   (an emoji's selector, an ideographic variation selector and the free variation selectors stay);
    /// - tabs, line breaks and the blanks (braille, Hangul and Khitan fillers) become U+0020, and each run of spaces
    ///   keeps only its first, so a typed U+3000 or no-break space stays; a space at the very start or end goes (a
    ///   kept direction mark between spaces splits their run).
    /// Private-use and unassigned characters stay and count as drawing (the Apple logo is a name). Text of only
    /// White_Space is no name; text that draws nothing is refused. The name is a label when, without the direction
    /// marks, isolates, joiners, selectors and tags, in compatibility form, without case and with its spaces as single
    /// spaces, it is exactly "me", "others", "in the room" or "speaker" followed by a number (with or without the
    /// space). A right-to-left number draws on the far side of the word, so a name holding one is also a label when,
    /// without its spaces and numbers, it is "speaker" ("߂ Speaker" draws "Speaker ߂"). Accents and other scripts are
    /// never folded, so "Mẹ" and "Με" stay names.
    public static func typedName(_ text: String) -> TypedName {
        let typed = Array(text.unicodeScalars)
        if typed.allSatisfy(\.properties.isWhitespace) { return .none }
        let flagTags = flagTagIndexes(typed)
        var kept: [Unicode.Scalar] = []
        var openIsolates: [Int] = []
        var closedIsolates: Set<Int> = []
        for (index, scalar) in typed.enumerated() {
            let value = scalar.value
            // A typed space separator (U+3000 between a Japanese family and given name, a no-break space) stays as
            // typed; tabs, line breaks and the blanks become a space.
            if isSpace(scalar) {
                kept.append(scalar)
                continue
            }
            if blanks.contains(value) || scalar.properties.isWhitespace {
                kept.append(" ")
                continue
            }
            let base = kept.last(where: { !isDirection($0.value) }).flatMap { isSpace($0) ? nil : $0 }
            if isTag(value) {
                if flagTags.contains(index) { kept.append(scalar) }
                continue
            }
            if isModifier(value) {
                if base != nil { kept.append(scalar) }
                continue
            }
            switch value {
            case 0x200E, 0x200F, 0x061C:
                kept.append(scalar)
                continue
            case 0x2066...0x2068:
                openIsolates.append(kept.count)
                kept.append(scalar)
                continue
            case 0x2069:
                if let open = openIsolates.popLast() {
                    closedIsolates.formUnion([open, kept.count])
                    kept.append(scalar)
                }
                continue
            default: break
            }
            if scalar.properties.isDefaultIgnorableCodePoint { continue }
            switch scalar.properties.generalCategory {
            case .format, .control, .surrogate: continue
            default: kept.append(scalar)
            }
        }
        // An isolate left open would carry its direction into the rest of the line.
        kept = kept.enumerated().filter { !isIsolate($0.element.value) || closedIsolates.contains($0.offset) }.map(
            \.element)
        // A name with no right-to-left letter keeps no mark, so no mark can reorder it ("‏e‏M" would draw "Me"). Other
        // right-to-left characters still reorder it, but each draws ink, so the name reads as a lookalike at most;
        // only a right-to-left number can make it draw as a label, and the check below refuses that.
        if !kept.contains(where: isRightToLeftLetter) { kept.removeAll { isDirection($0.value) } }
        var words = spaced(kept)
        while let last = words.last, endsNothing(last, after: words.dropLast().last) { words.removeLast() }
        let name = String(String.UnicodeScalarView(words))
        guard words.contains(where: drawsGlyph) else { return .invisible }
        let plain = String(
            String.UnicodeScalarView(
                words.filter { !isModifier($0.value) && !isTag($0.value) }.map { isSpace($0) ? " " : $0 }))
        let folded = plain.precomposedStringWithCompatibilityMapping.folding(options: .caseInsensitive, locale: nil)
            .split(separator: " ").joined(separator: " ")
        if isLabel(folded) { return .label(name) }
        // A right-to-left number draws on the far side of the word ("߂ Speaker" draws "Speaker ߂"), so with one the
        // word "speaker" and numbers alone is the label wherever the numbers sit.
        if words.contains(where: isRightToLeftNumber), folded.filter({ $0 != " " && !$0.isNumber }) == "speaker" {
            return .label(name)
        }
        return .name(name)
    }

    /// A strong right-to-left letter: Hebrew, Arabic, Syriac, Thaana, N'Ko and the other scripts in U+0590 to U+08FF,
    /// their presentation forms, and the right-to-left blocks of the supplementary planes.
    private static func isRightToLeftLetter(_ scalar: Unicode.Scalar) -> Bool {
        guard isRightToLeftBlock(scalar.value) else { return false }
        switch scalar.properties.generalCategory {
        case .uppercaseLetter, .lowercaseLetter, .titlecaseLetter, .modifierLetter, .otherLetter: return true
        default: return false
        }
    }

    /// A number from the same blocks: N'Ko, Adlam and Mende Kikakui digits, Arabic-Indic digits, and historic numbers
    /// such as the Phoenician and Kharoshthi ones.
    private static func isRightToLeftNumber(_ scalar: Unicode.Scalar) -> Bool {
        guard isRightToLeftBlock(scalar.value) else { return false }
        switch scalar.properties.generalCategory {
        case .decimalNumber, .letterNumber, .otherNumber: return true
        default: return false
        }
    }

    private static func isRightToLeftBlock(_ value: UInt32) -> Bool {
        switch value {
        case 0x0590...0x08FF, 0xFB1D...0xFDFF, 0xFE70...0xFEFE, 0x10800...0x10FFF, 0x1E800...0x1EFFF: return true
        default: return false
        }
    }

    /// "me", "others", "in the room", or "speaker" with a number, with or without the space.
    private static func isLabel(_ folded: String) -> Bool {
        if ["me", "others", "in the room"].contains(folded) { return true }
        guard folded.hasPrefix("speaker") else { return false }
        let rest = folded.dropFirst("speaker".count)
        let number = rest.first == " " ? rest.dropFirst() : rest
        return !number.isEmpty && number.allSatisfy(\.isNumber)
    }

    /// U+0020 or another space separator (Zs).
    private static func isSpace(_ scalar: Unicode.Scalar) -> Bool {
        scalar == " " || scalar.properties.generalCategory == .spaceSeparator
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

    /// The tag characters (U+E0020 to U+E007F).
    private static func isTag(_ value: UInt32) -> Bool { (0xE0020...0xE007F).contains(value) }

    /// The indexes of the tags in a well-formed emoji tag flag: U+1F3F4, one to seven tag letters (lowercase) or
    /// digits, then the cancel tag U+E007F.
    private static func flagTagIndexes(_ scalars: [Unicode.Scalar]) -> Set<Int> {
        var indexes: Set<Int> = []
        for (start, scalar) in scalars.enumerated() where scalar.value == 0x1F3F4 {
            var end = start + 1
            while end < scalars.count, end - start <= 7,
                (0xE0030...0xE0039).contains(scalars[end].value) || (0xE0061...0xE007A).contains(scalars[end].value)
            {
                end += 1
            }
            if end > start + 1, end < scalars.count, scalars[end].value == 0xE007F {
                indexes.formUnion(start + 1...end)
            }
        }
        return indexes
    }

    /// The direction marks (LRM, RLM, ALM) and the isolates (LRI, RLI, FSI, PDI): kept only in a name with a
    /// right-to-left letter, which can never be a label.
    private static func isDirection(_ value: UInt32) -> Bool {
        value == 0x200E || value == 0x200F || value == 0x061C || isIsolate(value)
    }

    private static func isIsolate(_ value: UInt32) -> Bool { (0x2066...0x2069).contains(value) }

    /// `scalars` with each run of spaces cut to its first space, and none at either end.
    private static func spaced(_ scalars: [Unicode.Scalar]) -> [Unicode.Scalar] {
        var result: [Unicode.Scalar] = []
        for scalar in scalars where !(isSpace(scalar) && (result.last.map(isSpace) ?? true)) { result.append(scalar) }
        if let last = result.last, isSpace(last) { result.removeLast() }
        return result
    }

    /// A last character that changes nothing: a joiner or the vowel separator, or an emoji presentation selector after
    /// a letter that is not an emoji. Other selectors pick the form of the letter they follow and stay.
    private static func endsNothing(_ scalar: Unicode.Scalar, after base: Unicode.Scalar?) -> Bool {
        switch scalar.value {
        case 0x200C, 0x200D, 0x180E: return true
        case 0xFE0E, 0xFE0F: return !(base.map { $0.properties.isEmoji && $0.value > 0x7F } ?? false)
        default: return false
        }
    }

    /// A letter, digit, punctuation or symbol, other than the object replacement character and the null notehead,
    /// or a private-use or unassigned character (a Mac draws the Apple logo, and a newer system may draw a character
    /// these tables do not know yet).
    private static func drawsGlyph(_ scalar: Unicode.Scalar) -> Bool {
        guard scalar.value != 0xFFFC, scalar.value != 0x1D159 else { return false }
        switch scalar.properties.generalCategory {
        case .uppercaseLetter, .lowercaseLetter, .titlecaseLetter, .modifierLetter, .otherLetter, .decimalNumber,
            .letterNumber, .otherNumber, .connectorPunctuation, .dashPunctuation, .openPunctuation,
            .closePunctuation, .initialPunctuation, .finalPunctuation, .otherPunctuation, .mathSymbol,
            .currencySymbol, .modifierSymbol, .otherSymbol, .privateUse, .unassigned:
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
