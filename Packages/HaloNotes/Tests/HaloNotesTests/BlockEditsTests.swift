import Foundation
import Testing

@testable import HaloNotes

/// Placing block components (add-notes-live-editing design D2). Each case checks the bytes and caret, that only
/// the edit's ranges changed (`expectOnlyChanged`), and, where it names blocks, the `HaloMarkdown` parse.
@Suite struct BlockEditsTests {
    let table = BlockEdits.Component.table(columns: 2, rows: 1)

    // MARK: Basics and line endings

    @Test func tableAfterParagraph() {
        expectInsert(table, "Plans‸", "Plans\n\nT‸\n\n", blocks: ["p Plans", "table"])
        expectInsert(table, "Plans‸\n\nNext", "Plans\n\nT‸\n\nNext", blocks: ["p Plans", "table", "p Next"])
        expectInsert(table, "Plans‸\n", "Plans\n\nT‸\n\n", blocks: ["p Plans", "table"])
    }

    @Test func crlfKeepsItsLineEnding() {
        expectInsert(table, "Plans‸\nNext", "Plans\n\nT‸\n\nNext", blocks: ["p Plans", "table", "p Next"], crlf: true)
        expectInsert(.divider, "Intro\nPlans‸", "Intro\nPlans\n\n---\n\n‸", blocks: ["p Intro", "rule"], crlf: true)
        expectInsert(.checklist, "- a‸\n- b", "- a\n- [ ] ‸\n- b", crlf: true)
        expectInsert(.codeBlock(language: "swift"), "Plans‸\n", "Plans\n\n```swift\n‸\n```\n\n", crlf: true)
        expectInsert(.callout(type: "tip"), "Plans‸\n", "Plans\n\n> [!tip]\n> ‸\n\n", crlf: true)
    }

    @Test func componentForms() {
        expectInsert(.heading(2), "Plans‸", "Plans\n\n## ‸", blocks: ["p Plans", "h2 "])
        expectInsert(.quote, "Plans‸", "Plans\n\n> ‸\n\n", blocks: ["p Plans", "quote"])
        expectInsert(.codeBlock(language: ""), "Plans‸", "Plans\n\n```\n‸\n```\n\n", blocks: ["p Plans", "fence"])
        expectInsert(
            .table(columns: 3, rows: 2), "Plans‸",
            "Plans\n\n| Column 1 | Column 2 | Column 3 |\n| --- | --- | --- |\n| ‸ |  |  |\n|  |  |  |\n\n",
            blocks: ["p Plans", "table"])
        expectInsert(.bulletedList, "Plans‸", "Plans\n\n- ‸", blocks: ["p Plans", "ul", "  li -"])
        expectInsert(.numberedList, "Plans‸", "Plans\n\n1. ‸", blocks: ["p Plans", "ol", "  li 1."])
    }

    // MARK: Units

    @Test func dividerNeverMakesASetextHeading() {
        expectInsert(.divider, "Plans‸", "Plans\n\n---\n\n‸", blocks: ["p Plans", "rule"])
        expectInsert(.divider, "Plans‸\n\nNext", "Plans\n\n---\n\n‸\n\nNext", blocks: ["p Plans", "rule", "p Next"])
        expectInsert(.divider, "Plans‸\nNext", "Plans\n\n---\n\n‸\n\nNext", blocks: ["p Plans", "rule", "p Next"])
        // Text typed on the caret's line is a paragraph of its own.
        let edit = BlockEdits.insert(.divider, in: "Plans\n\nNext", selection: NSRange(location: 5, length: 0))
        let typed = (edit.change.text as NSString).replacingCharacters(in: edit.selection, with: "Later")
        #expect(shape(typed) == ["p Plans", "rule", "p Later", "p Next"])
    }

