import Foundation
import Testing

@testable import HaloUI

@Suite struct DatePickerGridPressTests {
    @Test func aClickOnlySelectsWhenReleasedOnThePressedDay() {
        let start = PickerFixture.date(2026, 12, 2)
        let other = PickerFixture.date(2026, 12, 3)
        let press = DatePickerMonthGrid.Press(day: start)

        let outside: Date? = press.release(over: nil)
        let differentDay: Date? = press.release(over: other)
        #expect(outside == nil)
        #expect(differentDay == nil)
        #expect(press.release(over: start) == start)
    }

    @Test func releasingOutsideUsesTheLastDayTheDragVisited() {
        let start = PickerFixture.date(2026, 12, 2)
        let middle = PickerFixture.date(2026, 12, 4)
        let end = PickerFixture.date(2026, 12, 5)
        var press = DatePickerMonthGrid.Press(day: start)

        let stayedOnStart = press.move(to: start)
        let movedToMiddle = press.move(to: middle)
        let movedToEnd = press.move(to: end)
        #expect(!stayedOnStart)
        #expect(movedToMiddle)
        #expect(movedToEnd)
        #expect(press.release(over: nil) == end)
    }

    @Test func releasingOverACellUsesTheReleaseDay() {
        let start = PickerFixture.date(2026, 12, 2)
        let middle = PickerFixture.date(2026, 12, 4)
        let end = PickerFixture.date(2026, 12, 5)
        var press = DatePickerMonthGrid.Press(day: start)

        let movedToMiddle = press.move(to: middle)
        #expect(movedToMiddle)
        #expect(press.release(over: end) == end)
    }
}
