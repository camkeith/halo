import CoreGraphics
import Foundation
import HaloCore
import Testing

@testable import HaloUI

@Suite struct TimeGridLayoutTests {
    private let la = CalendarTestSupport.losAngeles
    private let rules = CalendarTestSupport.rules

    private func at(_ day: Int, _ hour: Int, _ minute: Int = 0, month: Int = 12) -> Date {
        CalendarTestSupport.at(la, 2026, month, day, hour, minute)
    }

    private func item(_ key: String, _ start: Date, _ end: Date, allDay: Bool = false) -> TimeGridItem<String> {
        TimeGridItem(key: key, start: start, end: end, isAllDay: allDay)
    }

    private func layout(
        _ items: [TimeGridItem<String>], days: [Date]? = nil, calendar: Calendar? = nil, hourHeight: CGFloat = 48,
        width: CGFloat = 400, open: Bool = false
    ) -> TimeGridLayout<String> {
        let calendar = calendar ?? la
        return TimeGridLayout(
            items: items, days: days ?? [calendar.startOfDay(for: at(7, 12))], calendar: calendar, rules: rules,
            hourHeight: hourHeight, dayWidth: width, allDayOpen: open)
    }

    private func block(_ layout: TimeGridLayout<String>, _ key: String, day: Int = 0) -> TimeGridBlock<String>? {
        layout.days[day].blocks.first { $0.key == key }
    }

    @Test func placementByStartAndDuration() throws {
        let grid = layout([item("a", at(7, 10), at(7, 11, 30))])
        let a = try #require(block(grid, "a"))
        #expect(a.frame == CGRect(x: 1, y: 480, width: 398, height: 72))
        #expect(a.minutes == 600...690)
        #expect(grid.dayHeight == 1152)
    }

    @Test func everyHourHeightScalesPlacement() throws {
        #expect(TimeGridLayout<String>.hourHeights == [32, 40, 48, 64, 80, 96])
        for height in TimeGridLayout<String>.hourHeights {
            let grid = layout([item("a", at(7, 10), at(7, 11))], hourHeight: height)
            let a = try #require(block(grid, "a"))
            #expect(a.frame.minY == 10 * height)
            #expect(a.frame.height == height)
            #expect(grid.dayHeight == 24 * height)
        }
    }

    @Test(arguments: [2, 3, 5])
    func clusterSharesTheColumnSideBySide(width count: Int) {
        let items = (0..<count).map { item("e\($0)", at(7, 10), at(7, 11)) }
        let grid = layout(items, width: 400)
        let blocks = grid.days[0].blocks
        #expect(blocks.count == count)
        #expect(Set(blocks.map(\.column)) == Set(0..<count))
        let columnWidth = 400 / CGFloat(count)
        for block in blocks {
            #expect(block.columnCount == count)
            #expect(block.columnSpan == 1)
            #expect(block.frame.width == columnWidth - 2)
            #expect(block.frame.minX == CGFloat(block.column) * columnWidth + 1)
        }
        #expect(grid.days[0].more.isEmpty)
    }

    @Test func staggeredChainReusesColumnsAndExpandsIntoFreeOnes() throws {
        // a 9 to 12 takes column 0; b and c 9 to 10 take 1 and 2; d 10:30 to 11 reuses column 1 and, with column 2
        // free from 10, expands across it.
        let grid = layout([
            item("a", at(7, 9), at(7, 12)), item("b", at(7, 9), at(7, 10)), item("c", at(7, 9), at(7, 10)),
            item("d", at(7, 10, 30), at(7, 11)),
        ])
        let a = try #require(block(grid, "a"))
        let d = try #require(block(grid, "d"))
        #expect(a.column == 0 && a.columnSpan == 1 && a.columnCount == 3)
        #expect(d.column == 1 && d.columnSpan == 2)
        // A chain where each overlaps only the next: e 9 to 10, f 9:30 to 10:30, g 10 to 11 back in column 0.
        let chain = layout([
            item("e", at(7, 9), at(7, 10)), item("f", at(7, 9, 30), at(7, 10, 30)), item("g", at(7, 10), at(7, 11)),
        ])
        #expect(block(chain, "e")?.column == 0)
        #expect(block(chain, "f")?.column == 1)
        #expect(block(chain, "g")?.column == 0)
        #expect(block(chain, "g")?.columnSpan == 1)
    }