    @Test func embedIsAUnit() {
        let embed = BlockEdits.Component.embed("![[chart.png]]")
        expectInsert(embed, "Plans‸", "Plans\n\n![[chart.png]]\n\n‸")
        expectInsert(embed, "Plans‸\nNext", "Plans\n\n![[chart.png]]\n\n‸\n\nNext")
        let edit = BlockEdits.insert(embed, in: "Plans\nNext", selection: NSRange(location: 2, length: 0))
        #expect(edit.change.replacements.count == 1)
        let typed = (edit.change.text as NSString).replacingCharacters(in: edit.selection, with: "Later")
        #expect(shape(typed) == ["p Plans", "p ![[chart.png]]", "p Later", "p Next"])
        // From the "+" beside a block that is not the caret's: one contiguous change after that block.
        let plus = BlockEdits.insert(embed, in: "Plans\n\nNext\n\nLater", selection: NSRange(location: 5, length: 0))
        #expect(plus.change.replacements.count == 1)
        #expect(plus.change.text == "Plans\n\n![[chart.png]]\n\n\n\nNext\n\nLater")
    }

    @Test func embedFromMidLineGoesWhereATableGoes() {
        for note in ["Plans for Q3\nNext", "- a\n  - a1\n- b", "> a\n> b", "Plans\n2. Call Jon"] {
            for offset in [1, 3] {
                let caret = NSRange(location: offset, length: 0)
                let embed = BlockEdits.insert(.embed("![[a.png]]"), in: note, selection: caret)
                let table = BlockEdits.insert(table, in: note, selection: caret)
                #expect(embed.change.replacements.first?.original == table.change.replacements.first?.original)
            }
        }
    }

    @Test func unitAndCodeAtTheNotesEnd() {
        expectInsert(.divider, "Plans\n‸", "Plans\n\n---\n\n‸")
        expectInsert(table, "Plans\n\n‸", "Plans\n\nT‸\n\n")
        expectInsert(.quote, "Plans‸", "Plans\n\n> ‸\n\n")
        expectInsert(
            .callout(type: "note"), "Plans‸", "Plans\n\n> [!note]\n> ‸\n\n", blocks: ["p Plans", "callout note"])
    }

    // MARK: Front matter

    @Test func dividerInAnEmptyNote() {
        expectInsert(.divider, "‸", "\n---\n\n‸", blocks: ["rule"])
        expectInsert(
            .divider, "\n---\n\nPara‸", "\n---\n\nPara\n\n---\n\n‸", blocks: ["rule", "p Para", "rule"])
        let text = BlockEdits.insert(.divider, in: "\n---\n\nPara", selection: NSRange(location: 10, length: 0))
            .change.text
        #expect(BlockScanner.scanAll(text as NSString).first?.kind == .thematicBreak)
    }

    @Test func dividerBelowADividerThatStartsTheNote() {
        let edit = BlockEdits.insert(.divider, in: "---\n\nPlans", selection: NSRange(location: 10, length: 0))
        expectEdit(edit, from: "---\n\nPlans", "\n---\n\nPlans\n\n---\n\n‸", blocks: ["rule", "p Plans", "rule"])
        #expect(edit.change.replacements.count == 2)
        expectInsert(.divider, "----\n\nPlans‸", "----\n\nPlans\n\n---\n\n‸", blocks: ["rule", "p Plans", "rule"])
        expectInsert(.divider, " ---\n\nPlans‸", " ---\n\nPlans\n\n---\n\n‸", blocks: ["rule", "p Plans", "rule"])
    }

    @Test func dividerAfterAByteOrderMark() {
        let note = "\u{FEFF}---\n\nPlans"
        let edit = BlockEdits.insert(.divider, in: note, selection: NSRange(location: 11, length: 0))
        expectEdit(edit, from: note, "\u{FEFF}\n---\n\nPlans\n\n---\n\n‸")
        #expect(BlockScanner.scanAll(edit.change.text as NSString).allSatisfy { $0.kind != .frontMatter })
    }

    // MARK: Neighbors and selections

