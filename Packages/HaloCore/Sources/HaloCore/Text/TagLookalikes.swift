/// The characters that draw like the brackets, bars and slashes of a tag ("＜", "〈", "∕", "｜"). One list serves the
/// prompt's escape (`CommandPrompt`), the marks the guard reads (`CommandGuard`) and the bases a variation selector never
/// follows (`InvisibleText`), so none of them can read a character the others miss (round 7 security review).
enum TagLookalikes {
    /// Fullwidth, small, single angle quotation, the two angle brackets, the mathematical angle bracket, and the two
    /// common homoglyphs: the Canadian syllabics "ᐸ" and the modifier arrowhead "˂" (round 8 run note 3).
    static let lessThan: [Unicode.Scalar] = [
        "\u{FF1C}", "\u{FE64}", "\u{2039}", "\u{2329}", "\u{3008}", "\u{27E8}", "\u{1438}", "\u{02C2}",
    ]
    static let greaterThan: [Unicode.Scalar] = [
        "\u{FF1E}", "\u{FE65}", "\u{203A}", "\u{232A}", "\u{3009}", "\u{27E9}", "\u{1433}", "\u{02C3}",
    ]
    /// Fullwidth, divides and the click letter.
    static let bars: [Unicode.Scalar] = ["\u{FF5C}", "\u{2223}", "\u{01C0}"]
    /// Fullwidth, division, fraction, big solidus and the box-drawing diagonal "╱".
    static let slashes: [Unicode.Scalar] = ["\u{FF0F}", "\u{2215}", "\u{2044}", "\u{29F8}", "\u{2571}"]

    static let all: Set<Unicode.Scalar> = Set(lessThan + greaterThan + bars + slashes)

    /// The ASCII character `scalar` draws like, or nil when it is none of these.
    static func ascii(_ scalar: Unicode.Scalar) -> Unicode.Scalar? {
        if lessThan.contains(scalar) { return "<" }
        if greaterThan.contains(scalar) { return ">" }
        if bars.contains(scalar) { return "|" }
        if slashes.contains(scalar) { return "/" }
        return nil
    }
}
