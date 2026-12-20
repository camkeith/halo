/// Characters a person cannot see but a language model reads: controls, format characters, direction marks and the
/// other default-ignorable code points. Text from a note goes through `visible(_:)` before a prompt escapes its own
/// tags, so an invisible character can neither hide words from the person nor split one of those tags; a reply goes
/// through it before anyone sees it (add-voice-commands build note 40). Ask can use it for its blocks the same way.
public enum InvisibleText {
    /// `text` without the characters nobody sees. Kept are tab, line feed and carriage return, and what scripts and
    /// emoji need:
    /// - a zero-width joiner or non-joiner, or a Mongolian vowel separator, between two letters, marks or symbols of
    ///   which neither is ASCII (Persian, Indic and emoji sequences), or after a virama;
    /// - a variation selector after a character that is not ASCII, or after the digit, `#` or `*` of a keycap;
    /// - the tag characters of a subdivision flag, such as England, Scotland and Wales.
    public static func visible(_ text: String) -> String {
        let parts = split(text)
        guard !parts.hidden.isEmpty else { return text }
        var view = String.UnicodeScalarView()
        view.append(contentsOf: parts.visible)
        return String(view)
    }

    /// Whether `visible(_:)` would leave anything out.
    public static func contains(_ text: String) -> Bool { !split(text).hidden.isEmpty }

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
            if isHidden(scalar), !keeps(scalar, after: visible.last, before: next) {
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
        case 9, 10, 13: false
        // The interlinear annotation characters are format characters that are not default-ignorable.
        case 0xFFF9...0xFFFB: true
        default: scalar.properties.generalCategory == .control || scalar.properties.isDefaultIgnorableCodePoint
        }
    }

    private static func keeps(_ scalar: Unicode.Scalar, after previous: Unicode.Scalar?, before next: Unicode.Scalar?)
        -> Bool
    {
        guard let previous else { return false }
        switch scalar.value {
        case 0x200C, 0x200D, 0x180E:
            // After a virama a joiner can end a word, as in a Malayalam chillu.
            return joins(previous)
                && (next.map(joins) ?? false || previous.properties.canonicalCombiningClass == .virama)
        case 0xFE00...0xFE0F, 0xE0100...0xE01EF, 0x180B...0x180D, 0x180F:
            return !previous.isASCII || "0123456789#*".unicodeScalars.contains(previous)
        default:
            return false
        }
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

    /// A black flag, three to seven tag letters or digits and the cancel tag: the end of that sequence.
    private static func flagEnd(_ scalars: [Unicode.Scalar], after start: Int) -> Int? {
        var index = start + 1
        while index < scalars.count,
            (0xE0030...0xE0039).contains(scalars[index].value)
                || (0xE0061...0xE007A).contains(scalars[index].value)
        {
            index += 1
        }
        let count = index - start - 1
        guard (3...7).contains(count), index < scalars.count, scalars[index].value == 0xE007F else { return nil }
        return index + 1
    }

    private static func isScopedDirection(_ scalar: Unicode.Scalar) -> Bool {
        (0x202A...0x202E).contains(scalar.value) || (0x2066...0x2069).contains(scalar.value)
    }
}
