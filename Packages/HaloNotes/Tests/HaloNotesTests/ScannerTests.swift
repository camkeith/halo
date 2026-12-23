import Foundation
import HaloNotes
import Testing

/// `BlockScanner` states and tokens (design D3, D5).
@Suite struct ScannerTests {
    func texts(_ blocks: [BlockScanner.ScannedBlock], _ text: String) -> [String] {
        blocks.map { (text as NSString).substring(with: $0.range) }
    }

    /// A fence four columns or more deep in a list closes on a line as deep, so the words after it are not code.
    @Test func fenceDeepInAListCloses() {
        for head in ["10. a\n\n", "- a\n  - b\n\n"] {
            let blocks = BlockScanner.scanAll((head + "    ```\n        ```\n    x\n    ```\n\nAfter") as NSString)
            #expect(blocks.last?.kind == .paragraph, "\(head)")
            #expect(blocks.dropLast().last?.kind == .codeBlock(fenced: true), "\(head)")
            #expect(blocks.last?.entryState.fence == nil, "\(head)")
        }
        // At the top level a line four columns deep still closes nothing.
        let open = BlockScanner.scanAll("```\nx\n    ```\n\nAfter" as NSString)
        #expect(open.last?.kind == .codeBlock(fenced: true))
    }

    @Test func fenceOpenAndCloseState() throws {
        let text = "Intro\n\n```swift\nlet x = 1\n\nlet y = 2\n```\n\nAfter"
        let blocks = BlockScanner.scanAll(text as NSString)
        #expect(texts(blocks, text) == ["Intro", "```swift\nlet x = 1", "let y = 2\n```", "After"])
        #expect(blocks.map(\.kind) == [.paragraph, .codeBlock(fenced: true), .codeBlock(fenced: true), .paragraph])
        let fence = BlockScanner.Fence(marker: "`", length: 3)
        #expect(blocks[1].endState.fence == fence)
        #expect(blocks[2].entryState.fence == fence)
        #expect(blocks[2].endState.fence == nil)
        #expect(blocks[3].entryState == .initial)
    }