    @Test func minimumBlockHeightStepsTheNextBlockRight() throws {
        let grid = layout([item("short", at(7, 10), at(7, 10, 15)), item("next", at(7, 10, 15), at(7, 11))])
        let short = try #require(block(grid, "short"))
        let next = try #require(block(grid, "next"))
        #expect(short.frame.height == 22)
        #expect(next.column == 1)
        // Back to back events that are each long enough stay in one column.
        let stacked = layout([item("a", at(7, 10), at(7, 11)), item("b", at(7, 11), at(7, 12))])
        #expect(block(stacked, "b")?.column == 0)
        // A short event at 11:50 PM keeps its minimum height inside the day.
        let late = try #require(block(layout([item("late", at(7, 23, 50), at(7, 23, 55))]), "late"))
        #expect(late.frame.maxY == 1152)
        #expect(late.frame.height == 22)
    }

    @Test func eventsAcrossMidnightSplitOverTheirDays() throws {
        let days = CalendarTestSupport.days(la, from: at(7, 0), count: 2)
        let grid = layout([item("late", at(7, 22), at(8, 2))], days: days)
        let first = try #require(block(grid, "late", day: 0))
        let second = try #require(block(grid, "late", day: 1))
        #expect(first.minutes == 1320...1440)
        #expect(first.frame == CGRect(x: 1, y: 1056, width: 398, height: 96))
        #expect(second.minutes == 0...120)
        #expect(second.frame.minY == 0 && second.frame.height == 96)
    }

    @Test func springForwardDayKeepsTwentyFourRowsAndWallClockTimes() throws {
        // March 8, 2026 in Los Angeles is 23 hours long; 2 AM does not exist.
        let day = la.startOfDay(for: CalendarTestSupport.at(la, 2026, 3, 8, 12))
        let grid = layout(
            [item("early", CalendarTestSupport.at(la, 2026, 3, 8, 3), CalendarTestSupport.at(la, 2026, 3, 8, 4))],
            days: [day])
        #expect(grid.dayHeight == CGFloat(24 * 48))
        let early = try #require(block(grid, "early"))
        #expect(early.frame.minY == CGFloat(3 * 48))
        #expect(early.frame.height == 48)
    }

    @Test func fallBackDayOverlapsTheRepeatedHourInOneRow() throws {
        // November 1, 2026: 1:30 AM happens twice, at 08:30Z (daylight) and 09:30Z (standard).
        let day = la.startOfDay(for: CalendarTestSupport.at(la, 2026, 11, 1, 12))
        let first = LibraryTestSupport.instant("2026-11-01T08:30:00Z")
        let second = LibraryTestSupport.instant("2026-11-01T09:30:00Z")
        let grid = layout(
            [item("first", first, first + 1800), item("second", second, second + 1800)], days: [day])
        let a = try #require(block(grid, "first"))
        let b = try #require(block(grid, "second"))
        #expect(a.minutes == 90...120 && b.minutes == 90...120)
        #expect(a.frame.minY == b.frame.minY)
        #expect(Set([a.column, b.column]) == [0, 1])
        #expect(grid.dayHeight == CGFloat(24 * 48))
    }

    @Test func floatingAndZonedEventsInTheDisplayZone() throws {
        // A London 2 PM meeting draws at 6 AM in Los Angeles; a floating 9 AM event fetched in New York draws at 9 AM.
        let london = LibraryTestSupport.instant("2026-12-07T14:00:00Z")
        let newYork = TimeZone(identifier: "America/New_York")!
        var fetch = Calendar(identifier: .gregorian)
        fetch.timeZone = newYork
        let floatingStart = fetch.date(from: DateComponents(year: 2026, month: 12, day: 7, hour: 9))!
        let display = CalendarTimeRules.displayDate(
            floatingStart, eventZone: nil, isAllDay: false, fetchZone: newYork, displayZone: la.timeZone)
        let grid = layout([item("london", london, london + 3600), item("floating", display, display + 3600)])
        #expect(block(grid, "london")?.frame.minY == CGFloat(6 * 48))
        #expect(block(grid, "floating")?.frame.minY == CGFloat(9 * 48))
    }

    @Test func allDayPackingWithMoreAndOpening() throws {
        let days = CalendarTestSupport.days(la, from: at(7, 0), count: 7)
        var items = (0..<5).map { item("d\($0)", at(9, 0), at(10, 0), allDay: true) }
        items.append(item("trip", at(5, 0), at(9, 0), allDay: true))  // Saturday to Tuesday, ends at midnight
        let closed = layout(items, days: days)
        #expect(closed.allDay.rowCount == 5)
        #expect(closed.allDay.visibleRowCount == 3)
        #expect(closed.allDay.canOpen)
        #expect(closed.allDay.segments.allSatisfy { $0.row < 2 })
        #expect(closed.allDay.moreLabel(column: 2) == "+3 more")
        #expect(closed.allDay.moreLabel(column: 0) == nil)
        let trip = try #require(closed.allDay.segments.first { $0.key == "trip" })
        #expect(trip.firstColumn == 0 && trip.columnCount == 2)
        #expect(trip.continuesBefore && !trip.continuesAfter)
        let open = layout(items, days: days, open: true)
        #expect(open.allDay.segments.count == 6)
        #expect(open.allDay.visibleRowCount == 5)
        #expect(open.allDay.hiddenCounts.isEmpty)
        // Three rows fit without "+N more".
        let three = layout(Array(items.prefix(3)), days: days)
        #expect(three.allDay.visibleRowCount == 3 && !three.allDay.canOpen && three.allDay.segments.count == 3)
        // Both all-day end conventions cover the same columns.
        let inclusive = layout([item("x", at(9, 0), at(9, 23, 59) + 59, allDay: true)], days: days)
        let midnight = layout([item("x", at(9, 0), at(10, 0), allDay: true)], days: days)
        #expect(inclusive.allDay.segments == midnight.allDay.segments)
        #expect(closed.days.allSatisfy { $0.blocks.isEmpty })
    }