    @Test func blocksUnderATable() {
        let rows = "| a | b |\n| --- | --- |\n| 1 | 2 |\n"
        expectInsert(table, rows + "‸", rows + "\nT‸\n\n", blocks: ["table", "table"])
        expectInsert(.divider, rows + "‸", rows + "\n---\n\n‸", blocks: ["table", "rule"])
    }

    @Test func blankLineAfterHeadingsAndQuotes() {
        expectInsert(
            .codeBlock(language: ""), "# Title‸\nBody", "# Title\n\n```\n‸\n```\n\nBody",
            blocks: ["h1 Title", "fence", "p Body"])
        expectInsert(table, "> a‸", "> a\n\nT‸\n\n", blocks: ["quote", "table"])
    }

    @Test func selectionKeepsItsText() {
        expectInsert(table, "«Plans» for Q3", "Plans for Q3\n\nT‸\n\n", blocks: ["p Plans for Q3", "table"])
        // A selection that ends at the next line's start counts only the lines before it.
        expectInsert(table, "«Plans\n»Next", "Plans\n\nT‸\n\nNext", blocks: ["p Plans", "table", "p Next"])
        expectInsert(table, "Plans\n‸Next", "Plans\nNext\n\nT‸\n\n")
    }

    @Test func caretInsideALine() {
        expectInsert(table, "Plans‸ for Q3", "Plans for Q3\n\nT‸\n\n")
        expectInsert(table, "‸Plans for Q3", "Plans for Q3\n\nT‸\n\n")
    }

    @Test func emptyMarkersAreTaken() {
        expectInsert(table, "- a\n- ‸", "- a\n\nT‸\n\n", blocks: ["ul", "  li - a", "table"])
        expectInsert(table, "Intro\n\n# ‸", "Intro\n\nT‸\n\n", blocks: ["p Intro", "table"])
        expectInsert(table, "- a\n  - ‸", "- a\n\nT‸\n\n", blocks: ["ul", "  li - a", "table"])
        expectInsert(table, "## ‸", "T‸\n\n", blocks: ["table"])
        expectInsert(table, "Plans\n‸\nNext", "Plans\n\nT‸\n\nNext", blocks: ["p Plans", "table", "p Next"])
        expectInsert(
            table, "- a\n- ‸\n- b", "- a\n\nT‸\n\n- b", blocks: ["ul", "  li - a", "table", "ul", "  li - b"])
        expectInsert(
            table, "- a\n  - ‸\n- b", "- a\n\nT‸\n\n- b", blocks: ["ul", "  li - a", "table", "ul", "  li - b"])
        expectInsert(
            table, "- a\n‸\n- b", "- a\n\nT‸\n\n- b", blocks: ["ul", "  li - a", "table", "ul", "  li - b"])
        expectInsert(
            table, "- a\n\n‸\n\n- b", "- a\n\nT‸\n\n- b", blocks: ["ul", "  li - a", "table", "ul", "  li - b"])
        expectInsert(table, "Intro\n\n  ‸", "Intro\n\nT‸\n\n")
        expectInsert(table, "Intro\n\n\t‸", "Intro\n\nT‸\n\n")
    }

    @Test func emptyLinesThatAreKept() {
        expectInsert(
            table, "- a\n  - a1\n  - ‸\n  - a2", "- a\n  - a1\n  - \n  - a2\n\nT‸\n\n",
            blocks: ["ul", "  li - a", "    li - a1", "    li -", "    li - a2", "table"])
        expectInsert(table, "- ‸\n  - x", "- \n  - x\n\nT‸\n\n", blocks: ["ul", "  li -", "    li - x", "table"])
        expectInsert(
            table, "- a\n‸\n  - a1", "- a\n\n  - a1\n\nT‸\n\n", blocks: ["ul", "  li - a", "    li - a1", "table"])
        expectInsert(table, "> a\n>‸\n> b", "> a\n>\n> b\n\nT‸\n\n", blocks: ["quote", "table"])
        expectInsert(table, "Plans\n- ‸", "Plans\n- \n\nT‸\n\n", blocks: ["h2 Plans", "table"])
        // A `>` line that ends a quote is part of it, not an empty quote block.
        expectInsert(table, "> a\n>‸", "> a\n>\n\nT‸\n\n", blocks: ["quote", "table"])
    }

