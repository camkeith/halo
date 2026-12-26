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

    @Test(arguments: [-1, 0, 1] as [CGFloat])
    func narrowDayCollapsesEventAndOverflowWidths(_ width: CGFloat) throws {
        let a = item("a", at(7, 10), at(7, 11))
        let event = try #require(block(layout([a], width: width), "a"))
        #expect(event.frame.size.width == 0)

        let b = item("b", at(7, 10), at(7, 11))
        let more = try #require(layout([a, b], width: width).days[0].more.first)
        #expect(more.frame.size.width == 0)
        #expect(more.rowFrame(0).size.width == 0)
        #expect(more.rows.count == 2)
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

    /// Issue #201: an all-day row grows to its longest wrapped title, up to three lines, and a short row keeps one.
    @Test func allDayRowsGrowToTheirWrappedTitles() {
        let days = CalendarTestSupport.days(la, from: at(7, 0), count: 7)
        let items = [
            item("holiday", at(7, 0), at(8, 0), allDay: true),
            item("trip", at(8, 0), at(10, 0), allDay: true),
            item("offsite", at(7, 0), at(8, 0), allDay: true),
        ]
        let grid = layout(items, days: days)
        let titles = ["holiday": "Pearl Harbor Remembrance Day", "trip": "Trip", "offsite": "Off"]
        let measure = CalendarTestSupport.FixedMeasure()
        // 58 pt bars leave 47 pt of text, seven 6 pt characters. "Remembrance" is wider than a line, so the title
        // still needs more than three lines and the row stays capped.
        let rows = AllDayRowHeights(
            grid.allDay, barWidth: { CGFloat($0.columnCount) * 60 - 2 }, title: { titles[$0] }, baseHeight: 22,
            measure: measure)
        let holiday = grid.allDay.segments.first { $0.key == "holiday" }!
        let offsite = grid.allDay.segments.first { $0.key == "offsite" }!
        #expect(holiday.row != offsite.row)
        // Capped at three lines: 2 pt gap, 3 pt insets and 3 lines of 15 pt.
        #expect(rows.height(ofRow: holiday.row) == CGFloat(2 + 6 + 3 * 15))
        #expect(rows.height(ofRow: offsite.row) == CGFloat(22))
        #expect(rows.barHeight(ofRow: holiday.row) == CGFloat(51))
        #expect(rows.offset(ofRow: 0) == 0)
        #expect(rows.offset(ofRow: 1) == rows.height(ofRow: 0))
        #expect(rows.total == rows.heights.reduce(0, +))
        // Every bar fits its title one line high when the columns are wide.
        let wide = AllDayRowHeights(
            grid.allDay, barWidth: { _ in 400 }, title: { titles[$0] }, baseHeight: 22, measure: measure)
        #expect(wide.heights.allSatisfy { $0 == 22 })
        // Two lines: the 2 pt gap, the insets and two title lines.
        #expect(AllDayRowHeights(titleLines: [1, 2], baseHeight: 22, lineHeight: 15).heights == [22, 38])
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

    @Test func fiveEventsInANarrowDayKeepOneColumnAndListTheRest() throws {
        let items = (0..<5).map { item("e\($0)", at(7, 14), at(7, 16)) }
        let day = layout(items, width: 150).days[0]
        #expect(day.blocks.count == 1)
        let more = try #require(day.more.first)
        #expect(day.more.count == 1)
        // A two-hour block is 96 pt: five 18 pt rows, so all four hidden events are listed and nothing says "more".
        #expect(more.hidden.count == 4)
        #expect(more.rows == more.hidden)
        #expect(more.label == nil)
        #expect(more.cluster.count == 5)
        #expect(more.minutes == 840...960)
        #expect(more.frame.width + 2 >= 60 && day.blocks[0].frame.width + 2 >= 60)
        #expect(more.frame.minX > day.blocks[0].frame.maxX)
    }

    /// Issue #200: the default Week column is about 110 pt (the ideal window, sidebar and gutter leave that, and the
    /// layout's day width is 8 pt less). Two overlapping events keep their titles instead of one bare "+2 more".
    @Test(arguments: [102.0, 110])
    func twoOverlappingEventsAtTheDefaultWeekWidthKeepTheirTitles(width: CGFloat) throws {
        let grid = layout(
            [item("design", at(7, 13, 30), at(7, 14, 30)), item("call", at(7, 14, 24), at(7, 14, 54))], width: width)
        let day = grid.days[0]
        let named = Set(day.blocks.map(\.key) + day.more.flatMap(\.rows))
        #expect(named == ["design", "call"])
        #expect(day.more.allSatisfy { $0.label == nil })
        #expect(day.more.flatMap(\.overflow).isEmpty)
    }

    /// Issue #201: a Week column that fits one 60 pt column used to fold two overlapping events into one bare "+2
    /// more" although its block holds both as rows.
    @Test func narrowColumnListsOverlappingEventsInsteadOfABareMore() throws {
        let grid = layout(
            [item("design", at(7, 13, 30), at(7, 14, 30)), item("call", at(7, 14, 24), at(7, 14, 54))], width: 100)
        let day = grid.days[0]
        #expect(day.blocks.isEmpty)
        let more = try #require(day.more.first)
        #expect(day.more.count == 1)
        #expect(more.rows == ["design", "call"])
        #expect(more.overflow.isEmpty)
        #expect(more.label == nil)
        #expect(more.rowFrame(0) == CGRect(x: 0, y: 2, width: more.frame.width, height: 18))
        #expect(more.rowFrame(1).minY == 20)
    }

    @Test(arguments: [(3, 3, nil), (5, 5, nil), (10, 6, "+4 more")] as [(Int, Int, String?)])
    func listBlockShowsTheRowsThatFitThenMore(count: Int, rows: Int, label: String?) throws {
        // One every 10 minutes, 90 minutes long, in a column that fits one 60 pt column.
        let items = (0..<count).map { item("e\($0)", at(7, 13) + Double($0) * 600, at(7, 14, 30) + Double($0) * 600) }
        let more = try #require(layout(items, width: 100).days[0].more.first)
        #expect(more.hidden == items.map(\.key))
        #expect(more.rows == Array(items.prefix(rows).map(\.key)))
        #expect(more.overflow == Array(items.dropFirst(rows).map(\.key)))
        #expect(more.label == label)
        // Every row and the "+N more" row sit inside the block.
        let lastRow = more.label == nil ? more.rows.count - 1 : more.rows.count
        #expect(more.rowFrame(lastRow).maxY <= more.frame.height)
    }

    @Test func shorterHourHeightListsFewerRows() throws {
        // At 32 pt an hour, 1 PM to 4 PM is 96 pt: five rows, so four events and "+6 more".
        let items = (0..<10).map { item("e\($0)", at(7, 13) + Double($0) * 600, at(7, 14, 30) + Double($0) * 600) }
        let more = try #require(layout(items, hourHeight: 32, width: 100).days[0].more.first)
        #expect(more.rows.count == 4)
        #expect(more.label == "+6 more")
    }

    /// The now line struck through "+6 more" under a list block's rows, where the label had only its own row.
    @Test @MainActor func theMoreRowMakesRoomBesideTheNowLine() throws {
        let items = (0..<8).map { item("e\($0)", at(7, 13), at(7, 14, 30)) }
        let more = try #require(layout(items, width: 100).days[0].more.first)
        #expect(more.rows.count == 2 && more.label == "+6 more")
        let row = more.rowFrame(2)
        // 2 PM crosses the label's row: 48 pt down a block that starts at 1 PM.
        let mark: ClosedRange<CGFloat> = 47...50
        #expect(mark.lowerBound > row.minY && mark.upperBound < row.maxY)
        let frame = more.labelFrame(nowMark: mark)
        #expect(frame.minY == row.minY && frame.maxY == more.frame.height)
        let label = CalendarMoreBlockView.labelSpan(
            height: frame.height, nowMark: (mark.lowerBound - frame.minY)...(mark.upperBound - frame.minY))
        #expect(label == (mark.upperBound - frame.minY)..<frame.height)
        // Elsewhere the label keeps its row, and without rows it has the whole block.
        #expect(more.labelFrame(nowMark: 10...13) == row)
        #expect(more.labelFrame(nowMark: nil) == row)
        let short = layout(
            [item("a", at(7, 10), at(7, 10, 15)), item("b", at(7, 10), at(7, 10, 15))], width: 100)
        let bare = try #require(short.days[0].more.first)
        #expect(bare.labelFrame(nowMark: 5...8) == CGRect(origin: .zero, size: bare.frame.size))
    }

    @Test func blockTooShortForTwoRowsIsOneMore() throws {
        // Two 15 minute events draw one 22 pt block, which holds one row: never one event over "+1 more".
        let short = layout(
            [item("a", at(7, 10), at(7, 10, 15)), item("b", at(7, 10), at(7, 10, 15))], width: 100)
        let more = try #require(short.days[0].more.first)
        #expect(more.frame.height == 22)
        #expect(more.rows.isEmpty)
        #expect(more.label == "+2 more")
        #expect(more.rowFrame(0) == CGRect(origin: .zero, size: more.frame.size))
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

    /// Issue #201: a column whose only bar below row 1 fits in the closed strip's last row shows it, even when
    /// another column needs "+N more".
    @Test func closedAllDayStripShowsABarThatFitsInTheLastRow() throws {
        let days = CalendarTestSupport.days(la, from: at(7, 0), count: 7)
        let monday = (0..<4).map { item("mon\($0)", at(7, 0), at(8, 0), allDay: true) }
        let tuesday = (0..<3).map { item("tue\($0)", at(8, 0), at(9, 0), allDay: true) }
        let closed = layout(monday + tuesday, days: days)
        #expect(closed.allDay.rowCount == 4 && closed.allDay.visibleRowCount == 3 && closed.allDay.canOpen)
        #expect(closed.allDay.moreLabel(column: 0) == "+2 more")
        #expect(closed.allDay.moreLabel(column: 1) == nil)
        let tuesdayBars = closed.allDay.segments.filter { $0.firstColumn == 1 }
        #expect(Set(tuesdayBars.map(\.key)) == ["tue0", "tue1", "tue2"])
        #expect(tuesdayBars.first { $0.key == "tue2" }?.row == 2)
        #expect(closed.allDay.segments.filter { $0.firstColumn == 0 }.map(\.key) == ["mon0", "mon1"])
    }

    @Test func closedAllDayStripDrawsABarWhereItIsAloneAndCountsItWhereItIsNot() throws {
        // Three Monday to Tuesday bars fill rows 0 to 2; a Tuesday to Thursday trip lands in row 3. Tuesday has two
        // bars from row 2 down, so it says "+2 more"; Monday draws its third bar and Wednesday and Thursday draw the
        // trip in the last row, each piece flat where the event goes on.
        let days = CalendarTestSupport.days(la, from: at(7, 0), count: 7)
        let items =
            (0..<3).map { item("pair\($0)", at(7, 0), at(9, 0), allDay: true) }
            + [item("trip", at(8, 0), at(11, 0), allDay: true)]
        let closed = layout(items, days: days)
        #expect(closed.allDay.rowCount == 4)
        #expect((0..<4).map { closed.allDay.moreLabel(column: $0) } == [nil, "+2 more", nil, nil])
        let pair = try #require(closed.allDay.segments.first { $0.key == "pair2" })
        #expect(pair.row == 2 && pair.firstColumn == 0 && pair.columnCount == 1)
        #expect(!pair.continuesBefore && pair.continuesAfter)
        let trip = try #require(closed.allDay.segments.first { $0.key == "trip" })
        #expect(trip.row == 2 && trip.firstColumn == 2 && trip.columnCount == 2)
        #expect(trip.continuesBefore && !trip.continuesAfter)
        // Open, every bar is whole in its packed row.
        let open = layout(items, days: days, open: true)
        #expect(open.allDay.segments.first { $0.key == "trip" }?.row == 3)
        #expect(open.allDay.segments.first { $0.key == "trip" }?.columnCount == 3)
    }

    @Test func listRowTitleFitsWholeOrIsCutAtAWord() {
        // 6 pt per character. A 106 pt row (under 110) shows no time: 106 - 6 - 3 - 4 = 93 pt, 15 characters.
        let measure = CalendarTestSupport.FixedMeasure()
        let whole = CalendarListRowText(
            title: "Design review", time: "1:30 PM", width: 106, stripe: 3, measure: measure)
        #expect(!whole.showsTime && whole.title == "Design review")
        let cut = CalendarListRowText(
            title: "Support rotation handoff", time: "1:30 PM", width: 106, stripe: 3, measure: measure)
        #expect(cut.title == "Support\u{2026}")
        // From 110 pt the time shows and the title gets what is left: 210 - 6 - 3 - 4 - 42 - 4 = 151 pt.
        let wide = CalendarListRowText(
            title: "Support rotation handoff", time: "1:30 PM", width: 210, stripe: 3, measure: measure)
        #expect(wide.showsTime && wide.title == "Support rotation handoff")
    }
}
