import Foundation
import Testing

@testable import HaloNotes

/// Numbers after a list key or Numbered List (design D4 "Numbers"): on past the other blocks an item holds, and through
/// two lists that become one.
@Suite struct BlockEditsListNumberTests {
    /// Presses each of `keys` (other words are typed at the caret) and gives the marked note after them, nil at a beep.
    func note(_ marked: String, after keys: [String]) -> String? {
        var (text, selection) = Marked.parse(marked)
        for key in keys {
            let edit: BlockEdits.Edit?
            switch key {
            case "tab", "shift-tab", "return", "backspace":
                edit = BlockEditsNestedKeyTests.press(key, text, selection)
            case "numbered": edit = BlockEdits.turnInto(.numberedList, in: text, selection: selection)
            default:
                text = (text as NSString).replacingCharacters(in: selection, with: key)
                selection = NSRange(location: selection.location + (key as NSString).length, length: 0)
                continue
            }
            guard let edit else { return nil }
            expectOnlyChanged(text, edit.change)
            (text, selection) = (edit.change.text, edit.selection)
        }
        return Marked.show(text, selection)
    }

    // MARK: Past an item's other blocks

    /// Blocks an item holds under its words, with the next number right after them and no blank line.
    static let held = [
        "![[Photo.png]]", "words", "words\n   more", "> quote", "> quote\n\n   words", "# Plans\n\n   words",
        "---\n\n   words", "| a | b |\n   | --- | --- |\n   | 1 | 2 |\n\n   words", "```\n   x\n   ```\n\n   words",
        "Plans\n   ---\n\n   words", "<img src=\"a.png\">", "<div>\n   words\n   </div>", "- x\n\n   words",
    ]

    @Test(arguments: held) func numbersGoOnPastWhatAnItemHolds(_ block: String) {
        for (mark, ending) in [(".", "\n"), (")", "\n"), (".", "\r\n")] {
            // Raw HTML goes on to a blank line, so an item that comes to stand in the same one gets that line.
            let blank = block.hasPrefix("<") ? "\n" : ""
            func lines(_ text: String) -> String {
                text.replacingOccurrences(of: "#", with: mark).replacingOccurrences(of: "BLOCK", with: block)
                    .replacingOccurrences(of: "\n", with: ending)
            }
            for (before, keys, after) in [
                (
                    "1# a\n\n   BLOCK\n2# b‸\n3# c\n4# d", ["return", "x", "return", "y"],
                    "1# a\n\n   BLOCK\n2# b\n3# x\n4# y‸\n5# c\n6# d"
                ),
                ("1# a\n\n   BLOCK\n2# b‸\n3# c\n4# d", ["tab"], "1# a\n\n   BLOCK\n\(blank)   1# b‸\n2# c\n3# d"),
                ("1# a‸\n2# b\n\n   BLOCK\n3# c\n4# d", ["return"], "1# a\n2# ‸\n3# b\n\n   BLOCK\n4# c\n5# d"),
                (
                    "1# a\n   1# b‸\n2# c\n\n   BLOCK\n3# d\n4# e", ["shift-tab"],
                    "1# a\n2# b‸\n3# c\n\n   BLOCK\n4# d\n5# e"
                ),
                (
                    "1# a\n\n   BLOCK\n2# b\n   1# ‸\n3# c", ["return"],
                    "1# a\n\n   BLOCK\n2# b\n3# ‸\n4# c"
                ),
            ] where !(mark == ")" && block.contains("#")) {
                #expect(note(lines(before), after: keys) == lines(after), "\(keys) \(lines(before).debugDescription)")
                // Every line that looks like an item is one.
                let text = Marked.parse(lines(after)).text
                let items = shape(text).filter { $0.contains("li ") }.count
                #expect(items == text.matches(of: #/(?m)^ *(-|\d+[.)]) /#).count, "\(text.debugDescription)")
            }
        }
    }