    @Test func plusBesideATableGoesAfterItsLastRow() {
        let rows = "| a | b |\n| --- | --- |\n| 1 | 2 |\n| 3 | 4 |"
        for offset in [2, 30, 40] {
            let edit = BlockEdits.insert(.divider, in: rows, selection: NSRange(location: offset, length: 0))
            expectEdit(edit, from: rows, rows + "\n\n---\n\n‸", blocks: ["table", "rule"])
        }
    }

    // MARK: Lists

    @Test func tableBetweenListItems() {
        expectInsert(
            table, "- a\n- b‸\n- c", "- a\n- b\n\nT‸\n\n- c",
            blocks: ["ul", "  li - a", "  li - b", "table", "ul", "  li - c"])
        expectInsert(
            table, "1. a‸\n2. b", "1. a\n\nT‸\n\n2. b", blocks: ["ol", "  li 1. a", "table", "ol", "  li 2. b"])
    }

    @Test func sameKindListItemsJoinTheList() {
        expectInsert(
            .checklist, "- a\n- b‸\n- c", "- a\n- b\n- [ ] ‸\n- c",
            blocks: ["ul", "  li - a", "  li - b", "  li - [ ]", "  li - c"])
        expectInsert(
            .numberedList, "1. a‸\n2. b", "1. a\n2. ‸\n3. b", blocks: ["ol", "  li 1. a", "  li 2.", "  li 3. b"])
        expectInsert(
            .numberedList, "1. a‸\n- b", "1. a\n2. ‸\n- b", blocks: ["ol", "  li 1. a", "  li 2.", "ul", "  li - b"])
        expectInsert(.numberedList, "1. a‸\n1. b", "1. a\n1. ‸\n1. b")
        expectInsert(.numberedList, "1. a\n1. b‸", "1. a\n1. b\n1. ‸")
        expectInsert(.numberedList, "9. a‸", "9. a\n10. ‸")
        expectInsert(.numberedList, "9) a‸", "9) a\n10) ‸")
        expectInsert(.numberedList, "1. a‸\n2. b\n7. c", "1. a\n2. ‸\n2. b\n7. c")
        expectInsert(.bulletedList, "* a‸", "* a\n* ‸")
        expectInsert(.bulletedList, "- a‸\n\nPara", "- a\n- ‸\n\nPara", blocks: ["ul", "  li - a", "  li -", "p Para"])
        expectInsert(
            .checklist, "- a‸\n  - a1", "- a\n  - a1\n- [ ] ‸", blocks: ["ul", "  li - a", "    li - a1", "  li - [ ]"])
        // Items written after spaces are one placement block (the wide clause), so the item goes after both.
        expectInsert(.bulletedList, "  - a‸\n  - b", "  - a\n  - b\n  - ‸")
    }

    @Test func otherListKindsGetABlankLine() {
        expectInsert(
            .checklist, "* a\n* b‸", "* a\n* b\n\n- [ ] ‸", blocks: ["ul", "  li * a", "  li * b", "ul", "  li - [ ]"])
        expectInsert(.numberedList, "- a‸", "- a\n\n1. ‸", blocks: ["ul", "  li - a", "ol", "  li 1."])
    }

    // MARK: The caret rule's boundaries

