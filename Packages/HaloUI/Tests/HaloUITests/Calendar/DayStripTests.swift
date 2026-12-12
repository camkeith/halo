import CoreGraphics
import Foundation
import Testing

@testable import HaloUI

@Suite struct DayStripSnapTests {
    private let width: CGFloat = 100

    private func target(
        origin: CGFloat = 0, offset: CGFloat, velocity: CGFloat, unit: DayStripSnap.Unit = .day, max: Int = 14,
        reduceMotion: Bool = false
    ) -> CGFloat {
        DayStripSnap.target(
            origin: origin, offset: offset, velocity: velocity, columnWidth: width, unit: unit, maxColumns: max,
            reduceMotion: reduceMotion)
    }

    @Test func nearestBoundaryBelowTheThreshold() {
        #expect(target(offset: 40, velocity: 100) == 0)
        #expect(target(offset: 60, velocity: -100) == 100)
        #expect(target(offset: -40, velocity: 0) == 0)
        #expect(target(offset: 140, velocity: 299) == 100)
    }

    @Test func aFlickCarriesSeveralUnitsAndNeverMoreThanFourteenDays() {
        #expect(DayStripSnap.flickThreshold == 300)
        let flick = target(offset: 20, velocity: 2000)
        #expect(flick == 1000)
        #expect(flick.truncatingRemainder(dividingBy: width) == 0)
        #expect(target(offset: 20, velocity: 50_000) == 1400)
        #expect(target(offset: -20, velocity: -50_000) == -1400)
        // The cap counts from where the gesture began.
        #expect(target(origin: 300, offset: 500, velocity: 50_000) == 1700)
    }

    @Test func aFlickMovesAtLeastOneUnitInItsDirection() {
        #expect(target(offset: 0, velocity: 300) == 100)
        #expect(target(offset: 0, velocity: -300) == -100)
        #expect(target(offset: 10, velocity: 300) == 200)
        #expect(target(offset: -30, velocity: 400) >= 100)
    }

    @Test func weekUnitsFollowTheFirstWeekday() {
        let calendar = LibraryTestSupport.calendar("America/Los_Angeles", firstWeekday: 1)
        let window = DayStripWindow(
            around: CalendarTestSupport.at(calendar, 2026, 12, 7), weekdaysOnly: false, calendar: calendar)
        let sunday = DayStripSnap.unit(dayView: false, swipeByWeek: true, window: window, firstWeekday: 1)
        #expect(sunday == DayStripSnap.Unit(columns: 7, phase: 6))
        // From Sunday, December 6 (column -1), drag two days and lift slowly: back to that Sunday.
        let settled = target(origin: -100, offset: 100, velocity: 50, unit: sunday)
        #expect(settled == -100)
        #expect(calendar.component(.weekday, from: window.date(atColumn: Int(settled / width))) == 1)
        let mondayFirst = DayStripSnap.unit(dayView: false, swipeByWeek: true, window: window, firstWeekday: 2)
        #expect(mondayFirst == DayStripSnap.Unit(columns: 7, phase: 0))
        let flicked = target(offset: 0, velocity: 3000, unit: mondayFirst)
        #expect(flicked == 1400)
        #expect(calendar.component(.weekday, from: window.date(atColumn: Int(flicked / width))) == 2)
    }

    @Test func fiveDayUnitsSkipWeekends() {
        let calendar = CalendarTestSupport.losAngeles
        let window = DayStripWindow(
            around: CalendarTestSupport.at(calendar, 2026, 12, 9), weekdaysOnly: true, calendar: calendar)
        let unit = DayStripSnap.unit(dayView: false, swipeByWeek: true, window: window, firstWeekday: 1)
        #expect(unit == DayStripSnap.Unit(columns: 5, phase: 0))
        #expect(DayStripSnap.maxColumns(weekdaysOnly: true) == 10)
        let settled = target(offset: 50, velocity: 900, unit: unit, max: 10)
        #expect(settled == 500)
        #expect(calendar.component(.weekday, from: window.date(atColumn: 5)) == 2)
        #expect(calendar.component(.weekday, from: window.date(atColumn: 4)) == 6)
        #expect(target(offset: 0, velocity: 50_000, unit: unit, max: 10) == 1000)
    }

