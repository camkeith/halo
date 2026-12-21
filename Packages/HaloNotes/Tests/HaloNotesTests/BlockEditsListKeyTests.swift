import Foundation
import Testing

@testable import HaloNotes

/// List and quote keys (design D4), each with the isolation and renumbering of design D3.
extension BlockEditsTests {
    func key(
        _ action: (String, NSRange) -> BlockEdits.Edit?, _ marked: String, _ expected: String,
        blocks: [String]? = nil, sourceLocation: SourceLocation = #_sourceLocation
    ) {
        let (text, selection) = Marked.parse(marked)
        guard let edit = action(text, selection) else {
            Issue.record("no edit", sourceLocation: sourceLocation)
            return
        }
        expectEdit(edit, from: text, expected, blocks: blocks, sourceLocation: sourceLocation)
    }

    func result(_ action: (String, NSRange) -> BlockEdits.KeyResult, _ marked: String) -> BlockEdits.KeyResult {
        let (text, selection) = Marked.parse(marked)
        return action(text, selection)
    }

    func returnKey(_ text: String, _ selection: NSRange) -> BlockEdits.Edit? {
        BlockEdits.returnKey(in: text, selection: selection)
    }

    func backspace(_ text: String, _ selection: NSRange) -> BlockEdits.Edit? {
        BlockEdits.backspace(in: text, selection: selection)
    }

    func backspaceAtStart(_ text: String, _ selection: NSRange) -> BlockEdits.Edit? {
        BlockEdits.backspaceAtContentStart(in: text, selection: selection)
    }

    func bodyText(_ text: String, _ selection: NSRange) -> BlockEdits.Edit? {
        BlockEdits.turnInto(.bodyText(""), in: text, selection: selection)
    }

    // MARK: Return

    @Test func returnContinuesAList() {
        key(returnKey, "- [ ] Call Jon‸", "- [ ] Call Jon\n- [ ] ‸")
        key(returnKey, "- a‸\n- b", "- a\n- ‸\n- b")
        key(returnKey, "* a‸", "* a\n* ‸")
        key(returnKey, "1. a\n2. b\n3. c‸", "1. a\n2. b\n3. c\n4. ‸")
        key(returnKey, "1. a\n1. b\n1. c‸", "1. a\n1. b\n1. c\n1. ‸")
        key(
            returnKey, "1. a‸\n2. b\n3. c", "1. a\n2. ‸\n3. b\n4. c",
            blocks: ["ol", "  li 1. a", "  li 2.", "  li 3. b", "  li 4. c"])
        key(returnKey, "9) a‸", "9) a\n10) ‸")
        key(returnKey, "  - a‸", "  - a\n  - ‸")
        key(returnKey, "- Plans‸ for Jon", "- Plans\n- ‸ for Jon")
        key(returnKey, "1. ‸text", "1. \n2. ‸text")
        key(returnKey, "> - a‸", "> - a\n> - ‸")
        key(returnKey, "- a‸\r\n- b", "- a\r\n- ‸\r\n- b")
    }

    @Test func returnOnAnEmptyItemEndsTheList() {
        // The spec's "Continue and end a list".
        var text = "- [ ] Call Jon"
        for typed in ["\r", "Email Cameron", "\r", "\r"] {
            let caret = NSRange(location: (text as NSString).length, length: 0)
            if typed == "\r" {
                text = BlockEdits.returnKey(in: text, selection: caret)?.change.text ?? text + "\n"
            } else {
                text += typed
            }
        }
        #expect(text == "- [ ] Call Jon\n- [ ] Email Cameron\n\n")
        #expect(shape(text + "Notes") == ["ul", "  li - [ ] Call Jon", "  li - [ ] Email Cameron", "p Notes"])
        key(returnKey, "- a\n- ‸", "- a\n\n‸")
        key(returnKey, "1. a\n2. ‸\n3. c", "1. a\n\n‸\n\n3. c")
        key(returnKey, "- a\n  - ‸", "- a\n- ‸", blocks: ["ul", "  li - a", "  li -"])
    }

