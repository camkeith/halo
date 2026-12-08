import CoreGraphics
import Foundation
import SwiftUI
import Testing

@testable import HaloUI

@Suite struct DatePickerLayoutTests {
    private typealias F = PickerFixture

    @Test func everyMonthHasSixRows() {
        for firstWeekday in [1, 2] {
            let calendar = F.calendar(firstWeekday: firstWeekday)
            for year in [2026, 2027] {
                for month in 1...12 {
                    let first = calendar.date(from: DateComponents(year: year, month: month, day: 1))!
                    let grid = CalendarGrid.month(containing: first, calendar: calendar)
                    let model = MonthGridModel(grid: grid, today: F.now)
                    #expect(grid.days.count == 42)
                    #expect(model.rows.count == DatePickerLayout.rows)
                    #expect(model.rows.allSatisfy { $0.count == DatePickerLayout.columns })
                    #expect(calendar.component(.weekday, from: grid.days[0].date) == firstWeekday)
                }
            }
        }
    }

    @Test func mondayFirstHeader() {
        let calendar = F.calendar(firstWeekday: 2)
        let model = MonthGridModel(grid: CalendarGrid.month(containing: F.now, calendar: calendar), today: F.now)
        #expect(model.weekdayInitials == ["M", "T", "W", "T", "F", "S", "S"])
        let sunday = MonthGridModel(grid: CalendarGrid.month(containing: F.now, calendar: F.calendar()), today: F.now)
        #expect(sunday.weekdayInitials.first == "S")
    }

    @Test func heightIsOneConstantPerMode() {
        // The content height depends on the mode alone: the grid always draws six rows and the preview reserves
        // two lines, so February 2026 (four weeks) and August 2026 (six) open the same popover.
        let calendar = F.calendar()
        let february = DatePickerState(mode: .date, value: F.date(2026, 2, 10), now: F.now, calendar: calendar)
        let august = DatePickerState(mode: .date, value: F.date(2026, 8, 10), now: F.now, calendar: calendar)
        #expect(february.gridModel.rows.count == august.gridModel.rows.count)
        #expect(DatePickerLayout.gridHeight == CGFloat(192))
        for mode in [DatePickerState.Mode.date, .dateAndTime, .range] {
            #expect(DatePickerLayout.contentSize(for: mode).width == 312)
        }
        #expect(DatePickerLayout.contentHeight(for: .dateAndTime) > DatePickerLayout.contentHeight(for: .date))
        #expect(DatePickerLayout.contentHeight(for: .range) > DatePickerLayout.contentHeight(for: .date))
        #expect(DatePickerLayout.cellWidth == 36 && DatePickerLayout.cellHeight == 32)
        #expect(DatePickerLayout.cellWidth * 7 + DatePickerLayout.inset * 2 <= DatePickerLayout.width)
        #expect(DatePickerLayout.fieldMinHeight == 28)
    }

    @Test func aBandWithNoPicker() {
        let calendar = F.calendar()
        let week = DateInterval(start: F.date(2026, 12, 6), end: F.date(2026, 12, 13))
        let model = MonthGridModel(
            grid: CalendarGrid.month(containing: F.now, calendar: calendar), today: F.now, selection: week,
            selectionEnds: false)
        let days = (6...12).map { F.date(2026, 12, $0) }
        #expect(days.allSatisfy { model.isInBand($0) })
        #expect(!days.contains { model.isSelectionEnd($0) })
        #expect(!model.isInBand(F.date(2026, 12, 5)) && !model.isInBand(F.date(2026, 12, 13)))
        #expect(model.position(of: F.date(2026, 12, 6)) == .inRange)
    }

    @Test func contrastStyle() {
        let grid = CalendarGrid.month(containing: F.now, calendar: F.calendar())
        let plain = MonthGridModel(grid: grid, today: F.now)
        #expect(plain.todayRingWidth == 1.5)
        #expect(!plain.strokesFills)
        let contrast = MonthGridModel(grid: grid, today: F.now, increaseContrast: true)
        #expect(contrast.todayRingWidth == 2)
        #expect(contrast.strokesFills)
    }

    /// NO TRUNCATION (D12): in a container narrower than "Thu, Dec 4, 2025, 11:30 AM PST" the field wraps to a
    /// second line and grows past its 28 pt minimum, rather than cutting its words.
    @MainActor @Test func narrowFieldWrapsToTwoLines() throws {
        let value = F.date(2025, 12, 4, 11, 30, in: "America/Los_Angeles")
        let context = DatePickerContext.fixed(now: F.now, calendar: F.calendar())
        let words = DateEntryFormat.text(
            value, hasTime: true, timeZone: F.losAngeles, calendar: F.calendar(), now: F.now)
        #expect(words == "Thu, Dec 4, 2025, 11:30 AM PST")

        func height(width: CGFloat?) throws -> CGFloat {
            let field = DateField("Start", selection: .constant(value), timeZone: F.losAngeles, context: context)
                .frame(width: width)
                .fixedSize(horizontal: width == nil, vertical: true)
            let renderer = ImageRenderer(content: field)
            renderer.scale = 1
            return CGFloat(try #require(renderer.cgImage).height)
        }

        let wide = try height(width: nil)
        let narrow = try height(width: 150)
        #expect(wide == DatePickerLayout.fieldMinHeight)
        #expect(narrow > DatePickerLayout.fieldMinHeight)
        #expect(narrow >= HaloTokens.Typography.body.lineHeight * 2)
    }
}
