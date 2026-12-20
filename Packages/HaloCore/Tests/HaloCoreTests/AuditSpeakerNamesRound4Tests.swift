import Foundation
import HaloCore
import Testing

/// Audit round 4 (run): the simplified name rule (D9). Kept from the audit. Names compare by scalars, since
/// Swift's `==` treats canonically equivalent strings as equal and would hide a change in what is stored.
@Suite struct AuditSpeakerNamesRound4Tests {
    private func scalars(_ text: String?) -> [UInt32]? { text.map { $0.unicodeScalars.map(\.value) } }

    /// Real names in many scripts are stored with exactly the scalars typed.
    @Test(arguments: [
        // Vietnamese, precomposed
        "M\u{1EB9}", "Nguy\u{1EC5}n Th\u{1ECB} M\u{1EB9}", "M\u{00EA}", "M\u{00E8}",
        // Turkish dotted and dotless I
        "\u{0130}lkay", "I\u{015F}\u{0131}l", "I\u{015E}IL", "\u{0130}N THE ROOM", "\u{0131}n the room", "\u{0130}",
        // German sharp s
        "Wei\u{00DF}", "STRA\u{1E9E}E", "Others\u{00DF}",
        // Greek final sigma and capitals
        "\u{039F}\u{03B4}\u{03C5}\u{03C3}\u{03C3}\u{03AD}\u{03B1}\u{03C2}", "\u{039F}\u{0394}\u{03A5}\u{03A3}",
        "\u{039C}\u{03B5}", "\u{03BC}\u{03B5}", "\u{03C2}",
        // CJK, Hangul, an ideographic variation sequence, Extension B and J
        "\u{674E}\u{660E}", "\u{5C71}\u{7530}\u{592A}\u{90CE}", "\u{AE40}\u{BBFC}\u{C900}", "\u{845B}\u{E0100}\u{57CE}",
        "\u{2000B}", "\u{323B0}",
        // Emoji: family, skin tone, subdivision flag, keycap, presentation selectors, regional flag, Unicode 17
        "\u{1F469}\u{200D}\u{1F469}\u{200D}\u{1F467}\u{200D}\u{1F466}", "\u{1F44D}\u{1F3FD}",
        "\u{1F3F4}\u{E0067}\u{E0062}\u{E0073}\u{E0063}\u{E0074}\u{E007F}", "1\u{FE0F}\u{20E3}", "\u{2764}\u{FE0F}",
        "\u{263A}\u{FE0E}", "\u{1F1EF}\u{1F1F5}", "\u{1FAEA}",
        // Joiners inside words
        "\u{0915}\u{094D}\u{200D}\u{0937}", "\u{0DC1}\u{0DCA}\u{200D}\u{0DBB}\u{0DD3}",
        "\u{0645}\u{0647}\u{0631}\u{200C}\u{0622}\u{0648}\u{0627}",
        // Mongolian with a vowel separator and a free variation selector
        "\u{182A}\u{1820}\u{1836}\u{180E}\u{1820}", "\u{182E}\u{1823}\u{1829}\u{182D}\u{1823}\u{182F}\u{180B}",
        // Lao, Thai, Ethiopic, Tamil, Burmese, Tibetan, Inuktitut, N'Ko, Yi, Hebrew, Arabic
        "\u{0EAA}\u{0EBB}\u{0EA1}", "\u{0E2A}\u{0E21}\u{0E0A}\u{0E32}\u{0E22}", "\u{130C}\u{1273}\u{1278}\u{12CD}",
        "\u{0BA4}\u{0BAE}\u{0BBF}\u{0BB4}\u{0BCD}", "\u{1021}\u{1031}\u{102C}\u{1004}\u{103A}",
        "\u{0F56}\u{0F40}\u{0FB2}\u{0F0B}\u{0F64}\u{0F72}\u{0F66}", "\u{1403}\u{14C4}\u{1483}",
        "\u{07D2}\u{07DE}\u{07CF}",
        "\u{A188}\u{A320}", "\u{05D3}\u{05D5}\u{05D3}", "\u{0639}\u{0644}\u{064A}",
        // Labels with something more
        "Me.", "Speaker 2.", "Speaker", "Speaker Two", "Others team", "Jon (Me)",
    ])
    func namesInEveryScriptStayAsTyped(_ name: String) {
        #expect(scalars(MeetingSpeakerNames.storedName(name)) == scalars(name), "\(name.unicodeScalars.map(\.value))")
    }

