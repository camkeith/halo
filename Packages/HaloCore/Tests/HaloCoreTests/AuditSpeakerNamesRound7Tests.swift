import Foundation
import HaloCore
import Testing

/// Audit round 7 (run): the mark drop for names with no right-to-left letter. Kept from the audit. Names compare
/// by scalars.
@Suite struct AuditSpeakerNamesRound7Tests {
    private func scalars(_ text: String?) -> [UInt32]? { text.map { $0.unicodeScalars.map(\.value) } }

    /// B1: a right-to-left number (N'Ko, Adlam, Mende Kikakui digits; Phoenician and Kharoshthi numbers) is strong
    /// right to left without being a letter, so with no mark at all it draws before the word: CoreText draws each of
    /// these, inside FSI..PDI, as "Speaker" then the number, which the rule refuses when typed in that order
    /// ("Speaker 𞥒" draws like "Speaker 1"). Failed at 476ecba46.
    @Test(arguments: [
        "\u{07C2} Speaker", "\u{07C2}Speaker", "\u{200F}\u{07C2} Speaker", "\u{07C1}\u{07C2} Speaker",
        "\u{1E952} Speaker", "\u{1E8C8} Speaker", "\u{10916} Speaker", "\u{10A40} Speaker",
    ])
    func rightToLeftNumbersBeforeTheWordAreLabels(_ text: String) {
        guard case .label = MeetingSpeakerNames.typedName(text) else {
            Issue.record("\(text.unicodeScalars.map(\.value)) draws as a label but is a name")
            return
        }
    }

    /// The same numbers after the word are refused today (the control for the case above).
    @Test(arguments: ["Speaker \u{07C2}", "Speaker\u{1E952}", "Speaker \u{10916}"])
    func rightToLeftNumbersAfterTheWordAreLabels(_ text: String) {
        guard case .label = MeetingSpeakerNames.typedName(text) else {
            Issue.record("\(text.unicodeScalars.map(\.value)) is not a label")
            return
        }
    }

    /// A letter from each right-to-left range keeps the marks typed with it.
    @Test(arguments: [
        "\u{200F}\u{0710}\u{0712}",  // Syriac
        "\u{200F}\u{0780}\u{0781}",  // Thaana
        "\u{200F}\u{07CA}\u{07CB}",  // N'Ko
        "\u{200F}\u{0800}\u{0801}",  // Samaritan
        "\u{200F}\u{0840}\u{0841}",  // Mandaic
        "\u{200F}\u{0870}",  // Arabic Extended-B
        "\u{200F}\u{FB2A}",  // Hebrew presentation form
        "\u{200F}\u{FB50}",  // Arabic presentation form A
        "\u{200F}\u{FE8D}",  // Arabic presentation form B
        "\u{200F}\u{10D00}\u{10D01}",  // Hanifi Rohingya
        "\u{200F}\u{10E80}",  // Yezidi
        "\u{200F}\u{1E900}\u{1E901}",  // Adlam
        "\u{200F}\u{1EE00}",  // Arabic mathematical
        "\u{200F}\u{0640}x",  // the tatweel, a modifier letter
        "\u{2067}\u{05D3}\u{05D5}\u{05D3}\u{2069} 2",
    ])
    func aRightToLeftLetterInEachRangeKeepsTheMarks(_ name: String) {
        #expect(scalars(MeetingSpeakerNames.storedName(name)) == scalars(name), "\(name.unicodeScalars.map(\.value))")
    }

    /// The marks go before the spaces are cut, so a mark between spaces leaves one space and a mark at either end
    /// leaves no space there.
    @Test(arguments: [
        ("Jon \u{200E} Doe", "Jon Doe"), ("Jon \u{200F}", "Jon"), ("\u{2068} Jon\u{2069}", "Jon"),
        ("\u{5C71}\u{7530}\u{3000}\u{200F}\u{3000}\u{592A}\u{90CE}", "\u{5C71}\u{7530}\u{3000}\u{592A}\u{90CE}"),
        ("\u{200F}\u{FA10}\u{3000}\u{F900}", "\u{FA10}\u{3000}\u{F900}"), ("\u{200F}\u{F8FF}", "\u{F8FF}"),
        (
            "\u{2067}\u{1F3F4}\u{E0067}\u{E0062}\u{E0073}\u{E0063}\u{E0074}\u{E007F}\u{2069} Ana",
            "\u{1F3F4}\u{E0067}\u{E0062}\u{E0073}\u{E0063}\u{E0074}\u{E007F} Ana"
        ),
        ("\u{200F}\u{061F}Jon", "\u{061F}Jon"), ("\u{200F}\u{0662}", "\u{0662}"),
    ])
    func marksGoBeforeTheSpacesAreCut(_ text: String, _ stored: String) {
        #expect(scalars(MeetingSpeakerNames.storedName(text)) == scalars(stored), "\(text.unicodeScalars.map(\.value))")
    }

    /// Marks alone, or with only zero-width characters, draw nothing.
    @Test(arguments: [
        "\u{200F}", "\u{2068}\u{2069}", "\u{200E}\u{200B}", "\u{061C}\u{200D}\u{FE0F}", "\u{2067}\u{2069}\u{E0067}",
    ])
    func marksAloneDrawNothing(_ text: String) {
        #expect(MeetingSpeakerNames.typedName(text) == .invisible, "\(text.unicodeScalars.map(\.value))")
    }
}
