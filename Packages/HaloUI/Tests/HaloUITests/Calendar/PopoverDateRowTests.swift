import Foundation
import Testing

@testable import HaloUI

/// add-calendar-views, calendar-popovers "Date row": the Mac's locale and hour cycle, the multi-day all-day form,
/// another time zone's line with Time zone support on, and the floating line.
@Suite struct PopoverDateRowTests {
    private let la = CalendarTestSupport.losAngeles
    private let london = TimeZone(identifier: "Europe/London")!

    private func at(_ day: Int, _ hour: Int = 0, _ minute: Int = 0, month: Int = 12) -> Date {
        CalendarTestSupport.at(la, 2026, month, day, hour, minute)
    }

    @Test func timedReadsTheDayThenTheTimes() {
        let lines = PopoverDateRow.lines(
            start: at(7, 14), end: at(7, 15), kind: .timed(eventZone: la.timeZone), showsEventZone: true, calendar: la)
        #expect(lines == ["Monday, December 7, 2026", "2:00 to 3:00 PM"])
    }

    @Test func aTwentyFourHourMacDropsTheDayPeriod() {
        let britain = LibraryTestSupport.calendar("America/Los_Angeles", locale: "en_GB")
        let lines = PopoverDateRow.lines(
            start: at(7, 14), end: at(7, 15), kind: .timed(eventZone: la.timeZone), showsEventZone: false,
            calendar: britain)
        #expect(lines.last == "14:00 to 15:00")
    }

    @Test func aLondonEventAddsItsOwnTimesOnlyWithTimeZoneSupport() {
        let start = at(7, 6)
        let end = at(7, 7)
        let shown = PopoverDateRow.lines(
            start: start, end: end, kind: .timed(eventZone: london), showsEventZone: true, calendar: la)
        #expect(shown == ["Monday, December 7, 2026", "6:00 to 7:00 AM", "2:00 to 3:00 PM London time"])
        let off = PopoverDateRow.lines(
            start: start, end: end, kind: .timed(eventZone: london), showsEventZone: false, calendar: la)
        #expect(off == ["Monday, December 7, 2026", "6:00 to 7:00 AM"])
    }

    @Test func aFloatingEventSaysSo() {
        let lines = PopoverDateRow.lines(
            start: at(8, 7), end: at(8, 8), kind: .timed(eventZone: nil), showsEventZone: true, calendar: la)
        #expect(lines == ["Tuesday, December 8, 2026", "7:00 to 8:00 AM", PopoverDateRow.floatingLine])
    }

    @Test func allDayForms() {
        #expect(
            PopoverDateRow.lines(
                start: at(7), end: at(8), kind: .allDay(firstDay: at(7), dayCount: 1), showsEventZone: true,
                calendar: la) == ["Monday, December 7, 2026", "All day"])
        #expect(
            PopoverDateRow.lines(
                start: at(7), end: at(10), kind: .allDay(firstDay: at(7), dayCount: 3), showsEventZone: true,
                calendar: la) == ["December 7 to 9, 2026 · All day, 3 days"])
        #expect(
            PopoverDateRow.lines(
                start: at(30, month: 11), end: at(3), kind: .allDay(firstDay: at(30, month: 11), dayCount: 3),
                showsEventZone: false, calendar: la) == ["November 30 to December 2, 2026 · All day, 3 days"])
    }

    @Test func aTimedEventAcrossDaysNamesTheEndDay() {
        let lines = PopoverDateRow.lines(
            start: at(10, 22), end: at(11, 7), kind: .timed(eventZone: la.timeZone), showsEventZone: true,
            calendar: la)
        #expect(lines == ["Thursday, December 10, 2026", "10:00 PM to Friday, December 11, 2026, 7:00 AM"])
    }
}