    @Test func dayViewAlwaysUsesDays() {
        let calendar = CalendarTestSupport.losAngeles
        let window = DayStripWindow(
            around: CalendarTestSupport.at(calendar, 2026, 12, 9), weekdaysOnly: false, calendar: calendar)
        #expect(DayStripSnap.unit(dayView: true, swipeByWeek: true, window: window, firstWeekday: 1) == .day)
        #expect(DayStripSnap.unit(dayView: false, swipeByWeek: false, window: window, firstWeekday: 1) == .day)
    }

    @Test func reduceMotionMovesAtLeastOneUnitTheGestureAskedFor() {
        // The strip did not follow the fingers: offset is where the gesture would have put it.
        #expect(target(offset: 40, velocity: 100, reduceMotion: true) == 100)
        #expect(target(offset: -10, velocity: -20, reduceMotion: true) == -100)
        #expect(target(offset: 0, velocity: 0, reduceMotion: true) == 0)
        #expect(target(offset: 260, velocity: 0, reduceMotion: true) == 300)
        #expect(target(offset: 20, velocity: 2000, reduceMotion: true) == 1000)
    }
}

@Suite struct DayStripWindowTests {
    private let calendar = CalendarTestSupport.losAngeles

    private func window(weekdaysOnly: Bool = false) -> DayStripWindow {
        DayStripWindow(
            around: CalendarTestSupport.at(calendar, 2026, 12, 9), weekdaysOnly: weekdaysOnly, calendar: calendar)
    }

    @Test func realizedColumnsAreTheVisibleOnesPlusOneEachSide() {
        let strip = window()
        #expect(strip.realized(offset: 0, viewport: 700, columnWidth: 100) == -1...7)
        #expect(strip.realized(offset: 250, viewport: 700, columnWidth: 100) == 1...10)
        // Visible from -0.4 to 0.6 columns: columns -1 and 0, plus one each side.
        #expect(strip.realized(offset: -40, viewport: 100, columnWidth: 100) == -2...1)
    }

    @Test func columnViewsAreReused() {
        let first = DayStripWindow.reuse([:], for: -1...7)
        #expect(first.count == 9 && Set(first.values) == Set(-1...7))
        let moved = DayStripWindow.reuse(first, for: 0...8)
        #expect(moved.count == 9 && Set(moved.values) == Set(0...8))
        #expect(Set(moved.keys) == Set(first.keys))
        let unchanged = first.filter { (0...7).contains($0.value) }
        #expect(unchanged.allSatisfy { moved[$0.key] == $0.value })
        let freed = first.first { $0.value == -1 }!.key
        #expect(moved[freed] == 8)
    }

    @Test func columnsAndDatesAgreeAcrossDaylightSaving() {
        for strip in [window(), window(weekdaysOnly: true)] {
            for column in -200...200 {
                let date = strip.date(atColumn: column)
                #expect(calendar.startOfDay(for: date) == date)
                #expect(strip.column(of: date) == column)
                if strip.weekdaysOnly { #expect(!calendar.isDateInWeekend(date)) }
            }
        }
        let weekdays = window(weekdaysOnly: true)
        #expect(calendar.component(.weekday, from: weekdays.base) == 2)
        // Saturday, December 12 shows as Monday, December 14.
        let saturday = CalendarTestSupport.at(calendar, 2026, 12, 12, 10)
        #expect(
            weekdays.date(atColumn: weekdays.column(of: saturday)) == CalendarTestSupport.at(calendar, 2026, 12, 14))
    }

    @Test func rebasingBeyondFiveYears() {
        let strip = window()
        #expect(strip.contains(CalendarTestSupport.at(calendar, 2031, 12, 1)))
        let far = CalendarTestSupport.at(calendar, 2032, 1, 4)
        #expect(!strip.contains(far))
        let rebased = strip.rebased(around: far)
        #expect(rebased.contains(far) && rebased.column(of: far) == 0)
        #expect(strip.columns.count > 3600 && strip.columns.contains(0))
    }
}
