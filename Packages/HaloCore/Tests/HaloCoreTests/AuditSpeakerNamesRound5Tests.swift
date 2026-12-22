import Foundation
import HaloCore
import Testing

/// Audit round 5 (run): the round 4 name rule with names in many scripts. Kept from the audit. Names compare by
/// scalars.
@Suite struct AuditSpeakerNamesRound5Tests {
    private func scalars(_ text: String?) -> [UInt32]? { text.map { $0.unicodeScalars.map(\.value) } }
    private static func u(_ value: UInt32) -> String { String(Unicode.Scalar(value)!) }

    /// Names in many scripts keep every scalar typed.
    @Test(arguments: [
        // CJK compatibility ideographs, from the BMP and the supplement
        "\u{FA10}\u{672C}", "\u{F900}", "\u{2F800}", "\u{FA6C}", "\u{FA19}\u{7530}", "\u{FA30}\u{5B50}",
        "\u{845B}\u{E0100}",
        // Hebrew with points and a mark, Arabic with harakat and ALM, balanced isolates
        "\u{05D3}\u{05B8}\u{05BC}\u{05D5}\u{05B4}\u{05D3}", "\u{200F}\u{05D3}\u{05D5}\u{05D3} 2",
        "\u{0645}\u{064F}\u{062D}\u{064E}\u{0645}\u{0651}\u{064E}\u{062F}",
        "\u{0645}\u{062D}\u{0645}\u{062F} \u{061C}2",
        "\u{2068}\u{05D3}\u{05D5}\u{05D3}\u{2069} Jon", "\u{2066}\u{05D0}\u{2067}b\u{2069}c\u{2069}",
        // Flags: regional, tag flags with letters and digits, two in a row, inside an isolate
        "\u{1F1EC}\u{1F1E7} Ana", "\u{1F3F4}\u{E0067}\u{E0062}\u{E0065}\u{E006E}\u{E0067}\u{E007F}",
        "\u{1F3F4}\u{E0075}\u{E0073}\u{E0030}\u{E0036}\u{E007F}",
        "\u{1F3F4}\u{E0067}\u{E0062}\u{E0073}\u{E0063}\u{E0074}\u{E007F}\u{1F3F4}\u{E0067}\u{E0062}\u{E0077}\u{E006C}\u{E0073}\u{E007F}",
        "\u{05D0}\u{2068}\u{1F3F4}\u{E0067}\u{E0062}\u{E007F}\u{2069}",
        // Private use and unassigned stay in a name ("Me" with the Apple logo is refused as "Me", and alone only the
        // Apple logo is a name, since the notes chore)
        "\u{F8FF}", "Jon\u{E000}", "x\u{F0000}", "Jon\u{F8FF}", "x\u{1FAFF}", "x\u{0378}",
        // Emoji selectors that stay at the end
        "\u{2764}\u{FE0F}", "Jon \u{2764}\u{FE0F}", "Jon\u{FE00}", "1\u{FE0F}\u{20E3}",
    ])
    func namesInManyScriptsStay(_ name: String) {
        #expect(scalars(MeetingSpeakerNames.storedName(name)) == scalars(name), "\(name.unicodeScalars.map(\.value))")
    }

    /// Noncharacters are for a program's own use, never for text, so they go (the notes chore; they were kept
    /// like unassigned characters until then).
    @Test func noncharactersGo() {
        for value: UInt32 in [0xFFFF, 0xFDD0, 0x1FFFE] {
            let name = Self.u(value)
            #expect(MeetingSpeakerNames.typedName(name) == .invisible)
            #expect(MeetingSpeakerNames.storedName("Jon" + name) == "Jon")
        }
    }

