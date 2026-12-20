import Foundation
import HaloCore
import Testing

/// Audit round 3 (run): the new name rule. Kept from the audit.
@Suite struct AuditSpeakerNamesRound3Tests {
    /// Stored names compare by scalars: `==` would hide a canonical change (round 4).
    private func scalars(_ text: String?) -> [UInt32]? { text.map { $0.unicodeScalars.map(\.value) } }

    /// Real names in Greek, Armenian, Cherokee, Cyrillic and scripts that need joiners stay exactly as typed.
    @Test(arguments: [
        // Greek
        "Μενέλαος", "Ευάγγελος", "ΜΑΡΙΑ", "Μαρία Παπαδοπούλου", "Μέμη", "Μη", "Ηλίας", "Ερμής", "μέλη",
        // Armenian
        "Մեսրոպ", "Հովհաննես", "Օհաննես", "Սոս", "Արմեն",
        // Cherokee (Sequoyah, Ahyoka, Tsali)
        "ᏍᏏᏉᏯ", "ᎠᏲᎦ", "ᏣᎵ", "ᎡᎻ",
        // Cyrillic
        "Мэри", "Емельян", "Олег", "Сергей", "Мехмет", "Мо", "Ме Лин", "ОТЕЦ",
        // Joiners and selectors that scripts need
        "علی‌رضا", "क्‍ष", "👩🏽‍💻 Ana", "🏴󠁧󠁢󠁳󠁣󠁴󠁿 Ewan", "1️⃣ Jon", "葛󠄀城",
        // Latin
        "Mé Lin", "Meé", "Otters", "Speakers 2", "Speaker Two", "Spe aker 2",
        // CJK compatibility ideographs draw their own form (round 4): a Tsukamoto, a Shoko, and two more
        "\u{FA10}\u{672C}", "\u{FA1A}\u{5B50}", "\u{FA19}\u{7530}", "\u{FA30}\u{5B50}",
        // Decomposed accents stay decomposed
        "Jose\u{0301}", "Nguye\u{0302}\u{0303}n",
    ])
    func realNamesStay(_ name: String) {
        #expect(scalars(MeetingSpeakerNames.storedName(name)) == scalars(name), "\(name.unicodeScalars.map(\.value))")
    }

    /// Reserved words hidden with blanks, ignorables, modifiers next to spaces, or lookalikes.
    @Test(arguments: [
        "Me \u{200D}", "Me \u{FE0F}", "\u{FE0F} Me", "Me\u{3000}\u{FE0F}", "Me\u{00AD}", "Me\u{115F}", "Me\u{1160}",
        "Me\u{2800}", "\u{3164}Me", "Me\u{FFA0}", "Me\u{180E}", "Me\u{FEFF}", "Me\u{2060}", "M\u{034F}e",
        "Me\u{E0001}", "\u{E0020}Me", "Speaker\u{2800}2", "Speaker\u{FFA0}2", "Speaker 2\u{200D}", "Speaker 2 \u{200D}",
        "Others\u{FE0F}", "Ｍｅ", "𝐌𝐞", "Ⓜe", "Speaker ２",
        "Speaker \u{0662}",
    ])
    func disguisedReservedWords(_ text: String) {
        #expect(MeetingSpeakerNames.storedName(text) == nil, "\(text.unicodeScalars.map(\.value))")
    }

    /// Names that draw nothing.
    @Test(arguments: [
        "\u{FE0F} \u{FE0F}", "\u{200D} \u{200D}", " \u{FE0F}", "\u{E0020}\u{E0020}", "\u{180B}", "\u{2800}\u{3164}",
        "\u{00AD}", "\u{17B4}", "\u{1D173}", "\u{FFF0}",
    ])
    func blankNames(_ text: String) {
        #expect(MeetingSpeakerNames.storedName(text) == nil, "\(text.unicodeScalars.map(\.value))")
    }

    /// The Mongolian vowel separator shapes the letter after it; dropping it changes how the name is drawn.
    @Test func mongolianVowelSeparatorStays() {
        let name = "\u{182A}\u{1820}\u{1837}\u{180E}\u{1820}"
        #expect(scalars(MeetingSpeakerNames.storedName(name)) == scalars(name))
    }

    /// Since round 3 (D9) lookalike letters and accents are names; they never fold.
    @Test(arguments: ["ᴏᴛʜᴇʀs", "ΟΤΗΕRS", "Οthers", "Μe", "Ꮇe", "ᎷᎬ", "Mẹ", "Mệ", "Mễ"])
    func lookalikesAndAccentsAreNames(_ name: String) {
        #expect(scalars(MeetingSpeakerNames.storedName(name)) == scalars(name))
    }

    /// A name that only contains a reserved word is a name.
    @Test func foldedButNotReserved() {
        #expect(scalars(MeetingSpeakerNames.storedName("ᎷᎬ Rivera")) == scalars("ᎷᎬ Rivera"))
        #expect(scalars(MeetingSpeakerNames.storedName("με")) == scalars("με"))
    }
}
