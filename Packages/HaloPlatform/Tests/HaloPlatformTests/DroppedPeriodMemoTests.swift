import Foundation
import HaloCore
import HaloPlatform
import Testing

@Suite struct DroppedPeriodMemoTests {
    private func context(_ before: String, token: String = "element-1", after: String = "") -> CaretContext {
        CaretContext(before: before, after: after, elementToken: token)
    }

    @Test func theSameTailRepairsThePeriod() throws {
        let memo = try #require(DroppedPeriodMemo.make(inserted: "On my way", elementToken: "element-1"))
        #expect(memo.repairs(context: context("On my way"), newText: "Be there at five"))
        #expect(memo.units == 9)
    }

    @Test func onlyTheLastSixteenUnitsAreMeasured() throws {
        let long = "I will be there in about ten minutes or so"
        let memo = try #require(DroppedPeriodMemo.make(inserted: long, elementToken: "element-1"))
        #expect(memo.units == DroppedPeriodMemo.limit)
        #expect(
            memo.repairs(context: context("Something else entirely " + String(long.suffix(16))), newText: "Then home"))
    }

    @Test func typingInBetweenStopsIt() throws {
        let memo = try #require(DroppedPeriodMemo.make(inserted: "On my way", elementToken: "element-1"))
        #expect(!memo.repairs(context: context("On my way!"), newText: "Be there"))
        #expect(!memo.repairs(context: context("On my wa"), newText: "Be there"))
        #expect(!memo.repairs(context: context(""), newText: "Be there"))
    }

    @Test func anotherElementStopsIt() throws {
        let memo = try #require(DroppedPeriodMemo.make(inserted: "On my way", elementToken: "element-1"))
        #expect(!memo.repairs(context: context("On my way", token: "element-2"), newText: "Be there"))
    }

    @Test func newWordsThatStartWithPunctuationStopIt() throws {
        let memo = try #require(DroppedPeriodMemo.make(inserted: "On my way", elementToken: "element-1"))
        for text in [", then home", "... then home", "!", "\u{2026} later", ""] {
            #expect(!memo.repairs(context: context("On my way"), newText: text), "\(text) should not repair")
        }
        #expect(memo.repairs(context: context("On my way"), newText: "  Be there"))
    }

    @Test func emptyInsertedTextKeepsNoMemo() {
        #expect(DroppedPeriodMemo.make(inserted: "", elementToken: "element-1") == nil)
    }

    @Test func theMemoKeepsNoText() throws {
        let memo = try #require(DroppedPeriodMemo.make(inserted: "Meet Cameron at five", elementToken: "element-1"))
        let mirror = String(describing: memo)
        #expect(!mirror.contains("Cameron"))
        #expect(!mirror.contains("five"))
    }

    @Test func theRepairedContextReadsAsIfThePeriodWereThere() throws {
        let memo = try #require(DroppedPeriodMemo.make(inserted: "On my way", elementToken: "element-1"))
        let repaired = memo.repaired(context("On my way", after: " rest"))
        #expect(repaired.before == "On my way.")
        #expect(repaired.after == " rest")
        #expect(repaired.elementToken == "element-1")
    }

    @Test(arguments: ["\u{1F600}", "\u{4ECA}\u{65E5}\u{306F}\u{9023}\u{7D61}\u{3057}\u{307E}\u{3059}", "a"])
    func anyScriptMeasuresWithoutLosingAUnit(inserted: String) throws {
        let memo = try #require(DroppedPeriodMemo.make(inserted: inserted, elementToken: "element-1"))
        #expect(memo.units == min(DroppedPeriodMemo.limit, inserted.utf16.count))
        #expect(memo.repairs(context: context(inserted), newText: "Next"))
    }
}
