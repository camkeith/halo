/// Characters a person cannot see but a language model reads: controls, format characters, direction marks and the
/// other default-ignorable code points. Text from a note goes through `visible(_:)` before a prompt escapes its own
/// tags, so an invisible character can neither hide words from the person nor split one of those tags; a reply goes
/// through it before anyone sees it (add-voice-commands build note 40). Ask can use it for its blocks the same way.
public enum InvisibleText {
    /// `text` without the characters nobody sees. Kept are tab, line feed and carriage return, and what scripts and
    /// emoji need:
    /// - a zero-width joiner or non-joiner, or a Mongolian vowel separator, between two letters, marks or symbols of
    ///   which neither is ASCII (Persian, Indic and emoji sequences), or after a virama;
    /// - one variation selector right after a visible character it can vary: an ideographic selector after an
    ///   ideograph, a Mongolian one after a Mongolian letter, a text or emoji selector after a character that can be
    ///   an emoji (the digit, `#` or `*` of a keycap too), any other after a base of a standardized variation
    ///   sequence;
    /// - the tag characters of the flags of England, Scotland and Wales.
    public static func visible(_ text: String) -> String {
        guard text.unicodeScalars.contains(where: isHidden) else { return text }
        let parts = split(text)
        guard !parts.hidden.isEmpty else { return text }
        var view = String.UnicodeScalarView()
        view.append(contentsOf: parts.visible)
        return String(view)
    }

    /// Whether `visible(_:)` would leave anything out.
    public static func contains(_ text: String) -> Bool { !split(text).hidden.isEmpty }

    /// `visible(text)` in UTF-16 units, and where each of them stands in `text`, for a caller that looks for a passage
    /// as a person sees it and changes the text itself.
    static func visibleUnits(of text: String) -> (units: [UInt16], offsets: [Int]) {
        let parts = split(text)
        var units: [UInt16] = []
        var offsets: [Int] = []
        units.reserveCapacity(parts.visible.count)
        offsets.reserveCapacity(parts.visible.count)
        var offset = 0
        var next = 0
        for (index, scalar) in parts.visible.enumerated() {
            while next < parts.hidden.count, parts.hidden[next].at == index {
                offset += UTF16.width(parts.hidden[next].scalar)
                next += 1
            }
            for unit in scalar.utf16 {
                units.append(unit)
                offsets.append(offset)
                offset += 1
            }
        }
        return (units, offsets)
    }

    /// `edited` with the hidden characters of `original` put back where the text around them is unchanged: in the start
    /// and the end that `edited` shares with `visible(original)`. Direction embeddings, overrides and isolates stay
    /// out, because only one end of a pair could come back.
    public static func restoring(_ original: String, in edited: String) -> String {
        let parts = split(original)
        let restorable = parts.hidden.filter { !isScopedDirection($0.scalar) }
        guard !restorable.isEmpty else { return edited }
        let before = parts.visible
        let after = Array(edited.unicodeScalars)
        let shortest = min(before.count, after.count)
        var start = 0
        while start < shortest, before[start] == after[start] { start += 1 }
        var end = 0
        while end < shortest - start, before[before.count - 1 - end] == after[after.count - 1 - end] { end += 1 }
        var inserts: [(at: Int, scalar: Unicode.Scalar)] = []
        for hidden in restorable {
            if hidden.at <= start {
                inserts.append(hidden)
            } else if hidden.at >= before.count - end {
                inserts.append((hidden.at - before.count + after.count, hidden.scalar))
            }
        }
        guard !inserts.isEmpty else { return edited }
        var view = String.UnicodeScalarView()
        var next = 0
        for (index, scalar) in after.enumerated() {
            while next < inserts.count, inserts[next].at == index {
                view.append(inserts[next].scalar)
                next += 1
            }
            view.append(scalar)
        }
        view.append(contentsOf: inserts[next...].map(\.scalar))
        return String(view)
    }

    /// The scalars a person sees, and each hidden one with the number of visible scalars before it.
    private static func split(_ text: String) -> (
        visible: [Unicode.Scalar], hidden: [(at: Int, scalar: Unicode.Scalar)]
    ) {
        let scalars = Array(text.unicodeScalars)
        var visible: [Unicode.Scalar] = []
        visible.reserveCapacity(scalars.count)
        var hidden: [(at: Int, scalar: Unicode.Scalar)] = []
        var index = 0
        while index < scalars.count {
            let scalar = scalars[index]
            if scalar.value == 0x1F3F4, let end = flagEnd(scalars, after: index) {
                visible.append(contentsOf: scalars[index..<end])
                index = end
                continue
            }
            let next = index + 1 < scalars.count ? scalars[index + 1] : nil
            let before = index > 0 ? scalars[index - 1] : nil
            if isHidden(scalar), !keeps(scalar, after: visible.last, written: before, before: next) {
                hidden.append((visible.count, scalar))
            } else {
                visible.append(scalar)
            }
            index += 1
        }
        return (visible, hidden)
    }