    @Test func listItemsKeepTheirNestedLines() {
        expectInsert(
            table, "- a‸\n  - a1\n- b", "- a\n  - a1\n\nT‸\n\n- b",
            blocks: ["ul", "  li - a", "    li - a1", "table", "ul", "  li - b"])
        expectInsert(
            table, "- a‸\n  > quoted\n  - a1\n- b", "- a\n  > quoted\n  - a1\n\nT‸\n\n- b",
            blocks: ["ul", "  li - a", "    li - a1", "table", "ul", "  li - b"])
        expectInsert(
            table, "- a‸\n  ## Sub\n  more\n- b", "- a\n  ## Sub\n  more\n\nT‸\n\n- b",
            blocks: ["ul", "  li - a", "  h2 Sub", "table", "ul", "  li - b"])
        expectInsert(
            table, "1. One‸\n   > quote\n2. Two", "1. One\n   > quote\n\nT‸\n\n2. Two",
            blocks: ["ol", "  li 1. One", "table", "ol", "  li 2. Two"])
        expectInsert(
            table, "- a‸\n  ***\n- b", "- a\n  ***\n\nT‸\n\n- b", blocks: ["ul", "  li - a", "table", "ul", "  li - b"])
        expectInsert(
            table, "10. a‸\n    - a1", "10. a\n    - a1\n\nT‸\n\n",
            blocks: ["ol", "  li 10. a", "    li - a1", "table"])
        expectInsert(
            table, "- a\n  - a1‸\n    - a2\n- b", "- a\n  - a1\n    - a2\n\nT‸\n\n- b",
            blocks: ["ul", "  li - a", "    li - a1", "      li - a2", "table", "ul", "  li - b"])
        expectInsert(table, " - a‸\n - b", " - a\n - b\n\nT‸\n\n", blocks: ["ul", "  li - a", "  li - b", "table"])
        expectInsert(table, "- a‸\n  more", "- a\n  more\n\nT‸\n\n", blocks: ["ul", "  li - a", "table"])
        expectInsert(table, "- a‸\nmore", "- a\nmore\n\nT‸\n\n", blocks: ["ul", "  li - a", "table"])
        expectInsert(table, "- a‸\n\n- b", "- a\n\nT‸\n\n- b", blocks: ["ul", "  li - a", "table", "ul", "  li - b"])
        expectInsert(
            table, "- a‸\n  # H\n  > q\n  ```\n  code\n  ```", "- a\n  # H\n  > q\n  ```\n  code\n  ```\n\nT‸\n\n",
            blocks: ["ul", "  li - a", "  h1 H", "table"])
    }

    @Test func plusBesideABlockPlacesFromItsLastLine() {
        expectInsert(table, "- a‸\n- b", "- a\n\nT‸\n\n- b", blocks: ["ul", "  li - a", "table", "ul", "  li - b"])
        expectInsert(
            table, "Para\n\n    code1‸\n\n    code2", "Para\n\n    code1\n\n    code2\n\nT‸\n\n",
            blocks: ["p Para", "indented code", "table"])
        #expect(BlockEdits.plusBlock(in: "- a\n- b", at: 1) == NSRange(location: 0, length: 3))
        #expect(BlockEdits.plusBlock(in: "Plans\nNext\nLater", at: 7) == NSRange(location: 6, length: 4))
        #expect(BlockEdits.plusBlock(in: "Plans\n2nd\nLater", at: 1) == NSRange(location: 0, length: 9))
    }

    @Test func setextHeadingsStayWhole() {
        expectInsert(table, "Plans‸\nNext\n===", "Plans\nNext\n===\n\nT‸\n\n", blocks: ["h1 Plans Next", "table"])
        expectInsert(
            table, "Intro\n\n---\nPlans‸\n---", "Intro\n\n---\nPlans\n---\n\nT‸\n\n",
            blocks: ["p Intro", "rule", "h2 Plans", "table"])
    }