    @Test func splitThenTypeOrRejoin() throws {
        let split = BlockEdits.returnKey(in: "- a\n- \n- c", selection: NSRange(location: 6, length: 0))
        let text = try #require(split).change.text
        #expect(text == "- a\n\n\n\n- c")
        // Typing a word puts a paragraph between two lists.
        let typed = (text as NSString).replacingCharacters(in: NSRange(location: 5, length: 0), with: "Notes")
        #expect(shape(typed) == ["ul", "  li - a", "p Notes", "ul", "  li - c"])
        // Backspace on the still-empty line joins the halves.
        key(backspace, "- a\n\n‸\n\n- c", "- a‸\n- c", blocks: ["ul", "  li - a", "  li - c"])
        key(backspace, "1. a\n\n‸\n\n3. c", "1. a‸\n2. c", blocks: ["ol", "  li 1. a", "  li 2. c"])
        key(backspace, "1. a\n\n‸\n\n1. c", "1. a‸\n1. c")
        key(backspace, "> a\n\n‸\n\n> c", "> a‸\n> c", blocks: ["quote"])
        // Not one list: Backspace deletes one character as today.
        #expect(BlockEdits.backspace(in: "- a\n\n\n\n* c", selection: NSRange(location: 5, length: 0)) == nil)
        #expect(BlockEdits.backspace(in: "- a\n\n\n- c", selection: NSRange(location: 5, length: 0)) == nil)
    }

    @Test func returnInAQuote() {
        // The spec's "Continue and end a quote".
        key(returnKey, "> Ship it‸", "> Ship it\n> ‸")
        key(returnKey, "> Ship it\n> Friday\n> ‸", "> Ship it\n> Friday\n\n‸")
        key(returnKey, "> a\n> ‸\n> c", "> a\n\n‸\n\n> c", blocks: ["quote", "quote"])
        key(returnKey, "> [!tip] Title‸\n> a", "> [!tip] Title\n> ‸\n> a")
        key(returnKey, "> > deep‸", "> > deep\n> > ‸")
        #expect(BlockEdits.returnKey(in: "Plans", selection: NSRange(location: 5, length: 0)) == nil)
        #expect(BlockEdits.returnKey(in: "```\n- item\n```", selection: NSRange(location: 10, length: 0)) == nil)
    }

    // MARK: Tab and Shift-Tab

    @Test func tabIndentsByTheParentsContentOffset() {
        key({ edit(BlockEdits.indent(in: $0, selection: $1)) }, "- a\n- b‸", "- a\n  - b‸")
        key({ edit(BlockEdits.indent(in: $0, selection: $1)) }, "10. a\n11. b‸", "10. a\n    1. b‸")
        key({ edit(BlockEdits.indent(in: $0, selection: $1)) }, "- a\n- b‸\n  - b1", "- a\n  - b‸\n    - b1")
        key({ edit(BlockEdits.indent(in: $0, selection: $1)) }, "1. a\n2. b‸\n3. c", "1. a\n   1. b‸\n2. c")
        #expect(result({ BlockEdits.indent(in: $0, selection: $1) }, "- a‸\n- b") == .refuse)
        #expect(result({ BlockEdits.indent(in: $0, selection: $1) }, "Plans‸") == .notApplicable)
    }

    @Test func shiftTabOutdentsToTheParent() {
        key({ edit(BlockEdits.outdent(in: $0, selection: $1)) }, "- a\n  - b‸", "- a\n- b‸")
        key({ edit(BlockEdits.outdent(in: $0, selection: $1)) }, "- a\n  - b‸\n    - b1", "- a\n- b‸\n  - b1")
        key({ edit(BlockEdits.outdent(in: $0, selection: $1)) }, "1. a\n   1. b‸\n2. c", "1. a\n2. b‸\n3. c")
        key(
            { edit(BlockEdits.outdent(in: $0, selection: $1)) }, "1. a\n   1. x\n   2. y‸\n   3. z\n2. c",
            "1. a\n   1. x\n2. y‸\n   2. z\n3. c")
        #expect(result({ BlockEdits.outdent(in: $0, selection: $1) }, "- a‸") == .refuse)
    }

