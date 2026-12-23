import Foundation
import HaloNotes
import Testing

/// Every link, image and code span a parse reports is at its own text (design D3), on the later lines of a paragraph
/// too. swift-markdown counts the columns of those lines from the paragraph's first line, so an indent, a tab or a
/// marker that differs from the first line's moved the range, and import, export and rename rewrote other characters.
@Suite struct LinkPositionTests {
    struct Case: Sendable, CustomTestStringConvertible {
        var name: String
        var note: String
        /// The text of each link, in order, and of its target inside it.
        var links: [[String]]
        var code: [String] = []

        var testDescription: String { name }
    }

    static let small = ["[b](Small.md)", "Small.md"]

    static let cases: [Case] = [
        // Lists and tasks.
        Case(name: "list item, same indent", note: "- item\n  see [b](Small.md) end\n", links: [small]),
        Case(name: "list item, more indent", note: "- item\n    see [b](Small.md) end\n", links: [small]),
        Case(name: "list item, much more indent", note: "- item\n      [b](Small.md)\n", links: [small]),
        Case(name: "list item, lazy line", note: "- item\nsee [b](Small.md) end\n", links: [small]),
        Case(name: "list item, lazy line with one space", note: "- item\n see [b](Small.md) end\n", links: [small]),
        Case(name: "list item, tab", note: "- item\n\tsee [b](Small.md) end\n", links: [small]),
        Case(name: "list item, two tabs", note: "- item\n\t\tsee [b](Small.md) end\n", links: [small]),
        Case(name: "list item, tab after the marker", note: "-\titem\n  see [b](Small.md)\n", links: [small]),
        Case(
            name: "wide list item", note: "-   item\n    see [b](Small.md)\n  or [b](Small.md)\n",
            links: [small, small]),
        Case(name: "task", note: "- [ ] do\n  see [b](Small.md) end\n", links: [small]),
        Case(name: "task, done, lazy line", note: "- [x] do\nsee [b](Small.md) end\n", links: [small]),
        Case(name: "ordered item", note: "10. item\n    see [b](Small.md)\n", links: [small]),
        Case(name: "ordered item, less indent", note: "10. item\n  see [b](Small.md)\n", links: [small]),
        Case(
            name: "nested lists", note: "- a\n  - b\n    see [b](Small.md)\n  lazy [b](Small.md)\n[b](Small.md)\n",
            links: [small, small, small]),
        Case(
            name: "nested on one line", note: "- - a\n    see [b](Small.md)\n  or [b](Small.md)\n",
            links: [small, small]),
        Case(
            name: "nested task", note: "- a\n\t- [ ] b\n\t  see [b](Small.md)\n\tor [b](Small.md)\n",
            links: [small, small]),
        Case(name: "second paragraph of an item", note: "- a\n\n  b\n     see [b](Small.md)\n", links: [small]),
        // Paragraphs and headings.
        Case(name: "wrapped line", note: "para\n[b](Small.md) end\n", links: [small]),
        Case(name: "wrapped line, indented", note: "para\n   [b](Small.md) end\n", links: [small]),
        Case(name: "indented first line", note: "   para\n[b](Small.md) end\n", links: [small]),
        Case(name: "setext heading", note: "Title\n   see [b](Small.md)\n===\n", links: [small]),
        // Quotes and callouts.
        Case(name: "quote", note: "> a\n> see [b](Small.md)\n", links: [small]),
        Case(name: "quote, lazy line", note: "> a\nsee [b](Small.md) end\n", links: [small]),
        Case(
            name: "quote without a space", note: "> a\n>see [b](Small.md)\n>   or [b](Small.md)\n",
            links: [small, small]),
        Case(name: "quote with a tab", note: "> a\n>\tsee [b](Small.md)\n", links: [small]),
        Case(name: "callout", note: "> [!tip] Title\n> see [b](Small.md)\nor [b](Small.md)\n", links: [small, small]),
        Case(name: "deep quote, lazy lines", note: "> > > a\n[b](Small.md)\n> [b](Small.md)", links: [small, small]),
        Case(
            name: "quote in a list", note: "- > a\n  > see [b](Small.md)\n  or [b](Small.md)\n", links: [small, small]),
        Case(
            name: "list in a quote, part of a tab", note: "> - a\n> \tsee [b](Small.md)\n>\tor [b](Small.md)\n",
            links: [small, small]),
        Case(
            name: "lazy line with part of a tab", note: "> - a\n>\t[b](Small.md)\n>  \t[b](Small.md)\n",
            links: [small, small]),
        Case(name: "marker that is text", note: "> a\n     > see [b](Small.md)\n", links: [small]),
        // Text of more than one byte, line ends and a byte order mark.
        Case(
            name: "emoji", note: "- 👩🏽‍💻 é\n    👩🏽‍💻 é 日本 [b](Small.md) 👩🏽‍💻 [é](Größe.md)\n",
            links: [small, ["[é](Größe.md)", "Größe.md"]]),
        Case(name: "CRLF", note: "- item\r\n    see [b](Small.md)\r\nlazy [b](Small.md)\r\n", links: [small, small]),
        Case(name: "lone CR", note: "- item\r    see [b](Small.md)\rlazy [b](Small.md)\r", links: [small, small]),
        Case(name: "byte order mark", note: "\u{FEFF}- item\n    see [b](Small.md)\n", links: [small]),
        Case(name: "after front matter", note: "---\na: 1\n---\n- item\n    [b](Small.md)\n", links: [small]),
        Case(
            name: "footnote lines", note: "[^1]: a\n    [b](Small.md)\n[^22]: [b](Small.md)\nx [b](Small.md)\n",
            links: [small, small, small]),
        // Every kind of link.
        Case(
            name: "images", note: "- item\n    ![a](pic.png) [![a](pic.png)](Small.md)\n",
            links: [
                ["![a](pic.png)", "pic.png"], ["[![a](pic.png)](Small.md)", "Small.md"], ["![a](pic.png)", "pic.png"],
            ]),
        Case(
            name: "reference links", note: "- item\n    [a][r] [r][] [r] ![r]\n\n[r]: Small.md\n",
            links: [["[a][r]", "[a][r]"], ["[r][]", "[r][]"], ["[r]", "[r]"], ["![r]", "![r]"]]),
        Case(
            name: "wiki links and embeds beside code", note: "- item\n    `[[No]]` [[Yes]] ![[Yes]] `[[No]]`\n",
            links: [["[[Yes]]", "Yes"], ["![[Yes]]", "Yes"]], code: ["`[[No]]`", "`[[No]]`"]),
        Case(
            name: "autolinks", note: "> a\n<https://a.example/> and https://b.example/x\n",
            links: [
                ["<https://a.example/>", "https://a.example/"], ["https://b.example/x", "https://b.example/x"],
            ]),
        Case(
            name: "angled", note: "- a\n    [b](<Small one.md> \"T\")\n",
            links: [["[b](<Small one.md> \"T\")", "Small one.md"]]),
        Case(
            name: "code span over two lines", note: "> a\n> `b\n> [[No]] c` [b](Small.md)\n> [b](Small.md)\n",
            links: [small, small], code: ["`b\n> [[No]] c`"]),
        Case(
            name: "HTML over two lines", note: "- a\n    <a\n    href=\"[[No]]\"> [b](Small.md)\n  [b](Small.md)\n",
            links: [small, small]),
        // Line ends that swift-markdown does not count.
        Case(
            name: "backslash break", note: "- a\\\n    see [b](Small.md)\\\nor [b](Small.md)\n  [b](Small.md)\n",
            links: [small, small, small]),
        Case(
            name: "two-space break", note: "- a  \n    see [b](Small.md)  \nor [b](Small.md)\n", links: [small, small]),
        Case(
            name: "destination on its own line",
            note: "> a [b](\n> Small.md\n> \"T\") [b](Small.md)\n>   [b](Small.md)\n",
            links: [["[b](\n> Small.md\n> \"T\")", "Small.md"], small, small]),
        Case(
            name: "label over two lines", note: "- a [b\n  c](Small.md) [b](Small.md)\n[b](Small.md)\n",
            links: [["[b\n  c](Small.md)", "Small.md"], small, small]),
        Case(
            name: "reference label over two lines",
            note: "a [b][r\n   s] [b](Small.md)\n [b](Small.md)\n\n[r s]: x.md\n",
            links: [["[b][r\n   s]", "[b][r\n   s]"], small, small]),
        // Reference definitions at the start of a paragraph.
        Case(name: "definition above text", note: "[r]: x.md\nsee [b](Small.md)\n", links: [small]),
        Case(
            name: "definitions above text",
            note: "> [r]: x.md 'T'\n> [s]:\n> <y z.md>\n> \"T\n> T\"\n>  see [b](Small.md)\n[r]\n",
            links: [small, ["[r]", "[r]"]]),
        Case(name: "no definition above text", note: "[r]: x.md y\n  see [b](Small.md)\n", links: [small]),
        // Text that a destination or a label can hold.
        Case(
            name: "brackets in code in the label", note: "[`]`](Small.md) [`](x)`](Small.md)\n",
            links: [["[`]`](Small.md)", "Small.md"], ["[`](x)`](Small.md)", "Small.md"]], code: ["`]`", "`](x)`"]),
        Case(
            name: "escaped parentheses", note: "[b](a\\).md) [b](a\\(b.md) [b](<a\\>b.md>)\n",
            links: [["[b](a\\).md)", "a\\).md"], ["[b](a\\(b.md)", "a\\(b.md"], ["[b](<a\\>b.md>)", "a\\>b.md"]]),
        Case(
            name: "links in brackets", note: "[[b](Small.md)] [[a]] [![a](pic.png)]\n\n[a]: x.md\n",
            links: [small, ["[[a]]", "a"], ["![a](pic.png)", "pic.png"]]),
        // Tables.
        Case(
            name: "table", note: "| a | b |\n|---|---|\n| [b](Small.md) | ![a](pic.png) |\n",
            links: [small, ["![a](pic.png)", "pic.png"]]),
        Case(
            name: "table with other indents",
            note: "| [b](Small.md) |\n|---|\n  | [b](Small.md) |\n | é [b](Small.md)\n",
            links: [small, small, small]),
        Case(
            name: "table with escaped pipes",
            note: "| a \\| é \\| [b](Small.md) |\n|---|\n| `\\|` \\| [b](Small.md) |\n",
            links: [small, small], code: ["`\\|`"]),
        Case(
            name: "table in a list in a quote",
            note: "> - | a |\n>   |---|\n>    | [b](Small.md) |\n> \t| [b](Small.md) |\n",
            links: [small, small]),
        Case(
            name: "table under text",
            note:
                "a [b](Small.md)\n   and [b](Small.md)\n| [b](Small.md) |\n|---|\n| [b](Small.md) |\n\n- [b](Small.md)\n[b](Small.md)\n",
            links: [small, small, small, small, small, small]),
        Case(
            name: "tables under text in a quote and a list",
            note:
                "> a [b](Small.md)\n> | [b](Small.md) |\n> |---|\n\n- a [b](Small.md)\n  | [b](Small.md) |\n  |---|\n  | [b](Small.md) |\n",
            links: [small, small, small, small, small]),
        Case(
            name: "table beside a list", note: "| a |\n|---|\n- item\n    [b](Small.md)\n",
            links: [small]),
        // swift-markdown gives a row that ends left of the table's start column no range.
        Case(
            name: "table in a task with a short first row",
            note: "- [ ] | [b](Small.md) | `[[Old]]` |\n  |---|---|\n  |1|\n  | 2 | b |\n  | 3 | c |\n",
            links: [small], code: ["`[[Old]]`"]),
        Case(
            name: "code block under a table with a short row",
            note: "- [ ] | a | b |\n  |---|---|\n  |1|\n      [b](Small.md)\n", links: []),
        Case(
            name: "short rows in an indented table",
            note: "   | `[[a]]` |\n|---|\n||\nc\n| [b](Small.md) |\n\n    [b](Small.md)\n", links: [small],
            code: ["`[[a]]`"]),
        Case(
            name: "short rows in an ordered item after a byte order mark",
            note: "\u{FEFF}10. [ ] | a |\n    |---|\n    |1|\n    | [b](Small.md) |\n", links: [small]),
        Case(
            name: "reference link in a short row",
            note: "- [ ] | a |\n  |---|\n  [r]\n  | [b](Small.md) |\n\n[r]: x.md\n",
            links: [["[r]", "[r]"], small]),
    ]

