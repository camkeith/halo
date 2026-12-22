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
        /// The linked person's id in People, which opens their page (slice 2).
        public var personID: String?
        /// The owner, in a meeting in person (slice 2).
        public var isOwner: Bool
        /// The speaker this one was joined into (slice 2).
        public var mergedInto: String?

        public init(
            id: String, track: MeetingTrack, ordinal: Int, name: String? = nil, personName: String? = nil,
            personID: String? = nil, isOwner: Bool = false, mergedInto: String? = nil
        ) {
            self.id = id
            self.track = track
            self.ordinal = ordinal
            self.name = name
            self.personName = personName
            self.personID = personID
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

    /// `text` without isolates (LRI, RLI, FSI, PDI), for VoiceOver: it speaks a string in its logical order, so the
    /// isolates `isolated` adds for drawing carry nothing there.
    public static func withoutIsolates(_ text: String) -> String {
        String(String.UnicodeScalarView(text.unicodeScalars.filter { !(0x2066...0x2069).contains($0.value) }))
    }

    /// A label as a language model reads it, in front of every line it stands for: one line, and never long.
    public static func short(_ label: String) -> String {
        String(label.split(whereSeparator: \.isNewline).joined(separator: " ").prefix(60))
    }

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
    /// - noncharacters go;
    /// - each run of spaces, tabs, line breaks and blanks (braille, Hangul and Khitan fillers) becomes one space: the
    ///   first space separator typed in it, so a typed U+3000 or no-break space stays, or U+0020 for a run with none;
    ///   a kept direction mark or isolate does not split a run, a run at the very start or end goes, inside an isolate
    ///   too, and a run's space beside an isolate's edge sits outside it (before its initiator, after its PDI, never
    ///   across an empty isolate). The Ogham space mark draws a stroke at the baseline, so it stays as a character of the name.
    /// Private-use and unassigned characters stay, but only the Apple logo (U+F8FF) counts as drawing on its own, since
    /// some draw nothing. Text of only White_Space is no name; text with no character sure to draw is refused. The name is a label when, without the direction
    /// marks, isolates, joiners, selectors and tags, and without the private-use and unassigned characters, the object
    /// replacement character and the null notehead (some draw nothing inside a name, so "Me\u{F850}" draws "Me"), in
    /// compatibility form, without case and with its spaces as single spaces, it is exactly "me", "others", "in the room" or "speaker" followed by a number (with or without the
    /// space). A strong right-to-left number (N'Ko, Adlam, Mende Kikakui, historic numbers) draws on the far side of
    /// the word, so a name holding a number from the right-to-left blocks is also a label when, without its spaces and
    /// numbers, it is "speaker" ("߂ Speaker" draws "Speaker ߂"). The check counts every number in those blocks, so it
    /// also refuses names that draw as typed, on purpose: the weak Arabic-Indic, Hanifi Rohingya and Rumi digits
    /// ("٢ Speaker") and a number inside the word ("Spe߂aker"). Accents and other scripts are never folded, so "Mẹ" and
    /// "Με" stay names.
    public static func typedName(_ text: String) -> TypedName {
        let typed = Array(text.unicodeScalars)
        if typed.allSatisfy(\.properties.isWhitespace) { return .none }
        let flagTags = flagTagIndexes(typed)
        var kept: [Unicode.Scalar] = []
        var openIsolates: [Int] = []
        var closedIsolates: Set<Int> = []
        for (index, scalar) in typed.enumerated() {
            let value = scalar.value
            // Spaces, tabs, line breaks and the blanks are kept as typed until `spaced` makes each run one space.
            if isGap(scalar) {
                kept.append(scalar)
                continue
            }
            let base = kept.last(where: { !isDirection($0.value) }).flatMap { isGap($0) ? nil : $0 }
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
            // A noncharacter is for a program's own use, never for text.
            if scalar.properties.isDefaultIgnorableCodePoint || scalar.properties.isNoncharacterCodePoint { continue }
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
        // A name needs a character sure to draw: a private-use or unassigned character may draw nothing ("\u{F850}"
        // alone draws an empty gutter), except the Apple logo.
        guard words.contains(where: { drawsGlyph($0) && (!mayDrawNothing($0) || $0.value == 0xF8FF) }) else {
            return .invisible
        }
        let plain = String(
            String.UnicodeScalarView(
                words.filter { !isModifier($0.value) && !isTag($0.value) && !mayDrawNothing($0) }
                    .map { isSpace($0) ? " " : $0 }))
        // The characters dropped above can leave a space at an end or two in a row ("Me \u{F850}" reads "me "), so
        // the spaces are collapsed and trimmed again.
        let folded = plain.precomposedStringWithCompatibilityMapping.folding(options: .caseInsensitive, locale: nil)
            .split(separator: " ").joined(separator: " ")
        if isLabel(folded) { return .label(name) }
        // A strong right-to-left number draws on the far side of the word ("߂ Speaker" draws "Speaker ߂"), so with one
        // the word "speaker" and numbers alone is the label wherever the numbers sit. Every number in the blocks counts,
        // the weak Arabic-Indic digits too: a safe over-refusal.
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

    /// U+0020 or another space separator (Zs) that draws a blank. The Ogham space mark draws a stroke at the baseline,
    /// so it is a character of the name ("Speaker\u{1680}2" reads "Speaker_2").
    private static func isSpace(_ scalar: Unicode.Scalar) -> Bool {
        scalar.value != 0x1680 && (scalar == " " || scalar.properties.generalCategory == .spaceSeparator)
    }

    /// A space, or a tab, line break or blank that draws as one.
    private static func isGap(_ scalar: Unicode.Scalar) -> Bool {
        isSpace(scalar) || blanks.contains(scalar.value)
            || (scalar.value != 0x1680 && scalar.properties.isWhitespace)
    }

    /// Whether `text` holds a number from the right-to-left blocks, which makes "speaker" with it a label wherever it
    /// sits (the Speakers sheet says why in other words).
    public static func holdsRightToLeftNumber(_ text: String) -> Bool {
        text.unicodeScalars.contains(where: isRightToLeftNumber)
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

    /// An isolate initiator: LRI, RLI or FSI.
    private static func isOpening(_ value: UInt32) -> Bool { (0x2066...0x2068).contains(value) }

    /// `scalars` with each run of gaps as one space: the first space separator typed in the run (U+3000, a no-break
    /// space), or U+0020 for a run of tabs, line breaks and blanks. A direction mark or isolate does not split a run,
    /// a run at the very start or end goes, inside an isolate too, and a run's space beside an isolate's edge moves
    /// outside it, before its initiator or after its PDI, so the words around the isolate keep their space and the
    /// isolate draws none at its edge.
    private static func spaced(_ scalars: [Unicode.Scalar]) -> [Unicode.Scalar] {
        var result: [Unicode.Scalar] = []
        var run: (index: Int, typed: Bool)?
        var started = false
        for scalar in scalars {
            if isGap(scalar) {
                let typed = isSpace(scalar)
                if let current = run {
                    if !current.typed, typed {
                        result[current.index] = scalar
                        run = (current.index, true)
                    }
                } else if started {
                    run = (result.count, typed)
                    result.append(typed ? scalar : " ")
                }
                continue
            }
            if !isDirection(scalar.value) {
                run = nil
                started = true
            }
            result.append(scalar)
        }
        if let current = run { result.remove(at: current.index) }
        var index = 0
        while index < result.count {
            defer { index += 1 }
            guard isGap(result[index]) else { continue }
            // Past the marks and PDIs after it, to after the last PDI; else before the initiators before it. Each scan
            // stops at an isolate's other edge, so a space never crosses an empty isolate into the next one and a
            // second save keeps it where it is.
            var after = index + 1
            var lastClose: Int?
            while after < result.count, isDirection(result[after].value), !isOpening(result[after].value) {
                if result[after].value == 0x2069 { lastClose = after }
                after += 1
            }
            var before = index
            var firstOpen: Int?
            while before > 0, isDirection(result[before - 1].value), result[before - 1].value != 0x2069 {
                before -= 1
                if isOpening(result[before].value) { firstOpen = before }
            }
            if let lastClose {
                result.insert(result.remove(at: index), at: lastClose)
                index = lastClose
            } else if let firstOpen {
                result.insert(result.remove(at: index), at: firstOpen)
            }
        }
        return result
    }

    /// A private-use or unassigned character, the object replacement character or the null notehead: some draw
    /// nothing inside a name (Apple's private-use U+F850 and U+F870 to U+F87F, unassigned U+0E00 and U+FB0F, U+FFFC),
    /// so the label check reads the name without them; the name keeps them as typed.
    private static func mayDrawNothing(_ scalar: Unicode.Scalar) -> Bool {
        if scalar.value == 0xFFFC || scalar.value == 0x1D159 { return true }
        switch scalar.properties.generalCategory {
        case .privateUse, .unassigned: return true
        default: return false
        }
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

    /// The speakers joined into `id`, in the order given: the sheet shows each under its target with Separate (D9).
    public static func joined(into id: String, in speakers: [Speaker]) -> [Speaker] {
        let byID = index(speakers)
        return speakers.filter { $0.id != id && shown($0, in: byID)?.id == id }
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