    func edit(_ result: BlockEdits.KeyResult) -> BlockEdits.Edit? {
        if case .edit(let edit) = result { return edit }
        return nil
    }

    // MARK: Backspace

    @Test func backspaceOnAnEmptyItemInSource() {
        key(backspace, "- [ ] Call Jon\n- [ ] ‸", "- [ ] Call Jon\n\n‸")
        key(backspace, "- a\n  - ‸", "- a\n- ‸")
        #expect(BlockEdits.backspace(in: "- a", selection: NSRange(location: 3, length: 0)) == nil)
        #expect(BlockEdits.backspace(in: "Plans", selection: NSRange(location: 5, length: 0)) == nil)
    }

    @Test func backspaceAtAContentStart() {
        key(
            backspaceAtStart, "- [ ] a\n- [ ] ‸b\n- [ ] c", "- [ ] a\n\n‸b\n\n- [ ] c",
            blocks: ["ul", "  li - [ ] a", "p b", "ul", "  li - [ ] c"])
        key(
            backspaceAtStart, "1. a\n2. ‸b\n3. c", "1. a\n\n‸b\n\n3. c",
            blocks: ["ol", "  li 1. a", "p b", "ol", "  li 3. c"])
        key(backspaceAtStart, "1. ‸a\n2. b\n3. c", "‸a\n\n1. b\n2. c", blocks: ["p a", "ol", "  li 1. b", "  li 2. c"])
        key(backspaceAtStart, "1. ‸a\n1. b\n1. c", "‸a\n\n1. b\n1. c")
        key(
            backspaceAtStart, "- a\n- ‸b\n  - b1\n    - b11\n- c", "- a\n\n‸b\n\n- b1\n  - b11\n- c",
            blocks: ["ul", "  li - a", "p b", "ul", "  li - b1", "    li - b11", "  li - c"])
        key(backspaceAtStart, "- a\n  - ‸b", "- a\n- ‸b")
        key(backspaceAtStart, "Intro\n## ‸Plans", "Intro\n\n‸Plans", blocks: ["p Intro", "p Plans"])
        key(backspaceAtStart, "> ‸a\n> b", "‸a\n\n> b", blocks: ["p a", "quote"])
        key(backspaceAtStart, "> a\n> ‸b", "> a‸b", blocks: ["quote"])
        #expect(BlockEdits.backspaceAtContentStart(in: "- ab", selection: NSRange(location: 3, length: 0)) == nil)
    }

    @Test func bodyTextOnSplitItems() {
        key(bodyText, "1. a\n2. ‸b\n3. c", "1. a\n\n‸b\n\n3. c")
        key(bodyText, "1. ‸a\n2. b\n3. c", "‸a\n\n1. b\n2. c")
    }

    @Test func returnOnEmptyMiddleItemThenBackspace() throws {
        let first = try #require(
            BlockEdits.returnKey(in: "1. a\n2. \n3. c", selection: NSRange(location: 8, length: 0)))
        #expect(first.change.text == "1. a\n\n\n\n3. c")
        let second = try #require(BlockEdits.backspace(in: first.change.text, selection: first.selection))
        #expect(second.change.text == "1. a\n2. c")
        let same = try #require(BlockEdits.returnKey(in: "1. a\n1. \n1. c", selection: NSRange(location: 8, length: 0)))
        let joined = try #require(BlockEdits.backspace(in: same.change.text, selection: same.selection))
        #expect(joined.change.text == "1. a\n1. c")
    }
}
