import AppKit
import Foundation
import HaloCore
import HaloUI
import SwiftUI
import Testing

@testable import Halo

/// Month and Year (add-calendar-views D4): six rows always, two-line pill titles broken at a word, "+N more" counts,
/// day numbers and Year days opening Day, a month title's double-click opening Month, the neutral Year shading and
/// the 4 by 3 or 3 by 4 grid. Fake data only.
@MainActor @Suite struct CalendarMonthYearViewTests {
    private let calendar = Calendar.current

    /// Every character 6 pt wide, lines 15 and 14 pt.
    private struct FixedMeasure: EventBlockTextMeasuring {
        func width(of text: String, role: EventBlockTextRole) -> CGFloat { CGFloat(text.count) * 6 }
        func lineHeight(of role: EventBlockTextRole) -> CGFloat { role == .title ? 15 : 14 }
        var glyphWidth: CGFloat { 12 }
    }

    private func occurrence(_ id: String, title: String? = nil, day: Int, hour: Int, month: Int = 12, days: Int = 0)
        -> CalendarOccurrence
    {
        let start = FakeCalendar.date(day, hour, month: month)
        let end = calendar.date(byAdding: .day, value: days, to: start)!.addingTimeInterval(3600)
        return CalendarOccurrence(
            key: OccurrenceKey(itemID: id, instance: .single), occurrenceDate: start, calendarID: "work",
            color: FakeCalendar.blue, title: title ?? id, start: start, end: end)
    }

    private func month(_ month: Date, _ items: [CalendarOccurrence], cell: CGSize = CGSize(width: 120, height: 100))
        -> MonthLayout<OccurrenceKey>
    {
        CalendarMonthGrid.layout(
            month: month, occurrences: items, settings: CalendarSettings(), calendar: calendar,
            today: FakeCalendar.date(9, 11), cellSize: cell, measure: FixedMeasure())
    }

    @Test func monthAlwaysHasSixRows() {
        // February 2026 starts on a Sunday and fills four weeks; December 2026 needs five.
        for start in [FakeCalendar.date(1, month: 2), FakeCalendar.date(1), FakeCalendar.date(1, month: 8)] {
            let layout = month(start, [])
            #expect(layout.rows.count == 6)
            #expect(layout.rows.allSatisfy { $0.count == 7 })
        }
    }

    @Test func aPillTitleWrapsToTwoLinesAtAWord() throws {
        let title = "Quarterly planning review"
        let layout = month(
            FakeCalendar.date(1), [occurrence("plan", title: title, day: 8, hour: 10)],
            cell: CGSize(width: 200, height: 100))
        let cell = try #require(
            layout.rows.joined().first { calendar.isDate($0.date, inSameDayAs: FakeCalendar.date(8)) })
        let pill = try #require(cell.pills.first)
        #expect(pill.titleLines.count == 2)
        let first = try #require(pill.titleLines.first)
        #expect(title.hasPrefix(first))
        // The break falls at a word: the title continues with a space after the first line.
        // The break falls at a word, never inside one, with the whole title shown.
        #expect(pill.titleLines == ["Quarterly planning", "review"])
    }

    @Test func moreCountsTheHiddenEvents() throws {
        let items = (0..<10).map { occurrence("e\($0)", day: 8, hour: 8 + $0) }
        let layout = month(FakeCalendar.date(1), items, cell: CGSize(width: 120, height: 90))
        let cell = try #require(
            layout.rows.joined().first { calendar.isDate($0.date, inSameDayAs: FakeCalendar.date(8)) })
        #expect(cell.hiddenCount > 0)
        #expect(cell.pills.count + cell.hiddenCount == 10)
        #expect(cell.moreLabel == "+\(cell.hiddenCount) more")
    }

    @Test func aDayNumberOpensDayOnThatDate() {
        let harness = CalendarSectionHarness()
        harness.section.show(.month, containing: FakeCalendar.date(9))
        #expect(harness.model.model.period.view == .month)
        harness.section.openDay(FakeCalendar.date(15))
        #expect(harness.model.model.period.view == .day)
        #expect(harness.model.model.period.interval.start == FakeCalendar.date(15))
    }

    @Test func yearShadesInFourNeutralStepsNeverACalendarColorOrGold() {
        #expect([0, 1, 2, 3, 4, 5, 9].map(YearLayout.shade(forCount:)) == [0, 1, 1, 2, 2, 3, 3])
        let tokens = (0...3).map(YearLayout.shadeToken)
        #expect(Set(tokens.map(\.light)).count == 4)
        let gold = [HaloTokens.Color.goldInk, HaloTokens.Color.goldWash]
        #expect(tokens.allSatisfy { !gold.contains($0) })
        // A shade is a stone token, never the calendar's color.
        let blue = FakeCalendar.blue.light
        let blueHex =
            UInt32(blue.red * 255) << 16 | UInt32(blue.green * 255) << 8 | UInt32(blue.blue * 255)
        #expect(tokens.allSatisfy { $0.light != blueHex })
        // Counts come from the events, every day an event covers counted.
        let layout = CalendarYearGrid.layout(
            year: FakeCalendar.date(1), occurrences: [occurrence("trip", day: 8, hour: 10, days: 2)],
            settings: CalendarSettings(), calendar: calendar, today: FakeCalendar.date(9), width: 1200)
        let december = layout.months[11].days.filter(\.isInMonth)
        #expect(december.filter { $0.shade == 1 }.map(\.dayNumber) == [8, 9, 10])
    }

    @Test func aYearDayOpensDayAndAMonthTitleDoubleClickOpensMonth() {
        let harness = CalendarSectionHarness()
        let section = harness.section
        section.show(.year, containing: FakeCalendar.date(9))
        #expect(harness.model.model.period.view == .year)
        section.openDay(FakeCalendar.date(3, month: 3))
        #expect(harness.model.model.period.view == .day)
        #expect(harness.model.model.period.interval.start == FakeCalendar.date(3, month: 3))
        section.show(.year, containing: FakeCalendar.date(9))
        section.openMonth(FakeCalendar.date(1, month: 6))
        #expect(harness.model.model.period.view == .month)
        #expect(harness.model.model.period.interval.start == FakeCalendar.date(1, month: 6))
    }

    @Test func yearIsFourByThreeOrThreeByFourUnder900Points() {
        let wide = YearLayout(year: FakeCalendar.date(1), counts: [:], calendar: calendar, today: Date(), width: 1200)
        #expect(wide.columns == 4 && wide.rows == 3)
        let narrow = YearLayout(year: FakeCalendar.date(1), counts: [:], calendar: calendar, today: Date(), width: 899)
        #expect(narrow.columns == 3 && narrow.rows == 4)
    }

    @Test func monthAndYearDrawInAHostingView() {
        let harness = CalendarSectionHarness()
        harness.section.show(.month, containing: FakeCalendar.date(9))
        let view = NSHostingView(rootView: CalendarSectionView(section: harness.section))
        view.frame = NSRect(x: 0, y: 0, width: 960, height: 640)
        view.layoutSubtreeIfNeeded()
        harness.section.show(.year, containing: FakeCalendar.date(9))
        view.layoutSubtreeIfNeeded()
        #expect(view.fittingSize.width >= 0)
    }
}
