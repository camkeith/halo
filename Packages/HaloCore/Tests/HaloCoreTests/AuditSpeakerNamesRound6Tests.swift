import Foundation
import HaloCore
import Testing

/// Audit round 6 (run): typed spaces and labels drawn by direction marks. Kept from the audit. Names compare by
/// scalars.
@Suite struct AuditSpeakerNamesRound6Tests {
    private func scalars(_ text: String?) -> [UInt32]? { text.map { $0.unicodeScalars.map(\.value) } }

    /// Names whose typed space separator is part of the name keep it.
    @Test(arguments: [
        "\u{5C71}\u{7530}\u{3000}\u{592A}\u{90CE}",  // Japanese, ideographic space
        "\u{6B27}\u{9633}\u{3000}\u{4FEE}",  // Chinese, ideographic space
        "\u{AE40} \u{BBFC}\u{C900}",  // Korean
        "Jean\u{00A0}Pierre", "Ana\u{2009}Lu",  // no-break and thin space
        "\u{1822}\u{1828}\u{202F}\u{1824}\u{1828}",  // Mongolian narrow no-break space before a suffix
        "\u{0645}\u{062D}\u{0645}\u{062F}\u{00A0}\u{0639}\u{0644}\u{064A}",  // Arabic, no-break space
        "\u{05D3}\u{05D5}\u{05D3}\u{2009}\u{05DC}\u{05D5}\u{05D9}",  // Hebrew, thin space
        "\u{1F1EF}\u{1F1F5}\u{3000}\u{5C71}\u{7530}",  // flag, ideographic space
        "\u{FA10}\u{3000}\u{F900}",  // compatibility ideographs
        "\u{F8FF}\u{00A0}Halo",  // private use
    ])
    func typedSpacesInManyScriptsStay(_ name: String) {
        #expect(scalars(MeetingSpeakerNames.storedName(name)) == scalars(name), "\(name.unicodeScalars.map(\.value))")
    }

    /// A run keeps its first typed space (a tab before U+3000 gives way to it since the notes chore); spaces at either
    /// end go.
    @Test(arguments: [
        ("Jon\u{00A0} Rivera", "Jon\u{00A0}Rivera"), ("Jon \u{00A0}Rivera", "Jon Rivera"),
        ("\u{3000} Jon\u{3000}", "Jon"), ("\u{5C71}\u{7530}\t\u{3000}\u{592A}", "\u{5C71}\u{7530}\u{3000}\u{592A}"),
        ("\u{200B}\u{3000}Jon", "Jon"),
    ])
    func runsKeepTheirFirstSpace(_ text: String, _ stored: String) {
        #expect(scalars(MeetingSpeakerNames.storedName(text)) == scalars(stored), "\(text.unicodeScalars.map(\.value))")
    }

    /// Any space separator, anywhere, still reads as the label.
    @Test(arguments: [
        "Me\u{3000}", "\u{3000}Others", "Speaker\u{2007}2", "in\u{205F}the\u{00A0}room", "IN\u{3000}THE\u{3000}ROOM",
        "\u{FF33}\u{FF50}\u{FF45}\u{FF41}\u{FF4B}\u{FF45}\u{FF52}\u{3000}\u{FF12}",
    ])
    func spacedLabelsAreLabels(_ text: String) {
        guard case .label = MeetingSpeakerNames.typedName(text) else {
            Issue.record("\(text.unicodeScalars.map(\.value)) is not a label")
            return
        }
    }

    /// B1: CoreText drew each of these, inside FSI..PDI, exactly as a label ("Speaker2", "Me", "Others",
    /// "in the room") at 80510b1ac. With no right-to-left letter the marks go, so each is stored as it draws, and
    /// what is stored is never a label.
    @Test(arguments: [
        "2\u{200F}Speaker", "\u{200F}2\u{200F}Speaker", "\u{200F}e\u{200F}M", "\u{2067}e\u{200F}M\u{2069}",
        "\u{061C}e\u{061C}M", "\u{200F}s\u{200F}r\u{200F}e\u{200F}h\u{200F}t\u{200F}O",
        "\u{200F}the room\u{200F} in", "\u{200F}room\u{200F} in the",
    ])
    func labelsDrawnByMarksAreNeverStored(_ text: String) {
        switch MeetingSpeakerNames.typedName(text) {
        case .label: break
        case .name(let name):
            #expect(
                !name.unicodeScalars.contains {
                    [0x200E, 0x200F, 0x061C].contains($0.value) || (0x2066...0x2069).contains($0.value)
                })
            #expect(MeetingSpeakerNames.typedName(name) == .name(name), "\(name) reads as a label")
        default: Issue.record("\(text.unicodeScalars.map(\.value)) is not a name or a label")
        }
    }
}
