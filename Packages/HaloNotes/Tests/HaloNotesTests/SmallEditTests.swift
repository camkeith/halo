import Foundation
import HaloNotes
import Testing

/// A deterministic generator (SplitMix64) so new block ids are known in tests.
struct SeededGenerator: RandomNumberGenerator {
    var state: UInt64

    mutating func next() -> UInt64 {
        state &+= 0x9E37_79B9_7F4A_7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
        z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
        return z ^ (z >> 31)
    }
}

/// `BlockIDs`, `TodayAppend` and `MentionLinker` (designs D9, D10, D17). Each case
/// checks that bytes outside the edit are unchanged.
@Suite struct SmallEditTests {
    func check(_ change: TextChange, _ before: String, _ expected: String) {
        #expect(change.text == expected)
        #expect(Array(change.text.utf8) == Array(expected.utf8))
        expectOnlyChanged(before, change)
    }

    func block(_ text: String, containing needle: String) throws -> Block {
        let location = (text as NSString).range(of: needle).location
        return try #require(
            HaloMarkdown.parse(text).blocks.last {
                NSLocationInRange(location, $0.range) && $0.kind != .list(ordered: false)
            })
    }

    // MARK: Block ids

    @Test func blockLink() throws {
        let before = "# Q1 planning\n\nHire two engineers.\nBy March.\n\nBudget is set.\n"
        let paragraph = try block(before, containing: "Hire two")
        var generator = SeededGenerator(state: 7)
        let result = try #require(BlockIDs.ensure(in: before, blockRange: paragraph.range, using: &generator))
        #expect(result.id.count == 6)
        #expect(result.id.allSatisfy { ($0.isASCII && $0.isLowercase) || $0.isNumber })
        let change = try #require(result.change)
        check(change, before, "# Q1 planning\n\nHire two engineers.\nBy March. ^\(result.id)\n\nBudget is set.\n")
        let reparsed = try block(change.text, containing: "Hire two")
        #expect(reparsed.blockID == result.id)
        #expect(HaloMarkdown.parse(change.text).links.isEmpty)

        // Asking again returns the same id and changes nothing.
        let again = try #require(BlockIDs.ensure(in: change.text, blockRange: reparsed.range))
        #expect(again.id == result.id)
        #expect(again.change == nil)
    }

    @Test func newIDsAreUniqueInTheNote() throws {
        let before = "One\n\nTwo\n"
        let two = try block(before, containing: "Two")
        var first = SeededGenerator(state: 42)
        let taken = try #require(BlockIDs.ensure(in: before, blockRange: two.range, using: &first)).id
        var same = SeededGenerator(state: 42)
        let next = try #require(BlockIDs.ensure(in: before, blockRange: two.range, existing: [taken], using: &same))
        #expect(next.id != taken)
    }

    @Test func listItemQuoteAndTableIDs() throws {
        var generator = SeededGenerator(state: 1)
        let list = "- first item\n  continues\n  - nested\n- second\n"
        let item = try #require(HaloMarkdown.parse(list).blocks.first { $0.kind == .listItem(ordered: false) })
        let itemResult = try #require(BlockIDs.ensure(in: list, blockRange: item.range, using: &generator))
        let itemChange = try #require(itemResult.change)
        check(itemChange, list, "- first item\n  continues ^\(itemResult.id)\n  - nested\n- second\n")
        #expect(HaloMarkdown.parse(itemChange.text).blocks.contains { $0.blockID == itemResult.id })

        let quote = "> Quoted\r\n> text\r\n\r\nAfter\r\n"
        let quoteBlock = try #require(HaloMarkdown.parse(quote).blocks.first { $0.kind == .blockQuote })
        let quoteResult = try #require(BlockIDs.ensure(in: quote, blockRange: quoteBlock.range, using: &generator))
        check(try #require(quoteResult.change), quote, "> Quoted\r\n> text ^\(quoteResult.id)\r\n\r\nAfter\r\n")

        let table = "| a | b |\r\n| - | - |\r\n| 1 | 2 |\r\n"
        let tableBlock = try #require(HaloMarkdown.parse(table).blocks.first { $0.kind == .table })
        let tableResult = try #require(BlockIDs.ensure(in: table, blockRange: tableBlock.range, using: &generator))
        let tableChange = try #require(tableResult.change)
        check(tableChange, table, "| a | b |\r\n| - | - |\r\n| 1 | 2 |\r\n\r\n^\(tableResult.id)\r\n")
        #expect(
            HaloMarkdown.parse(tableChange.text).blocks.contains { $0.kind == .table && $0.blockID == tableResult.id })
    }

    @Test func blocksThatCannotCarryAnIDAreRefused() throws {
        let text = "---\na: 1\n---\n\n***\n"
        for block in HaloMarkdown.parse(text).blocks {
            #expect(BlockIDs.ensure(in: text, blockRange: block.range) == nil, "\(block.kind)")
        }
        #expect(BlockIDs.ensure(in: "Text\n", blockRange: NSRange(location: 1, length: 2)) == nil)
    }

    // MARK: Today

    @Test func todayLine() {
        #expect(TodayAppend.line(text: "call the bank", time: "14:02") == "- 14:02 call the bank")
        #expect(TodayAppend.line(text: "first line\nsecond line", time: "14:02") == "- 14:02 first line\n  second line")
        #expect(TodayAppend.line(text: "a  \r\n\r\nb\n", time: "09:00") == "- 09:00 a\n\n  b")
    }

    @Test func multiLineDictation() {
        let before = "# Monday, 7 December 2026\n\n- 09:12 earlier\n"
        let line = TodayAppend.line(text: "first line\nsecond line", time: "14:02")
        let change = TodayAppend.appending(line, to: before)
        check(change, before, before + "- 14:02 first line\n  second line\n")
        let items = HaloMarkdown.parse(change.text).blocks.filter { $0.kind == .listItem(ordered: false) }
        #expect(items.count == 2)
    }

    @Test func blankLineBeforeWhenTheNoteDoesNotEndInAList() {
        let line = "- 14:02 call the bank"
        let cases: [(String, String)] = [
            ("", "- 14:02 call the bank\n"),
            ("\u{FEFF}", "\u{FEFF}- 14:02 call the bank\n"),
            ("# 2026-12-07", "# 2026-12-07\n\n- 14:02 call the bank\n"),
            ("# 2026-12-07\n", "# 2026-12-07\n\n- 14:02 call the bank\n"),
            ("Notes\n\n\n", "Notes\n\n\n- 14:02 call the bank\n"),
            ("- a", "- a\n- 14:02 call the bank\n"),
            ("- a\n", "- a\n- 14:02 call the bank\n"),
            ("---\ntags: [daily]\n---\n", "---\ntags: [daily]\n---\n\n- 14:02 call the bank\n"),
        ]
        for (before, after) in cases {
            check(TodayAppend.appending(line, to: before), before, after)
        }
    }

    @Test func crlfNoteGetsCrlf() {
        let before = "# Today\r\n\r\n- 09:00 a\r\n"
        let line = TodayAppend.line(text: "x\ny", time: "14:02")
        check(TodayAppend.appending(line, to: before), before, before + "- 14:02 x\r\n  y\r\n")
    }

    // MARK: Mentions

    @Test func aliasMention() {
        let before = "Bob said yes\n"
        let change = MentionLinker.link(occurrence: NSRange(location: 0, length: 3), in: before, title: "Robert Chen")
        check(change, before, "[[Robert Chen|Bob]] said yes\n")
        let link = HaloMarkdown.parse(change.text).links.first
        #expect(link?.target == "Robert Chen" && link?.display == "Bob")
    }

    @Test func mentionWithTheTitleAsWrittenOrInAnotherCase() {
        let exact = "Ask Robert Chen today\n"
        let range = (exact as NSString).range(of: "Robert Chen")
        check(
            MentionLinker.link(occurrence: range, in: exact, title: "Robert Chen"), exact,
            "Ask [[Robert Chen]] today\n")
        let lower = "Ask robert chen today\n"
        check(
            MentionLinker.link(occurrence: range, in: lower, title: "Robert Chen"), lower,
            "Ask [[Robert Chen|robert chen]] today\n")
    }
}
