import Testing

@testable import HaloCore

@Suite struct AskInputSpanTests {
    private let typed = [AskInputSpan(0..<10, .typed)]

    @Test func aPasteInsideTypedTextSplitsItsMark() {
        let marks = typed.replacing(4..<4, count: 3, with: [AskInputSpan(0..<3, .outside)])
        #expect(marks == [AskInputSpan(0..<4, .typed), AskInputSpan(4..<7, .outside), AskInputSpan(7..<13, .typed)])
        // Typing inside the paste splits that one, and deleting it all joins the typed parts again.
        #expect(
            marks.replacing(5..<5, count: 1, with: [AskInputSpan(0..<1, .typed)]).map(\.range)
                == [0..<4, 4..<5, 5..<6, 6..<8, 8..<14])
        #expect(marks.replacing(4..<7, count: 0) == typed)
        #expect(marks.replacing(0..<13, count: 0).isEmpty)
    }

    @Test func textWithoutAMarkLeavesAGap() {
        #expect(typed.replacing(4..<6, count: 2) == [AskInputSpan(0..<4, .typed), AskInputSpan(6..<10, .typed)])
        #expect(typed.replacing(10..<10, count: 2) == typed)
        #expect([].replacing(0..<0, count: 2, with: [AskInputSpan(0..<2, .typed)]) == [AskInputSpan(0..<2, .typed)])
    }

    @Test func twoDictationsStayApart() {
        let first = [AskInputSpan(0..<2, .dictated, dictationID: "a")]
        let both = first.replacing(2..<2, count: 2, with: [AskInputSpan(0..<2, .dictated, dictationID: "b")])
        #expect(both.count == 2)
        #expect(first.replacing(2..<2, count: 2, with: first) == [AskInputSpan(0..<4, .dictated, dictationID: "a")])
    }

    @Test func aCorrectionTakesTheLowestMark() {
        let spoken = AskInputSpan(10..<14, .dictated, dictationID: "a")
        let marks = typed + [spoken, AskInputSpan(14..<20, .outside)]
        #expect(marks.lowest(in: 2..<5, count: 4) == [AskInputSpan(0..<4, .typed)])
        #expect(marks.lowest(in: 8..<12, count: 1) == [AskInputSpan(0..<1, .dictated, dictationID: "a")])
        #expect(marks.lowest(in: 8..<15, count: 1) == [AskInputSpan(0..<1, .outside)])
        #expect(marks.lowest(in: 18..<21, count: 1).isEmpty, "a part has no mark")
        #expect(marks.lowest(in: 3..<3, count: 1).isEmpty, "nothing was replaced")
    }

    @Test func theLowerOfTwoMarksWins() {
        let other = [AskInputSpan(2..<4, .outside), AskInputSpan(4..<6, .typed)]
        #expect(typed.lowered(by: other) == other)
        #expect(other.lowered(by: typed) == other)
        #expect(typed.lowered(by: []).isEmpty)
    }

    @Test(arguments: [
        ("abcdefghij", [0..<10]), ("abXdefghij", [0..<2, 3..<10]), ("abcdefghijk", [0..<10]), ("cdefghij", [0..<8]),
        ("", []), ("abcdabcdefghij", [0..<4, 8..<14]),
    ])
    func onlyTheUnchangedEndsKeepTheirMarks(new: String, kept: [Range<Int>]) {
        #expect(typed.carried(from: "abcdefghij", to: new).map(\.range) == kept)
    }
}