    @Test func linesTypedWithReturn() {
        expectInsert(
            table, "Plans‸\nNext\nLater", "Plans\n\nT‸\n\nNext\nLater", blocks: ["p Plans", "table", "p Next"])
        expectInsert(
            table, "Plans\nNext‸\nLater", "Plans\nNext\n\nT‸\n\nLater", blocks: ["p Plans", "table", "p Later"])
        for next in ["Équipe", "E\u{301}quipe", "会議", "𠀋"] {
            expectInsert(table, "Plans‸\n" + next, "Plans\n\nT‸\n\n" + next, blocks: ["p Plans", "table", "p " + next])
        }
        expectInsert(table, "Plans  ‸\nNext", "Plans  \n\nT‸\n\nNext", blocks: ["p Plans", "table", "p Next"])
    }

    @Test func linesThatStayWithTheLineAbove() {
        for note in ["Plans\n2. Call Jon", "Plans\n*Next*", "Plans\\\nNext", "**Q3\nplans**", "Plans\nNext ^plans"] {
            let caret = NSRange(location: 2, length: 0)
            let edit = BlockEdits.insert(table, in: note, selection: caret)
            expectEdit(edit, from: note, note + "\n\nT‸\n\n")
        }
    }

    @Test func headerRowIsNotACut() {
        let note = "Plans\nName | Age\n--- | ---"
        let edit = BlockEdits.insert(table, in: note, selection: NSRange(location: 2, length: 0))
        #expect(edit.change.replacements.first?.original.location != 5)
    }

    @Test func longOutlineFromOneScan() {
        let nested = Array(repeating: "  - n", count: 2_000).joined(separator: "\n")
        let note = "- root\n" + nested
        let edit = BlockEdits.insert(table, in: note, selection: NSRange(location: 3, length: 0))
        expectEdit(edit, from: note, note + "\n\nT‸\n\n")
    }

    // MARK: Open fences at the note's end

    @Test func openFenceClosesAtTheEnd() {
        expectInsert(table, "```\ncode\n‸", "```\ncode\n\n```\n\nT‸\n\n", blocks: ["fence", "table"])
        expectInsert(table, "```swift\ncode‸", "```swift\ncode\n```\n\nT‸\n\n", blocks: ["fence", "table"])
        expectInsert(table, "~~~~\ncode‸", "~~~~\ncode\n~~~~\n\nT‸\n\n", blocks: ["fence", "table"])
        expectInsert(
            table, "- a‸\n  ```\n  code", "- a\n  ```\n  code\n  ```\n\nT‸\n\n", blocks: ["ul", "  li - a", "table"])
    }

    // MARK: Body text

    @Test func bodyText() {
        expectInsert(.bodyText(""), "Intro\n\n## ‸", "Intro\n\n‸")
        expectInsert(.bodyText(""), "## Plans‸", "## Plans\n\n‸")
        expectInsert(.bodyText(""), "Plans‸\nNext", "Plans\n\n‸\n\nNext")
        expectInsert(.bodyText(""), "- a‸\n  - a1", "- a\n  - a1\n\n‸")
        let edit = BlockEdits.insert(.bodyText(""), in: "Plans\nNext", selection: NSRange(location: 2, length: 0))
        let typed = (edit.change.text as NSString).replacingCharacters(in: edit.selection, with: "Later")
        #expect(shape(typed) == ["p Plans", "p Later", "p Next"])
    }

    // MARK: Quotes and callouts

    @Test func quotesAndCalloutsStayWhole() {
        for offset in [1, 5, 9] {
            let edit = BlockEdits.insert(table, in: "> a\n> b\n> c", selection: NSRange(location: offset, length: 0))
            expectEdit(edit, from: "> a\n> b\n> c", "> a\n> b\n> c\n\nT‸\n\n", blocks: ["quote", "table"])
        }
        let callout = "> [!tip] Before you ship\n> Run the tests"
        for offset in [3, 12, 28] {
            let edit = BlockEdits.insert(table, in: callout, selection: NSRange(location: offset, length: 0))
            expectEdit(edit, from: callout, callout + "\n\nT‸\n\n", blocks: ["callout tip", "table"])
        }
    }

    // MARK: Regions and helpers

