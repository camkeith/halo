import Foundation
import Testing

@testable import HaloNotes

/// List keys over the lines nested in the item, or that come to nest in it (slice 1 audit 6): later items count from
/// one of their own under the item that moved, and an item that ends lets its nested lines out one level.
@Suite struct BlockEditsNestedKeyTests {
    static func press(_ key: String, _ note: String, _ selection: NSRange) -> BlockEdits.Edit? {
        switch key {
        case "tab": if case .edit(let edit) = BlockEdits.indent(in: note, selection: selection) { return edit }
        case "shift-tab": if case .edit(let edit) = BlockEdits.outdent(in: note, selection: selection) { return edit }
        case "return": return BlockEdits.returnKey(in: note, selection: selection)
        default: return BlockEdits.backspace(in: note, selection: selection)
        }
        return nil
    }

    /// Presses `key` in the marked note, checks the marked result, and what `typed` at the caret then reads as.
    func expect(
        _ key: String, _ marked: String, _ after: String, typed: String = "", blocks: [String]? = nil,
        sourceLocation: SourceLocation = #_sourceLocation
    ) {
        let (note, selection) = Marked.parse(marked)
        let edit = Self.press(key, note, selection)
        #expect(
            edit.map { Marked.show($0.change.text, $0.selection) } == after, "\(key) in \(note.debugDescription)",
            sourceLocation: sourceLocation)
        guard let edit else { return }
        expectOnlyChanged(note, edit.change, sourceLocation: sourceLocation)
        if let blocks {
            let text = (edit.change.text as NSString).replacingCharacters(in: edit.selection, with: typed)
            #expect(shape(text) == blocks, sourceLocation: sourceLocation)
        }
    }

    // MARK: Later items under the item that moved

    @Test func laterItemsCountFromOneUnderTheMovedItem() {
        // A list that starts at 2 cannot interrupt the moved item's words, so "2. d" would be words of "c".
        expect(
            "shift-tab", "1. a\n   1. b\n   2. c‸\n   3. d", "1. a\n   1. b\n2. c‸\n   1. d",
            blocks: ["ol", "  li 1. a", "    li 1. b", "  li 2. c", "    li 1. d"])
        expect(
            "shift-tab", "1. a\n\t1. b\n\t2. c‸\n\t3. d\n\t4. e", "1. a\n\t1. b\n2. c‸\n\t1. d\n\t2. e",
            blocks: ["ol", "  li 1. a", "    li 1. b", "  li 2. c", "    li 1. d", "    li 2. e"])
        expect(
            "shift-tab", "- a\n\t1. b\n\t2. c‸\n\t3. d", "- a\n\t1. b\n2. c‸\n\t1. d",
            blocks: ["ul", "  li - a", "    li 1. b", "ol", "  li 2. c", "    li 1. d"])
        // A loose list, another delimiter, and a line break of two characters.
        expect("shift-tab", "1) a\n\n   1) b\n\n   2) c‸\n\n   3) d", "1) a\n\n   1) b\n\n2) c‸\n\n   1) d")
        expect("shift-tab", "1. a\r\n   1. b\r\n   2. c‸\r\n   3. d", "1. a\r\n   1. b\r\n2. c‸\r\n   1. d")
        // The later items go on from the moved item's own nested ones, which they now follow.
        expect(
            "shift-tab", "1. a\n   1. b\n   2. c‸\n      1. x\n   3. d", "1. a\n   1. b\n2. c‸\n   1. x\n   2. d",
            blocks: ["ol", "  li 1. a", "    li 1. b", "  li 2. c", "    li 1. x", "    li 2. d"])
        expect(
            "shift-tab", "1. a\n   1. b\n   2. c‸\n      - x\n   3. d", "1. a\n   1. b\n2. c‸\n   - x\n   1. d")
        // Numbers that did not count up by one still start at one; a list that repeats 1 is left alone.
        expect("shift-tab", "1. a\n   1. b\n   2. c‸\n   5. d\n   6. e", "1. a\n   1. b\n2. c‸\n   1. d\n   2. e")
        expect("shift-tab", "1. a\n   1. b\n   1. c‸\n   1. d\n   1. e", "1. a\n   1. b\n2. c‸\n   1. d\n   1. e")
        // The line scan takes a list four columns deep right under words for those words.
        expect(
            "shift-tab", "10) a\n    more\n    1. b‸\n    2. c\n       - x",
            "10) a\n    more\n1. b‸\n    1. c\n       - x",
            blocks: ["ol", "  li 10) a", "ol", "  li 1. b", "    li 1. c", "      li - x"])
    }

    /// Another list right under the item: its first number counts too, but only where it would be words of the item.
    @Test func anotherListUnderTheMovedItem() {
        expect(
            "shift-tab", "- a\n  - c‸\n  3. d\n  4. e", "- a\n- c‸\n  1. d\n  2. e",
            blocks: ["ul", "  li - a", "  li - c", "    li 1. d", "    li 2. e"])
        expect("shift-tab", "- a\n  - c‸\n\n  3. d", "- a\n- c‸\n\n  3. d")
        expect("shift-tab", "- a\n  - c‸\n  - d", "- a\n- c‸\n  - d")
    }

    /// The moved item's content starts further in than the later items sit, so they move there and stay nested.
    @Test func laterItemsStayNestedUnderAWiderMarker() {
        expect(
            "shift-tab", "- a\n  1. b\n  2. c‸\n  3. d\n     - x\n- e", "- a\n  1. b\n2. c‸\n   1. d\n      - x\n- e",
            blocks: [
                "ul", "  li - a", "    li 1. b", "ol", "  li 2. c", "    li 1. d", "      li - x", "ul", "  li - e",
            ])
        expect(
            "shift-tab", "9. a\n   1. b\n   2. c‸\n      - x\n   3. d", "9. a\n   1. b\n10. c‸\n    - x\n    1. d",
            blocks: ["ol", "  li 9. a", "    li 1. b", "  li 10. c", "    li - x", "    li 1. d"])
    }

    /// Code in a line that moves in to stay nested keeps its own tabs.
    @Test func laterItemsKeepTheirCode() {
        let note = "- a\n  1. b‸\n  2. c\n\n     ```\n     \tx\n     ```"
        expect("shift-tab", note, "- a\n1. b‸\n   1. c\n\n      ```\n      \tx\n      ```")
        let text = BlockEdits.outdent(in: Marked.parse(note).text, selection: Marked.parse(note).selection)
        guard case .edit(let edit) = text else {
            Issue.record("the key refused")
            return
        }
        #expect(BlockEditsNestedVerbatimTests.verbatim(edit.change.text) == ["code:\tx\n"])
    }

    @Test func returnOnAnEmptyMiddleItemThenTyping() {
        for (note, after) in [
            ("1. a\n   1. b\n   2. ‸\n   3. d", "1. a\n   1. b\n2. ‸\n   1. d"),
            ("1. a\n\t1. b\n\t2. ‸\n\t3. d", "1. a\n\t1. b\n2. ‸\n\t1. d"),
        ] {
            for key in ["return", "backspace"] {
                expect(
                    key, note, after, typed: "c",
                    blocks: ["ol", "  li 1. a", "    li 1. b", "  li 2. c", "    li 1. d"])
            }
        }
    }

    /// The item's later paragraph, in a tab-indented list, reads as code while the item is empty; it still moves along.
    @Test func anEmptyTabIndentedItemMovesWithItsParagraph() {
        for key in ["return", "backspace", "shift-tab"] {
            expect(
                key, "- a\n\t- ‸\n\n\t\tb\n- c", "- a\n- ‸\n\n\tb\n- c", typed: "n",
                blocks: ["ul", "  li - a", "  li - n", "  li - c"])
        }
        expect("tab", "- a\n- ‸\n\n\tb", "- a\n  - ‸\n\n      b", typed: "n", blocks: ["ul", "  li - a", "    li - n"])
    }

    // MARK: Items beside the ones that moved

    /// The parent's later items come to nest in the moved item beside its own, not in the last of those, where the list
    /// is indented by four spaces or tabs and Halo's Tab nested one by two.
    @Test func laterItemsNestBesideTheMovedItemsOwn() {
        let tree = ["ul", "  li - a", "  li - b", "    li - c", "    li - d", "  li - e"]
        for (note, after) in [
            ("- a\n    - b‸\n      - c\n    - d\n- e", "- a\n- b‸\n  - c\n  - d\n- e"),
            ("- a\n\t- b‸\n      - c\n\t- d\n- e", "- a\n- b‸\n  - c\n  - d\n- e"),
            ("- a\r\n\t- b‸\r\n\t  - c\r\n\t- d\r\n- e", "- a\r\n- b‸\r\n  - c\r\n  - d\r\n- e"),
        ] {
            expect("shift-tab", note, after, blocks: tree)
        }
        for key in ["return", "backspace"] {
            expect(
                key, "- a\n    - ‸\n      - c\n    - d\n- e", "- a\n- ‸\n  - c\n  - d\n- e", typed: "b", blocks: tree)
            expect(
                key, "- a\n\t- ‸\n      - c\n\t- d\n- e", "- a\n- ‸\n  - c\n  - d\n- e", typed: "b", blocks: tree)
        }
        // What is nested in them goes along, and so do a loose list's paragraphs and code.
        expect(
            "shift-tab", "- a\n    - b‸\n      - c\n        - x\n    - d\n      - y",
            "- a\n- b‸\n  - c\n    - x\n  - d\n    - y",
            blocks: ["ul", "  li - a", "  li - b", "    li - c", "      li - x", "    li - d", "      li - y"])
        expect(
            "shift-tab", "- a\n    - b‸\n      - c\n\n    more\n\n    - d\n\n          code",
            "- a\n- b‸\n  - c\n\n  more\n\n  - d\n\n        code")
        // Only a list still open takes them: under words of the moved item they stay where they are.
        expect(
            "shift-tab", "- a\n    - b‸\n      - c\n\n      more\n    - d", "- a\n- b‸\n  - c\n\n  more\n    - d",
            blocks: ["ul", "  li - a", "  li - b", "    li - c", "    li - d"])
        // A tab already sits beside a tab.
        expect("shift-tab", "- a\n\t- b‸\n\t\t- c\n\t- d", "- a\n- b‸\n\t- c\n\t- d")
    }

    /// Numbers go on from the moved item's own, whichever column its list sits at, and a list that repeats one number
    /// goes on repeating it.
    @Test func laterNumbersGoOnFromTheMovedItemsOwn() {
        expect(
            "shift-tab", "1. a\n    1. b‸\n       1. x\n    2. c\n    3. d", "1. a\n2. b‸\n   1. x\n   2. c\n   3. d",
            blocks: ["ol", "  li 1. a", "  li 2. b", "    li 1. x", "    li 2. c", "    li 3. d"])
        expect(
            "shift-tab", "1. a\n   1. b‸\n      1. x\n      1. y\n   2. c\n   3. d",
            "1. a\n2. b‸\n   1. x\n   1. y\n   1. c\n   1. d")
        expect(
            "shift-tab", "1. a\n   1. b‸\n      1. x\n      2. y\n   1. c", "1. a\n2. b‸\n   1. x\n   2. y\n   3. c")
        expect("shift-tab", "1. a\n   1. b‸\n      1. x\n   1. c", "1. a\n2. b‸\n   1. x\n   1. c")
        // The parent's list repeats one number too.
        expect("shift-tab", "1. a\n   1. b‸\n1. c", "1. a\n1. b‸\n1. c")
        expect("return", "1. a\n   - x\n1. b\n   1. ‸", "1. a\n   - x\n1. b\n1. ‸")
    }

    /// Later lines at more than one column all stay in the moved item.
    @Test func laterLinesAtSeveralColumnsStayNested() {
        expect(
            "shift-tab", "- a\n\t1. b‸\n\t- c\n  - d\n- e", "- a\n1. b‸\n\t- c\n    - d\n- e",
            blocks: ["ul", "  li - a", "ol", "  li 1. b", "    li - c", "    li - d", "ul", "  li - e"])
        expect(
            "shift-tab", "9. a\n\t1. b‸\n\t2. c\n   3. d", "9. a\n10. b‸\n\t1. c\n    2. d",
            blocks: ["ol", "  li 9. a", "  li 10. b", "    li 1. c", "    li 2. d"])
        expect(
            "shift-tab", "9. a\n    1. b‸\n    2. c\n\n   more", "9. a\n10. b‸\n    1. c\n\n    more",
            blocks: ["ol", "  li 9. a", "  li 10. b", "    li 1. c"])
        // A fence moves whole, whatever its lines look like.
        let fence = "9. a\n10. b‸\n\n    ```\n    x\n        - y\n    ```"
        expect("shift-tab", "9. a\n   1. b‸\n\n   ```\n   x\n       - y\n   ```", fence)
        #expect(BlockEditsNestedVerbatimTests.verbatim(Marked.parse(fence).text) == ["code:x\n    - y\n"])
    }

    /// Tab puts an item at the end of the list it joins: its number goes on from the last item there, whatever that
    /// holds, and Return goes on from it.
    @Test func tabCountsOnInTheListItJoins() {
        for (note, after, next) in [
            ("1. a\n   1. b\n2. c‸", "1. a\n   1. b\n   2. c‸", "   3. "),
            ("1. a\n   1. b\n      1. c\n2. d‸", "1. a\n   1. b\n      1. c\n   2. d‸", "   3. "),
            ("1. a\n   1. b\n      - c\n2. d‸\n3. e", "1. a\n   1. b\n      - c\n   2. d‸\n2. e", "   3. "),
            ("1. a\n\n   1. b\n\n2. c‸", "1. a\n\n   1. b\n\n   2. c‸", "   3. "),
            ("1. a\n   1. b\n      more\n2. c‸", "1. a\n   1. b\n      more\n   2. c‸", "   3. "),
            ("1. a\n   1. b\nlazy\n2. c‸", "1. a\n   1. b\nlazy\n   2. c‸", "   3. "),
            ("1. a\n   1. b\n\n      more\n2. c‸", "1. a\n   1. b\n\n      more\n   2. c‸", "   3. "),
            (
                "1. a\n   1. b\n\n      ```\n      7. x\n      ```\n2. c‸",
                "1. a\n   1. b\n\n      ```\n      7. x\n      ```\n   2. c‸", "   3. "
            ),
            ("1. a\r\n   1. b\r\n      1. c\r\n2. d‸", "1. a\r\n   1. b\r\n      1. c\r\n   2. d‸", "   3. "),
            ("1) a\n   1) b\n      - c\n2) d‸", "1) a\n   1) b\n      - c\n   2) d‸", "   3) "),
            ("1. a\n   8. b\n      - x\n2. c‸\n   - y", "1. a\n   8. b\n      - x\n   9. c‸\n      - y", "   10. "),
            ("1. a\n   9. b\n2. c‸\n   - y", "1. a\n   9. b\n   10. c‸\n       - y", "   11. "),
            // A list of all 1. stays one.
            ("1. a\n   1. b\n   1. c\n1. d‸", "1. a\n   1. b\n   1. c\n   1. d‸", "   1. "),
            (
                "1. a\n   1. b\n      - x\n   1. c\n      - y\n1. d‸",
                "1. a\n   1. b\n      - x\n   1. c\n      - y\n   1. d‸", "   1. "
            ),
            // Another list, or words of the item around it, starts one of its own.
            ("1. a\n   1) b\n2. c‸", "1. a\n   1) b\n   1. c‸", "   2. "),
            ("1. a\n   4. b\n\n   more\n2. c‸", "1. a\n   4. b\n\n   more\n   1. c‸", "   2. "),
            ("1. a\n   ```\n   5. x\n   ```\n2. b‸", "1. a\n   ```\n   5. x\n   ```\n   1. b‸", "   2. "),
            ("1. a\n\n       5. x\n2. b‸", "1. a\n\n       5. x\n   1. b‸", "   2. "),
        ] {
            expect("tab", note, after)
            let (text, selection) = Marked.parse(after)
            let edit = BlockEdits.returnKey(in: text, selection: selection)
            let ending = note.contains("\r\n") ? "\r\n" : "\n"
            #expect(
                edit.map { Marked.show($0.change.text, $0.selection) }?.contains(ending + next + "‸") == true,
                "return in \(text.debugDescription)")
        }
    }

    /// A nested list indented with tabs or four spaces keeps its column for the item Tab puts at its end, so the next
    /// Tab nests it in the one above.
    @Test func tabJoinsAListAtItsColumn() {
        for indent in ["\t", "    "] {
            expect(
                "tab", "1. a\n\(indent)1. b\n\(indent)\(indent)1. c\n2. d‸",
                "1. a\n\(indent)1. b\n\(indent)\(indent)1. c\n    2. d‸",
                blocks: ["ol", "  li 1. a", "    li 1. b", "      li 1. c", "    li 2. d"])
            expect("tab", "- a\n\(indent)- b\n- c‸\n  - x", "- a\n\(indent)- b\n    - c‸\n      - x")
            expect(
                "tab", "- a\n\(indent)- b\n    - c‸", "- a\n\(indent)- b\n      - c‸",
                blocks: ["ul", "  li - a", "    li - b", "      li - c"])
        }
        // Text that only looks like an item at that column does not count.
        expect("tab", "- a\n\n      - x\n- b‸", "- a\n\n      - x\n  - b‸")
    }

    // MARK: Another block between two items

    /// A heading, quote, rule, fence or paragraph under an item ends it, with no blank line needed, so the item after it
    /// has nothing to nest in and Tab beeps. Nested there, "b" would be words of the quote or code.
    @Test func tabStopsAtAnotherBlock() {
        for marked in [
            "- a\n# H\n- b‸", "- a\n---\n- b‸", "10. a\n> q\n11. b‸", "- a\n```\nx\n```\n- b‸", "- a\n> q\nlazy\n- b‸",
            "- a\n  - b\n\n  words\n  - c‸", "- a\n  - b\n  # H\n  - c‸",
        ] {
            let (note, selection) = Marked.parse(marked)
            #expect(BlockEdits.indent(in: note, selection: selection) == .refuse, "\(note.debugDescription)")
        }
    }

    /// An item of another kind above is one to nest in too.
    @Test func tabNestsUnderAnItemOfAnotherKind() {
        for (note, after, blocks) in [
            ("1. a\n- b‸\n2. c", "1. a\n   - b‸\n2. c", ["ol", "  li 1. a", "    li - b", "  li 2. c"]),
            ("- a\n1. b‸\n2. c", "- a\n  1. b‸\n1. c", ["ul", "  li - a", "    li 1. b", "ol", "  li 1. c"]),
            ("1. a\n- [ ] b‸", "1. a\n   - [ ] b‸", ["ol", "  li 1. a", "    li - [ ] b"]),
            ("- a\n* b‸", "- a\n  * b‸", ["ul", "  li - a", "    li * b"]),
            ("1. a\n   - x\n- b‸", "1. a\n   - x\n   - b‸", ["ol", "  li 1. a", "    li - x", "    li - b"]),
        ] {
            expect("tab", note, after, blocks: blocks)
        }
    }

    /// Words that only carry on an item with no indent leave it open, so Tab and Shift-Tab still act after them.
    @Test func lazyWordsKeepTheItemOpen() {
        expect("tab", "- a\nlazy\n- b‸", "- a\nlazy\n  - b‸", blocks: ["ul", "  li - a", "    li - b"])
        expect("shift-tab", "- a\nlazy\n  - b‸", "- a\nlazy\n- b‸", blocks: ["ul", "  li - a", "  li - b"])
        expect("return", "- a\nlazy\n  - ‸", "- a\nlazy\n- ‸", typed: "n", blocks: ["ul", "  li - a", "  li - n"])
        // The items after such words are still nested in the one that moves, or come to nest in it.
        expect(
            "tab", "- a\n- b‸\nlazy\n  - c", "- a\n  - b‸\nlazy\n    - c",
            blocks: ["ul", "  li - a", "    li - b", "      li - c"])
        expect(
            "shift-tab", "- a\n  1. b‸\nlazy\n  2. c", "- a\n1. b‸\nlazy\n   1. c",
            blocks: ["ul", "  li - a", "ol", "  li 1. b", "    li 1. c"])
        expect(
            "return", "1. a\nlazy\n    - ‸\n    - c", "1. a\nlazy\n- ‸\n    - c", typed: "n",
            blocks: ["ol", "  li 1. a", "ul", "  li - n", "    li - c"])
    }

    // MARK: Numbers that grow a digit

    /// `9.` becoming `10.` moves its item's words one column in, so the lines nested in it move with them.
    @Test func aLongerNumberKeepsItsNestedLines() {
        expect(
            "return", "8. a‸\n9. b\n   - x\n\n     more\n10. c\n    - y",
            "8. a\n9. ‸\n10. b\n    - x\n\n      more\n11. c\n    - y", typed: "n",
            blocks: ["ol", "  li 8. a", "  li 9. n", "  li 10. b", "    li - x", "  li 11. c", "    li - y"])
        // Return before an item's nested lines gives them to the new item.
        expect(
            "return", "9. a‸\n   - x", "9. a\n10. ‸\n    - x", typed: "n",
            blocks: ["ol", "  li 9. a", "  li 10. n", "    li - x"])
        expect(
            "shift-tab", "8. a\n   - b‸\n9. c\n   - x", "8. a\n- b‸\n9. c\n   - x")
        expect(
            "shift-tab", "8. a\n   1. b‸\n9. c\n   - x", "8. a\n9. b‸\n10. c\n    - x",
            blocks: ["ol", "  li 8. a", "  li 9. b", "  li 10. c", "    li - x"])
        // Tab on item 10 shortens its number, and its lines move by the same columns.
        expect("tab", "9. a\n10. b‸\n    - x", "9. a\n   1. b‸\n      - x")
        // The rejoined half counts on past nine.
        expect("backspace", "8. a\n9. b\n\n‸\n\n9. c\n   - x", "8. a\n9. b‸\n10. c\n    - x")
        // Four columns of tab already reach past a two-digit number, not past one of three.
        expect("return", "8. a‸\n9. b\n\t- x", "8. a\n9. ‸\n10. b\n\t- x")
        expect("return", "98. a‸\n99. b\n\t- x", "98. a\n99. ‸\n100. b\n     - x")
        // Items beside each other stay so, one indented with a tab and one with spaces, with what is nested in them.
        expect(
            "return", "8. a‸\n9. b\n\t- x\n    - y\n      - z\n   - w\n     - v",
            "8. a\n9. ‸\n10. b\n\t- x\n    - y\n      - z\n    - w\n      - v", typed: "n",
            blocks: [
                "ol", "  li 8. a", "  li 9. n", "  li 10. b", "    li - x", "    li - y", "      li - z", "    li - w",
                "      li - v",
            ])
        // An item behind two tabs, or spaces and a tab, goes along with the one it is nested in.
        for lines in ["\t1.  x\n\t\t1.  y", "    1.  x\n    \t1.  y"] {
            expect(
                "return", "8.  a‸\n9.  b\n" + lines, "8.  a\n9. ‸\n10.  b\n     1.  x\n         1.  y", typed: "n",
                blocks: ["ol", "  li 8.  a", "  li 9. n", "  li 10.  b", "    li 1.  x", "      li 1.  y"])
        }
        // Code nested in it keeps its own tabs.
        expect(
            "return", "8. a‸\n9. b\n\n   ```\n   \tx\n   ```", "8. a\n9. ‸\n10. b\n\n    ```\n    \tx\n    ```")
        #expect(BlockEditsNestedVerbatimTests.verbatim("9. ‸\n10. b\n\n    ```\n    \tx\n    ```") == ["code:\tx\n"])
    }

    // MARK: An empty item that ends

    /// Note with the caret on its empty item, and the note after Return or Backspace.
    static let endings: [(note: String, after: String, blocks: [String])] = [
        ("- ‸\n  - b", "‸\n\n- b", ["p n", "ul", "  li - b"]),
        ("- ‸\n    - b", "‸\n\n- b", ["p n", "ul", "  li - b"]),
        ("- ‸\n\t- b", "‸\n\n- b", ["p n", "ul", "  li - b"]),
        ("- a\n- ‸\n  - b\n- c", "- a\n\n‸\n\n- b\n- c", ["ul", "  li - a", "p n", "ul", "  li - b", "  li - c"]),
        (
            "- a\n- ‸\n\t- b\n\t\t- d\n- c", "- a\n\n‸\n\n- b\n\t- d\n- c",
            ["ul", "  li - a", "p n", "ul", "  li - b", "    li - d", "  li - c"]
        ),
        (
            "- [ ] a\n- [ ] ‸\n  - [ ] b\n\n    more", "- [ ] a\n\n‸\n\n- [ ] b\n\n  more",
            ["ul", "  li - [ ] a", "p n", "ul", "  li - [ ] b"]
        ),
        (
            "1. a\n2. ‸\n   - b\n3. c", "1. a\n\n‸\n\n- b\n3. c",
            ["ol", "  li 1. a", "p n", "ul", "  li - b", "ol", "  li 3. c"]
        ),
        ("- a\r\n- ‸\r\n  - b", "- a\r\n\r\n‸\r\n\r\n- b", ["ul", "  li - a", "p n", "ul", "  li - b"]),
        // Words, code and a fence nested in it keep their content.
        ("- ‸\n  words\n\n      code", "‸\n\nwords\n\n    code", ["p n", "p words", "indented code"]),
        ("1. ‸\n   ```\n   \tx\n   ```", "‸\n\n```\n\tx\n```", ["p n", "fence"]),
        // Lines at the item's own content set how far all of them go; code keeps its four columns past it.
        ("- ‸\n  words\n    - b", "‸\n\nwords\n  - b", ["p n", "p words", "ul", "  li - b"]),
        ("- ‸\n    words\n\n      code", "‸\n\n  words\n\n    code", ["p n", "p words", "indented code"]),
        // The line that leads goes to the line's start, and each line under it keeps its depth.
        ("- ‸\n    words\n  - b\n    more", "‸\n\nwords\n- b\n  more", ["p n", "p words", "ul", "  li - b"]),
        // A number that could not interrupt the words gets a blank line above it; at a list's start it is 1.
        ("1. a\n2. ‸\n   b\n3. c", "1. a\n\n‸\n\nb\n\n3. c", ["ol", "  li 1. a", "p n", "p b", "ol", "  li 3. c"]),
        ("1. ‸\n   b\n2. c", "‸\n\nb\n1. c", ["p n", "p b", "ol", "  li 1. c"]),
        // The item's later paragraphs are its own, though a blank line right under an empty item ends it.
        ("- a\n- ‸\n\n\tb\n- c", "- a\n\n‸\n\nb\n- c", ["ul", "  li - a", "p n", "p b", "ul", "  li - c"]),
        ("- ‸\n\n      code", "‸\n\n    code", ["p n", "indented code"]),
        // Right under words the empty marker is a heading's underline until it holds a word.
        ("Intro\n- ‸\n\t- b", "Intro\n\n‸\n\n- b", ["p Intro", "p n", "ul", "  li - b"]),
        // Words that only carried on the item are read with it, and the list goes on after them.
        (
            "1. a\n2. ‸\nlazy\n3. c", "1. a\n\n‸\n\nlazy\n\n3. c",
            ["ol", "  li 1. a", "p n", "p lazy", "ol", "  li 3. c"]
        ),
        // One blank line for a run of numbers, and none where the number was more of the words already.
        (
            "- a\n- ‸\n  1. b\n\n  words\n  2. more\n3. d\n4. e", "- a\n\n‸\n\n1. b\n\nwords\n2. more\n\n3. d\n4. e",
            ["ul", "  li - a", "p n", "ol", "  li 1. b", "p words", "ol", "  li 3. d", "  li 4. e"]
        ),
        // The first item of a numbered list is a removal, so the rest counts from its number.
        ("1. ‸\n2. b\n3. c", "‸\n\n1. b\n2. c", ["p n", "ol", "  li 1. b", "  li 2. c"]),
    ]

    @Test(arguments: 0..<endings.count) func anEmptyItemLetsItsNestedLinesOut(_ index: Int) {
        let (note, after, blocks) = Self.endings[index]
        for key in ["return", "backspace"] { expect(key, note, after, typed: "n", blocks: blocks) }
    }

    /// In a quote or callout Return moves them past the quote's own markers. Backspace deletes one character there.
    @Test func anEmptyItemInAQuoteLetsItsNestedLinesOut() {
        for (note, after, blocks) in [
            (
                "> - a\n> - ‸\n>     - b\n>       - c", "> - a\n\n‸\n\n> - b\n>   - c",
                ["quote", "    li - a", "p n", "quote", "    li - b", "      li - c"]
            ),
            ("> - a\n> - ‸\n> \t- b", "> - a\n\n‸\n\n> - b", ["quote", "    li - a", "p n", "quote", "    li - b"]),
            (
                "> [!note]\n> - a\n> - ‸\n>\t- b\n>\n>\t  more", "> [!note]\n> - a\n\n‸\n\n> - b\n>\n>   more",
                ["callout note", "    li - a", "p n", "quote", "    li - b"]
            ),
            // The later lines of the lists around a nested item come out too, because the whole list ends.
            (
                "> - a\n>     - ‸\n>         - x\n>     - b\n>       more\n> - c",
                "> - a\n\n‸\n\n> - x\n> - b\n>   more\n> - c",
                ["quote", "    li - a", "p n", "quote", "    li - x", "    li - b", "    li - c"]
            ),
            (
                "> 1. a\n> 2. ‸\n>    b\n> 3. c", "> 1. a\n\n‸\n\n> b\n>\n> 3. c",
                ["quote", "    li 1. a", "p n", "quote", "    li 3. c"]
            ),
            (
                "> - a\n> - ‸\n>\n>   ```\n>   \tx\n>   ```", "> - a\n\n‸\n\n>\n> ```\n> \tx\n> ```",
                ["quote", "    li - a", "p n", "quote"]
            ),
            ("> - a\n> - ‸\n>\n> b", "> - a\n\n‸\n\n>\n> b", ["quote", "    li - a", "p n", "quote"]),
        ] {
            expect("return", note, after, typed: "n", blocks: blocks)
            let (text, selection) = Marked.parse(note)
            #expect(BlockEdits.backspace(in: text, selection: selection) == nil)
            let code = BlockEditsNestedVerbatimTests.verbatim(Marked.parse(after).text)
            #expect(code == (note.contains("```") ? ["code:\tx\n"] : []), "\(note.debugDescription)")
        }
    }

    /// Code under the empty item that cannot keep its tabs one level out: Return beeps, and Backspace deletes one
    /// character as anywhere else, so the marker can still go.
    @Test func anEmptyItemOverCodeThatCannotMove() {
        for marked in [
            "- ‸\n\t```\n\t\tx\n\t```", "1. a\n   1. ‸\n\t\t```\n\t\t\tx\n\t\t```", "1. ‸\n   a\n\n\t```\n\t\tx\n\t```",
        ] {
            let (note, selection) = Marked.parse(marked)
            let edit = BlockEdits.returnKey(in: note, selection: selection)
            #expect(edit?.change.isEmpty == true && edit?.change.text == note, "\(note.debugDescription)")
            #expect(edit?.selection == selection)
            #expect(BlockEdits.backspace(in: note, selection: selection) == nil, "\(note.debugDescription)")
        }
    }
}