    /// An isolate without its PDI, and a PDI without its isolate, go; a matched pair stays.
    @Test(arguments: [
        ("\u{2067}\u{05D3}\u{05D5}\u{05D3}", "\u{05D3}\u{05D5}\u{05D3}"),
        ("\u{05D3}\u{05D5}\u{05D3}\u{2069}", "\u{05D3}\u{05D5}\u{05D3}"),
        ("\u{2066}\u{05D0}\u{2067}b\u{2069}", "\u{05D0}\u{2067}b\u{2069}"),
        ("\u{2069}a\u{2066}", "a"),
        ("\u{202E}Jon\u{202C}", "Jon"),
    ])
    func unbalancedIsolatesGo(_ text: String, _ stored: String) {
        #expect(scalars(MeetingSpeakerNames.storedName(text)) == scalars(stored))
    }

    /// Tags outside a well-formed tag flag go: eight tags, capital tag letters, no cancel tag, a cancel tag alone, a
    /// space before the tags, and tags after the cancel tag.
    @Test(arguments: [
        ("\u{1F3F4}\u{E0067}\u{E0062}\u{E0065}\u{E006E}\u{E0067}\u{E0067}\u{E0067}\u{E0067}\u{E007F}", "\u{1F3F4}"),
        ("\u{1F3F4}\u{E0047}\u{E0042}\u{E007F}", "\u{1F3F4}"),
        ("\u{1F3F4}\u{E0067}\u{E0062}\u{E0065}\u{E006E}\u{E0067} Jon", "\u{1F3F4} Jon"),
        ("\u{1F3F4}\u{E007F}", "\u{1F3F4}"),
        ("\u{1F3F4} \u{E0067}\u{E0062}\u{E007F}", "\u{1F3F4}"),
        ("\u{1F3F4}\u{E0067}\u{E0062}\u{E007F}\u{E0068}\u{E0069}", "\u{1F3F4}\u{E0067}\u{E0062}\u{E007F}"),
        ("Jon\u{E0069}\u{E0067}\u{E006E}\u{E006F}\u{E0072}\u{E0065}\u{E007F}", "Jon"),
    ])
    func malformedTagsGo(_ text: String, _ stored: String) {
        #expect(scalars(MeetingSpeakerNames.storedName(text)) == scalars(stored))
    }

    /// Direction marks and isolates never hide a reserved word.
    @Test(arguments: [
        "\u{2068}Me\u{2069}", "\u{200F}Speaker 2", "Speaker\u{2066} 2\u{2069}", "M\u{2068}e\u{2069}", "Me\u{200E}",
        "\u{061C}Others", "\u{2067}In the room\u{2069}", "\u{200E} Me \u{200E}",
    ])
    func marksDoNotHideALabel(_ text: String) {
        guard case .label = MeetingSpeakerNames.typedName(text) else {
            Issue.record("\(text.unicodeScalars.map(\.value)) is not a label")
            return
        }
    }

    /// Zero-width and direction characters alone draw nothing, so they are refused with the reason.
    @Test(arguments: [
        "\u{200B}", "\u{200B}\u{200B}\u{200B}", "\u{200B} ", " \u{200B}\n", "\u{200E}", "\u{200F}\u{061C}",
        "\u{2068}\u{2069}", "\u{2066}\u{200B}\u{2069}", "\u{FEFF}\u{200B}", "\u{E0002}", "\u{2065}",
    ])
    func zeroWidthAloneIsRefused(_ text: String) {
        #expect(MeetingSpeakerNames.typedName(text) == .invisible, "\(text.unicodeScalars.map(\.value))")
    }

    /// Only White_Space is no name.
    @Test(arguments: [" ", "\u{3000}\u{00A0}\n", "\u{2028}\u{2029}\t", "\u{1680}\u{205F}"])
    func whiteSpaceIsNoName(_ text: String) {
        #expect(MeetingSpeakerNames.typedName(text) == .none)
    }

    /// The isolate the page draws a label in.
    @Test func isolatedWrapsInFirstStrongIsolate() {
        #expect(scalars(MeetingSpeakerNames.isolated("\u{05D3} 2")) == [0x2068, 0x05D3, 0x20, 0x32, 0x2069])
    }
}
