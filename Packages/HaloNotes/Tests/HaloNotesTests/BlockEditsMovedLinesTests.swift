import Foundation
import Markdown
import Testing

@testable import HaloNotes

/// The lines a kind change moves (run audit round 4 B1 to B3 and N1, product audit 4): an item whose marker
/// changes width takes its nested lines with it, and Turn Into refuses wherever those lines cannot move evenly.
@Suite struct BlockEditsMovedLinesTests {
    static let components: [BlockEdits.Component] = [
        .bodyText(""), .heading(1), .heading(2), .heading(3), .bulletedList, .numberedList, .checklist, .quote,
        .callout(type: "tip"), .codeBlock(language: ""),
    ]

    /// Note, caret, kind, and what Turn Into wrongly wrote there before the fix (run audit round 4).
    static let escapes: [(note: String, caret: Int, kind: BlockEdits.Component, wrong: String)] = [
        // B1: a tab right after the item's content offset changes width when the line moves out by the offset.
        ("- a\n\n  \t<div>\n  \tx\n  \t</div>", 0, .bodyText(""), "a\n\n\n\t<div>\n\tx\n\t</div>"),
        ("1. a\n   \t```\n   \tz\n   \t```", 0, .heading(1), "# a\n\t```\n\tz\n\t```"),
        ("- a\n  \t```\n  \tz\n  \t```", 0, .bodyText(""), "a\n\t```\n\tz\n\t```"),
        ("1. > [!note]\n   > \t```\n   > \tz\n   > \t```", 0, .heading(1), "# > [!note]\n> \t```\n> \tz\n> \t```"),
        // B2: a list item inside a quote or callout leaves its list; its nested lines never move out.
        ("> - item\n>\n>       code", 0, .heading(1), "# - item\n>\n>       code"),
        ("> [!note]\n> - a\n>\n>       code", 10, .bodyText(""), "> [!note]\n\n- a\n\n>\n>       code"),
        (
            "> > - item\n> >\n> > \t<div>\n> > \tinside\n> > \t</div>", 0, .heading(1),
            "# > - item\n> >\n> > \t<div>\n> > \tinside\n> > \t</div>"
        ),
        // B3: top-level raw HTML right after an indented code block was read as code by the scanner.
        ("    code\n<div>\nx\n</div>", 9, .heading(1), "    code\n# <div>\nx\n</div>"),
        ("    code\n<!-- c\n\nd -->", 9, .quote, "    code\n> <!-- c\n\nd -->"),
    ]

