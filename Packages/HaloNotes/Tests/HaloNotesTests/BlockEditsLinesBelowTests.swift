import Foundation
import Markdown
import Testing

@testable import HaloNotes

/// The lines around a changed block (slice 1 audit 5): a fence always closes, no line below reads as code or as
/// words of the new block, a callout's list keeps no literal markers, and list keys act in tab-indented lists.
@Suite struct BlockEditsLinesBelowTests {
    static func caret(_ note: String, _ word: String) -> NSRange {
        NSRange(location: (note as NSString).range(of: word, options: .backwards).location, length: 0)
    }

    // MARK: Code Block on a two-line heading

    /// Note, selection length from its start, and the text Code Block writes: the fence closes after the last line
    /// that stays, never on the removed underline.
    static let fences: [(note: String, length: Int, after: String)] = [
        ("Plans\n===\nNext\n\nLater", 0, "```\nPlans\n```\nNext\n\nLater"),
        ("Plans\n---\nNext\n\nLater", 0, "```\nPlans\n```\nNext\n\nLater"),
        ("Plans\n===\n\nNext", 0, "```\nPlans\n```\n\nNext"),
        ("Plans\n===", 0, "```\nPlans\n```"),
        ("Plans\n===\n", 0, "```\nPlans\n```\n"),
        ("Plans\n===\n- a\n- b", 0, "```\nPlans\n```\n- a\n- b"),
        ("Plans\r\n===\r\nNext", 0, "```\r\nPlans\r\n```\r\nNext"),
        ("Plans\r\n===", 0, "```\r\nPlans\r\n```"),
        ("Plans\nfor Jon\n===\nNext", 0, "```\nPlans\nfor Jon\n```\nNext"),
        ("A\n===\nB\n---\nNext", 11, "```\nA\nB\n```\nNext"),
    ]

    @Test(arguments: 0..<fences.count) func codeBlockOnATwoLineHeadingCloses(_ index: Int) {
        let (note, length, after) = Self.fences[index]
        let edit = BlockEdits.turnInto(
            .codeBlock(language: ""), in: note, selection: NSRange(location: 0, length: length))
        #expect(edit?.change.text == after, "case \(index)")
        if let edit { expectOnlyChanged(note, edit.change) }
        let code = BlockEditsNestedVerbatimTests.verbatim(edit?.change.text ?? "")
        #expect(code.count == 1 && code.first?.contains("```") == false, "case \(index)")
    }

    // MARK: Lines below in the outer list

    static let leaving: [BlockEdits.Component] = [
        .heading(1), .heading(3), .quote, .callout(type: "tip"), .codeBlock(language: ""),
    ]
    static let staying: [BlockEdits.Component] = [.bodyText(""), .bulletedList, .numberedList, .checklist]

    /// A nested item whose later lines would read as code, or as words of the new block or of a line it moved.
    static let nested: [(note: String, word: String)] = [
        ("- a\n    - b\n    - c", "b"),
        ("- a\n\t- b\n\t- c", "b"),
        ("- [ ] a\n    - [ ] b\n    - [ ] c\n- [ ] d", "b"),
        ("1. a\n    1. b\n    2. c", "b"),
        ("10. a\n    - b\n    - c", "b"),
        ("10. a\n\n    b\n\n    c", "b"),
        ("- a\n  - b\n    - c\n    - d", "c"),
        ("- a\n    - b\nlazy\n    - c", "b"),
        ("- a\n    - b\n\n    - c", "b"),
        ("- a\n  1. b\n  2. c\n     - d\n  3. e", "c"),
    ]

