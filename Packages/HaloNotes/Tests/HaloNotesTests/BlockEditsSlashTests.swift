import Foundation
import Testing

@testable import HaloNotes

/// Block components from "/" (design D2): decided on the note with the `/query` removed.
extension BlockEditsTests {
    @Test func slashWithTextAfterIt() {
        expectSlash(
            .divider, "Plans /divider‸ for Q3", "Plans  for Q3\n\n---\n\n‸", blocks: ["p Plans  for Q3", "rule"])
        expectSlash(table, "Plans /table‸ for Q3\nNext", "Plans  for Q3\n\nT‸\n\nNext")
    }

    @Test func slashAloneTakesItsLine() {
        expectSlash(table, "Intro\n\n/table‸", "Intro\n\nT‸\n\n", blocks: ["p Intro", "table"])
        expectSlash(table, "- /table‸", "T‸\n\n", blocks: ["table"])
        expectSlash(table, "- a\n- /table‸", "- a\n\nT‸\n\n", blocks: ["ul", "  li - a", "table"])
        expectSlash(table, "  /table‸", "T‸\n\n", blocks: ["table"])
    }

    @Test func slashOnAnEmptyLineBetweenBlocks() {
        expectSlash(
            table, "Intro\n/table‸\n2. Call Jon", "Intro\n\nT‸\n\n2. Call Jon",
            blocks: ["p Intro", "table", "ol", "  li 2. Call Jon"])
        expectSlash(
            table, "## Tuesday\n/table‸\n9:00 standup", "## Tuesday\n\nT‸\n\n9:00 standup",
            blocks: ["h2 Tuesday", "table", "p 9:00 standup"])
        expectSlash(table, "Intro\n/table‸\n===", "Intro\n\nT‸\n\n===", blocks: ["p Intro", "table", "p ==="])
        expectSlash(
            table, "Intro\n/table‸\n2026 goals", "Intro\n\nT‸\n\n2026 goals",
            blocks: ["p Intro", "table", "p 2026 goals"])
        expectSlash(table, "Intro\n/table‸\n---", "Intro\n\nT‸\n\n---", blocks: ["p Intro", "table", "rule"])
    }

    @Test func slashOnABlankLineInsideAnItem() {
        expectSlash(table, "- a\n/table‸\n  more", "- a\n\n  more\n\nT‸\n\n", blocks: ["ul", "  li - a", "table"])
    }

    /// `Intro`, `Second`, `2. Call Jon` with `Second` replaced by the query: the same bytes as above, so the same
    /// result as Return twice there (review round 13).
    @Test func slashOverASelectedLine() {
        let note = "Intro\nSecond\n2. Call Jon"
        let typed = (note as NSString).replacingCharacters(in: NSRange(location: 6, length: 6), with: "/table")
        let edit = BlockEdits.insert(table, in: typed, replacingQuery: NSRange(location: 6, length: 6))
        expectEdit(
            edit, from: typed, "Intro\n\nT‸\n\n2. Call Jon", blocks: ["p Intro", "table", "ol", "  li 2. Call Jon"])
    }

    @Test func slashAfterAHardBreak() {
        expectSlash(table, "Intro\\\n/table‸\nNext", "Intro\\\n\nT‸\n\nNext", blocks: ["p Intro\\", "table", "p Next"])
    }

    // MARK: A marker left under a paragraph line

    @Test func slashCommandAfterAMarkerUnderAParagraph() {
        expectSlash(table, "Plans\n- /table‸", "Plans\n\nT‸\n\n", blocks: ["p Plans", "table"])
        expectSlash(table, "Plans\n1. /table‸", "Plans\n\nT‸\n\n", blocks: ["p Plans", "table"])
        expectSlash(
            table, "Plans\n- /table‸\n  notes", "Plans\n\n- \n  notes\n\nT‸\n\n",
            blocks: ["p Plans", "ul", "  li -", "table"])
        for marker in ["* ", "+ ", "1) ", "2. "] {
            let edit = slash(table, "Plans\n" + marker + "/table")
            // `2. ` never interrupts a paragraph and the others are setext underlines or empty items, so each one
            // is read into `Plans` and gains the blank line, then its line is taken.
            #expect(edit.change.text == "Plans\n\n" + Marked.table2x1 + "\n\n", "\(marker)")
        }
    }

