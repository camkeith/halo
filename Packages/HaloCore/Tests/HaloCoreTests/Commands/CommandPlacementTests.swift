import Foundation
import Testing

@testable import HaloCore

@Suite struct CommandPlacementTests {
    private let table = "| A |\n| - |\n| 1 |"

    /// The caret is the bar `¦` in the note.
    private func place(_ text: String, _ note: String) -> String {
        let parts = note.components(separatedBy: "¦")
        let plain = parts.joined()
        let placed = CommandPlacement.insertion(text, at: (parts[0] as NSString).length, in: plain)
        return (plain as NSString).replacingCharacters(
            in: NSRange(location: placed.range.lowerBound, length: placed.range.count), with: placed.text)
    }

    @Test func blocksGoAfterTheParagraphWithBlankLines() {
        #expect(place(table, "¦") == table)
        #expect(place(table, "¦One\ntwo\n\nThree") == "One\ntwo\n\n\(table)\n\nThree")
        #expect(place(table, "One\nt¦wo\n\nThree") == "One\ntwo\n\n\(table)\n\nThree")
        #expect(place(table, "One¦") == "One\n\n\(table)")
        #expect(place(table, "One\n¦") == "One\n\n\(table)")
        #expect(place(table, "One\n\n¦") == "One\n\n\(table)")
        #expect(place(table, "One¦\n") == "One\n\n\(table)\n")
    }

    @Test func blocksAtAnEmptyLine() {
        #expect(place(table, "One\n¦\nTwo") == "One\n\n\(table)\n\nTwo")
        #expect(place(table, "One\n\n¦\n\nTwo") == "One\n\n\(table)\n\nTwo")
        #expect(place(table, "One\n\n\n\n¦\n\n\n\nTwo") == "One\n\n\n\n\(table)\n\n\n\nTwo")
        // Blanks would turn the table into code.
        #expect(place(table, "One\n    ¦\nTwo") == "One\n\n\(table)\n\nTwo")
        #expect(place(table, "\n¦\nTwo") == "\n\(table)\n\nTwo")
    }

    @Test func aListIsNotTornApart() {
        #expect(place(table, "- one\n- t¦wo\n- three\n\nEnd") == "- one\n- two\n- three\n\n\(table)\n\nEnd")
        #expect(place("- a\n- b", "- one¦") == "- one\n\n- a\n- b")
    }

    @Test(arguments: ["- item", "* item", "1. item", "# Title", "| a |", "> quote", "one\n\ntwo"])
    func theseAreBlocks(_ text: String) {
        #expect(place(text, "One¦ two") == "One two\n\n" + text)
    }

    @Test func aSingleLineGoesAtTheCaret() {
        #expect(place("Friday works.", "¦") == "Friday works.")
        #expect(place("Friday works.", "Hi ¦there") == "Hi Friday works. there")
        #expect(place("Friday works.", "Hi.¦") == "Hi. Friday works.")
        #expect(place("Friday", "Hi (¦)") == "Hi (Friday)")
        #expect(place("Friday", "🎉¦ yes") == "🎉 Friday yes")
        #expect(place("金曜日", "会議は¦です") == "会議は金曜日です")
        #expect(place("-5 degrees", "It is ¦") == "It is -5 degrees")
    }

    @Test func keepsWindowsLineEnds() {
        #expect(place("a\n\nb", "One\r\nt¦wo\r\n\r\nEnd") == "One\r\ntwo\r\n\r\na\r\n\r\nb\r\n\r\nEnd")
        #expect(place("a\n\nb", "One\r\n¦") == "One\r\n\r\na\r\n\r\nb")
    }

    @Test func aCaretOutsideTheNoteIsMovedInside() {
        #expect(CommandPlacement.insertion("a", at: 9, in: "b ").range == 2..<2)
        #expect(CommandPlacement.insertion("a", at: -1, in: "b").range == 0..<0)
    }
}
