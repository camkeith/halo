import Foundation
import HaloCore
import Testing

/// Audit round 8 (run): the right-to-left number rule. Kept from the audit. Names compare by scalars.
@Suite struct AuditSpeakerNamesRound8Tests {
    private func scalars(_ text: String?) -> [UInt32]? { text.map { $0.unicodeScalars.map(\.value) } }

    private func isLabel(_ text: String) -> Bool {
        if case .label = MeetingSpeakerNames.typedName(text) { true } else { false }
    }

    /// A right-to-left number beside other numbers, or with the word in another case or width, still draws as
    /// "Speaker" and numbers ("߂ 2 Speaker" draws "Speaker 2 ߂").
    @Test(arguments: [
        "\u{07C2} 2 Speaker", "2 \u{07C2} Speaker", "\u{07C2}2Speaker", "Speaker \u{07C2} 2", "\u{07C2} Speaker 2",
        "\u{07C2}\u{00A0}Speaker", "\u{07C2}\u{3000}Speaker", "\u{07C2} SPEAKER", "\u{07C2} \u{FF33}\u{FF50}eaker",
        "\u{07C2}\t\tSpeaker", "\u{200F}\u{07C2} Speaker\u{200F}",
        "\u{2067}\u{07C2}\u{2069} Speaker",
    ])
    func rightToLeftNumbersWithOtherNumbersAreLabels(_ text: String) {
        #expect(isLabel(text), "\(text.unicodeScalars.map(\.value))")
    }

    /// One number from each block that holds them is a right-to-left number: Arabic-Indic and extended, N'Ko,
    /// Imperial Aramaic, Palmyrene, Nabataean, Hatran, Phoenician, Meroitic, Kharoshthi, Old South Arabian, Psalter
    /// Pahlavi, Old Hungarian, Hanifi Rohingya, Rumi, Mende Kikakui, Adlam, Indic and Ottoman Siyaq.
    @Test(
        arguments: [
            0x0661, 0x06F1, 0x07C1, 0x10858, 0x10879, 0x108A7, 0x108FB, 0x10916, 0x109C0, 0x10A40, 0x10A7D, 0x10BA9,
            0x10CFA, 0x10D31, 0x10E60, 0x1E8C7, 0x1E951, 0x1EC71, 0x1ED01,
        ] as [UInt32])
    func aNumberFromEachBlockMakesTheLabel(_ value: UInt32) {
        let number = String(Unicode.Scalar(value)!)
        #expect(isLabel(number + " Speaker"), "\(value)")
        #expect(isLabel("Speaker" + number), "\(value)")
    }

    /// A right-to-left number in any other name keeps the name, as typed.
    @Test(arguments: [
        "\u{07C2} Speaker Jon", "\u{07C2} Speakers", "Jon \u{07C2}", "\u{07C2} Me", "Others \u{07C2}",
        "\u{07C2} in the room", "\u{1E952} Ana", "\u{05D3}\u{05D5}\u{05D3} \u{07C2}", "\u{07C2} Spea",
        "\u{07C2} peaker",
    ])
    func otherNamesWithARightToLeftNumberStay(_ text: String) {
        #expect(scalars(MeetingSpeakerNames.storedName(text)) == scalars(text), "\(text.unicodeScalars.map(\.value))")
    }

    /// No other right-to-left character, alone before a label, makes it refused: each draws ink, so the name is a
    /// lookalike ("؟Me" draws "Me؟").
    @Test(arguments: [
        "\u{061F}Me", "\u{05BE}2 Speaker", "\u{05F3}Others", "\u{FDFC} in the room", "\u{0701}Me", "\u{060D}2 Speaker",
    ])
    func rightToLeftPunctuationKeepsTheName(_ text: String) {
        #expect(scalars(MeetingSpeakerNames.storedName(text)) == scalars(text), "\(text.unicodeScalars.map(\.value))")
    }
}
