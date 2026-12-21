import Foundation
import Testing

@testable import HaloNotes

/// Changing a block's kind (design D3): markers, fences and isolation blank lines only.
extension BlockEditsTests {
    func turn(
        _ component: BlockEdits.Component, _ marked: String, _ expected: String, blocks: [String]? = nil,
        sourceLocation: SourceLocation = #_sourceLocation
    ) {
        let (text, selection) = Marked.parse(marked)
        guard let edit = BlockEdits.turnInto(component, in: text, selection: selection) else {
            Issue.record("no edit", sourceLocation: sourceLocation)
            return
        }
        let (expectedText, _) = Marked.expand(expected)
        #expect(edit.change.text == expectedText, sourceLocation: sourceLocation)
        expectOnlyChanged(text, edit.change, sourceLocation: sourceLocation)
        if let blocks { #expect(shape(edit.change.text) == blocks, sourceLocation: sourceLocation) }
    }

    @Test func calloutOverThreeParagraphs() {
        turn(
            .callout(type: "note"), "«Plans\n\nNext\n\nLater»", "> [!note]\n> Plans\n>\n> Next\n>\n> Later",
            blocks: ["callout note"])
        let parsed = HaloMarkdown.parse("> [!note]\n> Plans\n>\n> Next\n>\n> Later")
        #expect(parsed.callouts.count == 1)
        turn(.quote, "«Plans\n\nNext»", "> Plans\n>\n> Next", blocks: ["quote"])
        turn(.bodyText(""), "«> Plans\n>\n> Next»", "Plans\n\nNext", blocks: ["p Plans", "p Next"])
    }

    @Test func middleItemToBodyText() {
        turn(
            .bodyText(""), "- [ ] a\n- [ ] b‸\n- [ ] c", "- [ ] a\n\nb\n\n- [ ] c",
            blocks: ["ul", "  li - [ ] a", "p b", "ul", "  li - [ ] c"])
        turn(
            .bodyText(""), "1. a\n2. b‸\n3. c", "1. a\n\nb\n\n3. c",
            blocks: ["ol", "  li 1. a", "p b", "ol", "  li 3. c"])
        turn(
            .bodyText(""), "- a\n- b‸\n  - b1\n    - b11\n- c", "- a\n\nb\n\n- b1\n  - b11\n- c",
            blocks: ["ul", "  li - a", "p b", "ul", "  li - b1", "    li - b11", "  li - c"])
        turn(
            .bodyText(""), "- a\n- b‸\n  - b1\n- c", "- a\n\nb\n\n- b1\n- c",
            blocks: ["ul", "  li - a", "p b", "ul", "  li - b1", "  li - c"])
    }

    @Test func firstNumberedItemIsARemoval() {
        turn(.bodyText(""), "1. a‸\n2. b\n3. c", "a\n\n1. b\n2. c", blocks: ["p a", "ol", "  li 1. b", "  li 2. c"])
        turn(.bodyText(""), "1. a‸\n1. b\n1. c", "a\n\n1. b\n1. c", blocks: ["p a", "ol", "  li 1. b", "  li 1. c"])
        // Without the blank line, `2. b` could not interrupt the paragraph.
        #expect(shape("a\n2. b\n3. c") == ["p a"])
    }

    @Test func quoteLinesToBodyText() {
        turn(.bodyText(""), "> a\n> b‸\n> c", "> a\n\nb\n\n> c", blocks: ["quote", "p b", "quote"])
        turn(
            .bodyText(""), "> [!tip] Title\n> a\n> b‸\n> c", "> [!tip] Title\n> a\n\nb\n\n> c",
            blocks: ["callout tip", "p b", "quote"])
        turn(.bodyText(""), "«> a\n> b\n> c»", "a\nb\nc", blocks: ["p a"])
    }

    @Test func headingToBodyText() {
        turn(.bodyText(""), "Intro\n## Plans‸", "Intro\n\nPlans", blocks: ["p Intro", "p Plans"])
        turn(.bodyText(""), "## Plans‸\n---", "Plans\n\n---", blocks: ["p Plans", "rule"])
        turn(.bodyText(""), "## Plans‸\nNext", "Plans\n\nNext", blocks: ["p Plans", "p Next"])
        turn(.bodyText(""), "Plans‸\n===", "Plans", blocks: ["p Plans"])
    }

    @Test func headingJoinsAParagraphsLines() {
        turn(
            .heading(2), "«Plans for\nJon\nand Cameron»", "## Plans for Jon and Cameron",
            blocks: ["h2 Plans for Jon and Cameron"])
        turn(.heading(2), "«Plans for  \nJon»", "## Plans for Jon", blocks: ["h2 Plans for Jon"])
        turn(.heading(2), "«Plans for\\\nJon\\\\\nnow»", "## Plans for Jon\\\\ now")
        turn(.heading(1), "«Plans\n\nNext»", "# Plans\n\n# Next", blocks: ["h1 Plans", "h1 Next"])
        turn(.heading(2), "«- a\n- b»", "## a\n## b", blocks: ["h2 a", "h2 b"])
    }

    @Test func calloutsTurnIntoOtherKinds() {
        let callout = "> [!tip] Before you ship\n> Run the tests"
        turn(
            .bodyText(""), "> [!tip]‸ Before you ship\n> Run the tests", "Before you ship\n\nRun the tests",
            blocks: ["p Before you ship", "p Run the tests"])
        turn(
            .quote, "> [!tip]‸ Before you ship\n> Run the tests", "> Before you ship\n>\n> Run the tests",
            blocks: ["quote"])
        turn(.bulletedList, "> [!tip]‸ Before you ship\n> Run the tests", "- Before you ship\n\n- Run the tests")
        turn(.bulletedList, "«> [!tip]\n> a»", "- a", blocks: ["ul", "  li - a"])
        turn(
            .callout(type: "warning"), "> [!tip]‸ Before you ship\n> Run the tests",
            "> [!warning] Before you ship\n> Run the tests", blocks: ["callout warning"])
        // From its body too: Callout on one callout's lines changes its type, so the body never splits off.
        turn(
            .callout(type: "note"), "> [!tip] Before you ship\n> Run‸ the tests",
            "> [!note] Before you ship\n> Run the tests", blocks: ["callout note"])
        turn(
            .callout(type: "note"), "> [!tip] Before you ship\n> «Run\n> the» tests",
            "> [!note] Before you ship\n> Run\n> the tests", blocks: ["callout note"])
        // Lines beyond the callout make one new callout, its title a paragraph in it.
        turn(
            .callout(type: "note"), "«Plans\n\n> [!tip] Title\n> a»", "> [!note]\n> Plans\n>\n> Title\n>\n> a",
            blocks: ["callout note"])
        #expect(shape(callout) == ["callout tip"])
    }

    @Test func listKinds() {
        turn(.bulletedList, "«Plans\nNext»", "- Plans\n- Next", blocks: ["ul", "  li - Plans", "  li - Next"])
        turn(.numberedList, "«Plans\nNext»", "1. Plans\n2. Next", blocks: ["ol", "  li 1. Plans", "  li 2. Next"])
        turn(.checklist, "## Plans‸", "- [ ] Plans")
        turn(.bulletedList, "## Plans‸\nNext", "- Plans\n\nNext", blocks: ["ul", "  li - Plans", "p Next"])
        turn(.numberedList, "1. a\nb‸", "1. a\n2. b", blocks: ["ol", "  li 1. a", "  li 2. b"])
        turn(.bulletedList, "* a‸", "a")
        turn(.checklist, "* a‸", "* [ ] a")
    }

    @Test func formatTogglesKeepTheirBehavior() {
        turn(.heading(2), "Pa‸ra\n# Title\n", "## Para\n# Title\n")
        turn(.heading(2), "## Para\n# Ti‸tle\n", "## Para\n## Title\n")
        turn(.heading(2), "## Para\n## Ti‸tle\n", "## Para\nTitle\n")
        turn(.checklist, "‸Buy milk\n- item\n  nested", "- [ ] Buy milk\n- item\n  nested")
        turn(.checklist, "- [ ] Buy milk\n- it‸em\n  nested", "- [ ] Buy milk\n- [ ] item\n  nested")
        turn(.checklist, "- [ ] Buy milk\n- [ ] item\n  nes‸ted", "- [ ] Buy milk\n- [ ] item\n  - [ ] nested")
        turn(.checklist, "- [ ] Bu‸y milk\n- [ ] item\n  - [ ] nested", "Buy milk\n\n- [ ] item\n  - [ ] nested")
        let edit = BlockEdits.turnInto(.heading(2), in: "Para\n# Title\n", selection: NSRange(location: 2, length: 0))
        #expect(edit?.selection == NSRange(location: 5, length: 0))
    }

    /// Marker changes touch only the characters that differ, so unchanged marker characters keep their runs.
    @Test func markerChangesAreMinimal() throws {
        let checklist = try #require(
            BlockEdits.turnInto(.checklist, in: "- item", selection: NSRange(location: 3, length: 0)))
        #expect(checklist.change.replacements.map(\.original) == [NSRange(location: 2, length: 0)])
        let heading = try #require(
            BlockEdits.turnInto(.heading(3), in: "## Plans", selection: NSRange(location: 4, length: 0)))
        #expect(heading.change.text == "### Plans")
        #expect(heading.change.replacements.allSatisfy { $0.original.length == 0 })
    }

    @Test func codeBlocksWrapAndUnwrap() {
        turn(.codeBlock(language: ""), "«a\n- b»", "```\na\n- b\n```", blocks: ["fence"])
        turn(.codeBlock(language: "swift"), "Intro\n\nle‸t x\n\nAfter", "Intro\n\n```swift\nlet x\n```\n\nAfter")
        turn(.bodyText(""), "```\na‸\n- b\n```", "a\n- b")
        turn(.codeBlock(language: ""), "```swift\na‸\n```\nNext", "a\n\nNext")
    }

    @Test func turnIntoIsOffInFrontMatterAndTables() {
        #expect(
            BlockEdits.turnInto(.heading(1), in: "---\ntitle: a\n---\nBody", selection: NSRange(location: 5, length: 0))
                == nil)
        #expect(
            BlockEdits.turnInto(
                .quote, in: "| a | b |\n| --- | --- |\n| 1 | 2 |", selection: NSRange(location: 2, length: 0)) == nil)
        #expect(BlockEdits.turnInto(table, in: "Plans", selection: NSRange(location: 2, length: 0)) == nil)
    }
}
