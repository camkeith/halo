import AppKit
import Foundation
import HaloCore
import HaloUI
import SwiftUI
import Testing

@testable import Halo

/// Day and Week on the strip (add-calendar-views D4, D28): the days a period shows, the column grounds, the focus
/// order with "+N more" blocks, and the all-day strip's remembered open state. Fake data only.
@MainActor @Suite struct CalendarGridViewTests {
    private let calendar = Calendar.current

    private func occurrence(_ id: String, day: Int, hour: Int, minute: Int = 0, minutes: Int = 60, allDay: Bool = false)
        -> CalendarOccurrence
    {
        let start = FakeCalendar.date(day, allDay ? 0 : hour, allDay ? 0 : minute)
        let end =
            allDay
            ? calendar.date(byAdding: .day, value: 1, to: start)! : start.addingTimeInterval(Double(minutes) * 60)
        return CalendarOccurrence(
            key: OccurrenceKey(itemID: id, instance: .single), occurrenceDate: start, calendarID: "work",
            color: FakeCalendar.blue, title: id, start: start, end: end, isAllDay: allDay)
    }

    private func weekPeriod() -> CalendarPeriod {
        CalendarPeriod(view: .week, interval: CalendarModelHarness.week)
    }

    @Test func aFiveDayWeekShowsWeekdaysOnly() {
        var settings = CalendarSettings()
        settings.firstWeekday = 2
        let seven = CalendarWeekGrid.days(for: weekPeriod(), settings: settings, calendar: settings.calendar())
        #expect(seven.count == 7)
        #expect(seven.first == FakeCalendar.date(7))
        settings.daysPerWeek = 5
        let five = CalendarWeekGrid.days(for: weekPeriod(), settings: settings, calendar: settings.calendar())
        #expect(five == (7...11).map { FakeCalendar.date($0) })
        #expect(five.allSatisfy { !calendar.isDateInWeekend($0) })
        // A Sunday-first week starts on December 6.
        settings.daysPerWeek = 7
        settings.firstWeekday = 1
        let sunday = CalendarWeekGrid.days(for: weekPeriod(), settings: settings, calendar: settings.calendar())
        #expect(sunday.first == FakeCalendar.date(6))
        // Day view shows its one day.
        let day = CalendarPeriod(view: .day, interval: DateInterval(start: FakeCalendar.date(9), duration: 86_400))
        #expect(CalendarWeekGrid.days(for: day, settings: settings, calendar: calendar) == [FakeCalendar.date(9)])
    }

    @Test func goToDateReachesSaturdayInDayWithAFiveDayWeek() async throws {
        _ = NSApplication.shared
        let harness = CalendarSectionHarness {
            $0.daysPerWeek = 5
            $0.firstWeekday = 2
            $0.swipeByWeek = true
        }
        let section = harness.section
        let friday = FakeCalendar.date(11)
        let saturday = FakeCalendar.date(12)
        let sunday = FakeCalendar.date(13)
        section.show(.week, containing: friday)
        let host = NSHostingView(rootView: CalendarSectionView(section: section))
        host.frame = NSRect(x: 0, y: 0, width: 960, height: 640)
        func currentStrip(columns: Int) async throws -> DayStripScrollView {
            try #require(
                await eventually {
                    host.layoutSubtreeIfNeeded()
                    return findStrip(in: host)?.configuration.periodColumns == columns
                })
            return try #require(findStrip(in: host))
        }
        let week = try await currentStrip(columns: 5)
        #expect(week.configuration.unit.columns == 5)

