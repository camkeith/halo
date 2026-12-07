import Foundation
import Testing

@testable import HaloUI

@Suite struct CalendarGridTests {
    private let sunday = LibraryTestSupport.calendar("America/Los_Angeles", firstWeekday: 1)
    private let monday = LibraryTestSupport.calendar("America/Los_Angeles", firstWeekday: 2)

    @Test func decemberWithASundayStart() {
        let grid = CalendarGrid.month(containing: day(sunday, 2026, 12, 15), calendar: sunday)
        #expect(grid.days.count == 42)
        #expect(grid.days.first?.date == day(sunday, 2026, 11, 29))
        #expect(sunday.component(.weekday, from: grid.days[0].date) == 1)
        #expect(grid.days.last?.date == day(sunday, 2027, 1, 9))
        #expect(grid.interval == DateInterval(start: day(sunday, 2026, 12, 1), end: day(sunday, 2027, 1, 1)))
        #expect(!grid.days[0].isInPeriod)
        #expect(grid.days[2].isInPeriod && grid.days[2].dayNumber == 1)
        #expect(grid.days.filter(\.isInPeriod).count == 31)
    }

    @Test func mondayStartWeek() {
        let grid = CalendarGrid.week(containing: day(monday, 2026, 12, 6), calendar: monday)
        #expect(grid.days.count == 7)
        #expect(grid.days.first?.date == day(monday, 2026, 11, 30))
        #expect(grid.days.last?.date == day(monday, 2026, 12, 6))
        #expect(grid.days.allSatisfy { $0.isInPeriod })
    }

    @Test func daylightSavingWeekHasSevenDistinctDays() {
        let newYork = LibraryTestSupport.calendar("America/New_York", firstWeekday: 1)
        let grid = CalendarGrid.week(containing: day(newYork, 2026, 11, 1), calendar: newYork)
        let dates = grid.days.map(\.date)
        #expect(Set(dates).count == 7)
        #expect(grid.days.map(\.dayNumber) == [1, 2, 3, 4, 5, 6, 7])
        #expect(dates.allSatisfy { newYork.startOfDay(for: $0) == $0 })
    }

    @Test func overflowAndOpeningADay() {
        let date = day(sunday, 2026, 12, 4)
        let items = (0..<5).map { index in
            LibraryItem(
                id: "d\(index)", title: "Dictation", createdAt: date.addingTimeInterval(Double(index + 8) * 3600),
                kind: .dictation, preview: "Item \(index)")
        }
        let grid = CalendarGrid.month(containing: date, calendar: sunday, items: items)
        let cell = grid.days.first { $0.date == date }!
        #expect(cell.items.map(\.title) == ["Item 0", "Item 1", "Item 2"])
        #expect(cell.items[0].time == "8:00 AM")
        #expect(cell.overflow == 2)
        #expect(cell.overflowText == "+2 more")
        #expect(cell.kindCounts == [.dictation: 5])
        let open = cell.openAction(calendar: sunday)
        #expect(open.mode == .timeline)
        #expect(open.range == DateInterval(start: date, end: day(sunday, 2026, 12, 5)))

        let week = CalendarGrid.week(containing: date, calendar: sunday, items: items)
        let column = week.days.first { $0.date == date }!
        #expect(column.items.count == 5)
        #expect(column.overflowText == nil)
    }

    @Test func rightArrowCrossesIntoJanuary() {
        let grid = CalendarGrid.month(containing: day(sunday, 2026, 12, 1), calendar: sunday)
        let move = grid.move(.right, from: day(sunday, 2026, 12, 31))
        #expect(move.focus == day(sunday, 2027, 1, 1))
        #expect(move.interval == DateInterval(start: day(sunday, 2027, 1, 1), end: day(sunday, 2027, 2, 1)))
        // Inside the period the period stays.
        let inside = grid.move(.down, from: day(sunday, 2026, 12, 10))
        #expect(inside.focus == day(sunday, 2026, 12, 17))
        #expect(inside.interval == grid.interval)
        #expect(grid.move(.up, from: day(sunday, 2026, 12, 3)).focus == day(sunday, 2026, 11, 26))
        #expect(grid.move(.left, from: day(sunday, 2026, 12, 3)).focus == day(sunday, 2026, 12, 2))
    }

    @Test func shiftingPeriods() {
        let grid = CalendarGrid.month(containing: day(sunday, 2026, 12, 1), calendar: sunday)
        #expect(grid.shifted(by: 1).interval.start == day(sunday, 2027, 1, 1))
        #expect(grid.shifted(by: -1).interval.start == day(sunday, 2026, 11, 1))
        let week = CalendarGrid.week(containing: day(monday, 2026, 12, 6), calendar: monday)
        #expect(week.shifted(by: 1).days.first?.date == day(monday, 2026, 12, 7))
    }

    private func day(_ calendar: Calendar, _ year: Int, _ month: Int, _ day: Int) -> Date {
        LibraryTestSupport.local(calendar, year, month, day, 0, 0)
    }
}