    @Test func regions() {
        let note = "---\ntitle: a\n---\n\nPlans\n\n```\ncode\n```\n\n| a | b |\n| --- | --- |\n| 1 | 2 |"
        let source = note as NSString
        func region(_ word: String) -> BlockEdits.Region {
            BlockEdits.region(in: note, selection: NSRange(location: source.range(of: word).location, length: 0))
        }
        #expect(region("title") == .frontMatter)
        #expect(region("Plans") == .body)
        #expect(region("code") == .codeBlock)
        #expect(region("| 1") == .table)
        let span = NSRange(location: source.range(of: "Plans").location, length: source.range(of: "| 1").location - 10)
        #expect(BlockEdits.region(in: note, selection: span) == .table)
    }

    @Test func codeLanguages() {
        for good in ["swift", "c++", "c#", "objective-c", "x.y", "Python3"] {
            #expect(BlockEdits.isValidCodeLanguage(good))
        }
        for bad in ["", "two words", "a`b", "ü", "a{b"] {
            #expect(!BlockEdits.isValidCodeLanguage(bad))
        }
    }

    /// Regions the run audit's mutants B12 and B13b showed untested: code wins over the properties for a selection
    /// that touches both, and a blank line in a fence, closed or open, reads as code.
    @Test func regionEdges() {
        let properties = "---\ntitle: x\n---\n```\ncode\n```"
        #expect(BlockEdits.region(in: properties, selection: NSRange(location: 5, length: 18)) == .codeBlock)
        #expect(BlockEdits.region(in: properties, selection: NSRange(location: 5, length: 0)) == .frontMatter)
        // A blank line inside the properties, and one in properties left open, are the properties.
        let blank = "---\ntitle: x\n\ntags: a\n---\n\nPlans"
        #expect(BlockEdits.region(in: blank, selection: NSRange(location: 13, length: 0)) == .frontMatter)
        #expect(BlockEdits.region(in: "---\ntitle: x\n\ntags: a", selection: NSRange(location: 13, length: 0)) == .body)
        for (text, at) in [
            ("```\ncode\n\nmore\n```", 9), ("```\ncode\n\n", 9), ("```\ncode\n\n\nmore", 10),
            ("Plans\n\n```\ncode\n\n\nmore\n```\n\nNext", 18),
        ] {
            #expect(BlockEdits.region(in: text, selection: NSRange(location: at, length: 0)) == .codeBlock, "\(text)")
        }
        #expect(BlockEdits.region(in: "```\ncode\n```\n\nNext", selection: NSRange(location: 13, length: 0)) == .body)
    }

    @Test func pipesAreEscaped() {
        #expect(BlockEdits.escapingPipes("[[Roadmap|the plan]]") == "[[Roadmap\\|the plan]]")
        #expect(BlockEdits.escapingPipes("a\\|b") == "a\\|b")
        #expect(BlockEdits.escapingPipes("a\\\\|b") == "a\\\\\\|b")
    }

    /// Words for one table cell: every kind of line break is one space and pipes are escaped, so the row stays one
    /// row with its cells (slice 1 product and run audits).
    @Test func tableCellTextStaysInTheRow() {
        #expect(BlockEdits.tableCellText("one\ntwo") == "one two")
        #expect(BlockEdits.tableCellText("one\r\ntwo\rthree\u{2028}four\u{2029}five") == "one two three four five")
        #expect(BlockEdits.tableCellText("a|b\n\nc") == "a\\|b  c")
        #expect(BlockEdits.tableCellText("plain") == "plain")
        let row = "| A | B |\n| --- | --- |\n| x | y |"
        let inserted = (row as NSString).replacingCharacters(
            in: NSRange(location: 27, length: 0), with: BlockEdits.tableCellText(" one\ntwo | three"))
        #expect(inserted == "| A | B |\n| --- | --- |\n| x one two \\| three | y |")
        #expect(shape(inserted) == shape(row))
    }
}
