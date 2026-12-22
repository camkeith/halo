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
        for component in Self.components {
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
            ("> - item\n>\n>       more", 0, .quotedItem),
            ("> [!note]\n> - a\n>\n>       more", 10, .quotedItem),
            // Indented code at the top level is rewritten line by line, so it refuses as nested code does.
            ("    one\n    two\n    three", 9, .nestedCode),
            ("Intro\n\n    code", 10, .nestedCode),
        ]
        for (note, caret, reason) in cases {
            let selection = NSRange(location: caret, length: 0)
            #expect(BlockEdits.turnIntoRefusal(in: note, selection: selection) == reason, "\(note.debugDescription)")
        }
    }

    /// A quoted list item with nothing nested in it, and a plain tab-indented note, still act.
    @Test func linesThatMoveEvenlyStillAct() {
        let notes = ["> - a\n> - b\n\nAfter", "> [!note]\n> - a\n> - b", "- a\n- b\n\nAfter", "- a\twith a tab"]
        for note in notes {
            let caret = NSRange(location: (note as NSString).range(of: "a").location, length: 0)
            #expect(BlockEdits.turnIntoRefusal(in: note, selection: caret) == nil, "\(note.debugDescription)")
            #expect(BlockEdits.turnInto(.heading(1), in: note, selection: caret) != nil, "\(note.debugDescription)")
        }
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
}