    @Test func scanningFromAStoredStateFindsTheBlock() throws {
        let text = "Intro\n\n```swift\nlet x = 1\n\nlet y = 2\n```\n\nAfter"
        let string = text as NSString
        let all = BlockScanner.scanAll(string)
        let offset = string.range(of: "let y").location
        let fromStart = try #require(BlockScanner.scanBlock(containing: offset, in: string))
        #expect(fromStart == all[2])
        // The styler resumes from a cached block start and its entry state.
        let resumed = try #require(
            BlockScanner.scanBlock(
                containing: offset, in: string, from: all[2].range.location, state: all[2].entryState))
        #expect(resumed == all[2])
        // An offset in the blank line before a block returns that block.
        let blank = string.range(of: "\n\nAfter").location + 1
        #expect(BlockScanner.scanBlock(containing: blank, in: string)?.kind == .paragraph)
        #expect(BlockScanner.scanBlock(containing: string.length, in: "Text\n\n" as NSString) == nil)
    }

    @Test func typingAFenceChangesTheEndState() {
        let closed = BlockScanner.scanAll("Para\n\nMore" as NSString)
        let opened = BlockScanner.scanAll("```\n\nMore" as NSString)
        #expect(closed[0].endState.fence == nil)
        #expect(opened[0].endState.fence != nil)
        #expect(opened[1].kind == .codeBlock(fenced: true))
    }

    @Test func tildeFenceClosesOnlyOnItsOwnMarker() {
        let text = "~~~~\n```\n~~~\n~~~~\nText"
        let blocks = BlockScanner.scanAll(text as NSString)
        #expect(texts(blocks, text) == ["~~~~\n```\n~~~\n~~~~", "Text"])
        #expect(blocks[0].endState.fence == nil)
    }

    @Test func frontMatterState() {
        let text = "---\ntitle: Plan\n\ntags: [a]\n---\nBody"
        let blocks = BlockScanner.scanAll(text as NSString)
        #expect(blocks.map(\.kind) == [.frontMatter, .frontMatter, .paragraph])
        #expect(blocks[0].endState.inFrontMatter)
        #expect(blocks[1].entryState.inFrontMatter)
        #expect(!blocks[1].endState.inFrontMatter)

        let withMark = "\u{FEFF}---\na: 1\n---\nBody"
        #expect(BlockScanner.scanAll(withMark as NSString).first?.kind == .frontMatter)

        let later = BlockScanner.scanAll("Body\n\n---\na: 1\n---" as NSString)
        #expect(later.map(\.kind) == [.paragraph, .thematicBreak, .heading(level: 2)])

        let unterminated = BlockScanner.scanAll("---\ntitle: Plan" as NSString)
        #expect(unterminated.map(\.kind) == [.thematicBreak, .paragraph])
    }

    @Test func tableRows() throws {
        let text = "| a | b |\n|---|:-:|\n| 1 | [[x]] |\nlazy row\n\nAfter"
        let string = text as NSString
        let blocks = BlockScanner.scanAll(string)
        #expect(blocks.map(\.kind) == [.tableRow, .tableRow, .tableRow, .tableRow, .paragraph])
        #expect(blocks[0...3].allSatisfy { $0.endState.inTable })
        #expect(!blocks[4].entryState.inTable)
        let delimiter = BlockScanner.tokens(of: blocks[1], in: string)
        #expect(delimiter.map(\.kind) == [.marker])
        let row = BlockScanner.tokens(of: blocks[2], in: string)
        #expect(row.filter { $0.kind == .marker }.count == 3)
        let link = try #require(row.first { $0.kind == .wikilink })
        #expect(string.substring(with: link.range) == "[[x]]")
        // A pipe line without a delimiter row is a paragraph.
        #expect(BlockScanner.scanAll("a | b\nc" as NSString).map(\.kind) == [.paragraph])
    }

    @Test func listItemsAreBlocksWithMarkers() throws {
        let text = "- [ ] Task #tag\n  continued\n  - nested **bold**\n1. ordered"
        let string = text as NSString
        let blocks = BlockScanner.scanAll(string)
        #expect(texts(blocks, text) == ["- [ ] Task #tag\n  continued", "  - nested **bold**", "1. ordered"])
        #expect(blocks.map(\.kind) == [.listItem(ordered: false), .listItem(ordered: false), .listItem(ordered: true)])
        let tokens = BlockScanner.tokens(of: blocks[0], in: string)
        #expect(tokens.map { string.substring(with: $0.range) } == ["-", "[ ]", "#tag"])
        #expect(tokens.map(\.kind) == [.marker, .marker, .tag])
        #expect(BlockScanner.tokens(of: blocks[1], in: string).map(\.kind) == [.marker, .strong])
    }

    @Test func headingsQuotesAndSetext() {
        let text = "## Title ^h1\n\n> [!tip] Hint\n> body\n\nSetext\n==="
        let string = text as NSString
        let blocks = BlockScanner.scanAll(string)
        #expect(blocks.map(\.kind) == [.heading(level: 2), .callout(type: "tip"), .heading(level: 1)])
        #expect(BlockScanner.tokens(of: blocks[0], in: string).map(\.kind) == [.marker, .blockID])
        #expect(BlockScanner.tokens(of: blocks[1], in: string).map(\.kind) == [.marker, .marker])
        #expect(BlockScanner.tokens(of: blocks[2], in: string).map { string.substring(with: $0.range) } == ["==="])
    }

    /// Words, raw HTML and other blocks nested in an item end at an item further out, whatever its number, and the list
    /// goes on after them (CommonMark 5.2, 5.3).
    @Test func blocksInAnItemEndAtTheNextItem() {
        let ordered = BlockKind.listItem(ordered: true)
        let bullet = BlockKind.listItem(ordered: false)
        for (text, kinds) in [
            ("1. a\n\n   words\n2. b", [ordered, .paragraph, ordered]),
            ("1) a\n\n   words\n   more\n2) b", [ordered, .paragraph, ordered]),
            ("- a\n  1. x\n\n     words\n  2. y", [bullet, ordered, .paragraph, ordered]),
            ("1. a\n\n   <img src=\"a.png\">\n2. b", [ordered, .html, ordered]),
            ("1. a\n\n   > q\n\n   words\n2. b", [ordered, .blockQuote, .paragraph, ordered]),
            ("1. a\n\n   # H\n   words\n2. b", [ordered, .heading(level: 1), .paragraph, ordered]),
            // An empty item, which is no underline there.
            ("- a\n\n  words\n- ", [bullet, .paragraph, bullet]),
            ("- a\n\n  words\n---\nb", [bullet, .paragraph, .thematicBreak, .paragraph]),
            // Items further in than the words.
            ("1. a\n\n   words\n    1. x\n    2. y", [ordered, .paragraph, ordered, ordered]),
            // Beside the words a number other than 1 is more of them, and at the top level too.
            ("1. a\n\n   words\n   2. b", [ordered, .paragraph]),
            ("words\n2. b", [.paragraph]),
            ("   words\n2. b", [.paragraph]),
            ("- a\n\n  words\n  ---", [bullet, .heading(level: 2)]),
            ("words\n    1. x", [.paragraph]),
        ] {
            #expect(BlockScanner.scanAll(text as NSString).map(\.kind) == kinds, "\(text.debugDescription)")
        }
    }

    /// Indented code ends at the first line indented less than four columns, as in CommonMark.
    @Test func indentedCodeEndsAtALineThatIsNot() {
        for (text, kinds) in [
            ("    code\n<div>\nx\n</div>", [BlockKind.codeBlock(fenced: false), .html]),
            ("    code\n   words", [.codeBlock(fenced: false), .paragraph]),
            ("    code\n\tmore", [.codeBlock(fenced: false)]),
        ] {
            #expect(BlockScanner.scanAll(text as NSString).map(\.kind) == kinds, "\(text.debugDescription)")
        }
    }

    @Test func inlineTokensSkipCodeAndLinks() {
        let text = "`#not` [#not](u) *em* ==hi== https://x.y/#a [^1] <b>#no</b> \\#no #yes"
        let string = text as NSString
        let block = BlockScanner.scanAll(string)[0]
        let tokens = BlockScanner.tokens(of: block, in: string)
        #expect(
            tokens.map(\.kind) == [.codeSpan, .link, .emphasis, .highlight, .url, .footnoteReference, .tag])
        #expect(string.substring(with: tokens.last!.range) == "#yes")
    }
}
