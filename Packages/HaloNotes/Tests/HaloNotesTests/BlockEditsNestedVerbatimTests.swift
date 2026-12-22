import Foundation
import Markdown
import Testing

@testable import HaloNotes

/// Turn Into never rewrites code or raw HTML that sits in a quote, callout or list (round 3 audits B1): each repro
/// of both reports refuses with its reason, and any edit that is allowed keeps every such block as swift-markdown
/// reads it, at every depth.
@Suite struct BlockEditsNestedVerbatimTests {
    /// Code and raw HTML as swift-markdown reads them, code only below `minimumCodeDepth`.
    static func verbatim(_ text: String, minimumCodeDepth: Int = 0) -> [String] {
        var found: [String] = []
        func walk(_ markup: Markup, depth: Int) {
            if let code = markup as? CodeBlock, depth >= minimumCodeDepth { found.append("code:" + code.code) }
            if let html = markup as? HTMLBlock { found.append("html:" + html.rawHTML) }
            for child in markup.children { walk(child, depth: depth + 1) }
        }
        for child in Document(parsing: text).children { walk(child, depth: 0) }
        return found
    }

    /// Whether every one of `kept` is still in `text`, at any depth: an item leaving its list takes its code along.
    static func keeps(_ kept: [String], in text: String) -> Bool {
        var after = verbatim(text)
        for block in kept {
            guard let index = after.firstIndex(of: block) else { return false }
            after.remove(at: index)
        }
        return true
    }

    static let components: [BlockEdits.Component] = [
        .bodyText(""), .heading(1), .heading(2), .heading(3), .bulletedList, .numberedList, .checklist, .quote,
        .callout(type: "tip"), .codeBlock(language: ""),
    ]

    /// Every repro, with the text of a line that must refuse and the reason.
    static let repros: [(note: String, line: String, reason: BlockEdits.TurnIntoRefusal)] = [
        // A callout's head line takes the whole callout, fence included.
        ("> [!note] Title\n> ```\n> x\n>\n> y\n> ```\n\nAfter", "> [!note] Title", .nestedCode),
        ("> [!tip]\n> ```\n> x\n> ```\n> Outro\n\nAfter", "> [!tip]", .nestedCode),
        ("> [!tip]\n> ```\n> a\n> ```\n\nAfter", "> [!tip]", .nestedCode),
        ("> [!note] T\n> ```\n> a\n> b\n> ```\n\nAfter", "> [!note] T", .nestedCode),
        ("> [!note] T\n> ~~~\n> a\n>\n> b\n> ~~~\n\nAfter", "> [!note] T", .nestedCode),
        // A fence in a list in a quote, and in a quote in a list.
        ("> - ```\n>   x\n>   ```\n\nAfter", ">   x", .nestedCode),
        ("> - ```\n>   x\n>   ```\n\nAfter", "> - ```", .nestedCode),
        ("- > ```\n  > x\n  > ```\n\nAfter", "  > x", .nestedCode),
        ("- > ```\n  > x\n  > ```\n\nAfter", "- > ```", .nestedCode),
        // A fence in a list item. From the item's own line, a nested line indented with a tab would not move out
        // by the item's offset, so the code would change.
        ("- a\n\n  ```\n  x\n  ```\n\nAfter", "  x", .nestedCode),
        ("- a\n\n\t```\n\tx\n\t```\n\nAfter", "- a", .nestedCode),
        // Raw HTML in a quote or a list item. cmark ends the quoted block a line short of `</pre>`.
        ("> <pre>\n> a\n>\n> b\n> </pre>\n\nAfter", "> b", .html),
        ("> <pre>\n> a\n>\n> b\n> </pre>\n\nAfter", "> <pre>", .html),
        ("> <pre>\n> a\n>\n> b\n> </pre>\n\nAfter", "> </pre>", .html),
        ("> <pre>\r\n> a\r\n>\r\n> b\r\n> </pre>\r\n\r\nAfter", "> </pre>", .html),
        ("- > <pre>\n  > a\n  >\n  > b\n  > </pre>\n\nAfter", "  > </pre>", .html),
        ("> <div>\n> a\n> </div>", "> a", .html),
        ("- <pre>\n  a\n\n  b\n  </pre>", "  a", .html),
        ("- <pre>\n  a\n\n  b\n  </pre>", "- <pre>", .html),
    ]