    @Test func fiveDayWeeksHoldWeekdaysOnly() throws {
        // Two weeks of weekdays from Monday, December 7: a Saturday event is not drawn, and a Friday to Monday trip
        // covers Friday's and Monday's adjacent columns.
        let weekdays = CalendarTestSupport.days(la, from: at(7, 0), count: 14).filter { !la.isDateInWeekend($0) }
        #expect(weekdays.count == 10)
        let grid = layout(
            [item("saturday", at(12, 10), at(12, 11)), item("trip", at(11, 0), at(15, 0), allDay: true)],
            days: weekdays)
        #expect(grid.days.allSatisfy { $0.blocks.isEmpty })
        let trip = try #require(grid.allDay.segments.first)
        #expect(trip.firstColumn == 4 && trip.columnCount == 2)
    }

    @Test func sundayAndMondayFirstWeekdays() {
        let sunday = LibraryTestSupport.calendar("America/Los_Angeles", firstWeekday: 1)
        let monday = LibraryTestSupport.calendar("America/Los_Angeles", firstWeekday: 2)
        let event = item("sunday", at(6, 10), at(6, 11))
        for (calendar, column) in [(sunday, 0), (monday, 6)] {
            let days = CalendarGrid.week(containing: at(6, 12), calendar: calendar).days.map(\.date)
            let grid = layout([event], days: days, calendar: calendar)
            #expect(grid.days.firstIndex { !$0.blocks.isEmpty } == column)
        }
    }

    @Test func noEventColumnUnderSixtyPoints() {
        for width in stride(from: CGFloat(60), through: 420, by: 15) {
            for count in 1...8 {
                let items = (0..<count).map { item("e\($0)", at(7, 14, $0 * 5), at(7, 16)) }
                let day = layout(items, width: width).days[0]
                let frames = day.blocks.map(\.frame) + day.more.map(\.frame)
                #expect(frames.allSatisfy { $0.width + 2 >= 60 }, "width \(width), \(count) events")
                let shown = day.blocks.count + day.more.reduce(0) { $0 + $1.hidden.count }
                #expect(shown == count)
            }
        }
    }

    @Test func fiveEventsInANarrowDayKeepOneColumnAndMore() throws {
        let items = (0..<5).map { item("e\($0)", at(7, 14), at(7, 16)) }
        let day = layout(items, width: 150).days[0]
        #expect(day.blocks.count == 1)
        let more = try #require(day.more.first)
        #expect(day.more.count == 1)
        #expect(more.label == "+4 more")
        #expect(more.hidden.count == 4)
        #expect(more.cluster.count == 5)
        #expect(more.minutes == 840...960)
        #expect(more.frame.width + 2 >= 60 && day.blocks[0].frame.width + 2 >= 60)
        #expect(more.frame.minX > day.blocks[0].frame.maxX)
    }

    @Test func keptEventsAreChosenByStartThenLongerFirst() {
        // Same start: the longer stays drawn.
        let sameStart = layout(
            [
                item("short", at(7, 14), at(7, 15)), item("long", at(7, 14), at(7, 16)),
                item("later", at(7, 14, 30), at(7, 15)),
            ], width: 150)
        #expect(sameStart.days[0].blocks.map(\.key) == ["long"])
        #expect(Set(sameStart.days[0].more.flatMap(\.hidden)) == ["short", "later"])
        // An earlier start wins over length.
        let earlier = layout(
            [item("long", at(7, 14), at(7, 17)), item("early", at(7, 13, 30), at(7, 14, 30))], width: 100)
        #expect(earlier.days[0].blocks.isEmpty)
        #expect(earlier.days[0].more.first?.hidden == ["early", "long"])
        let wider = layout(
            [
                item("long", at(7, 14), at(7, 17)), item("early", at(7, 13, 30), at(7, 14, 30)),
                item("mid", at(7, 14), at(7, 15)),
            ], width: 150)
        #expect(wider.days[0].blocks.map(\.key) == ["early"])
    }
}
