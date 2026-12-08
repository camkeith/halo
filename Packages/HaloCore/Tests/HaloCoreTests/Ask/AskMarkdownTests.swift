import Foundation
import HaloCore
import Testing

@Suite struct AskMarkdownTests {
    @Test func openEmphasisIsHidden() {
        let blocks = AskMarkdown.blocks("Here is the **EU memo", final: false)
        #expect(blocks.completed.isEmpty)
        #expect(blocks.open == .paragraph("Here is the EU memo"))
        #expect(
            AskMarkdown.blocks("the **EU memo** is done", final: false).open == .paragraph("the **EU memo** is done"))
    }

    @Test func otherUnclosedMarkersAreHidden() {
        #expect(AskMarkdown.blocks("a *word", final: false).open == .paragraph("a word"))
        #expect(AskMarkdown.blocks("run `make", final: false).open == .paragraph("run make"))
        #expect(AskMarkdown.blocks("the **", final: false).open == .paragraph("the "))
        #expect(AskMarkdown.blocks("`a * b`", final: false).open == .paragraph("`a * b`"))
        #expect(AskMarkdown.blocks("2 * 3 = 6", final: false).open == .paragraph("2 * 3 = 6"))
    }

    @Test func listItemAppearsAfterItsNewline() {
        let partial = AskMarkdown.blocks("Two things:\n- the deck", final: false)
        #expect(partial.completed.isEmpty)
        #expect(partial.open == .paragraph("Two things:"))
        let done = AskMarkdown.blocks("Two things:\n- the deck\n", final: false)
        #expect(done.completed == [.paragraph("Two things:"), .bullet("the deck")])
        #expect(done.open == nil)
        let numbered = AskMarkdown.blocks("1. one\n2) two\n3", final: false)
        #expect(numbered.completed == [.numbered(1, "one"), .numbered(2, "two")])
        #expect(numbered.open == nil)
    }

    @Test func paragraphsCompleteAtABlankLine() {
        let blocks = AskMarkdown.blocks("First paragraph.\n\nSecond", final: false)
        #expect(blocks.completed == [.paragraph("First paragraph.")])
        #expect(blocks.open == .paragraph("Second"))
    }

    @Test func codeBlocks() {
        let open = AskMarkdown.blocks("Run:\n```swift\nlet a = **b\n", final: false)
        #expect(open.completed == [.paragraph("Run:")])
        #expect(open.open == .code(language: "swift", text: "let a = **b\n"))
        let closed = AskMarkdown.blocks("```\nx\n```\n", final: false)
        #expect(closed.completed == [.code(language: nil, text: "x")])
    }

    @Test func finalReturnsEverything() {
        let blocks = AskMarkdown.blocks("Intro\n- a\n- b\n```\ncode", final: true)
        #expect(
            blocks.completed == [.paragraph("Intro"), .bullet("a"), .bullet("b"), .code(language: nil, text: "code")])
        #expect(blocks.open == nil)
        #expect(AskMarkdown.blocks("the **EU memo", final: true).completed == [.paragraph("the **EU memo")])
    }

    @Test func headingsReadAsParagraphs() {
        #expect(AskMarkdown.blocks("## Summary\n\n", final: false).completed == [.paragraph("Summary")])
    }

    @Test func completedBlocksNeverChangeWhileStreaming() {
        let reply =
            "Here is what you said.\n\n- You promised Dev the **deck** [1].\n- Pricing moves to *Q3*.\n\n"
            + "```\nnote\n```\nThat is all."
        var seen: [AskMarkdown.Block] = []
        for end in reply.indices {
            let blocks = AskMarkdown.blocks(String(reply[..<end]), final: false)
            #expect(Array(blocks.completed.prefix(seen.count)) == seen)
            #expect(blocks.completed.count >= seen.count)
            seen = blocks.completed
        }
        let final = AskMarkdown.blocks(reply, final: true).completed
        #expect(Array(final.prefix(seen.count)) == seen)
    }
}