    @Test func markerUnderAQuoteParagraphKeepsTheQuotePrefix() {
        let edit = slash(table, "> Plans\n> - /table")
        expectEdit(
            edit, from: "> Plans\n> - /table", "> Plans\n>\n> - \n\nT‸\n\n", blocks: ["quote", "    li -", "table"])
        let quote = HaloMarkdown.parse(edit.change.text).blocks
        #expect(quote.contains { $0.kind == .paragraph && $0.depth == 0 } == false)
        #expect(quote.contains { if case .listItem = $0.kind { true } else { false } })
    }

    @Test func markerUnderAnItemsParagraphMakesTheListLoose() {
        let edit = slash(table, "- Plans\n  - /table")
        #expect(edit.change.text.hasPrefix("- Plans\n\n"))
        #expect(!shape(edit.change.text).contains { $0.contains("h2") })
    }

    @Test func markerThatStartsAnItemGetsNoBlankLine() {
        expectSlash(table, "Plans\n\n- /table‸", "Plans\n\nT‸\n\n")
        expectSlash(table, "- a\n- /table‸\n- b", "- a\n\nT‸\n\n- b")
    }

    // MARK: "/" and Insert agree

    /// Every empty-line and marker-only case: `/table` on the line gives the bytes and caret of Insert › Table
    /// from that line of the note with the query removed, with the blank line above a leftover marker.
    @Test func slashMatchesInsertOnEmptyBlocks() {
        let cases: [(note: String, offset: Int, blank: Int?)] = [
            ("Intro\n\n", 7, nil), ("- ", 2, nil), ("- a\n- ", 6, nil), ("  ", 2, nil), ("Intro\n\n\t", 8, nil),
            ("Intro\n\n2. Call Jon", 6, nil), ("## Tuesday\n\n9:00 standup", 11, nil), ("Intro\n\n===", 6, nil),
            ("Intro\n\n2026 goals", 6, nil), ("Intro\n\n---", 6, nil), ("- a\n\n  more", 4, nil),
            ("Intro\\\n\nNext", 7, nil), ("- a\n- \n- b", 6, nil), ("- a\n  - \n- b", 8, nil), ("- a\n\n- b", 4, nil),
            ("- a\n\n\n\n- b", 5, nil), ("## ", 3, nil), ("Plans\n\nNext", 6, nil),
            ("Plans\n- ", 8, 6), ("Plans\n1. ", 9, 6), ("Plans\n* ", 8, 6), ("Plans\n+ ", 8, 6), ("Plans\n1) ", 9, 6),
            ("Plans\n2. ", 9, 6), ("Plans\n- \n  notes", 8, 6), ("> Plans\n> - ", 12, 8),
        ]
        for item in cases {
            let typed = (item.note as NSString).replacingCharacters(
                in: NSRange(location: item.offset, length: 0), with: "/table")
            let fromSlash = BlockEdits.insert(
                table, in: typed, replacingQuery: NSRange(location: item.offset, length: 6))
            var removed = item.note
            var caret = item.offset
            if let blank = item.blank {
                let prefix = item.note.hasPrefix(">") ? ">\n" : "\n"
                removed = (removed as NSString).replacingCharacters(
                    in: NSRange(location: blank, length: 0), with: prefix)
                caret += (prefix as NSString).length
            }
            let fromInsert = BlockEdits.insert(table, in: removed, selection: NSRange(location: caret, length: 0))
            #expect(fromSlash.change.text == fromInsert.change.text, "\(item.note.debugDescription)")
            #expect(fromSlash.selection == fromInsert.selection, "\(item.note.debugDescription)")
            expectOnlyChanged(typed, fromSlash.change)
        }
    }

    @Test func embedOverASlashQuery() {
        let embed = BlockEdits.Component.embed("![[chart.png]]")
        expectSlash(embed, "Plans\n\n/image‸", "Plans\n\n![[chart.png]]\n\n‸")
        expectSlash(embed, "Plans /image‸ for Q3\nNext", "Plans  for Q3\n\n![[chart.png]]\n\n‸\n\nNext")
    }

    func slash(_ component: BlockEdits.Component, _ text: String) -> BlockEdits.Edit {
        let source = text as NSString
        let slash = source.range(of: "/", options: .backwards)
        var end = slash.location
        while end < source.length,
            !CharacterSet.whitespacesAndNewlines.contains(UnicodeScalar(source.character(at: end))!)
        {
            end += 1
        }
        return BlockEdits.insert(
            component, in: text, replacingQuery: NSRange(location: slash.location, length: end - slash.location))
    }
}