        section.openDay(friday)
        let day = try await currentStrip(columns: 1)
        #expect(day.configuration.unit.columns == 1)
        #expect(day.configuration.maxColumns == DayStripSnap.maxDays)
        let fridayOffset = day.offset
        let anchor = NSView()
        section.toggleGoToDate(below: anchor)
        let provider = try #require(section.datePicker as? SystemCalendarDatePickerProvider)
        let picker = try #require(provider.goToDateContent)
        picker.picker.dateValue = saturday
        picker.go()
        #expect(section.model.period.interval.start == saturday)
        try #require(
            await eventually {
                host.layoutSubtreeIfNeeded()
                return day.settleTarget != nil || day.offset != fridayOffset
            })
        day.finishSpring()
        #expect(abs(day.offset - fridayOffset - day.configuration.columnWidth) < 0.001)
        #expect(section.model.period.interval.start == saturday)

        // Move one actual strip column, then back. The settled days come from the grid, not the picker value.
        day.accessibilityScroll(towardLaterDays: true)
        day.finishSpring()
        #expect(section.model.period.interval.start == sunday)
        day.accessibilityScroll(towardLaterDays: false)
        day.finishSpring()
        #expect(section.model.period.interval.start == saturday)

        section.show(.week, containing: friday)
        let restoredWeek = try await currentStrip(columns: 5)
        #expect(restoredWeek.configuration.unit.columns == 5)
    }

    @Test func todaysColumnIsSurfaceInsideWorkingHoursOnly() {
        let settings = CalendarSettings()
        let days = (7...13).map { FakeCalendar.date($0) }
        let grid = CalendarWeekGrid(
            days: days, occurrences: [], calendar: calendar, settings: settings, dayWidth: 120, allDayOpen: false)
        let now = FakeCalendar.date(9, 11)
        let today = grid.grounds(column: 2, now: now)
        #expect(today.map(\.minutes) == [0..<480, 480..<1080, 1080..<1440])
        #expect(today.map(\.token) == [HaloTokens.Color.sunken, HaloTokens.Color.surface, HaloTokens.Color.sunken])
        // Every other day: ground inside the day start and end, sunken outside, weekends not dimmed.
        for column in [0, 1, 3, 5, 6] {
            let bands = grid.grounds(column: column, now: now)
            #expect(bands.map(\.token) == [HaloTokens.Color.sunken, HaloTokens.Color.ground, HaloTokens.Color.sunken])
        }
        // Working hours move with Settings.
        var early = settings
        early.dayStart = 6 * 60
        early.dayEnd = 20 * 60
        let moved = CalendarWeekGrid(
            days: days, occurrences: [], calendar: calendar, settings: early, dayWidth: 120, allDayOpen: false)
        #expect(moved.grounds(column: 2, now: now).map(\.minutes) == [0..<360, 360..<1200, 1200..<1440])
    }

    @Test func listRowsAndTheMoreRowAreFocusStopsInTimeOrder() throws {
        let day = FakeCalendar.date(8)
        let items = [
            occurrence("early", day: 8, hour: 9, minutes: 30),
            occurrence("a", day: 8, hour: 10), occurrence("b", day: 8, hour: 10), occurrence("c", day: 8, hour: 10),
            occurrence("d", day: 8, hour: 10), occurrence("late", day: 8, hour: 14),
        ]
        // 130 pt holds two readable columns; the rest of the cluster is one list block, 48 pt tall: one row, then
        // "+2 more" (issue #201).
        let grid = CalendarWeekGrid(
            days: [day], occurrences: items, calendar: calendar, settings: CalendarSettings(), dayWidth: 130,
            allDayOpen: false)
        let more = try #require(grid.layout.days[0].more.first)
        let row = try #require(more.rows.first)
        #expect(more.rows.count == 1)
        #expect(more.label == "+\(more.overflow.count) more" && more.overflow.count == 2)
        let order = CalendarGridStops(grid.focusStops).stops.map(\.id)
        let moreStop = try #require(order.firstIndex { if case .more = $0 { true } else { false } })
        let rowStop = try #require(order.firstIndex(of: .event(row)))
        #expect(order.first == .event(CalendarModelHarness.key("early")))
        #expect(order.last == .event(CalendarModelHarness.key("late")))
        #expect(order[moreStop] == .more(day: day, first: more.overflow[0]))
        #expect(rowStop > 0 && rowStop + 1 == moreStop && moreStop < order.count - 1)
        // Every event is reachable: drawn as a block, listed as a row, or behind the "+N more" row.
        let blocks = Set(grid.layout.days[0].blocks.map(\.key))
        #expect(blocks.union(more.rows).union(more.overflow) == Set(items.map(\.key)))
    }

    @Test func floatingAndAllDayEventsKeepTheirWallTimeInAnotherZone() throws {
        let fetch = try zonedCalendar("America/Los_Angeles")
        let display = try zonedCalendar("Europe/London")
        let start = date(7, hour: 9, in: fetch)
        let events = [
            FakeCalendar.fields("floating", start: start, timeZone: nil, repeats: true),
            FakeCalendar.fields("zoned", start: start, timeZone: fetch.timeZone),
            FakeCalendar.fields(
                "all-day", start: date(7, in: fetch), end: date(8, in: fetch), allDay: true),
        ].map {
            CalendarEventMapper.occurrence($0, calendar: nil, participants: nil, notes: nil, fetchZone: fetch.timeZone)
        }
        let originalDefault = NSTimeZone.default
        let grid = CalendarWeekGrid(
            days: [date(7, in: display), date(8, in: display)], occurrences: events, calendar: display,
            settings: CalendarSettings(), dayWidth: 120, allDayOpen: false)

        let blocks = grid.layout.days[0].blocks
        #expect(blocks.first { $0.key == events[0].key }?.minutes == (540.0...600.0))
        #expect(blocks.first { $0.key == events[1].key }?.minutes == (1020.0...1080.0))
        let bar = try #require(grid.layout.allDay.segments.first { $0.key == events[2].key })
        #expect(bar.firstColumn == 0 && bar.columnCount == 1)
        let displayed = try #require(grid.occurrences[events[0].key])
        let content = CalendarBlockContent.content(displayed, calendar: display)
        #expect(content.startTime == CalendarTimeText.time(date(7, hour: 9, in: display), calendar: display))
        let expectedRange = CalendarTimeText.range(
            date(7, hour: 9, in: display), date(7, hour: 10, in: display), calendar: display)
        #expect(content.timeRange == expectedRange)
        #expect(displayed.occurrenceDate == start)
        #expect(events[0].start == start)
        #expect(NSTimeZone.default == originalDefault)
        // An all-day bar says "All day" in its tooltip, never a midnight-to-midnight clock range.
        let allDay = CalendarBlockContent.content(try #require(grid.occurrences[events[2].key]), calendar: display)
        #expect(allDay.timeRange.isEmpty && allDay.startTime.isEmpty)
        #expect(allDay.tooltipLines == ["All day"])
    }

    @Test func aFloatingEventIsKeptWhenOnlyItsProjectedDatesOverlapTheDay() throws {
        let fetch = try zonedCalendar("America/Los_Angeles")
        let display = try zonedCalendar("Europe/London")
        let fields = FakeCalendar.fields("late", start: date(7, hour: 22, in: fetch), timeZone: nil)
        let event = CalendarEventMapper.occurrence(
            fields, calendar: nil, participants: nil, notes: nil, fetchZone: fetch.timeZone)
        let day = date(7, in: display)
        try #require(event.start >= date(8, in: display))
        let grid = CalendarWeekGrid(
            days: [day], occurrences: [event], calendar: display, settings: CalendarSettings(), dayWidth: 120,
            allDayOpen: false)
        #expect(grid.layout.days[0].blocks.first?.key == event.key)
        #expect(grid.layout.days[0].blocks.first?.minutes == (1320.0...1380.0))
    }

    private func zonedCalendar(_ id: String) throws -> Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = try #require(TimeZone(identifier: id))
        return calendar
    }

    private func date(_ day: Int, hour: Int = 0, in calendar: Calendar) -> Date {
        calendar.date(from: DateComponents(year: 2026, month: 12, day: day, hour: hour))!
    }

    @Test func declinedEventsAreLeftOutUnlessShown() {
        var declined = occurrence("no", day: 8, hour: 10)
        declined.ownStatus = .declined
        var settings = CalendarSettings()
        let hidden = CalendarWeekGrid(
            days: [FakeCalendar.date(8)], occurrences: [declined], calendar: calendar, settings: settings,
            dayWidth: 120, allDayOpen: false)
        #expect(hidden.layout.days[0].blocks.isEmpty)
        settings.showDeclined = true
        let shown = CalendarWeekGrid(
            days: [FakeCalendar.date(8)], occurrences: [declined], calendar: calendar, settings: settings,
            dayWidth: 120, allDayOpen: false)
        #expect(shown.layout.days[0].blocks.count == 1)
    }

    @Test func theAllDayStripKeepsItsOpenStateAcrossAPeriodChangeAndAReload() async {
        let harness = CalendarModelHarness(events: [CalendarModelHarness.event("standup", day: 8, hour: 9)])
        let model = harness.model
        #expect(await harness.drawn(["standup"]))
        let days = (7...13).map { FakeCalendar.date($0) }
        let allDay = (0..<5).map { occurrence("holiday\($0)", day: 8, hour: 0, allDay: true) }
        let closed = CalendarWeekGrid(
            days: days, occurrences: allDay, calendar: calendar, settings: CalendarSettings(), dayWidth: 120,
            allDayOpen: model.allDayExpanded)
        #expect(closed.layout.allDay.canOpen)
        #expect(closed.layout.allDay.moreLabel(column: 1) != nil)

        model.allDayExpanded = true
        let next = CalendarSection.period(
            .week, containing: FakeCalendar.date(15), settings: CalendarSettings(), calendar: calendar)
        model.show(next)
        harness.refetch()
        await harness.refetchAndSettle()
        #expect(model.allDayExpanded)
        let open = CalendarWeekGrid(
            days: days, occurrences: allDay, calendar: calendar, settings: CalendarSettings(), dayWidth: 120,
            allDayOpen: model.allDayExpanded)
        #expect(open.layout.allDay.isOpen)
        #expect(open.layout.allDay.moreLabel(column: 1) == nil)
        #expect(open.layout.allDay.visibleRowCount == open.layout.allDay.rowCount)
    }

    /// Issue #201: a long all-day title in a narrow Week column wraps over a taller row instead of being cut, while a
    /// row of short titles keeps the one-line height.
    @Test func aLongAllDayTitleWrapsInsteadOfBeingCut() throws {
        let days = (7...13).map { FakeCalendar.date($0) }
        var holiday = occurrence("holiday", day: 7, hour: 0, allDay: true)
        holiday.title = "Pearl Harbor Remembrance Day"
        let short = occurrence("off", day: 9, hour: 0, allDay: true)
        let columnWidth: CGFloat = 110
        let grid = CalendarWeekGrid(
            days: days, occurrences: [holiday, short], calendar: calendar, settings: CalendarSettings(),
            dayWidth: columnWidth, allDayOpen: false)
        let rows = CalendarDayHeaderView.allDayRows(grid: grid, columnWidth: columnWidth)
        let segment = try #require(grid.layout.allDay.segments.first { $0.key == holiday.key })
        let measure = EventBlockFontMeasure(titleSize: HaloTokens.Typography.callout.size)
        let content = CalendarBlockContent.content(holiday, calendar: calendar)
        let width = CGFloat(segment.columnCount) * columnWidth - 2
        let drawn = EventBlockText(
            content: content, size: CGSize(width: width, height: rows.barHeight(ofRow: segment.row)), measure: measure)
        #expect(!drawn.isTitleCut, "\(drawn.lines.map(\.text))")
        #expect(drawn.lines.filter { $0.kind == .title }.count > 1)
        // At the one-line height the same title was cut ("Pearl Harbor…").
        let oneLine = EventBlockText(
            content: content, size: CGSize(width: width, height: CalendarDayHeaderView.allDayRowHeight - 2),
            measure: measure)
        #expect(oneLine.isTitleCut)

        let shortOnly = CalendarWeekGrid(
            days: days, occurrences: [short], calendar: calendar, settings: CalendarSettings(),
            dayWidth: columnWidth, allDayOpen: false)
        let shortRows = CalendarDayHeaderView.allDayRows(grid: shortOnly, columnWidth: columnWidth)
        #expect(shortRows.heights == [CalendarDayHeaderView.allDayRowHeight])
    }

    /// A bar that began before the first visible day drew its name before the grid's edge, out of view.
    @Test func anAllDayBarNamesItselfInTheDaysInView() throws {
        func span(first: Int, days: Int, visible: Int) -> ClosedRange<CGFloat> {
            CalendarDayHeaderView.textSpan(
                barX: CGFloat(first) * 100 + 1, width: CGFloat(days) * 100 - 2, columnWidth: 100,
                viewport: CGFloat(visible) * 100)
        }
        // Wholly in view, begun two days before, going on after the last day, and both.
        #expect(span(first: 1, days: 3, visible: 7) == 0...298)
        #expect(span(first: -2, days: 5, visible: 7) == 199...498)
        #expect(span(first: 6, days: 2, visible: 7) == 0...99)
        #expect(span(first: -1, days: 3, visible: 1) == 99...199)
        // Leaving on either side, the name keeps the width of one day.
        #expect(span(first: -3, days: 3, visible: 7) == 200...298)
        #expect(span(first: 7, days: 2, visible: 7) == 0...98)

        // The row grows for the days in view, not for the hidden ones.
        var trip = occurrence("trip", day: 5, hour: 0, allDay: true)
        trip.end = FakeCalendar.date(9)
        trip.title = "Trip to the lake house with Jon"
        let grid = CalendarWeekGrid(
            days: (6...14).map { FakeCalendar.date($0) }, occurrences: [trip], calendar: calendar,
            settings: CalendarSettings(), dayWidth: 110, allDayOpen: false)
        let segment = try #require(grid.layout.allDay.segments.first)
        #expect(segment.firstColumn == 0 && segment.columnCount == 3)
        let whole = CalendarDayHeaderView.allDayRows(grid: grid, columnWidth: 110)
        let inView = CalendarDayHeaderView.allDayRows(grid: grid, columnWidth: 110, visible: 2..<9)
        #expect(whole.total == CalendarDayHeaderView.allDayRowHeight)
        #expect(inView.total > whole.total)
    }

    @Test func dayAndWeekDrawInAHostingView() async {
        let harness = CalendarModelHarness(events: [
            CalendarModelHarness.event("review", day: 8, hour: 10),
            CalendarModelHarness.event("lunch", day: 9, hour: 12),
        ])
        #expect(await harness.drawn(["review", "lunch"]))
        let view = NSHostingView(
            rootView: CalendarDayWeekView(
                model: harness.model, settings: CalendarSettings(), calendar: calendar, now: FakeCalendar.date(9, 11),
                isFocused: true))
        view.frame = NSRect(x: 0, y: 0, width: 960, height: 640)
        view.layoutSubtreeIfNeeded()
        let strip = findStrip(in: view)
        #expect(strip != nil)
        #expect(strip?.documentView?.frame.height == CalendarSettings().hourHeight * 24)
    }

    private func findStrip(in view: NSView) -> DayStripScrollView? {
        if let strip = view as? DayStripScrollView { return strip }
        for subview in view.subviews { if let found = findStrip(in: subview) { return found } }
        return nil
    }
}