    @Test func everyReproRefusesWithItsReason() {
        for (note, line, reason) in Self.repros {
            let start = (note as NSString).range(of: line).location
            for caret in [start, start + line.utf16.count] {
                let selection = NSRange(location: caret, length: 0)
                #expect(BlockEdits.turnIntoRefusal(in: note, selection: selection) == reason, "\(line) in \(note)")
                // A box after a bullet moves none of the lines under it.
                for component in Self.components where component != .checklist || line != "- a" {
                    #expect(
                        BlockEdits.turnInto(component, in: note, selection: selection) == nil,
                        "\(component) on \(line) in \(note)")
                }
            }
        }
    }

    /// From every caret and every line pair, an edit Turn Into makes keeps the nested code and the HTML.
    @Test func allowedEditsKeepNestedCodeAndHTML() {
        var failures: [String] = []
        for note in Set(Self.repros.map(\.note)) {
            let before = Self.verbatim(note, minimumCodeDepth: 1)
            let length = note.utf16.count
            var selections: [NSRange] = (0...length).map { NSRange(location: $0, length: 0) }
            selections += stride(from: 0, to: length, by: 3).map { NSRange(location: $0, length: min(5, length - $0)) }
            for selection in selections {
                for component in Self.components {
                    guard let edit = BlockEdits.turnInto(component, in: note, selection: selection) else { continue }
                    if !Self.keeps(before, in: edit.change.text) {
                        failures.append("\(component) at \(selection) in \(note.debugDescription)")
                    }
                }
            }
        }
        #expect(failures.isEmpty, "\(failures.count): \(failures.prefix(10))")
    }

    /// Lines outside the nested code still act, and a top-level fence still changes as a whole.
    @Test func linesOutsideStillAct() {
        let outro = "> [!tip]\n> ```\n> x\n> ```\n> Outro\n\nAfter"
        let at = (outro as NSString).range(of: "Outro").location
        #expect(BlockEdits.turnIntoRefusal(in: outro, selection: NSRange(location: at, length: 0)) == nil)
        let after = (outro as NSString).range(of: "After").location
        #expect(BlockEdits.turnInto(.heading(1), in: outro, selection: NSRange(location: after, length: 0)) != nil)
        let top = "```\na\n```\n\nAfter"
        #expect(BlockEdits.turnIntoRefusal(in: top, selection: NSRange(location: 4, length: 0)) == nil)
        #expect(BlockEdits.turnInto(.bodyText(""), in: top, selection: NSRange(location: 4, length: 0)) != nil)
        // An item whose nested code moves out with it by the item's offset keeps that code, so it acts.
        for note in ["- a\n\n  ```\n  x\n  ```\n\nAfter", "- [ ] a\n\n      x\n\nAfter"] {
            let edit = BlockEdits.turnInto(.heading(1), in: note, selection: NSRange(location: 3, length: 0))
            #expect(edit.map { Self.keeps(Self.verbatim(note, minimumCodeDepth: 1), in: $0.change.text) } == true)
        }
        // A quote with no code acts from its head as before.
        let callout = "> [!tip]\n> Plans\n\nAfter"
        #expect(BlockEdits.turnInto(.heading(1), in: callout, selection: NSRange(location: 2, length: 0)) != nil)
    }

    /// A type 1 block closed by an uppercase end tag ends there (run audit round 2 mutant R4d).
    @Test func uppercaseEndTagCloses() {
        let note = "<PRE>\na\n\nb\n</PRE>\n\nAfter"
        let after = (note as NSString).range(of: "After").location
        #expect(BlockEdits.turnIntoRefusal(in: note, selection: NSRange(location: 9, length: 0)) == .html)
        #expect(BlockEdits.turnIntoRefusal(in: note, selection: NSRange(location: after, length: 0)) == nil)
        #expect(BlockEdits.plusBlock(in: note, at: 0) == NSRange(location: 0, length: after - 2))
    }
}
