import Foundation
import HaloCore
import Testing

@testable import HaloUI

/// Independent audit attacks on the Speakers sheet's name filter (add-meeting-speakers task 1.11).
@Suite struct AuditSpeakerSheetAttackTests {
    typealias S = MeetingSpeakersSheetState

    @Test(arguments: [
        "Me", " me ", "ME", "\u{FF2D}\u{FF45}", "Others", "speaker 2", "Speaker\u{00A0}12", "Speaker２",
    ])
    func reservedWordsClear(_ text: String) {
        #expect(S.storedName(text) == nil)
    }

    @Test func invisibleOnlyNamesClear() {
        #expect(S.storedName("\u{200B}") == nil)
        #expect(S.storedName("\u{200D}") == nil)
        #expect(S.storedName("\u{202E}\u{2066}") == nil)
        #expect(S.storedName("\u{0000}\u{0007}") == nil)
    }

    /// Two joiners around a space would be a label nobody can see.
    @Test func joinersAroundASpaceClear() {
        #expect(S.storedName("\u{200D} \u{200D}") == nil)
    }

    @Test func aPastedLineBreakBecomesOneLine() {
        #expect(S.storedName("Jon\n\nCameron\t ") == "Jon Cameron")
    }

    /// Since round 3 (D9) a Cyrillic "Ме" or an accented "Mé" is a name: only the owner names speakers.
    @Test func aLookalikeOfMeIsAName() {
        #expect(S.storedName("\u{041C}\u{0435}") == "\u{041C}\u{0435}")
        #expect(S.storedName("M\u{00E9}") == "M\u{00E9}")
    }

    @Test func aStateWithoutSpeakersSavesNothing() {
        let state = S(content: .tellApart, audioKept: true)
        #expect(state.changes(["a": "Jon"]).isEmpty)
    }
}
