import Foundation
import HaloCore
import Testing

/// Audit round 2 (run): attacks on the shared name rule and the "Others" placement. Kept from the audit.
@Suite struct AuditSpeakerNamesRound2Tests {
    /// Letters that draw nothing but are not format or control characters (Lo, So, Mn): a name nobody can see.
    @Test(arguments: [
        "\u{3164}", "\u{FFA0}", "\u{115F}", "\u{1160}", "\u{2800}", "\u{034F}", "\u{FE0F}", "\u{3164}\u{3164}",
        "\u{180E}",
    ])
    func blankLettersAreNoName(_ text: String) {
        #expect(MeetingSpeakerNames.storedName(text) == nil, "\(text.unicodeScalars.map(\.value))")
    }

    /// Reserved words drawn with marks that draw nothing or with blanks.
    @Test(arguments: ["M\u{034F}e", "Me\u{FE0F}", "Speaker\u{3164}2", "Speaker\u{00A0}\u{0662}"])
    func disguisedReservedWords(_ text: String) {
        #expect(MeetingSpeakerNames.storedName(text) == nil, "\(text.unicodeScalars.map(\.value))")
    }

    /// Since round 3 (D9) lookalike letters are names: only the owner names speakers, and the rule only keeps a name
    /// from being one of the transcript's labels. Blanks around them still go.
    @Test(arguments: [
        ("\u{1D0D}\u{1D07}", "\u{1D0D}\u{1D07}"), ("\u{041C}\u{0435}\u{3164}", "\u{041C}\u{0435}"),
        ("M\u{0435}\u{2800}", "M\u{0435}"), ("\u{0555}thers", "\u{0555}thers"), ("Ot\u{0570}ers", "Ot\u{0570}ers"),
        ("\u{0405}peaker\u{00A0}\u{0662}", "\u{0405}peaker\u{00A0}\u{0662}"),
    ])
    func lookalikesAreNames(_ text: String, _ stored: String) {
        #expect(
            MeetingSpeakerNames.storedName(text)?.unicodeScalars.map(\.value) == stored.unicodeScalars.map(\.value),
            "\(text.unicodeScalars.map(\.value))")
    }

    /// Ordinary names stay as typed.
    @Test(arguments: ["Me Lin", "Mei", "Omer", "Ōtsuka", "Speaker of the House", "李明", "José", "👩‍💻 Ana"])
    func ordinaryNamesStay(_ name: String) {
        #expect(MeetingSpeakerNames.storedName(name)?.unicodeScalars.map(\.value) == name.unicodeScalars.map(\.value))
    }

    /// A renamed call label is not shown once the call has speakers, whether or not the line has a speaker id.
    @Test func othersOnceTheCallHasSpeakers() {
        let speakers = [MeetingSpeakerNames.Speaker(id: "a", track: .others, ordinal: 1)]
        for id in [nil, "a", "gone"] as [String?] {
            let label = MeetingSpeakerNames.label(
                speakerID: id, track: .others, speakers: speakers, callLabel: "Jon", inPerson: false)
            #expect(label.text == "Others")
        }
        // Speakers only on the room track (in person) leave the call label alone.
        let room = [MeetingSpeakerNames.Speaker(id: "m", track: .me, ordinal: 1)]
        let label = MeetingSpeakerNames.label(
            speakerID: nil, track: .others, speakers: room, callLabel: "Jon", inPerson: true)
        #expect(label.text == "Jon")
        // A meeting that was separated and then marked in person: Me lines read "In the room" until named.
        let me = MeetingSpeakerNames.label(
            speakerID: nil, track: .me, speakers: room, callLabel: "Jon", inPerson: true)
        #expect(me.text == "In the room")
    }
}
