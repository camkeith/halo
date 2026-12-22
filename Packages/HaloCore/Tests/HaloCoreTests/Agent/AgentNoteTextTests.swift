import Foundation
import HaloCore
import Testing

/// Where `add_to_note` puts its text (add-agent-tools D5).
@Suite struct AgentNoteTextTests {
    private func added(_ result: AgentNoteText.Addition) -> String {
        let utf16 = Array(result.body.utf16)
        return String(decoding: utf16[result.added], as: UTF16.self)
    }

    @Test func withoutAHeadingTheTextGoesAtTheEnd() throws {
        for (body, expected) in [
            ("", "- [ ] Buy boxes"), ("Plan", "Plan\n- [ ] Buy boxes"), ("Plan\n", "Plan\n- [ ] Buy boxes"),
            ("Plan\r\n", "Plan\r\n- [ ] Buy boxes"),
        ] {
            let result = try AgentNoteText.adding("- [ ] Buy boxes\n\n", to: body)
            #expect(result.body == expected)
            #expect(added(result) == "- [ ] Buy boxes")
        }
    }

    @Test func withAHeadingTheTextEndsThatSection() throws {
        let body = "# Move\nIntro\n\n## Packing\n- Tape\n\n### Rooms\nKitchen\n\n## Travel\nTrain\n"
        let result = try AgentNoteText.adding("- [ ] Buy boxes", to: body, under: "packing")
        #expect(
            result.body
                == "# Move\nIntro\n\n## Packing\n- Tape\n\n### Rooms\nKitchen\n- [ ] Buy boxes\n\n## Travel\nTrain\n")
        #expect(added(result) == "- [ ] Buy boxes")
        let last = try AgentNoteText.adding("Book seats", to: body, under: "Travel")
        #expect(last.body == body.dropLast() + "\nBook seats\n")
        let empty = try AgentNoteText.adding("Soon", to: "## Later\n\n## Now\nx", under: "Later")
        #expect(empty.body == "## Later\nSoon\n\n## Now\nx")
    }

    /// Everything the addition inserted, with one line break, so the step's label covers it all: the break after
    /// the text when a line feed follows it (the store's matcher pairs the one before with the note's), else the one
    /// before.
    @Test func insertedCoversTheNewLineBreak() throws {
        for (body, heading, inserted) in [
            ("", nil, "Soon"), ("Plan", nil, "\nSoon"), ("Plan\n", nil, "Soon"),
            ("# A\nx\n# B\ny", "A", "Soon\n"), ("# A\nx", "A", "\nSoon"), ("# A\nx\n\n# B", "A", "Soon\n"),
            ("## 🚢 Boat\r\nCameron 👋\r\n## Dock", "🚢 boat", "\nSoon"),
        ] as [(String, String?, String)] {
            let result = try AgentNoteText.adding("Soon", to: body, under: heading)
            let utf16 = Array(result.body.utf16)
            #expect(String(decoding: utf16[result.inserted], as: UTF16.self) == inserted, "\(body.debugDescription)")
            #expect(result.inserted.lowerBound <= result.added.lowerBound)
            #expect(result.inserted.upperBound >= result.added.upperBound)
            #expect(result.inserted.count == result.body.utf16.count - body.utf16.count)
        }
    }

    @Test func anUnknownHeadingListsTheHeadings() {
        #expect(throws: AgentCallError("the note has no heading Budget. Its headings are: Move, Packing")) {
            try AgentNoteText.adding("x", to: "# Move\n## Packing ##\n", under: "Budget")
        }
        #expect(throws: AgentCallError("the note has no headings, so leave heading out")) {
            try AgentNoteText.adding("x", to: "Just text", under: "Budget")
        }
        #expect(throws: AgentCallError("the text is empty")) { try AgentNoteText.adding(" \n", to: "x") }
    }

    @Test func headingsInCodeAndLookalikesAreNotSections() {
        let body = "```\n# Not a heading\n```\n#hashtag\n    # indented code\n## Réunion ##\n~~~\n## Also not\n~~~"
        #expect(AgentNoteText.headings(in: body).map(\.title) == ["Réunion"])
    }

    @Test func accentsAndCaseFoldWhenMatching() throws {
        let result = try AgentNoteText.adding("Jon", to: "## Réunion\nCameron", under: "reunion")
        #expect(result.body == "## Réunion\nCameron\nJon")
    }

    @Test func offsetsCountUTF16AndCarriageReturnsStay() throws {
        let body = "## 🚢 Boat\r\nCameron 👋\r\n## Dock\r\n"
        let result = try AgentNoteText.adding("Jon", to: body, under: "🚢 boat")
        #expect(result.body == "## 🚢 Boat\r\nCameron 👋\nJon\r\n## Dock\r\n")
        #expect(added(result) == "Jon")
    }

    /// Hostile text: a heading in the added text does not move what was added, and the first section wins.
    @Test func theFirstSectionOfANameWins() throws {
        let result = try AgentNoteText.adding("## Packing\nmore", to: "## Packing\na\n## Packing\nb", under: "Packing")
        #expect(result.body == "## Packing\na\n## Packing\nmore\n## Packing\nb")
        #expect(added(result) == "## Packing\nmore")
    }
}