    /// CJK compatibility ideographs are how a Japanese or Korean name keeps its own form of a character: Hiragino
    /// draws U+FA10 and U+585A, or U+FA1A and U+7965, with different glyphs. Canonical composition replaces them, so
    /// the transcript shows a different character from the one typed.
    @Test(arguments: [
        "\u{FA10}\u{672C}",  // a Tsukamoto with the dotted form
        "\u{FA1A}\u{5B50}",  // a Shoko with the old form of the first character
        "\u{FA30}", "\u{F900}", "\u{2F800}",
    ])
    func compatibilityIdeographsStay(_ name: String) {
        #expect(scalars(MeetingSpeakerNames.storedName(name)) == scalars(name), "\(name.unicodeScalars.map(\.value))")
    }

    /// Exactly a label, in compatibility form and without case: refused with the label case.
    @Test(arguments: [
        "Me", "ME", "me", "mE", "Others", "OTHERS", "In the room", "IN THE ROOM", "in  the\troom", "Speaker 2",
        "Speaker2", "speaker 02", "Speaker \u{00B2}", "Speaker \u{246B}", "Speaker \u{0662}", "Speaker \u{1D7D0}",
        "\u{FF2D}\u{FF45}", "\u{1D40C}\u{1D41E}", "\u{1D39}\u{1D49}", "\u{216F}e", "Other\u{017F}",
        // Blanks, ignorables and lone modifiers around or inside
        "\u{FE0F} Me", "\u{200D}Me", "Me\u{180E}", "\u{E0041}Me", "\u{FEFF}Me", "M\u{200B}e", "M\u{2060}e",
        "\u{2067}Me\u{2069}", "\u{202E}Me", "Me\u{200F}", "\u{3164}Me\u{2800}", "Speaker\u{3000}2", "Speaker\u{00A0}2",
        "M\u{FE0F}e", "M\u{200D}e", "Me\u{E0100}",
    ])
    func labelsAreRefused(_ text: String) {
        guard case .label = MeetingSpeakerNames.typedName(text) else {
            Issue.record("not a label: \(text.unicodeScalars.map(\.value)) -> \(MeetingSpeakerNames.typedName(text))")
            return
        }
        #expect(MeetingSpeakerNames.storedName(text) == nil)
    }

    /// Lookalikes, accents and other scripts are names.
    @Test(arguments: [
        "\u{041C}\u{0435}", "\u{039C}\u{0395}", "\u{13B7}\u{13AC}", "\u{1D0D}\u{1D07}", "M\u{00E9}", "M\u{1EB9}",
        "\u{0130}n the room", "Speaker \u{2161}", "Speaker \u{00BD}", "Speaker -1", "Speaker 1.5", "Spe aker 2",
        "\u{0301}Me", "Me\u{0332}",
    ])
    func lookalikesAreNames(_ text: String) {
        #expect(MeetingSpeakerNames.storedName(text) != nil, "\(text.unicodeScalars.map(\.value))")
    }

    /// Nothing that draws a letter, digit, punctuation or symbol.
    @Test(arguments: [
        "\u{2800}", "\u{3164}", "\u{FFA0}", "\u{115F}", "\u{1160}", "\u{16FE4}", "\u{180E}", "\u{FE0F}", "\u{0301}",
        "\u{FFFC}", "\u{1D159}", "\u{E0001}", "\u{2061}", "\u{17B4}", "\u{1BCA0}", "\u{13430}", "\u{FFF9}", "\u{0080}",
        "\u{1D173}", "\u{3000}\u{2800}", "\u{202E}\u{202C}", "\u{200D}\u{200C}\u{FE0F}", "\u{E0020}\u{E007F}",
        "\u{2060}\u{FEFF}", "\u{00AD}\u{034F}",
    ])
    func invisibleNamesAreRefused(_ text: String) {
        #expect(MeetingSpeakerNames.typedName(text) == .invisible, "\(text.unicodeScalars.map(\.value))")
    }

    /// A zero-width space alone is refused with a reason, like a word joiner alone; it used to clear the name like an
    /// empty field (blocker B2).
    @Test func zeroWidthSpaceAloneIsRefused() {
        #expect(MeetingSpeakerNames.typedName("\u{200B}") == .invisible)
    }

    /// The Apple logo and other private-use characters draw on a Mac; the reason line says nothing shows.
    @Test func privateUseDraws() {
        #expect(MeetingSpeakerNames.typedName("\u{F8FF}") != .invisible)
    }

    /// The left-to-right and right-to-left marks set the order of a mixed name; they draw nothing and reverse
    /// nothing after the name, so dropping them changes how a name such as "‏דוד 2" reads.
    @Test func directionMarksStay() {
        let name = "\u{200F}\u{05D3}\u{05D5}\u{05D3} 2"
        #expect(scalars(MeetingSpeakerNames.storedName(name)) == scalars(name))
    }

    /// A character newer than this Mac's Unicode tables stays; it used to be dropped without a word.
    @Test func unassignedStays() {
        #expect(scalars(MeetingSpeakerNames.storedName("x\u{1FAFF}")) == scalars("x\u{1FAFF}"))
    }
}
