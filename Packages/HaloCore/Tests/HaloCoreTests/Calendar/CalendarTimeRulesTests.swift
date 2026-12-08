import Foundation
import HaloCore
import Testing

@Suite struct CalendarTimeRulesTests {
    static let losAngeles = TimeZone(identifier: "America/Los_Angeles")!
    static let london = TimeZone(identifier: "Europe/London")!
    static let tokyo = TimeZone(identifier: "Asia/Tokyo")!

    static func calendar(_ zone: TimeZone) -> Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = zone
        return calendar
    }

    static func date(_ zone: TimeZone, _ year: Int, _ month: Int, _ day: Int, _ hour: Int = 0, _ minute: Int = 0)
        -> Date
    {
        calendar(zone).date(from: DateComponents(year: year, month: month, day: day, hour: hour, minute: minute))!
    }

    static func clock(_ date: Date, _ zone: TimeZone) -> (Int, Int) {
        let parts = calendar(zone).dateComponents([.hour, .minute], from: date)
        return (parts.hour!, parts.minute!)
    }

    @Test func wallClockPlacementOnA23HourDay() {
        let calendar = Self.calendar(Self.losAngeles)
        let day = Self.date(Self.losAngeles, 2026, 3, 8)
        #expect(calendar.dateInterval(of: .day, for: day)!.duration == 23 * 3_600)
        // 3:00 to 4:00 AM after the spring-forward change sits at its clock time, not at 2:00.
        let span = CalendarTimeRules.minuteSpan(
            start: Self.date(Self.losAngeles, 2026, 3, 8, 3), end: Self.date(Self.losAngeles, 2026, 3, 8, 4),
            onDay: day, in: calendar)
        #expect(span == 180...240)
        // 1:00 to 4:00 AM is two hours long and draws across the skipped row.
        let across = CalendarTimeRules.minuteSpan(
            start: Self.date(Self.losAngeles, 2026, 3, 8, 1), end: Self.date(Self.losAngeles, 2026, 3, 8, 4),
            onDay: day, in: calendar)
        #expect(across == 60...240)
        // The evening sits at its clock time too.
        #expect(
            CalendarTimeRules.minuteSpan(
                start: Self.date(Self.losAngeles, 2026, 3, 8, 20), end: Self.date(Self.losAngeles, 2026, 3, 8, 21),
                onDay: day, in: calendar) == 1_200...1_260)
    }

    @Test func wallClockPlacementOnA25HourDay() {
        let calendar = Self.calendar(Self.losAngeles)
        let day = Self.date(Self.losAngeles, 2026, 11, 1)
        #expect(calendar.dateInterval(of: .day, for: day)!.duration == 25 * 3_600)
        // 1:30 AM happens twice; both events sit in the same row.
        let firstHalfPast = Self.date(Self.losAngeles, 2026, 11, 1, 1, 30)
        let secondHalfPast = firstHalfPast.addingTimeInterval(3_600)
        let first = CalendarTimeRules.minuteSpan(
            start: firstHalfPast, end: firstHalfPast.addingTimeInterval(1_800), onDay: day, in: calendar)
        let second = CalendarTimeRules.minuteSpan(
            start: secondHalfPast, end: secondHalfPast.addingTimeInterval(1_800), onDay: day, in: calendar)
        #expect(first == 90...120)
        #expect(second == 90...120)
        #expect(
            CalendarTimeRules.minuteSpan(
                start: Self.date(Self.losAngeles, 2026, 11, 1, 14), end: Self.date(Self.losAngeles, 2026, 11, 1, 15),
                onDay: day, in: calendar) == 840...900)
    }

    @Test func anEventAcrossMidnightSplitsAcrossItsDays() {
        let calendar = Self.calendar(Self.losAngeles)
        let start = Self.date(Self.losAngeles, 2026, 12, 7, 22)
        let end = Self.date(Self.losAngeles, 2026, 12, 8, 2)
        #expect(
            CalendarTimeRules.minuteSpan(start: start, end: end, onDay: start, in: calendar) == 1_320...1_440)
        #expect(CalendarTimeRules.minuteSpan(start: start, end: end, onDay: end, in: calendar) == 0...120)
        #expect(
            CalendarTimeRules.minuteSpan(
                start: start, end: end, onDay: Self.date(Self.losAngeles, 2026, 12, 9), in: calendar) == nil)
        // An event ending exactly at midnight does not touch the next day.
        #expect(
            CalendarTimeRules.minuteSpan(
                start: start, end: Self.date(Self.losAngeles, 2026, 12, 8), onDay: end, in: calendar) == nil)
    }

    @Test func aNonexistentTimeResolvesForwardAndARepeatedTimeTakesTheFirst() {
        let calendar = Self.calendar(Self.losAngeles)
        let springForward = Self.date(Self.losAngeles, 2026, 3, 8)
        let resolved = CalendarTimeRules.resolve(hour: 2, minute: 30, onDay: springForward, in: calendar)!
        #expect(Self.clock(resolved, Self.losAngeles) == (3, 30))
        #expect(resolved == Self.date(Self.losAngeles, 2026, 3, 8, 3, 30))
        let fallBack = Self.date(Self.losAngeles, 2026, 11, 1)
        let ambiguous = CalendarTimeRules.resolve(hour: 1, minute: 30, onDay: fallBack, in: calendar)!
        // The first 1:30 AM is still daylight time (UTC-7).
        #expect(ambiguous == Date(timeIntervalSince1970: 1_793_521_800))
        #expect(CalendarTimeRules.resolve(hour: 0, minute: 0, onDay: fallBack, in: calendar) == fallBack)
    }

    @Test func aDayStepAcrossDSTKeepsTheClockTime() {
        let calendar = Self.calendar(Self.losAngeles)
        let saturday = Self.date(Self.losAngeles, 2026, 3, 7, 9)
        let sunday = CalendarTimeRules.addingDays(1, to: saturday, in: calendar)!
        let monday = CalendarTimeRules.addingDays(2, to: saturday, in: calendar)!
        #expect(Self.clock(sunday, Self.losAngeles) == (9, 0))
        #expect(Self.clock(monday, Self.losAngeles) == (9, 0))
        #expect(sunday.timeIntervalSince(saturday) == 23 * 3_600)
        let back = CalendarTimeRules.addingDays(-1, to: Self.date(Self.losAngeles, 2026, 11, 2, 9), in: calendar)!
        #expect(back == Self.date(Self.losAngeles, 2026, 11, 1, 9))
    }

    @Test func floatingAndAllDayEventsKeepTheirWallTimeInEveryDisplayZone() {
        // EventKit returned both in Los Angeles, the default zone of the fetch.
        let nineAM = Self.date(Self.losAngeles, 2026, 12, 7, 9)
        let allDay = Self.date(Self.losAngeles, 2026, 12, 7)
        for zone in [Self.losAngeles, Self.london, Self.tokyo] {
            let calendar = Self.calendar(zone)
            let floating = CalendarTimeRules.displayDate(
                nineAM, eventZone: nil, isAllDay: false, fetchZone: Self.losAngeles, displayZone: zone)
            #expect(CalendarTimeRules.wallClockMinute(of: floating, in: calendar) == 540)
            #expect(calendar.component(.day, from: floating) == 7)
            let day = CalendarTimeRules.displayDate(
                allDay, eventZone: Self.losAngeles, isAllDay: true, fetchZone: Self.losAngeles, displayZone: zone)
            #expect(CalendarTimeRules.wallClockMinute(of: day, in: calendar) == 0)
            #expect(calendar.component(.day, from: day) == 7)
            // A zoned event at the same moment shows that moment in the display zone.
            let zoned = CalendarTimeRules.displayDate(
                nineAM, eventZone: Self.losAngeles, isAllDay: false, fetchZone: Self.losAngeles, displayZone: zone)
            #expect(zoned == nineAM)
        }
        #expect(
            CalendarTimeRules.wallClockMinute(of: nineAM, in: Self.calendar(Self.london)) == 17 * 60)
    }

    @Test func allDaySpanIsTheSameForBothEndConventions() {
        let calendar = Self.calendar(Self.losAngeles)
        let start = Self.date(Self.losAngeles, 2026, 12, 7)
        let endOfLastDay = Self.date(Self.losAngeles, 2026, 12, 9, 23, 59).addingTimeInterval(59)
        let midnightAfter = Self.date(Self.losAngeles, 2026, 12, 10)
        let one = CalendarTimeRules.allDaySpan(start: start, end: endOfLastDay, in: calendar)
        let other = CalendarTimeRules.allDaySpan(start: start, end: midnightAfter, in: calendar)
        #expect(one == other)
        #expect(one.firstDay == start)
        #expect(one.dayCount == 3)
        // A single day, both conventions.
        let single = CalendarTimeRules.allDaySpan(
            start: start, end: Self.date(Self.losAngeles, 2026, 12, 8), in: calendar)
        let singleLate = CalendarTimeRules.allDaySpan(
            start: start, end: Self.date(Self.losAngeles, 2026, 12, 7, 23, 59).addingTimeInterval(59), in: calendar)
        #expect(single.dayCount == 1)
        #expect(single == singleLate)
        // Across the spring-forward change the day count is still calendar days.
        let dst = CalendarTimeRules.allDaySpan(
            start: Self.date(Self.losAngeles, 2026, 3, 7), end: Self.date(Self.losAngeles, 2026, 3, 9), in: calendar)
        #expect(dst.dayCount == 2)
    }

    @Test func theFetchIntervalIsWidenedOneDayEachSide() {
        let calendar = Self.calendar(Self.losAngeles)
        let week = DateInterval(
            start: Self.date(Self.losAngeles, 2026, 12, 6), end: Self.date(Self.losAngeles, 2026, 12, 13))
        let fetch = CalendarTimeRules.fetchInterval(for: week, in: calendar)
        #expect(fetch.start == Self.date(Self.losAngeles, 2026, 12, 5))
        #expect(fetch.end == Self.date(Self.losAngeles, 2026, 12, 14))
        // Across a DST change the widening is a calendar day, not 86,400 s.
        let march = DateInterval(
            start: Self.date(Self.losAngeles, 2026, 3, 1), end: Self.date(Self.losAngeles, 2026, 3, 8))
        let widened = CalendarTimeRules.fetchInterval(for: march, in: calendar)
        #expect(widened.end == Self.date(Self.losAngeles, 2026, 3, 9))
        #expect(widened.end.timeIntervalSince(march.end) == 23 * 3_600)
    }
}
