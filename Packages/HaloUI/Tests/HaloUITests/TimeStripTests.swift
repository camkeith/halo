import Foundation
import HaloCore
import Testing

@testable import HaloUI

@Suite struct TimeStripTests {
    @Test func brushKeyAndTypedBoundsCommitOnce() throws {
        let calendar = LibraryTestSupport.calendar("America/Los_Angeles")
        let march9 = LibraryTestSupport.instant("2024-03-09T08:00:00Z")
        let march10 = LibraryTestSupport.instant("2024-03-10T08:00:00Z")
        let march11 = LibraryTestSupport.instant("2024-03-11T07:00:00Z")
        let march12 = LibraryTestSupport.instant("2024-03-12T07:00:00Z")
        let initial = DateInterval(start: march9, end: march10)
        let expected = DateInterval(start: march10, end: march12)
        var readRequests: [DateInterval] = []
        var pointer = TimeStripBrush(selection: initial, calendar: calendar) { readRequests.append($0) }

        pointer.beginDrag(.end)
        pointer.previewDrag(by: 1)
        #expect(pointer.displayed == DateInterval(start: march9, end: march11))
        pointer.previewDrag(by: 2)
        #expect(pointer.displayed == DateInterval(start: march9, end: march12))
        #expect(pointer.selection == initial)
        #expect(readRequests.isEmpty)
        pointer.finishDrag()
        pointer.finishDrag()
        #expect(readRequests == [DateInterval(start: march9, end: march12)])
        pointer.beginDrag(.start)
        pointer.previewDrag(by: 1)
        pointer.finishDrag()
        #expect(pointer.selection == expected)
        #expect(readRequests == [DateInterval(start: march9, end: march12), expected])

        var keyboardReads: [DateInterval] = []
        var keyboard = TimeStripBrush(selection: initial, calendar: calendar) { keyboardReads.append($0) }
        keyboard.nudge(.end, by: 1)
        keyboard.nudge(.end, by: 1)
        keyboard.nudge(.start, by: 1)
        #expect(keyboard.displayed == expected)
        #expect(keyboard.selection == initial)
        #expect(keyboardReads.isEmpty)
        keyboard.applyKeyboard()
        keyboard.applyKeyboard()
        #expect(keyboardReads == [expected])

        var state = LibraryWindowState(calendar: calendar, clock: march9)
        state.chooseLensRangePreset(.today)
        var typedReads: [DateInterval] = []
        var typed = TimeStripBrush(selection: try #require(state.effectiveLens.range), calendar: calendar) {
            typedReads.append($0)
            state.lens.commitFixedRange($0)
        }
        let range = try #require(
            DateResolver(calendar: calendar).resolveRange("2024-03-10 to 2024-03-11", now: march9, preference: .recent))
        typed.applyTyped(range)
        typed.applyTyped(range)
        #expect(typed.selection == expected)
        #expect(typedReads == [expected])
        #expect(state.lens.rangePreset == nil)
        state.clock = march12
        #expect(state.lens.range == expected)
    }

    @Test func cancelledDragAndInvalidTypedRangeKeepTheCommittedSelection() {
        let calendar = LibraryTestSupport.calendar("America/Los_Angeles")
        let november2 = LibraryTestSupport.instant("2024-11-02T07:00:00Z")
        let november3 = LibraryTestSupport.instant("2024-11-03T07:00:00Z")
        let november4 = LibraryTestSupport.instant("2024-11-04T08:00:00Z")
        let initial = DateInterval(start: november2, end: november3)
        let shifted = DateInterval(start: november3, end: november4)
        var readRequests: [DateInterval] = []
        var brush = TimeStripBrush(selection: initial, calendar: calendar) { readRequests.append($0) }

        brush.beginDrag(.window)
        brush.previewDrag(by: 1)
        #expect(brush.displayed == shifted)
        brush.cancel()
        brush.previewDrag(by: 2)
        brush.finishDrag()
        #expect(brush.displayed == initial)
        #expect(readRequests.isEmpty)

        brush.nudge(.window, by: 1)
        brush.applyTyped(DateResolver(calendar: calendar).resolveRange("Nov 3 to", now: november3, preference: .recent))
        brush.applyTyped(DateInterval(start: november3, end: november3))
        #expect(brush.displayed == shifted)
        #expect(brush.selection == initial)
        #expect(readRequests.isEmpty)
        brush.cancel()
        brush.applyKeyboard()
        #expect(brush.displayed == initial)
        #expect(readRequests.isEmpty)
    }
}