    @Test(arguments: cases) func linksAreAtTheirOwnText(_ test: Case) {
        let note = test.note as NSString
        let document = HaloMarkdown.parse(test.note)
        let found = document.links.map { [note.substring(with: $0.range), note.substring(with: $0.targetRange)] }
        #expect(found == test.links)
        let code = document.spans.filter { $0.kind == .code }.map { note.substring(with: $0.range) }
        #expect(code == test.code)
        for (label, range) in allRanges(document) {
            #expect(isGraphemeBoundary(range.location, in: test.note), "\(label)")
            #expect(isGraphemeBoundary(NSMaxRange(range), in: test.note), "\(label)")
        }
    }

    @Test func emphasisAndTagsOnALaterLineAreAtTheirOwnText() {
        let note = "- [ ] do\n  **bold** *em* `#no` #yes\nlazy ***both***\n"
        let document = HaloMarkdown.parse(note)
        let text = note as NSString
        #expect(
            document.spans.map { text.substring(with: $0.range) } == [
                "**bold**", "*em*", "`#no`", "***both***", "***both***",
            ])
        #expect(document.tags.map(\.path) == ["yes"])
    }

    /// The columns of a deep quote moved this link past the end of the note.
    @Test func aLazyLineAtTheEndOfTheNoteIsRead() throws {
        let link = try #require(HaloMarkdown.parse("> > > > > > > > aaaaaa\n[b](c)").links.first)
        #expect(link.range == NSRange(location: 23, length: 6))
    }
}