    private static func isHidden(_ scalar: Unicode.Scalar) -> Bool {
        switch scalar.value {
        case 9, 10, 13, 0x20...0x7E: false
        // The interlinear annotation characters are format characters that are not default-ignorable.
        case 0xFFF9...0xFFFB: true
        default: scalar.properties.generalCategory == .control || scalar.properties.isDefaultIgnorableCodePoint
        }
    }

    /// `previous` is the last scalar kept, `written` the one before this in the text. Each decision depends only on
    /// scalars that stay, so a second pass keeps everything the first kept.
    private static func keeps(
        _ scalar: Unicode.Scalar, after previous: Unicode.Scalar?, written: Unicode.Scalar?,
        before next: Unicode.Scalar?
    ) -> Bool {
        guard let previous else { return false }
        switch scalar.value {
        case 0x200C, 0x200D, 0x180E:
            // After a virama a joiner can end a word, as in a Malayalam chillu.
            let joinsNext = next.map { joins($0) && !isHidden($0) } ?? false
            return joins(previous) && (joinsNext || previous.properties.canonicalCombiningClass == .virama)
        case 0xFE00...0xFE0F, 0xE0100...0xE01EF, 0x180B...0x180D, 0x180F:
            // One selector for one base it can vary: a run of them, or one after another script, is a hidden message.
            guard let written, !isHidden(written) else { return false }
            switch scalar.value {
            case 0xE0100...0xE01EF: return written.properties.isIdeographic
            case 0x180B...0x180D, 0x180F: return (0x1800...0x18AF).contains(written.value)
            case 0xFE0E, 0xFE0F: return written.properties.isEmoji
            default: return canTakeStandardVariant(written)
            }
        default:
            return false
        }
    }

    /// The bases of Unicode's standardized variation sequences for the selectors U+FE00 to U+FE0D: non-ASCII
    /// mathematical symbols, ideographs, the CJK and fullwidth punctuation that has variants, curly quotes, the digit
    /// zero, Myanmar, Phags-pa, Manichaean and Egyptian hieroglyphs. A selector after any other character, such as
    /// "é", "Ж", an ASCII "<" or a bracket or slash lookalike ("＜", "〈", "∕"), varies nothing, so it cannot hide inside
    /// a tag (round 7 B3).
    private static func canTakeStandardVariant(_ base: Unicode.Scalar) -> Bool {
        if base.isASCII { return base == "0" }
        if TagLookalikes.all.contains(base) { return false }
        if base.properties.generalCategory == .mathSymbol || base.properties.isIdeographic { return true }
        let ranges: [ClosedRange<UInt32>] = [
            0x2018...0x201D, 0x1000...0x109F, 0xA9E0...0xA9FF, 0xAA60...0xAA7F, 0xA840...0xA877, 0x3001...0x3002,
            0xFF01...0xFF01, 0xFF0C...0xFF0C, 0xFF0E...0xFF0E, 0xFF1A...0xFF1B, 0xFF1F...0xFF1F, 0x10AC0...0x10AFF,
            0x13000...0x1345F,
        ]
        return ranges.contains { $0.contains(base.value) }
    }

    private static func joins(_ scalar: Unicode.Scalar) -> Bool {
        guard !scalar.isASCII else { return false }
        switch scalar.properties.generalCategory {
        case .uppercaseLetter, .lowercaseLetter, .titlecaseLetter, .modifierLetter, .otherLetter, .nonspacingMark,
            .spacingMark, .enclosingMark, .otherSymbol, .modifierSymbol:
            return true
        default:
            return false
        }
    }

    /// The subdivision flags that Unicode recommends for display: England, Scotland and Wales. Any other tag text
    /// after a black flag shows as a plain flag, so it could carry a hidden message.
    private static let flags: [[UInt32]] = ["gbeng", "gbsct", "gbwls"].map { tags in
        tags.unicodeScalars.map { 0xE0000 + $0.value } + [0xE007F]
    }

    /// A black flag followed by the tags of one of `flags`: the end of that sequence.
    private static func flagEnd(_ scalars: [Unicode.Scalar], after start: Int) -> Int? {
        let rest = scalars[(start + 1)...].prefix(6).map(\.value)
        return flags.contains(rest) ? start + 7 : nil
    }

    private static func isScopedDirection(_ scalar: Unicode.Scalar) -> Bool {
        (0x202A...0x202E).contains(scalar.value) || (0x2066...0x2069).contains(scalar.value)
    }
}