    @Test(arguments: 0..<nested.count) func aNestedItemRefusesKindsThatWouldChangeTheLinesBelow(_ index: Int) {
        let (note, word) = Self.nested[index]
        for text in [note, note.replacingOccurrences(of: "\n", with: "\r\n")] {
            let selection = Self.caret(text, word)
            // The selection itself is fine, so the reason is each kind's own.
            #expect(BlockEdits.turnIntoRefusal(in: text, selection: selection) == nil, "case \(index)")
            let check = BlockEdits.TurnIntoCheck(in: text, selection: selection)
            for kind in Self.leaving {
                #expect(BlockEdits.turnInto(kind, in: text, selection: selection) == nil, "\(kind) in case \(index)")
                #expect(check.refusal(for: kind) == .linesBelow, "\(kind) in case \(index)")
            }
        }
    }

    /// A list kind and Body Text keep the outer list, so they still act there; so does every kind where the lines
    /// below keep their reading.
    @Test func otherKindsAndEvenListsStillAct() {
        for (note, word) in Self.nested {
            for kind in Self.staying {
                let check = BlockEdits.TurnIntoCheck(in: note, selection: Self.caret(note, word))
                #expect(check.refusal(for: kind) == nil, "\(kind) in \(note.debugDescription)")
                #expect(
                    BlockEdits.turnInto(kind, in: note, selection: Self.caret(note, word)) != nil,
                    "\(kind) in \(note.debugDescription)")
            }
        }
        for (note, word) in [
            ("- a\n  - b\n  - c", "b"), ("- a\n    - b\n- c", "b"), ("- a\n    - b\n\nAfter", "b"),
            ("- a\n\t- b", "b"), ("- a\n- b\n    - c", "a"), ("- a\n    - b\n    - c", "c"),
            ("Plans\n2. Next", "Plans"),
            ("Plans\nfor Jon", "Plans"),
        ] {
            for kind in Self.leaving + Self.staying {
                #expect(
                    BlockEdits.turnInto(kind, in: note, selection: Self.caret(note, word)) != nil,
                    "\(kind) in \(note.debugDescription)")
            }
        }
    }

    /// Words indented so deep that only the paragraph above keeps them words: they stay words in a quote.
    @Test func wordsThatWouldBecomeCodeRefuse() {
        let note = "- [ ] task\n      - sub"
        let check = BlockEdits.TurnIntoCheck(in: note, selection: Self.caret(note, "task"))
        #expect(check.refusal(for: .heading(1)) == .linesBelow)
        #expect(check.refusal(for: .codeBlock(language: "")) == .linesBelow)
        #expect(check.refusal(for: .quote) == nil)
    }

    /// Indented code after a paragraph would be words of an item, or lose its fence lines to one.
    @Test func codeBelowANewItemRefuses() {
        for note in ["Plans\n\n    code", "Plans\n\n\t```\n\tx\n\t```"] {
            let check = BlockEdits.TurnIntoCheck(in: note, selection: NSRange(location: 0, length: 0))
            for kind in [BlockEdits.Component.bulletedList, .numberedList, .checklist] {
                #expect(check.refusal(for: kind) == .linesBelow, "\(kind) in \(note.debugDescription)")
            }
            #expect(check.refusal(for: .heading(1)) == nil)
        }
    }

    /// The changed lines never turn into code: a line under an item in a quote sits where, out of the quote, it would.
    @Test func aDeepLineInAQuoteRefuses() {
        let note = "> 10. a\n>\n>     b"
        let check = BlockEdits.TurnIntoCheck(in: note, selection: Self.caret(note, "b"))
        #expect(check.refusal(for: .bodyText("")) == .innerItem)
        #expect(check.refusal(for: .bulletedList) == .innerItem)
        // Behind a tab the line looks two columns deep in the quote, and is four deep out of it.
        for note in ["> - a\n> \t- b", "> [!note] T\n> - a\n> \t- b", "> 1. a\n>\n> \tb"] {
            let check = BlockEdits.TurnIntoCheck(in: note, selection: Self.caret(note, "b"))
            for kind in [BlockEdits.Component.bodyText(""), .quote] {
                #expect(check.refusal(for: kind) != nil, "\(kind) in \(note.debugDescription)")
                #expect(BlockEdits.turnInto(kind, in: note, selection: Self.caret(note, "b")) == nil)
            }
        }
        // A tab that ends where the quote's content starts makes nothing deep.
        let plain = ">\tb"
        #expect(BlockEdits.turnInto(.bodyText(""), in: plain, selection: Self.caret(plain, "b"))?.change.text == "b")
        // Lines in a fence are code already, so its words may stay indented.
        let fence = "```\na\n    b\n```"
        #expect(
            BlockEdits.turnInto(.bodyText(""), in: fence, selection: Self.caret(fence, "a"))?.change.text
                == "a\n    b")
    }

    /// What a word in an ordinary note reads as: code or not, a marker left in the words of its line, and the words
    /// that share its paragraph or heading.
    struct Reading {
        var isCode: Bool
        var hasMarker: Bool
        var neighbors: Set<String>
    }

    static func readings(_ text: String) -> [String: Reading] {
        var result: [String: Reading] = [:]
        func words(_ line: String) -> [String] {
            line.split { !$0.isLetter && !$0.isNumber }.map(String.init).filter { $0.count == 2 && $0.first == "w" }
        }
        func walk(_ markup: Markup) {
            if let code = markup as? CodeBlock {
                for word in words(code.code) { result[word] = Reading(isCode: true, hasMarker: false, neighbors: []) }
            } else if markup is Paragraph || markup is Heading {
                let lines = markup.children.reduce(into: "") { text, inline in
                    text += (inline as? any InlineMarkup).map { $0 is SoftBreak ? "\n" : $0.plainText } ?? ""
                }
                for line in lines.components(separatedBy: "\n") {
                    let marker = line.range(of: #"^\s*([-*+]|[0-9]+[.)]|>|#+) "#, options: .regularExpression) != nil
                    for word in words(line) {
                        result[word] = Reading(isCode: false, hasMarker: marker, neighbors: Set(words(lines)))
                    }
                }
            } else {
                for child in markup.children { walk(child) }
            }
        }
        walk(Document(parsing: text))
        return result
    }

    /// Ordinary outlines, no code and no HTML: every caret line and every range of up to four lines, every kind. No
    /// edit makes a word code, leaves a marker in it, or joins a line below to words it did not share a block with.
    @Test func ordinaryOutlinesKeepTheirReading() {
        let notes = [
            "- w1\n- w2\n- w3", "1. w1\n2. w2\n3. w3", "- w1\n  - w2\n  - w3\n- w4",
            "- w1\n  - w2\n    - w3\n    - w4\n  - w5\n- w6", "1. w1\n   1. w2\n   2. w3\n2. w4",
            "- [ ] w1\n  - [ ] w2\n    - [ ] w3\n    - [ ] w4\n- [ ] w5", "- w1\n\n  w2\n\n  w3\n- w4",
            "10. w1\n    - w2\n    - w3\n11. w4", "- w1\n    - w2\n    - w3\n- w4", "w0\n- w1\n- w2\nw3",
            "> w1\n> w2\n>\n> w3\n\nw4", "> [!note] w1\n> w2\n> - w3\n> - w4\n\nw5", "# w1\nw2\n## w3\nw4",
            "- w1\n  > w2\n  > w3\n- w4", "- w1\n  ## w2\n  w3\n- w4", "w1\n===\nw2\n---\nw3",
            "- w1\n\t- w2\n\t- w3\n- w4",
            "- w1\n  1. w2\n  2. w3\n     - w4\n     - w5\n  3. w6\n- w7", "- w1\n    - w2\nw3\n    - w4",
            "> 10. w1\n>\n>     w2\n>\n>     w3\n\nw4", "> [!tip] w1\n> ## w2\n> w3\n> 1. w4\n> 2. w5",
            "- w1\n> [!note] w2\n> > w3\n\n- w4", "- w1\nw2\n2. w3",
        ]
        var failures: [String] = []
        var acted = 0
        for note in notes {
            let before = Self.readings(note)
            var lines: [NSRange] = []
            var start = 0
            for line in note.components(separatedBy: "\n") {
                lines.append(NSRange(location: start, length: line.utf16.count))
                start += line.utf16.count + 1
            }
            for first in lines.indices {
                for last in first..<min(lines.count, first + 4) {
                    let range = NSRange(
                        location: lines[first].location, length: NSMaxRange(lines[last]) - lines[first].location)
                    let selection = first == last ? NSRange(location: NSMaxRange(range), length: 0) : range
                    let touched = (note as NSString).substring(with: range)
                    let check = BlockEdits.TurnIntoCheck(in: note, selection: selection)
                    for kind in Self.leaving + Self.staying {
                        guard let edit = BlockEdits.turnInto(kind, in: note, selection: selection) else { continue }
                        acted += 1
                        let after = Self.readings(edit.change.text)
                        let isCode = if case .codeBlock = kind { true } else { false }
                        let wrong = before.filter { word, was in
                            guard let now = after[word] else { return true }
                            let shared = was.neighbors.contains { touched.contains($0) }
                            if isCode, now.isCode { return false }  // Counted below: one block, its fence closed.
                            return now.isCode || (now.hasMarker && !was.hasMarker)
                                || (!shared && !now.neighbors.isSubset(of: was.neighbors))
                        }
                        let code = BlockEditsNestedVerbatimTests.verbatim(edit.change.text)
                        let oneBlock = !isCode || (code.count == 1 && !code[0].contains("```"))
                        if !wrong.isEmpty || !oneBlock || check.refusal(for: kind) != nil {
                            failures.append(
                                "\(kind) at \(selection) in \(note.debugDescription): \(edit.change.text.debugDescription)"
                            )
                        }
                    }
                }
            }
        }
        #expect(acted > 1500)
        #expect(failures.isEmpty, "\(failures.count): \(failures.prefix(10))")
    }

    // MARK: Lines beside the change

    @Test func neighborsKeepBlocksOfTheirOwn() {
        for (note, length, kind, after) in [
            // Words at an outer item's indent are not words of the new item.
            ("- a\n  ## b\n  c", 0, BlockEdits.Component.bulletedList, "- a\n  - b\n\n  c"),
            ("- a\n  ## b\n  c", 0, .numberedList, "- a\n  1. b\n\n  c"),
            // Each heading becomes a paragraph of its own.
            ("A\n===\nb\n---\nNext", 11, .bodyText(""), "A\n\nb\n\nNext"),
            ("# A\n# b", 7, .bodyText(""), "A\n\nb"),
            ("A\n===\nb\n---", 11, .quote, "> A\n>\n> b"),
            ("a\n# b", 5, .callout(type: "tip"), "> [!tip]\n> a\n>\n> b"),
            // A quote or callout right above a callout does not take its head in.
            ("b\n> [!note] c", 0, .quote, "> b\n\n> [!note] c"),
            // An item that nests under a line made an item with it starts at 1.
            ("b\n   - c", 8, .numberedList, "1. b\n   1. c"),
        ] {
            let selection = length > 0 ? NSRange(location: 0, length: length) : Self.caret(note, "b")
            let edit = BlockEdits.turnInto(kind, in: note, selection: selection)
            #expect(edit?.change.text == after, "\(kind) in \(note.debugDescription)")
            if let edit { expectOnlyChanged(note, edit.change) }
        }
    }

    /// The guards of `turnIntoRefusal` the slice 1 mutants showed untested.
    @Test func refusalsForLinesInAndBelowTheSelection() {
        // A line indented with a tab inside the selection, with nothing below it.
        let tabbed = "- a\n\t- b"
        #expect(BlockEdits.turnIntoRefusal(in: tabbed, selection: NSRange(location: 0, length: 8)) == .unevenIndent)
        // Code with fewer spaces than the item's content: it stays in the outer item, so it would not move evenly.
        let short = "- a\n  - b\n\n   ```\n   x\n   ```"
        #expect(BlockEdits.turnIntoRefusal(in: short, selection: Self.caret(short, "b")) == .nestedCode)
        // A fence ends the item above it, so a line below the fence sits in none.
        let fence = "- a\n```\nx\n```\n\n\tcode"
        let through = NSRange(location: 0, length: 13)
        #expect(BlockEdits.turnIntoRefusal(in: fence, selection: through) == nil)
        #expect(BlockEdits.turnInto(.heading(1), in: fence, selection: through)?.change.text == "# a\n# x\n\n\tcode")
    }

    /// Checklist puts a box after the bullet and moves no line, so lines nested with tabs, code and raw HTML under the
    /// item keep it on, as in 0.0.2.
    @Test func checklistActsOverLinesItDoesNotMove() {
        for (note, word, after) in [
            ("- a\n\t- b\n\t\t- c", "a", "- [ ] a\n\t- b\n\t\t- c"),
            ("- a\n\t- b\n\t\t- c", "b", "- a\n\t- [ ] b\n\t\t- c"),
            ("- a\n\n\t\tcode", "a", "- [ ] a\n\n\t\tcode"),
            ("- a\n\n\t```\n\tx\n\t```", "a", "- [ ] a\n\n\t```\n\tx\n\t```"),
            ("- a\n\n  ```\n  x\n\nNext", "a", "- [ ] a\n\n  ```\n  x\n\nNext"),
            ("- a\n\n  <div>\n  x\n  </div>\nNext", "a", "- [ ] a\n\n  <div>\n  x\n  </div>\nNext"),
        ] {
            let selection = Self.caret(note, word)
            let edit = BlockEdits.turnInto(.checklist, in: note, selection: selection)
            #expect(edit?.change.text == after)
            #expect(BlockEdits.TurnIntoCheck(in: note, selection: selection).refusal(for: .checklist) == nil)
            let code = BlockEditsNestedVerbatimTests.verbatim(note)
            #expect(BlockEditsNestedVerbatimTests.verbatim(edit?.change.text ?? "") == code)
        }
        // Not on code or raw HTML of the bullet's own line.
        for (note, reason) in [
            ("- ```\n  a\n  ```", BlockEdits.TurnIntoRefusal.nestedCode), ("- <div>\n  a\n  </div>", .html),
            ("-     a", .nestedCode),
        ] {
            let check = BlockEdits.TurnIntoCheck(in: note, selection: NSRange(location: 2, length: 0))
            #expect(check.refusal(for: .checklist) == reason, "\(note.debugDescription)")
        }
        // Taking the box off, or a number's wider marker, would move the lines.
        for (note, kind) in [
            ("- [ ] a\n\t- b", BlockEdits.Component.checklist), ("1. a\n\t- b", .checklist),
            ("- a\n\t- b", .numberedList),
            ("-\ta\n\t- b", .checklist),
        ] {
            let check = BlockEdits.TurnIntoCheck(in: note, selection: Self.caret(note, "a"))
            #expect(check.refusal(for: kind) == .unevenIndent, "\(kind) in \(note.debugDescription)")
        }
    }

    // MARK: A callout that holds a list

    @Test func aCalloutsListBecomesTheKind() {
        let note = "> [!note]\n> - a\n> - b"
        let head = NSRange(location: 0, length: 0)
        for (kind, after) in [
            (BlockEdits.Component.bodyText(""), "- a\n- b"), (.checklist, "- [ ] a\n- [ ] b"),
            (.heading(1), "# a\n# b"), (.numberedList, "1. a\n2. b"), (.bulletedList, "- a\n- b"),
            (.codeBlock(language: ""), "```\n- a\n- b\n```"), (.quote, "> - a\n> - b"),
            (.callout(type: "tip"), "> [!tip]\n> - a\n> - b"),
        ] {
            let edit = BlockEdits.turnInto(kind, in: note, selection: head)
            #expect(edit?.change.text == after, "\(kind)")
            if let edit { expectOnlyChanged(note, edit.change) }
        }
        // The words keep their provenance: only markers and line breaks around them are replaced.
        let checklist = BlockEdits.turnInto(.checklist, in: note, selection: head)
        for word in ["a", "b"] {
            let at = (note as NSString).range(of: word, options: .backwards)
            #expect(
                checklist?.change.replacements.contains { NSIntersectionRange($0.original, at).length > 0 } == false)
        }
    }

    /// Another kind on a callout, or on quote lines that hold blocks, is that kind on what Body Text gives.
    @Test func aQuotesBlocksBecomeTheKind() {
        for (note, word, kind, after) in [
            ("> [!tip] T\n> ## H\n> c", "T", BlockEdits.Component.checklist, "- [ ] T\n\n- [ ] H\n- [ ] c"),
            ("> [!tip] T\n> - [ ] a\n\nAfter", "T", .checklist, "- [ ] T\n\n- [ ] a\n\nAfter"),
            ("> [!note]\n> A\n> ===\n> c", "[", .heading(2), "## A\n## c"),
            ("> [!note]\r\n> 1. a\r\n> 2. b\r\n\r\nAfter", "[", .bulletedList, "- a\r\n- b\r\n\r\nAfter"),
            ("Intro\n> - a\n> - b", "a", .heading(1), "Intro\n\n# a\n\n> - b"),
            ("> > a", "a", .heading(1), "# a"),
            ("> a\n> b", "a", .heading(1), "# a\n> b"),
            ("> [!note]\n> a", "[", .quote, "> a"),
            // Code Block keeps the lines of a quote as they are written.
            ("> - a\n> - b", "a", .codeBlock(language: ""), "```\n> - a\n```\n> - b"),
        ] {
            let edit = BlockEdits.turnInto(kind, in: note, selection: Self.caret(note, word))
            #expect(edit?.change.text == after, "\(kind) in \(note.debugDescription)")
            if let edit { expectOnlyChanged(note, edit.change) }
        }
        // A table inside is a table once it is body text, and Turn Into is off in a table.
        let table = "> [!note]\n> | a |\n> | - |\n> | b |"
        let check = BlockEdits.TurnIntoCheck(in: table, selection: NSRange(location: 0, length: 0))
        #expect(check.refusal(for: .checklist) == .table)
        #expect(check.refusal(for: .bodyText("")) == nil)
    }

    // MARK: List keys with tabs

    /// Note with its caret, the key, and the note after it.
    static let keys: [(note: String, key: String, after: String)] = [
        ("- a\n\t- b‸", "shift-tab", "- a\n- b‸"),
        ("- a\n\t- b\n\t- c‸", "tab", "- a\n\t- b\n      - c‸"),
        ("- a\n\t- b‸\n\t\t- c", "shift-tab", "- a\n- b‸\n\t- c"),
        ("1. a\n\t1. b‸\n\t2. c\n2. d", "shift-tab", "1. a\n2. b‸\n\t1. c\n3. d"),
        ("- a\n\t- ‸", "return", "- a\n- ‸"),
        ("- a\n\t- [ ] ‸", "backspace", "- a\n- [ ] ‸"),
        ("-\ta\n-\tb‸", "tab", "-\ta\n    -\tb‸"),
        // Whole leading tabs go and the rest stay, so code under the item keeps its own tabs.
        ("- a\n\t- b‸\n\n\t\t```\n\t\t\tx\n\t\t```", "shift-tab", "- a\n- b‸\n\n\t```\n\t\tx\n\t```"),
        ("- a\n  \t- b‸", "shift-tab", "- a\n- b‸"),
        ("- a\r\n\t- b‸\r\n\t- c", "shift-tab", "- a\r\n- b‸\r\n\t- c"),
    ]

    @Test(arguments: 0..<keys.count) func listKeysActInTabIndentedLists(_ index: Int) {
        let (marked, key, after) = Self.keys[index]
        let (note, selection) = Marked.parse(marked)
        var edit: BlockEdits.Edit?
        switch key {
        case "tab": if case .edit(let made) = BlockEdits.indent(in: note, selection: selection) { edit = made }
        case "shift-tab": if case .edit(let made) = BlockEdits.outdent(in: note, selection: selection) { edit = made }
        case "return": edit = BlockEdits.returnKey(in: note, selection: selection)
        default: edit = BlockEdits.backspace(in: note, selection: selection)
        }
        #expect(edit.map { Marked.show($0.change.text, $0.selection) } == after, "case \(index)")
        if let edit { expectOnlyChanged(note, edit.change) }
    }

    /// The outline moves by one level, up or down, and nothing else about it changes.
    @Test func tabAndShiftTabMoveOneLevel() {
        for note in [
            "- a\n\t- b\n\t- c", "- a\n  - b\n  - c", "1. a\n\t1. b\n\t2. c\n2. d", "- [ ] a\n\t- [ ] b\n\t- [ ] c",
        ] {
            let text = note as NSString
            func depth(_ word: String, _ text: String) -> Int? {
                HaloMarkdown.parse(text).blocks.last {
                    if case .listItem = $0.kind { return (text as NSString).substring(with: $0.range).contains(word) }
                    return false
                }?.depth
            }
            let caret = NSRange(location: text.range(of: "c").location, length: 0)
            guard case .edit(let down) = BlockEdits.indent(in: note, selection: caret),
                case .edit(let up) = BlockEdits.outdent(in: note, selection: caret)
            else {
                Issue.record("a key refused \(note.debugDescription)")
                continue
            }
            #expect(depth("c", note) == 2 && depth("c", down.change.text) == 3 && depth("c", up.change.text) == 1)
        }
    }

    /// Code under an item whose tabs would run to other stops: the key beeps and nothing changes, numbers included.
    @Test func aKeyThatWouldChangeCodeRefuses() {
        let note = "1. a\n2. b\n\n\t```\n\t\tx\n\t```\n3. c"
        let selection = Self.caret(note, "b")
        #expect(BlockEdits.indent(in: note, selection: selection) == .refuse)
        // Code under the item's own spaces keeps its tabs and moves whole, there and back.
        let nested = "- a\n- b\n\n  ```\n  \tx\n  ```"
        let after = "- a\n  - b\n\n    ```\n    \tx\n    ```"
        guard case .edit(let down) = BlockEdits.indent(in: nested, selection: Self.caret(nested, "b")),
            case .edit(let back) = BlockEdits.outdent(in: after, selection: Self.caret(after, "b"))
        else {
            Issue.record("a key refused")
            return
        }
        #expect(down.change.text == after)
        #expect(back.change.text == nested)
        #expect(BlockEditsNestedVerbatimTests.verbatim(after) == ["code:\tx\n"])
    }

    // MARK: Two changes as one

    /// `followed(by:)` gives the second change's text from the original, and keeps what both kept.
    @Test func changesCompose() {
        let original = "> - a\n> - b"
        let first = TextChange.applying(
            [(NSRange(location: 0, length: 2), ""), (NSRange(location: 6, length: 2), "")], to: original)
        let second = TextChange.applying(
            [(NSRange(location: 1, length: 0), "x"), (NSRange(location: 6, length: 1), "")], to: first.text)
        let both = first.followed(by: second, original: original)
        #expect(both.text == second.text)
        expectOnlyChanged(original, both)
        #expect(
            both.replacements.map(\.original) == [
                NSRange(location: 0, length: 2), NSRange(location: 3, length: 0), NSRange(location: 6, length: 2),
                NSRange(location: 10, length: 1),
            ])
        let nothing = TextChange(text: original, replacements: [])
        #expect(nothing.followed(by: first, original: original) == first)
        #expect(first.followed(by: TextChange(text: first.text, replacements: []), original: original) == first)
    }
}