    /// Items further in than such words, and what an item two levels down holds.
    @Test func numbersGoOnBesideNestedWords() {
        #expect(
            note("1. a\n\n   words\n    1. x‸\n    2. y\n2. b", after: ["return"])
                == "1. a\n\n   words\n    1. x\n    2. ‸\n    3. y\n2. b")
        #expect(
            note("- a\n  1. x\n\n     words\n  2. y‸\n  3. z", after: ["return"])
                == "- a\n  1. x\n\n     words\n  2. y\n  3. ‸\n  4. z")
        #expect(
            note("1. a\n\n   words\n- b‸\n2. c\n3. d", after: ["numbered"]) == "1. a\n\n   words\n2. b‸\n3. c\n4. d")
        // An empty line's insert goes on there too.
        let (text, selection) = Marked.parse("1. a\n\n   words‸\n2. b\n3. c")
        #expect(
            BlockEdits.insert(.numberedList, in: text, selection: selection).change.text
                == "1. a\n\n   words\n2. \n3. b\n4. c")
    }

    /// The later items of the list go below raw HTML in the item that moved.
    @Test func laterItemsBelowRawHTMLStayItems() {
        let after = "- a\n1. b‸\n\n   <img src=\"a.png\">\n\n   1. c\n- d"
        #expect(note("- a\n  1. b‸\n\n     <img src=\"a.png\">\n  2. c\n- d", after: ["shift-tab"]) == after)
        #expect(
            shape(Marked.parse(after).text) == ["ul", "  li - a", "ol", "  li 1. b", "    li 1. c", "ul", "  li - d"])
        // A tag with words after it is words.
        #expect(
            note("- a\n\n  <b>Plans</b> for May\n- b‸", after: ["tab"])
                == "- a\n\n  <b>Plans</b> for May\n  - b‸")
        // Nested deeper than the item, the HTML ends there anyway.
        #expect(
            note("- a\n  - x\n\n    <br>\n- b‸", after: ["tab"]) == "- a\n  - x\n\n    <br>\n  - b‸")
    }

    // MARK: Two lists that become one

    /// Note, keys, note after them and what it reads as.
    static let meetings: [(note: String, keys: [String], after: String, blocks: [String])] = [
        (
            "- Trip\n  1. Venue‸\n  2. Food\n3. Music\n4. Cake", ["shift-tab"],
            "- Trip\n1. Venue‸\n   1. Food\n2. Music\n3. Cake",
            ["ul", "  li - Trip", "ol", "  li 1. Venue", "    li 1. Food", "  li 2. Music", "  li 3. Cake"]
        ),
        (
            "- Trip\n  1. Venue\n  2. Food‸\n1. Music", ["shift-tab"], "- Trip\n  1. Venue\n2. Food‸\n3. Music",
            ["ul", "  li - Trip", "    li 1. Venue", "ol", "  li 2. Food", "  li 3. Music"]
        ),
        (
            "- Trip\n  1. ‸\n1. Music\n   - x", ["return", "Venue"], "- Trip\n1. Venue‸\n2. Music\n   - x",
            ["ul", "  li - Trip", "ol", "  li 1. Venue", "  li 2. Music", "    li - x"]
        ),
        (
            "- Trip\n  8. Venue‸\n1. Music\n   - x\n2. Cake\n   - y", ["shift-tab"],
            "- Trip\n8. Venue‸\n9. Music\n   - x\n10. Cake\n    - y",
            ["ul", "  li - Trip", "ol", "  li 8. Venue", "  li 9. Music", "    li - x", "  li 10. Cake", "    li - y"]
        ),
        // The parent's later list goes on from the moved item's own, past a blank line too.
        (
            "- a\n  - b‸\n\n    1. x\n    2. y\n\n  1. c\n  2. d", ["shift-tab"],
            "- a\n- b‸\n\n  1. x\n  2. y\n\n  3. c\n  4. d",
            ["ul", "  li - a", "  li - b", "    li 1. x", "    li 2. y", "    li 3. c", "    li 4. d"]
        ),
        // Tab takes the item between them away.
        (
            "1. a\n- b‸\n3. c\n4. d", ["tab"], "1. a\n   - b‸\n2. c\n3. d",
            ["ol", "  li 1. a", "    li - b", "  li 2. c", "  li 3. d"]
        ),
        (
            "1. a\n   - x\n1) b‸\n1. c", ["tab"], "1. a\n   - x\n   1) b‸\n2. c",
            ["ol", "  li 1. a", "    li - x", "    li 1) b", "  li 2. c"]
        ),
        // Numbered List on the items above, one at a time from the bottom, and between two lists.
        ("- a\n- b‸\n1. c", ["numbered"], "- a\n1. b‸\n2. c", ["ul", "  li - a", "ol", "  li 1. b", "  li 2. c"]),
        ("1. a\n- b‸\n1. c", ["numbered"], "1. a\n2. b‸\n3. c", ["ol", "  li 1. a", "  li 2. b", "  li 3. c"]),
        ("1) a\n- b‸\n2) c", ["numbered"], "1) a\n2) b‸\n3) c", ["ol", "  li 1) a", "  li 2) b", "  li 3) c"]),
        (
            "- a‸\n  - x\n\n  words\n\n1. c", ["numbered"], "1. a‸\n   - x\n\n   words\n\n2. c",
            ["ol", "  li 1. a", "    li - x", "  li 2. c"]
        ),
        // A list that repeats one number goes on repeating it, and so does the one it meets.
        ("- a‸\n1. b\n1. c", ["numbered"], "1. a‸\n1. b\n1. c", ["ol", "  li 1. a", "  li 1. b", "  li 1. c"]),
        (
            "1. a\n1. b\n- c‸\n1. d", ["numbered"], "1. a\n1. b\n1. c‸\n1. d",
            ["ol", "  li 1. a", "  li 1. b", "  li 1. c", "  li 1. d"]
        ),
        (
            "1. a\n1. b\n- c‸\n5. d\n6. e", ["tab"], "1. a\n1. b\n   - c‸\n1. d\n1. e",
            ["ol", "  li 1. a", "  li 1. b", "    li - c", "  li 1. d", "  li 1. e"]
        ),
        (
            "- a\n  1. x\n  1. y‸\n1. b", ["shift-tab"], "- a\n  1. x\n1. y‸\n1. b",
            ["ul", "  li - a", "    li 1. x", "ol", "  li 1. y", "  li 1. b"]
        ),
        // Numbers that follow no order, a list with another delimiter, and one past other words are left alone.
        (
            "- a‸\n1. b\n5. c", ["numbered"], "1. a‸\n1. b\n5. c", ["ol", "  li 1. a", "  li 1. b", "  li 5. c"]
        ),
        ("- a‸\n1) b", ["numbered"], "1. a‸\n1) b", ["ol", "  li 1. a", "ol", "  li 1) b"]),
        (
            "- a\n  1. x‸\n\nWords\n\n1. b", ["shift-tab"], "- a\n1. x‸\n\nWords\n\n1. b",
            ["ul", "  li - a", "ol", "  li 1. x", "p Words", "ol", "  li 1. b"]
        ),
    ]

    @Test(arguments: 0..<meetings.count) func twoListsThatMeetCountAsOne(_ index: Int) throws {
        let (before, keys, after, blocks) = Self.meetings[index]
        #expect(note(before, after: keys) == after, "\(keys) \(before.debugDescription)")
        #expect(shape(Marked.parse(after).text) == blocks)
    }

    /// Several items made numbered at once, at two levels that each meet a list below.
    @Test func numberedListMeetsAListAtEachLevel() {
        for (marked, after) in [
            ("«- a\n- b»\n1. c\n2. d", "1. a\n2. b\n3. c\n4. d"),
            ("«- a\n  - b»\n  1. c\n2. d", "1. a\n   1. b\n   2. c\n2. d"),
            ("«- a\n  - b»\n  1. c\n1. d", "1. a\n   1. b\n   2. c\n2. d"),
            ("«- a\n- b»\n1. c\n1. d", "1. a\n1. b\n1. c\n1. d"),
        ] {
            let (text, selection) = Marked.parse(marked)
            let edit = BlockEdits.turnInto(.numberedList, in: text, selection: selection)
            #expect(edit?.change.text == after, "\(text.debugDescription)")
        }
        // A list made from the bottom, one item at a time.
        var text = "- a\n- b\n- c\n- d"
        for word in ["d", "c", "b", "a"] {
            let caret = NSRange(location: NSMaxRange((text as NSString).range(of: word)), length: 0)
            text = BlockEdits.turnInto(.numberedList, in: text, selection: caret)?.change.text ?? "refused"
        }
        #expect(text == "1. a\n2. b\n3. c\n4. d")
    }

    /// Insert puts a new list's first item above a list with only a blank line between, which is one list to a reader.
    @Test func insertAboveANumberedList() {
        expectInsert(
            .numberedList, "- a‸\n1. b\n2. c", "- a\n\n1. ‸\n\n2. b\n3. c",
            blocks: ["ul", "  li - a", "ol", "  li 1.", "  li 2. b", "  li 3. c"])
        expectInsert(.numberedList, "Plans\n\n‸\n\n1. b\n2. c", "Plans\n\n1. ‸\n\n2. b\n3. c")
        expectInsert(.numberedList, "Plans‸\n\n1) b", "Plans\n\n1. ‸\n\n1) b")
        // On the empty line between the halves of a split list, or after a loose one.
        expectInsert(.numberedList, "1. a\n\n‸\n\n3. c", "1. a\n\n2. ‸\n\n3. c")
        expectInsert(.numberedList, "1) a\n\n‸\n\n2) c\n3) d", "1) a\n\n2) ‸\n\n3) c\n4) d")
        expectInsert(.numberedList, "1. a\n1. b\n\n‸", "1. a\n1. b\n\n1. ‸")
        expectInsert(.numberedList, "1. a\n\n- ‸\n\n2) c", "1. a\n\n2. ‸\n\n2) c")
        expectInsert(.numberedList, "Plans‸\n\nWords\n\n1. b", "Plans\n\n1. ‸\n\nWords\n\n1. b")
    }

    // MARK: Wider markers

    /// The spaces after a task box go with it, so the new marker is as wide as the lines nested in the item expect.
    @Test func spacesAfterATaskBoxGoWithIt() {
        for (marked, kind, after, blocks) in [
            (
                "- [ ]  a‸\n  - [ ]  b", BlockEdits.Component.numberedList, "1. a\n   - [ ]  b",
                ["ol", "  li 1. a", "    li - [ ]  b"]
            ),
            ("- [x]   a‸\n  - b", .bulletedList, "- a\n  - b", ["ul", "  li - a", "    li - b"]),
            (
                "«- [ ]  a\n  - [ ]  b»", .numberedList, "1. a\n   1. b", ["ol", "  li 1. a", "    li 1. b"]
            ),
            ("- [ ]       a‸", .bodyText(""), "a", ["p a"]),
            ("- [ ]\ta‸", .numberedList, "1. a", ["ol", "  li 1. a"]),
            // Checklist leaves a box that is there as it is written.
            ("«- [ ]  a\n- b»", .checklist, "- [ ]  a\n- [ ] b", ["ul", "  li - [ ]  a", "  li - [ ] b"]),
        ] {
            let (text, selection) = Marked.parse(marked)
            let edit = BlockEdits.turnInto(kind, in: text, selection: selection)
            #expect(edit?.change.text == after, "\(text.debugDescription)")
            if let edit { #expect(shape(edit.change.text) == blocks) }
        }
    }

    /// Lines past the item's marker but not at its words are the parent's, so they stay a part of the item they follow.
    @Test func shiftTabKeepsTheParentsLinesNested() {
        for (before, after, blocks) in [
            (
                "1. Venue\n   1. May‸\n\n    Words\n2. Food", "1. Venue\n2. May‸\n\n    Words\n3. Food",
                ["ol", "  li 1. Venue", "  li 2. May", "  li 3. Food"]
            ),
            (
                "- Venue\n  1. May‸\n\n   Words\n\n  1. June\n- Food",
                "- Venue\n1. May‸\n\n   Words\n\n   1. June\n- Food",
                ["ul", "  li - Venue", "ol", "  li 1. May", "    li 1. June", "ul", "  li - Food"]
            ),
            (
                "1. Venue\n   1. May‸\n     - x\n2. Food", "1. Venue\n2. May‸\n     - x\n3. Food",
                ["ol", "  li 1. Venue", "  li 2. May", "    li - x", "  li 3. Food"]
            ),
            (
                "10.   Venue\n      - May‸\n        1.   x\n\n      Words\n11.   Food",
                "10.   Venue\n- May‸\n  1.   x\n\n  Words\n11.   Food",
                ["ol", "  li 10.   Venue", "ul", "  li - May", "    li 1.   x", "ol", "  li 11.   Food"]
            ),
            (
                "1. Venue\n   1. May‸\n\n    ```\n    x\n    ```\n2. Food",
                "1. Venue\n2. May‸\n\n    ```\n    x\n    ```\n3. Food",
                ["ol", "  li 1. Venue", "  li 2. May", "  li 3. Food"]
            ),
        ] {
            #expect(note(before, after: ["shift-tab"]) == after, "\(before.debugDescription)")
            #expect(shape(Marked.parse(after).text) == blocks)
        }
    }

    /// Words of an outer item close the items above them, so the item after them goes out to that one's level.
    @Test func shiftTabGoesToTheItemThatHoldsIt() {
        let after = "- a\n- b\n  - x\n\n  words\n- c‸"
        #expect(note("- a\n- b\n  - x\n\n  words\n   - c‸", after: ["shift-tab"]) == after)
        #expect(
            note("- a\n  - b\n\n    words\n    - c‸", after: ["shift-tab"]) == "- a\n  - b\n\n    words\n  - c‸")
    }

    /// An empty item whose marker keeps its wide space holds its words that far in, so the lines that come to nest in
    /// it go there too.
    @Test func anEmptyWideMarkerKeepsLaterItemsNested() {
        for key in ["return", "backspace", "shift-tab"] {
            for (before, after, blocks) in [
                (
                    "1. a\n   1. b\n   2.   ‸\n   3. d\n2. e", "1. a\n   1. b\n2.   c‸\n     1. d\n3. e",
                    ["ol", "  li 1. a", "    li 1. b", "  li 2.   c", "    li 1. d", "  li 3. e"]
                ),
                (
                    "- a\n  -   ‸\n  - d\n    - x", "- a\n-   c‸\n    - d\n      - x",
                    ["ul", "  li - a", "  li -   c", "    li - d", "      li - x"]
                ),
                (
                    "1.  a\n    1.  b\n    2.  ‸\n    3.  d", "1.  a\n    1.  b\n2.  c‸\n    1.  d",
                    ["ol", "  li 1.  a", "    li 1.  b", "  li 2.  c", "    li 1.  d"]
                ),
            ] {
                #expect(note(before, after: [key, "c"]) == after, "\(key) \(before.debugDescription)")
                #expect(shape(Marked.parse(after).text) == blocks)
            }
        }
    }
}
