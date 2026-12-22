import Foundation
import HaloCore
import Testing

/// What a waiting card keeps of a call, and the passage that `edit_note` replaces (add-agent-tools D5, D6).
@Suite struct AgentChangeTests {
    private static let changes: [AgentChange] = [
        .edit(note: "n1", find: "Monday", replace: "Friday"), .renameNote("n1", to: "Moving plan"),
        .renameFolder("f1", to: "Moving"), .move(notes: ["n1", "n2"], to: .existing("f1")),
        .move(notes: ["n1"], to: .new("Moving")), .move(notes: ["n1"], to: nil),
        .tag(notes: ["n1"], add: ["house/moving"], remove: ["old"]),
        .trash([.init(kind: "note", id: "n1"), .init(kind: "meeting", id: "m1")]),
        .actionItem(line: "l1", meeting: "m1", .init(owner: "", dueDay: "2026-12-24", status: "done")),
        .person(name: "Jon Bell", otherName: "JB", company: "Harbor Labs"),
        .company(name: "Harbor Labs", otherName: nil), .word("Kestrel", heardAs: "Castrol"),
        .snippet(trigger: "my address", text: "12 Harbor Street"),
    ]

    @Test(arguments: changes) func aCardKeepsTheWholeCall(_ change: AgentChange) throws {
        let proposal = AgentProposal(change: change, since: 41, hasReadOutsideText: true)
        #expect(AgentProposal(arguments: try proposal.encoded()) == proposal)
        #expect(change.tool.changes)
    }

    @Test func aCallThatCannotBeReadIsNil() {
        #expect(AgentProposal(arguments: nil) == nil)
        #expect(AgentProposal(arguments: "") == nil)
        #expect(AgentProposal(arguments: #"{"change":{"explode":{}},"since":1,"hasReadOutsideText":false}"#) == nil)
    }

    @Test func theItemsAreWhatTheCallChanges() {
        #expect(Self.changes[3].items == [.init(kind: "note", id: "n1"), .init(kind: "note", id: "n2")])
        #expect(Self.changes[2].stepItem == .init(kind: "folder", id: "f1"))
        // The card of an action item closes with its meeting, which holds the words.
        #expect(Self.changes[8].items == [.init(kind: "action", id: "l1")])
        #expect(Self.changes[8].stepItem == .init(kind: "meeting", id: "m1"))
        #expect(Self.changes[11].items.isEmpty && Self.changes[11].stepItem == nil)
    }

    // MARK: edit_note

    private static func problem(_ find: String, _ text: String, _ body: String) -> String? {
        do throws(AgentCallError) {
            _ = try AgentNoteText.replacing(find, with: text, in: body)
            return nil
        } catch { return error.message }
    }

    @Test func onePassageIsReplacedAndTheRestStays() throws {
        let body = "# Plan\r\nMovers on Monday 🚚\nBoxes: 12\n"
        let edited = try AgentNoteText.replacing("on Monday 🚚", with: "on Friday", in: body)
        #expect(edited.body == "# Plan\r\nMovers on Friday\nBoxes: 12\n")
        #expect(String(decoding: Array(edited.body.utf16)[edited.written], as: UTF16.self) == "on Friday")
        let removed = try AgentNoteText.replacing("\nBoxes: 12", with: "", in: body)
        #expect(removed.body == "# Plan\r\nMovers on Monday 🚚\n" && removed.written.isEmpty)
        #expect(try AgentNoteText.replacing("a", with: "b", in: "a").body == "b")
    }

    @Test func aPassageThatIsNotThereOnceChangesNothing() {
        #expect(Self.problem("Tuesday", "x", "Monday")?.contains("does not have those words") == true)
        #expect(Self.problem("monday", "x", "Monday")?.contains("does not have those words") == true)
        #expect(Self.problem("Monday, then more", "x", "Monday")?.contains("does not have") == true)
        #expect(Self.problem("ab", "x", "ab ab ab")?.contains("3 times") == true)
        // Two places that overlap are two places.
        #expect(Self.problem("aa", "x", "aaa")?.contains("2 times") == true)
        #expect(Self.problem("", "x", "Monday") == "find is empty")
        #expect(Self.problem("Monday", "Monday", "Monday") == "find and replace are the same")
        #expect(Self.problem("a", "b", "")?.contains("does not have") == true)
    }

    /// Half of a character is not a passage: the accent or the skin tone would stay behind.
    @Test func aMatchInsideACharacterDoesNotCount() throws {
        #expect(Self.problem("cafe", "tea", "cafe\u{301}")?.contains("does not have") == true)
        #expect(Self.problem("👍", "ok", "👍🏽")?.contains("does not have") == true)
        #expect(try AgentNoteText.replacing("cafe", with: "tea", in: "cafe\u{301} cafe").body == "cafe\u{301} tea")
    }
    /// The model may have read the note without the characters nobody sees (task 1.15a), so they do not count in the
    /// passage and stay in the note (task 2.3a).
    @Test func charactersNobodySeesDoNotHideAPassage() throws {
        let body = "\u{FEFF}Mo\u{AD}vers on\u{200B} Mon\u{200B}day 🚚,\u{200B} box\u{AD}es"
        let edited = try AgentNoteText.replacing("on Monday 🚚", with: "on Friday", in: body)
        // Those around the passage stay, and the one in its unchanged start does too.
        #expect(edited.body == "\u{FEFF}Mo\u{AD}vers on\u{200B} Friday,\u{200B} box\u{AD}es")
        #expect(String(decoding: Array(edited.body.utf16)[edited.written], as: UTF16.self) == "on\u{200B} Friday")
        let longer = try AgentNoteText.replacing("boxes", with: "12 boxes", in: body)
        #expect(longer.body.hasSuffix(",\u{200B} 12 box\u{AD}es"))
        // The model may also give the characters back, from a prompt that still has them.
        let given = try AgentNoteText.replacing("on\u{200B} Mon\u{200B}day", with: "on\u{200B} Sunday", in: body)
        #expect(given.body == "\u{FEFF}Mo\u{AD}vers on\u{200B} Sun\u{200B}day 🚚,\u{200B} box\u{AD}es")
        let removed = try AgentNoteText.replacing("Movers on Monday 🚚, ", with: "", in: body)
        #expect(removed.body == "\u{FEFF}box\u{AD}es" && removed.written == 1..<1)
        // Two places stay two, and hidden characters alone are no passage and no change.
        #expect(Self.problem("box", "x", "bo\u{AD}x box")?.contains("2 times") == true)
        #expect(Self.problem("\u{200B}", "x", body) == "find is empty")
        #expect(Self.problem("Monday", "Mon\u{AD}day", body) == "find and replace are the same")
        // Half of a character is no passage behind a hidden one either.
        #expect(Self.problem("cafe", "tea", "cafe\u{AD}\u{301}")?.contains("does not have") == true)
    }

    @Test func aHeadingIsFoundAcrossCharactersNobodySees() throws {
        let body = "# Pack\u{AD}ing\nTape\n\n# Tra\u{200B}vel"
        #expect(
            try AgentNoteText.adding("Boxes", to: body, under: "Packing").body
                == "# Pack\u{AD}ing\nTape\nBoxes\n\n# Tra\u{200B}vel")
    }
}