    @Test(arguments: 0..<escapes.count) func refusesWhereLinesCannotMove(_ index: Int) {
        let (note, caret, kind, wrong) = Self.escapes[index]
        let selection = NSRange(location: caret, length: 0)
        #expect(BlockEdits.turnInto(kind, in: note, selection: selection)?.change.text != wrong, "case \(index)")
        #expect(BlockEdits.turnIntoRefusal(in: note, selection: selection) != nil, "case \(index) gives no reason")
        // A box after a bullet moves none of the lines under it (`checklistActsOverLinesItDoesNotMove`).
        for component in Self.components where component != .checklist || !note.hasPrefix("- a") {
            #expect(
                BlockEdits.turnInto(component, in: note, selection: selection) == nil, "\(component) in case \(index)")
        }
    }

    /// The reason each refusal gives, so the help names the right one.
    @Test func reasonsNameTheLineThatCannotMove() {
        let cases: [(String, Int, BlockEdits.TurnIntoRefusal)] = [
            // A tab after the item's content offset, with no code or HTML on the moved lines.
            ("- a\n  \tmore", 0, .unevenIndent),
            ("1. a\n   \tmore", 0, .unevenIndent),
            // A list item inside a quote or a callout with lines nested in it.
            ("> - item\n>\n>       more", 0, .innerItem),
            ("> [!note]\n> - a\n>\n>       more", 10, .innerItem),
            // A lazy line under the item's words does not end the item.
            ("> - item\n> lazy\n>\n>       more", 0, .innerItem),
            // An item after another item's marker on one line, and after an item's quote.
            ("- - a\n\n        code", 0, .innerItem),
            ("- > - item\n  >\n  >       code", 0, .innerItem),
            // A tab after a nested item's marker sets where that item's own lines sit.
            ("- a\n  -\tb\n\n      more", 2, .unevenIndent),
            // Indented code at the top level is rewritten line by line, so it refuses as nested code does.
            ("    one\n    two\n    three", 9, .nestedCode),
            ("Intro\n\n    code", 10, .nestedCode),
            // The line scanner reads these lines as something else, so only the parser's reading refuses them: a
            // list and a second HTML block straight after an HTML block, and indented code straight after a quote.
            ("<style>\np{}\n</style>\n- ```\n  x\n\n  y\n  ```\nAfter", 34, .nestedCode),
            ("<textarea>\nt\n\nu\n</textarea>\n<?php\ne\n\nf\n?>", 37, .html),
            ("> # Head\n    code", 13, .nestedCode),
            // Blocks that only their item closes would take in the lines after them once they leave it, and code
            // under a line that ends its item would keep the item's indent.
            ("- a\n\n  ```\n  x\n\nAfter", 2, .nestedCode),
            ("- a\n\n  <div>\n  x\n  </div>\nAfter", 2, .html),
            ("- [ ] a\n      ```\n      x\n\n      y\n      ```", 6, .nestedCode),
            ("- a\n  more\n\n      code", 6, .nestedCode),
        ]
        for (note, caret, reason) in cases {
            let selection = NSRange(location: caret, length: 0)
            #expect(BlockEdits.turnIntoRefusal(in: note, selection: selection) == reason, "\(note.debugDescription)")
            // A box after a bullet moves no line, so what is under the item does not stop Checklist.
            let boxes = note.hasPrefix("- a") && caret < 4
            for component in Self.components where !(boxes && component == .checklist) {
                #expect(
                    BlockEdits.turnInto(component, in: note, selection: selection) == nil,
                    "\(component) in \(note.debugDescription)")
            }
        }
    }

    /// A quoted list item with nothing nested in it, and a plain tab-indented note, still act.
    @Test func linesThatMoveEvenlyStillAct() {
        let notes = [
            "> - a\n> - b\n\nAfter", "> [!note]\n> - a\n> - b", "- a\n- b\n\nAfter", "- a\twith a tab", "- - a\n- b",
            "- a\n  -\tb",
            "```\n- a\n```\n\n\tcode", "- a\n\n  ```\n  x\n  ```\n- b", "- a\n\n  <div>\n  x\n  </div>\n\nAfter",
        ]
        for note in notes {
            let caret = NSRange(location: (note as NSString).range(of: "a").location, length: 0)
            #expect(BlockEdits.turnIntoRefusal(in: note, selection: caret) == nil, "\(note.debugDescription)")
            #expect(BlockEdits.turnInto(.heading(1), in: note, selection: caret) != nil, "\(note.debugDescription)")
        }
    }

    /// Every kind at every line of blocks nested in quotes, callouts and items, two deep: an edit Turn Into makes
    /// keeps all code and raw HTML outside the lines it changes, as swift-markdown reads it.
    @Test func editsAtEveryLineKeepCodeAndHTML() {
        func nested(_ body: String) -> [String] {
            let lines = body.components(separatedBy: "\n")
            func under(_ head: String, _ pad: String) -> String {
                head + lines.map { $0.isEmpty ? "" : pad + $0 }.joined(separator: "\n")
            }
            let quoted = lines.map { $0.isEmpty ? ">" : "> " + $0 }.joined(separator: "\n")
            return [
                quoted, "> [!note]\n" + quoted, under("- a\n\n", "  "), under("10. a\n\n", "    "),
                under("-\ta\n\n", "    "), under("-\n", "  "), under("- a\nlazy\n\n", "  "),
                under("- [ ] a\n", "      "),
                "- " + under("", "  ").dropFirst(2),
            ]
        }
        let leaves = [
            "```\nx\n\ny\n```", "```\nopen", "    code", "<div>\nx\n</div>", "<pre>\nx\n\ny\n</pre>", "b\nc",
        ]
        var failures: [String] = []
        for note in leaves.flatMap(nested).flatMap({ [$0] + nested($0) }).map({ $0 + "\n\nAfter" }) {
            var start = 0
            for line in note.components(separatedBy: "\n") {
                let selection = NSRange(location: start, length: 0)
                start += line.utf16.count + 1
                let before = BlockEditsNestedVerbatimTests.verbatim(note)
                for component in Self.components {
                    guard let edit = BlockEdits.turnInto(component, in: note, selection: selection) else { continue }
                    if !BlockEditsNestedVerbatimTests.keeps(before, in: edit.change.text) {
                        failures.append("\(component) at \(selection.location) in \(note.debugDescription)")
                    }
                }
            }
        }
        #expect(failures.isEmpty, "\(failures.count): \(failures.prefix(10))")
    }

    /// Markup names and the text of code and raw HTML, by depth: the shape a reader gives the note.
    static func outline(_ text: String) -> [String] {
        var lines: [String] = []
        func walk(_ markup: Markup, depth: Int) {
            var label = String(repeating: " ", count: depth * 2) + String(describing: type(of: markup))
            if let code = markup as? CodeBlock { label += " " + code.code.debugDescription }
            if let html = markup as? HTMLBlock { label += " " + html.rawHTML.debugDescription }
            if let words = markup as? Markdown.Text { label += " " + words.string.debugDescription }
            lines.append(label)
            for child in markup.children { walk(child, depth: depth + 1) }
        }
        for child in Document(parsing: text).children { walk(child, depth: 0) }
        return lines
    }

    /// Note, selection, kind, the text Turn Into writes, and how the result reads: a wider or narrower marker takes
    /// the item's nested lines with it, so the outline and the nested code keep their shape (product audit 4).
    static let widths:
        [(note: String, selection: NSRange, kind: BlockEdits.Component, after: String, keepsShape: Bool)] = [
            ("- a\n  - b\n\nAfter", NSRange(location: 2, length: 0), .numberedList, "1. a\n   - b\n\nAfter", true),
            ("- a\n  - b\n\nAfter", NSRange(location: 2, length: 7), .numberedList, "1. a\n   1. b\n\nAfter", true),
            (
                "- a\n\n  more\n\nAfter", NSRange(location: 2, length: 0), .numberedList, "1. a\n\n   more\n\nAfter",
                true
            ),
            (
                "- a\n\n  ```\n  x\n  ```\n\nAfter", NSRange(location: 2, length: 0), .numberedList,
                "1. a\n\n   ```\n   x\n   ```\n\nAfter", true
            ),
            (
                "- a\n\n      code\n\nAfter", NSRange(location: 2, length: 0), .numberedList,
                "1. a\n\n       code\n\nAfter", true
            ),
            (
                "- [ ] a\n\n      ```\n      x\n      ```", NSRange(location: 6, length: 0), .numberedList,
                "1. a\n\n       ```\n       x\n       ```", true
            ),
            (
                "- a\n  - b\n\n    ```\n    x\n    ```", NSRange(location: 2, length: 7), .numberedList,
                "1. a\n   1. b\n\n      ```\n      x\n      ```", true
            ),
            // The offset is counted in columns: a tab after the marker runs to its stop, and an item with nothing
            // after its marker nests one column after it.
            (
                "-\ta\n\n        code", NSRange(location: 2, length: 0), .numberedList, "1. a\n\n       code", true
            ),
            (
                "1.\ta\n\n        code", NSRange(location: 3, length: 0), .bulletedList, "- a\n\n      code", true
            ),
            (
                "-\n  a\n\n      code", NSRange(location: 0, length: 0), .numberedList, "1. \n   a\n\n       code", true
            ),
            // A lazy line does not end the item, and lines of an outer item in the selection move with that item.
            (
                "- a\nlazy\n\n  more", NSRange(location: 2, length: 0), .numberedList, "1. a\nlazy\n\n   more", true
            ),
            (
                "- a\n  - b\n\n  more", NSRange(location: 2, length: 7), .numberedList, "1. a\n   1. b\n\n   more",
                true
            ),
            // A nested item starts its own numbers, whatever number the item above it has.
            ("1. a\n   - b", NSRange(location: 8, length: 0), .numberedList, "1. a\n   1. b", true),
            // An item later on the same line holds the lines under its own content.
            ("- -\ta\n      - b", NSRange(location: 14, length: 0), .numberedList, "- -\ta\n      1. b", true),
            // Narrowing moves them back, and a checklist's box leaves the content offset where it was.
            ("1. a\n   - b\n\nAfter", NSRange(location: 3, length: 0), .bulletedList, "- a\n  - b\n\nAfter", true),
            ("- a\n  - b\n\nAfter", NSRange(location: 2, length: 0), .checklist, "- [ ] a\n  - b\n\nAfter", true),
            (
                "9. a\n10. b\n    - c\n\nAfter", NSRange(location: 8, length: 0), .bulletedList,
                "9. a\n- b\n  - c\n\nAfter", false
            ),
        ]

    @Test(arguments: 0..<widths.count) func aWiderMarkerTakesItsNestedLines(_ index: Int) {
        let (note, selection, kind, after, keepsShape) = Self.widths[index]
        let edit = BlockEdits.turnInto(kind, in: note, selection: selection)
        #expect(edit?.change.text == after, "case \(index)")
        // The outline keeps its shape: only the list kinds in it change.
        func shape(_ text: String) -> [String] {
            Self.outline(text).map {
                $0.replacingOccurrences(of: "OrderedList", with: "List")
                    .replacingOccurrences(of: "UnorderedList", with: "List")
            }
        }
        // An item that leaves its list starts a list of its own, so only the rest keeps its shape.
        if keepsShape { #expect(shape(edit?.change.text ?? "") == shape(note), "case \(index)") }
    }

    /// Note, a word on the changed line, kind, the text Turn Into writes, and how it reads.
    static let leaving: [(note: String, word: String, kind: BlockEdits.Component, after: String, reads: [String])] = [
        // A nested item's lines move one level out, so its children lead the rest of the list it was in.
        (
            "- a\n  - b\n    - b1\n  - c", "b", .bodyText(""), "- a\n\n  b\n\n  - b1\n  - c",
            [
                "UnorderedList", "  ListItem", "    Paragraph", "      Text \"a\"", "    Paragraph",
                "      Text \"b\"", "    UnorderedList", "      ListItem", "        Paragraph",
                "          Text \"b1\"", "      ListItem", "        Paragraph", "          Text \"c\"",
            ]
        ),
        (
            "- a\n  - b\n\n        code", "b", .bodyText(""), "- a\n\n  b\n\n      code",
            [
                "UnorderedList", "  ListItem", "    Paragraph", "      Text \"a\"", "    Paragraph",
                "      Text \"b\"", "    CodeBlock \"code\\n\"",
            ]
        ),
        // Under an empty item the words are its first paragraph, with no blank line that would end it.
        (
            "-\n  - a\n\n    more", "a", .bodyText(""), "-\n  a\n\n  more",
            [
                "UnorderedList", "  ListItem", "    Paragraph", "      Text \"a\"", "    Paragraph",
                "      Text \"more\"",
            ]
        ),
        // An item whose content is code nests one column after its marker, so words after the code stay in it.
        (
            "-      code\n\n  - b\n\n    more", "b", .bodyText(""), "-      code\n\n  b\n\n  more",
            [
                "UnorderedList", "  ListItem", "    CodeBlock \" code\\n\"", "    Paragraph", "      Text \"b\"",
                "    Paragraph", "      Text \"more\"",
            ]
        ),
        // A line that looks like an item inside a fence holds nothing below the fence.
        (
            "```\n- a\n```\n  more", "a", .heading(1), "# a\n  more",
            ["Heading", "  Text \"a\"", "Paragraph", "  Text \"more\""]
        ),
        // A top-level item's lines go to the note's edge, whatever its own indent, with no second blank line.
        (
            "  - a\n\n        code", "a", .bodyText(""), "  a\n\n    code",
            ["Paragraph", "  Text \"a\"", "CodeBlock \"code\\n\""]
        ),
        (
            "- a\n\n  more", "a", .bodyText(""), "a\n\nmore",
            ["Paragraph", "  Text \"a\"", "Paragraph", "  Text \"more\""]
        ),
        // Words that only continue the paragraph would read as code under a heading or a fence: they go along.
        (
            "10. a\n\n    b\n    c\n\nAfter", "b", .heading(1), "10. a\n\n# b c\n\nAfter",
            [
                "OrderedList", "  ListItem", "    Paragraph", "      Text \"a\"", "Heading", "  Text \"b c\"",
                "Paragraph", "  Text \"After\"",
            ]
        ),
        ("- a\n      more", "a", .heading(2), "## a more", ["Heading", "  Text \"a more\""]),
        (
            "- a\n      more", "a", .codeBlock(language: ""), "```\n- a\n      more\n```",
            ["CodeBlock \"- a\\n      more\\n\""]
        ),
        // A line indented too deep to start a block takes the indent of the item around it.
        (
            "- a\n      more", "more", .bulletedList, "- a\n  - more",
            [
                "UnorderedList", "  ListItem", "    Paragraph", "      Text \"a\"", "    UnorderedList",
                "      ListItem", "        Paragraph", "          Text \"more\"",
            ]
        ),
        (
            "- a\n      more", "more", .bodyText(""), "- a\n\n  more",
            [
                "UnorderedList", "  ListItem", "    Paragraph", "      Text \"a\"", "    Paragraph",
                "      Text \"more\"",
            ]
        ),
    ]

    @Test(arguments: 0..<leaving.count) func linesUnderAChangeKeepTheirPlace(_ index: Int) {
        let (note, word, kind, after, reads) = Self.leaving[index]
        let caret = NSRange(location: (note as NSString).range(of: word).location, length: 0)
        let edit = BlockEdits.turnInto(kind, in: note, selection: caret)
        #expect(edit?.change.text == after, "case \(index)")
        #expect(Self.outline(after) == reads, "case \(index)")
    }

    /// Code straight under an item's heading is code, not words that continue it, so a heading never takes it along.
    @Test func codeUnderAHeadingInAnItemIsNotTakenAlong() {
        let note = "- # h\n      code"
        let edit = BlockEdits.turnInto(.heading(2), in: note, selection: NSRange(location: 4, length: 0))
        #expect(edit?.change.text.hasSuffix("\n    code") == true)
    }

    /// Numbered List goes on from the last item of the list the line joins, whatever that item holds, and each level it
    /// comes out to goes on from its own.
    @Test func numberedListCountsOnInTheListItJoins() {
        for (marked, after) in [
            ("1. a\n   - x\n- b‸", "1. a\n   - x\n2. b"),
            ("1. a\n   1. x\n   2. y\n- b‸", "1. a\n   1. x\n   2. y\n2. b"),
            ("1. a\n   more\n- b‸", "1. a\n   more\n2. b"),
            ("1. a\n\n- b‸", "1. a\n\n2. b"),
            ("1. a\n\n   more\n\nb‸", "1. a\n\n   more\n\n2. b"),
            ("1. a\n   1. b\n      - x\n   - c‸", "1. a\n   1. b\n      - x\n   2. c"),
            ("1. a\n1. b\n«- c\n- d»", "1. a\n1. b\n1. c\n1. d"),
            ("1. a\n   «- b\n   - c\n- d»", "1. a\n   1. b\n   2. c\n2. d"),
            ("- a\n  «- b\n  - c\n- d\n- e»", "- a\n  1. b\n  2. c\n1. d\n2. e"),
            ("1. a\n   - x\n«- b\n  - c\n- d»", "1. a\n   - x\n2. b\n   1. c\n3. d"),
            // Words between them end the list.
            ("1. a\n\nWords\n\n- b‸", "1. a\n\nWords\n\n1. b"),
            ("- a\n  1. x\n- b‸", "- a\n  1. x\n1. b"),
        ] {
            let (note, selection) = Marked.parse(marked)
            let edit = BlockEdits.turnInto(.numberedList, in: note, selection: selection)
            #expect(edit?.change.text == after, "\(note.debugDescription)")
            if let edit { expectOnlyChanged(note, edit.change) }
        }
    }
}
