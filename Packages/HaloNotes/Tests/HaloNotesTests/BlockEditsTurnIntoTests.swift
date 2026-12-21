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

    /// A fenced code block that holds a blank line is one block: Format › Code Block and Turn Into act on the whole
    /// fence and lose no code line (slice 1 run audit).
    @Test func aFenceWithABlankLineIsOneBlock() {
        turn(
            .codeBlock(language: "swift"), "```swift\nlet a = 1\n\n‸let b = 2\n```\n\nAfter",
            "let a = 1\n\nlet b = 2\n\nAfter")
        turn(.heading(1), "```swift\nlet a = 1‸\n\nlet b = 2\n```\n\nAfter", "# let a = 1\n\n# let b = 2\n\nAfter")
        turn(.bodyText(""), "«```swift\nlet a = 1\n\nlet b = 2\n```»\n\nAfter", "let a = 1\n\nlet b = 2\n\nAfter")
        turn(.bodyText(""), "~~~\none\n\n\n‸two\n~~~\n", "one\n\n\ntwo\n")
        turn(.quote, "```swift\nlet a = 1\n‸\nlet b = 2\n```\n\nAfter", "> let a = 1\n>\n> let b = 2\n\nAfter")
        // Code Block over two paragraphs, then Code Block again: the paragraphs come back.
        let wrapped = BlockEdits.turnInto(
            .codeBlock(language: "swift"), in: "Plans\n\nNext", selection: NSRange(location: 0, length: 11))
        #expect(wrapped?.change.text == "```swift\nPlans\n\nNext\n```")
        if let wrapped {
            let back = BlockEdits.turnInto(
                .codeBlock(language: "swift"), in: wrapped.change.text, selection: wrapped.selection)
            #expect(back?.change.text == "Plans\n\nNext")
        }
        let note = "```swift\nlet a = 1\n\nlet b = 2\n```\n\nAfter"
        for offset in [9, 19, 20, 30] {
            let caret = NSRange(location: offset, length: 0)
            #expect(BlockEdits.region(in: note, selection: caret) == .codeBlock, "\(offset)")
            #expect(BlockEdits.touchesFencedCode(in: note, selection: caret), "\(offset)")
            #expect(BlockEdits.plusBlock(in: note, at: offset) == NSRange(location: 0, length: 33), "\(offset)")
        }
        #expect(!BlockEdits.touchesFencedCode(in: note, selection: NSRange(location: 36, length: 0)))
        #expect(BlockEdits.plusBlock(in: "Plans\n\nNext", at: 6) == NSRange(location: 6, length: 0))
        #expect(BlockEdits.region(in: "```\na\n\n", selection: NSRange(location: 7, length: 0)) == .codeBlock)
    }

    /// Turn Into refuses a raw HTML block, as it refuses a table and the properties: Halo places no marker by an
    /// HTML block's lines (slice 1 run audit).
    @Test func turnIntoRefusesRawHTML() {
        let html = "<div>\nhtml block\n</div>\n\nAfter"
        let targets: [BlockEdits.Component] = [
            .bodyText(""), .heading(1), .bulletedList, .quote, .callout(type: "tip"), .codeBlock(language: "swift"),
        ]
        for offset in [0, 6, 17] {
            let caret = NSRange(location: offset, length: 0)
            #expect(BlockEdits.turnIntoRefusal(in: html, selection: caret) == .html, "\(offset)")
            for target in targets {
                #expect(BlockEdits.turnInto(target, in: html, selection: caret) == nil, "\(target) at \(offset)")
            }
        }
        #expect(BlockEdits.turnIntoRefusal(in: html, selection: NSRange(location: 20, length: 9)) == .html)
        #expect(BlockEdits.turnIntoRefusal(in: html, selection: NSRange(location: 25, length: 0)) == nil)
        turn(.heading(1), "<div>\nhtml block\n</div>\n\nAft‸er", "<div>\nhtml block\n</div>\n\n# After")
        #expect(
            BlockEdits.turnIntoRefusal(in: "| A |\n| --- |\n| x |", selection: NSRange(location: 15, length: 0))
                == .table)
        #expect(
            BlockEdits.turnIntoRefusal(in: "---\ntitle: a\n---\n\nBody", selection: NSRange(location: 5, length: 0))
                == .frontMatter)
        #expect(BlockEdits.turnIntoRefusal(in: "Plans", selection: NSRange(location: 2, length: 0)) == nil)
    }

    /// HTML blocks of CommonMark types 1 to 5 run to their end condition across blank lines (round 2 run audit
    /// B1): Turn Into refuses on every line, and a block goes after the whole HTML block.
    @Test func rawHTMLPastABlankLineIsOneBlock() {
        let targets: [BlockEdits.Component] = [.bodyText(""), .heading(1), .bulletedList, .quote]
        for note in [
            "<pre>\na\n\nb\n</pre>\n\nAfter", "<!--\nhidden\n\nmore\n-->\n\nAfter",
            "<script>\nx\n\ny\n</script>\n\nAfter", "<STYLE>\na\n\nb\n</style>\n\nAfter",
            "<?php\na\n\nb\n?>\n\nAfter", "<!DOCTYPE\n\nhtml>\n\nAfter", "<![CDATA[\na\n\nb\n]]>\n\nAfter",
        ] {
            let after = (note as NSString).range(of: "After").location
            for offset in 0..<(after - 2) {
                let caret = NSRange(location: offset, length: 0)
                #expect(BlockEdits.turnIntoRefusal(in: note, selection: caret) == .html, "\(note) at \(offset)")
                for target in targets {
                    #expect(BlockEdits.turnInto(target, in: note, selection: caret) == nil, "\(target) \(note)")
                }
            }
            #expect(BlockEdits.turnIntoRefusal(in: note, selection: NSRange(location: after, length: 0)) == nil)
            let end = (note as NSString).range(of: "\n\nAfter").location
            #expect(BlockEdits.plusBlock(in: note, at: 0) == NSRange(location: 0, length: end), "\(note)")
            let divider = BlockEdits.insert(.divider, in: note, selection: NSRange(location: 0, length: 0))
            #expect(divider.change.text.hasPrefix((note as NSString).substring(to: end) + "\n\n---"), "\(note)")
        }
        // A comment closed on its first line, and type 6 HTML, still end at the blank line.
        #expect(
            BlockEdits.turnIntoRefusal(in: "<!-- x -->\n\nPara", selection: NSRange(location: 14, length: 0)) == nil)
        #expect(
            BlockEdits.turnIntoRefusal(in: "<div>\na\n\nb\n</div>", selection: NSRange(location: 9, length: 0)) == nil)
        // Left open, it runs to the note's end.
        #expect(BlockEdits.turnIntoRefusal(in: "<pre>\na\n\nb", selection: NSRange(location: 9, length: 0)) == .html)
        // A tag name that only starts like one of them is type 7.
        #expect(BlockEdits.turnIntoRefusal(in: "<prefix>\n\nb", selection: NSRange(location: 10, length: 0)) == nil)
    }

    /// A fence inside a quote or callout (round 2 B3 of both audits): Turn Into refuses on its lines, fence lines
    /// included, and acts on the quote's other lines.
    @Test func fencedCodeInAQuoteRefusesTurnInto() {
        for (note, fenced) in [
            ("> ```\n> a\n> b\n> ```\n", ["a", "b"]),
            ("> [!note] T\n> ```\n> a\n> b\n> ```\n\nAfter", ["a", "b"]),
            ("> ```\n> x\n> ```\n\nAfter", ["x"]),
            ("> Intro\n>\n> ~~~~\n> x\n> ~~~~\n\nAfter", ["x"]),
            ("> > ```\n> > x\n> > ```", ["x"]),
        ] {
            let string = note as NSString
            var starts = fenced.map { string.range(of: "> \($0)").location }
            var search = NSRange(location: 0, length: string.length)
            while case let found = string.range(of: "```", options: [], range: search), found.location != NSNotFound {
                starts.append(found.location)
                search = NSRange(location: NSMaxRange(found), length: string.length - NSMaxRange(found))
            }
            for start in starts {
                let caret = NSRange(location: start + 2, length: 0)
                #expect(BlockEdits.turnIntoRefusal(in: note, selection: caret) == .quotedCode, "\(note) at \(start)")
                #expect(BlockEdits.turnInto(.heading(1), in: note, selection: caret) == nil)
                #expect(BlockEdits.turnInto(.bodyText(""), in: note, selection: caret) == nil)
            }
        }
        // Only a bare run of three or more of the opener's marks, at least as long, closes; quoted lines after the
        // fence act again.
        for (note, free, code) in [
            ("> ```\n> x\n> ```\n> tail", "tail", "x"), ("> ````\n> ```\n> x\n> ````\n> tail", "tail", "x"),
            ("> ```\n> ``` not\n> x\n> ```\n> tail", "tail", "x"), ("> ``inline``\n> tail", "tail", nil),
            ("> ```\n> ~~~\n> x\n> ```\n> tail", "tail", "x"),
        ] {
            let string = note as NSString
            let tail = NSRange(location: string.range(of: free).location, length: 0)
            #expect(BlockEdits.turnIntoRefusal(in: note, selection: tail) == nil, "\(note)")
            if let code {
                let line = NSRange(location: string.range(of: "> \(code)\n").location + 2, length: 0)
                #expect(BlockEdits.turnIntoRefusal(in: note, selection: line) == .quotedCode, "\(note)")
            }
        }
        let intro = "> Intro\n>\n> ```\n> x\n> ```\n\nAfter"
        #expect(BlockEdits.turnIntoRefusal(in: intro, selection: NSRange(location: 3, length: 0)) == nil)
        #expect(BlockEdits.turnIntoRefusal(in: intro, selection: NSRange(location: 3, length: 12)) == .quotedCode)
        // A selection from a paragraph above into the quoted fence.
        let above = "Plans\n\n> ```\n> x\n> ```"
        #expect(BlockEdits.turnIntoRefusal(in: above, selection: NSRange(location: 0, length: 16)) == .quotedCode)
        // A block from a quoted fence goes after the whole quote, the fence unchanged.
        let edit = BlockEdits.insert(.divider, in: intro, selection: NSRange(location: 19, length: 0))
        #expect(
            edit.change.text.hasPrefix("> Intro\n>\n> ```\n> x\n> ```\n\n---"), "\(edit.change.text.debugDescription)")
        #expect(BlockEdits.plusBlock(in: intro, at: 19) == NSRange(location: 0, length: 25))
    }

    /// Two fences with no blank line between them stay two blocks (mutant J2).
    @Test func adjacentFencesAreNotJoined() {
        let note = "```\na\n```\n```\nb\n```"
        #expect(BlockEdits.plusBlock(in: note, at: 14) == NSRange(location: 10, length: 9))
        turn(.bodyText(""), "```\na\n```\n```\n‸b\n```", "```\na\n```\nb")
    }

    /// The rules the run audit's mutants T1 to T4 showed untested.
    @Test func turnIntoEdgeRules() {
        // T1: a quote with a lazy continuation line is already a quote, so Quote takes it off.
        turn(.quote, "«> a\nb»", "a\nb")
        // T2: a quote or callout right under a quote keeps a blank line, so it does not join that quote.
        turn(.quote, "> a\n# b‸", "> a\n\n> b", blocks: ["quote", "quote"])
        turn(.callout(type: "note"), "> a\n# b‸", "> a\n\n> [!note]\n> b")
        // T3: an indented line under a new list item joins it; a line at column 0 gets a blank line.
        turn(.bulletedList, "# Head‸\n  more", "- Head\n  more")
        turn(.bulletedList, "# Head‸\nmore", "- Head\n\nmore")
        // T4: a checklist item's nested lines move out by the item's content offset, not the task box: an indented
        // code block in the item stays code.
        turn(.bodyText(""), "- [ ] task‸\n      nested", "task\n    nested")
        let (text, selection) = Marked.parse("- [ ] task‸\n\n      nested")
        let edit = BlockEdits.turnInto(.bodyText(""), in: text, selection: selection)
        #expect(edit.map { shape($0.change.text) } == ["p task", "indented code"])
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
