import Foundation
import HaloCore
import Testing

/// D15's write rules, with the grid in New York and the Mac's own zone in Los Angeles, across both 2027 clock
/// changes (March 14 forward, November 7 back).
@Suite struct CalendarWriteTimesTests {
    private static let display = TimeZone(identifier: "America/New_York")!
    private static let fetch = TimeZone(identifier: "America/Los_Angeles")!

    private static func calendar(_ zone: TimeZone) -> Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = zone
        return calendar
    }

    private static func date(_ month: Int, _ day: Int, _ hour: Int, _ minute: Int = 0, in zone: TimeZone) -> Date {
        calendar(zone).date(
            from: DateComponents(year: 2027, month: month, day: day, hour: hour, minute: minute))!
    }

    private static func parts(_ date: Date, in zone: TimeZone) -> DateComponents {
        calendar(zone).dateComponents([.year, .month, .day, .hour, .minute], from: date)
    }

    // MARK: A new event

    @Test func aNewEventStartsAtTheNextHalfHourAndRunsAnHour() {
        let calendar = Self.calendar(Self.display)
        let interval = CalendarWriteTimes.newEvent(at: Self.date(2, 3, 10, 5, in: Self.display), calendar: calendar)
        #expect(interval.start == Self.date(2, 3, 10, 30, in: Self.display))
        #expect(interval.end == Self.date(2, 3, 11, 30, in: Self.display))
    }

    @Test func aNewEventOnTheHalfHourKeepsIt() {
        let calendar = Self.calendar(Self.display)
        let interval = CalendarWriteTimes.newEvent(at: Self.date(2, 3, 10, 30, in: Self.display), calendar: calendar)
        #expect(interval.start == Self.date(2, 3, 10, 30, in: Self.display))
    }

    @Test func aNewEventLateAtNightStartsTheNextDay() {
        let calendar = Self.calendar(Self.display)
        let interval = CalendarWriteTimes.newEvent(at: Self.date(2, 3, 23, 40, in: Self.display), calendar: calendar)
        #expect(interval.start == Self.date(2, 4, 0, 0, in: Self.display))
        #expect(interval.end == Self.date(2, 4, 1, 0, in: Self.display))
    }

    @Test func aNewEventInTheSkippedHourResolvesForward() {
        let calendar = Self.calendar(Self.display)
        // 1:40 AM on March 14, 2027 rounds to 2:00 AM, which the spring-forward change skips.
        let interval = CalendarWriteTimes.newEvent(at: Self.date(3, 14, 1, 40, in: Self.display), calendar: calendar)
        let start = Self.parts(interval.start, in: Self.display)
        #expect(start.day == 14)
        #expect(start.hour == 3, "A skipped time resolves forward, as rule (b) does.")
        #expect(interval.duration == 3600)
    }

    // MARK: Repeat ends

    /// Both clock changes are inside: a day of 23 hours and one of 25.
    @Test(arguments: [(3, 14), (11, 7), (12, 12)]) func theLastMomentIsTheLastSecondOfTheDay(month: Int, day: Int) {
        let calendar = Self.calendar(Self.display)
        for hour in [0, 9, 23] {
            let end = CalendarWriteTimes.lastMoment(
                of: Self.date(month, day, hour, in: Self.display), in: calendar)
            #expect(end == Self.date(month, day, 23, 59, in: Self.display).addingTimeInterval(59))
        }
    }

    /// New York's last second of the day is 8:59:59 PM in Los Angeles. An all-day event there keeps its last day.
    @Test func aRepeatEndKeepsItsWallClockInAnotherZone() {
        let end = CalendarWriteTimes.lastMoment(
            of: Self.date(12, 12, 0, in: Self.display), in: Self.calendar(Self.display))
        let shown = CalendarRepeatChoice.daily.recurrence(end: .onDate(end))
        let stored = CalendarWriteTimes.movingEnd(of: shown, from: Self.display, to: Self.fetch)
        #expect(
            CalendarRepeatEnd(of: stored)
                == .onDate(Self.date(12, 12, 23, 59, in: Self.fetch).addingTimeInterval(59)))
        #expect(CalendarWriteTimes.movingEnd(of: stored, from: Self.fetch, to: Self.display) == shown)
        let counted = CalendarRepeatChoice.daily.recurrence(end: .afterCount(3))
        for other in [counted, .custom, nil] {
            #expect(CalendarWriteTimes.movingEnd(of: other, from: Self.display, to: Self.fetch) == other)
        }
    }

    // MARK: Stored dates

    @Test func aZonedEventKeepsItsInstant() {
        let start = Self.date(2, 3, 9, in: Self.display)
        let draft = CalendarEventDraft(
            calendarID: "work", start: start, end: start.addingTimeInterval(3600), timeZone: Self.display)
        let stored = CalendarWriteTimes.storedDates(
            for: draft, displayZone: Self.display, fetchZone: Self.fetch)
        #expect(stored.start == start)
        #expect(stored.end == start.addingTimeInterval(3600))
    }

    @Test(arguments: [(2, 3), (3, 14), (3, 15), (11, 7), (11, 8)])
    func aFloatingEventKeepsItsWallClock(month: Int, day: Int) {
        let start = Self.date(month, day, 9, in: Self.display)
        let draft = CalendarEventDraft(
            calendarID: "work", start: start, end: Self.date(month, day, 10, in: Self.display), timeZone: nil)
        let stored = CalendarWriteTimes.storedDates(
            for: draft, displayZone: Self.display, fetchZone: Self.fetch)
        let storedStart = Self.parts(stored.start, in: Self.fetch)
        let storedEnd = Self.parts(stored.end, in: Self.fetch)
        #expect(storedStart.day == day)
        #expect(storedStart.hour == 9)
        #expect(storedStart.minute == 0)
        #expect(storedEnd.day == day)
        #expect(storedEnd.hour == 10)
        #expect(stored.start != start, "The wall clock is kept, so the instant moves by the zone difference.")
    }

    @Test(arguments: [(3, 13), (3, 14), (11, 6), (11, 7)])
    func aOneDayAllDayEventKeepsItsDay(month: Int, day: Int) {
        let first = Self.calendar(Self.display).startOfDay(for: Self.date(month, day, 12, in: Self.display))
        let exclusiveEnd = CalendarTimeRules.addingDays(1, to: first, in: Self.calendar(Self.display))!
        let draft = CalendarEventDraft(
            calendarID: "work", start: first, end: exclusiveEnd, isAllDay: true, timeZone: nil)
        let stored = CalendarWriteTimes.storedDates(
            for: draft, displayZone: Self.display, fetchZone: Self.fetch)
        let storedStart = Self.parts(stored.start, in: Self.fetch)
        #expect(storedStart.day == day)
        #expect(storedStart.hour == 0)
        #expect(storedStart.minute == 0)
        // One day stores the midnight after it, and reads back as one day.
        #expect(Self.parts(stored.end, in: Self.fetch).day == day + 1)
        let span = CalendarTimeRules.allDaySpan(
            start: stored.start, end: stored.end, in: Self.calendar(Self.fetch))
        #expect(span.dayCount == 1)
    }

    @Test func aTwoDayAllDayEventKeepsBothDays() {
        let calendar = Self.calendar(Self.display)
        let first = calendar.startOfDay(for: Self.date(3, 13, 12, in: Self.display))
        let exclusiveEnd = CalendarTimeRules.addingDays(2, to: first, in: calendar)!
        let draft = CalendarEventDraft(
            calendarID: "work", start: first, end: exclusiveEnd, isAllDay: true, timeZone: nil)
        let stored = CalendarWriteTimes.storedDates(
            for: draft, displayZone: Self.display, fetchZone: Self.fetch)
        let storedStart = Self.parts(stored.start, in: Self.fetch)
        let storedEnd = Self.parts(stored.end, in: Self.fetch)
        #expect(storedStart.day == 13)
        #expect(storedEnd.day == 15)
        #expect(storedEnd.hour == 0)
        let span = CalendarTimeRules.allDaySpan(
            start: stored.start, end: stored.end, in: Self.calendar(Self.fetch))
        #expect(span.dayCount == 2)
    }

    @Test func anAllDayEventAcrossTheFallBackChangeKeepsItsDays() {
        let calendar = Self.calendar(Self.display)
        let first = calendar.startOfDay(for: Self.date(11, 6, 12, in: Self.display))
        let exclusiveEnd = CalendarTimeRules.addingDays(3, to: first, in: calendar)!
        let draft = CalendarEventDraft(
            calendarID: "work", start: first, end: exclusiveEnd, isAllDay: true, timeZone: nil)
        let stored = CalendarWriteTimes.storedDates(
            for: draft, displayZone: Self.display, fetchZone: Self.fetch)
        #expect(Self.parts(stored.start, in: Self.fetch).day == 6)
        #expect(Self.parts(stored.end, in: Self.fetch).day == 9)
        let span = CalendarTimeRules.allDaySpan(
            start: stored.start, end: stored.end, in: Self.calendar(Self.fetch))
        #expect(span.dayCount == 3)
    }

    @Test func anEndBeforeTheStartIsNeverStoredBackwards() {
        let start = Self.date(2, 3, 9, in: Self.display)
        let draft = CalendarEventDraft(
            calendarID: "work", start: start, end: start.addingTimeInterval(-3600), timeZone: Self.display)
        let stored = CalendarWriteTimes.storedDates(
            for: draft, displayZone: Self.display, fetchZone: Self.fetch)
        #expect(stored.end == stored.start)
    }

    // MARK: Alerts

    @Test func onlyAnAbsoluteAlertMoves() {
        let alerts: [CalendarAlert] = [
            .relative(-600), .absolute(Self.date(2, 3, 8, in: Self.display)), .unsupported,
        ]
        let moved = CalendarWriteTimes.shifting(alerts, by: 3600)
        #expect(moved[0] == .relative(-600))
        #expect(moved[1] == .absolute(Self.date(2, 3, 9, in: Self.display)))
        #expect(moved[2] == .unsupported)
        #expect(CalendarWriteTimes.shifting(moved, by: -3600) == alerts)
        #expect(CalendarWriteTimes.shifting(alerts, by: 0) == alerts)
    }
}
