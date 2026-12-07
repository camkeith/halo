import CoreFoundation
import HaloCore
import HaloPlatform
import Testing

struct CaretContextRangesTests {
    private func caret(_ location: Int) -> CFRange { CFRange(location: location, length: 0) }

    /// What the live read gives for `field` with the caret at `location`: the ranges, then the units in them.
    private func read(_ field: String, caret location: Int) -> (before: String, after: String)? {
        let units = Array(field.utf16)
        guard let ranges = CaretContext.ranges(selection: caret(location), length: units.count) else { return nil }
        let before = Array(units[ranges.before.location..<ranges.before.location + ranges.before.length])
        let after = Array(units[ranges.after.location..<ranges.after.location + ranges.after.length])
        return (CaretContext.beforeText(before), CaretContext.afterText(after))
    }

    @Test func middleOfALongFieldGives16BeforeAnd8After() throws {
        let ranges = try #require(CaretContext.ranges(selection: caret(50), length: 100))
        #expect(ranges.before.location == 34)
        #expect(ranges.before.length == 16)
        #expect(ranges.after.location == 50)
        #expect(ranges.after.length == 8)
    }

    @Test func caretAtTheStartGivesAnEmptyBefore() throws {
        let ranges = try #require(CaretContext.ranges(selection: caret(0), length: 100))
        #expect(ranges.before.length == 0)
        #expect(ranges.after.length == 8)
    }

    @Test func caretAtTheEndGivesAnEmptyAfter() throws {
        let ranges = try #require(CaretContext.ranges(selection: caret(100), length: 100))
        #expect(ranges.before.location == 84)
        #expect(ranges.before.length == 16)
        #expect(ranges.after.location == 100)
        #expect(ranges.after.length == 0)
    }

    @Test func caretFiveUnitsFromTheStartGivesFiveBefore() throws {
        let ranges = try #require(CaretContext.ranges(selection: caret(5), length: 100))
        #expect(ranges.before.location == 0)
        #expect(ranges.before.length == 5)
        #expect(ranges.after.length == 8)
    }

    @Test func aNonEmptySelectionGivesNil() {
        #expect(CaretContext.ranges(selection: CFRange(location: 10, length: 3), length: 100) == nil)
    }

    @Test func aLocationPastTheLengthGivesNil() {
        #expect(CaretContext.ranges(selection: caret(101), length: 100) == nil)
        #expect(CaretContext.ranges(selection: caret(-1), length: 100) == nil)
    }

    @Test func anEmojiStraddlingTheStartOfBeforeIsNotSplit() throws {
        // 15 letters after the emoji: the 16-unit range starts on the emoji's low surrogate.
        let field = "x😀abcdefghijklmno"
        let context = try #require(read(field, caret: field.utf16.count))
        #expect(context.before == "abcdefghijklmno")
        #expect(!context.before.contains("\u{FFFD}"))
    }

    @Test func anEmojiStraddlingTheEndOfAfterIsNotSplit() throws {
        // 7 letters after the caret, then the emoji: the 8-unit range ends on its high surrogate.
        let field = "Hi abcdefg😀 end"
        let context = try #require(read(field, caret: 3))
        #expect(context.before == "Hi ")
        #expect(context.after == "abcdefg")
    }

    @Test func aWholeEmojiInsideTheRangeIsKept() throws {
        let field = "say 😀 now"
        let context = try #require(read(field, caret: 6))
        #expect(context.before == "say 😀")
        #expect(context.after == " now")
    }
}
