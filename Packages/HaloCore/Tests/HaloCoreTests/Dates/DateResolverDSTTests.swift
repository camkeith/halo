import Foundation
import HaloCore
import Testing

/// Daylight saving in New York: 2027-03-14 is a 23-hour day (2:00 AM jumps to 3:00 AM EDT), 2027-11-07 a
/// 25-hour day (1:00 to 2:00 AM repeats).
@Suite struct DateResolverDSTTests {
    private let calendar = DateFixture.calendar()
    private var resolver: DateResolver { DateResolver(calendar: calendar) }

    @Test func springGapMovesForwardByTheGap() {
        let now = DateFixture.date(2027, 3, 1, 12)
        let result = resolver.resolve("Mar 14 2027 2:30am", now: now, preference: .upcoming)
        #expect(result == ResolvedDate(date: DateFixture.utc("2027-03-14T07:30:00Z"), hasDay: true, hasTime: true))
        #expect(calendar.component(.hour, from: result!.date) == 3)
    }

    @Test func fallOverlapTakesTheFirstOccurrence() {
        let now = DateFixture.date(2027, 11, 1, 12)
        let result = resolver.resolve("Nov 7 2027 1:30am", now: now, preference: .upcoming)
        #expect(result?.date == DateFixture.utc("2027-11-07T05:30:00Z"))
    }

    @Test func daysAreCountedWithTheCalendar() {
        let now = DateFixture.date(2027, 3, 13, 9)
        let result = resolver.resolve("in 1 day", now: now, preference: .upcoming)
        #expect(result == ResolvedDate(date: DateFixture.date(2027, 3, 14), hasDay: true, hasTime: false))
        // The field keeps its 9:00 AM on the new day: 9:00 AM EDT, not 10:00 AM.
        var parts = calendar.dateComponents([.year, .month, .day], from: result!.date)
        parts.hour = 9
        #expect(calendar.date(from: parts) == DateFixture.utc("2027-03-14T13:00:00Z"))
        let tomorrow = resolver.resolve("tomorrow", now: DateFixture.date(2027, 3, 14, 12), preference: .upcoming)
        #expect(tomorrow?.date == DateFixture.utc("2027-03-15T04:00:00Z"))
        let afterFall = resolver.resolve("tomorrow", now: DateFixture.date(2027, 11, 7, 12), preference: .upcoming)
        #expect(afterFall?.date == DateFixture.utc("2027-11-08T05:00:00Z"))
    }

    @Test func dayArithmeticUsesMidnightAfterADayThatStartedAtOneAM() {
        let calendar = DateFixture.calendar("America/Sao_Paulo")
        let resolver = DateResolver(calendar: calendar)
        let now = DateFixture.utc("2018-11-04T15:00:00Z")
        let start = DateFixture.utc("2018-11-04T03:00:00Z")
        let next = DateFixture.utc("2018-11-05T02:00:00Z")
        let today = DateInterval(start: start, end: next)
        #expect(resolver.resolve("tomorrow", now: now, preference: .upcoming)?.date == next)
        #expect(resolver.resolve("in 1 day", now: now, preference: .upcoming)?.date == next)
        #expect(resolver.resolveRange("today", now: now, preference: .upcoming) == today)
        #expect(DatePreset.tomorrow.day(now: now, calendar: calendar) == next)
        #expect(DateRangePreset.today.interval(now: now, calendar: calendar) == today)
    }

    @Test func nextSundayLandsOnTheStartOfThatDay() {
        let spring = resolver.resolve("next sunday", now: DateFixture.date(2027, 3, 10, 12), preference: .upcoming)
        #expect(spring?.date == DateFixture.utc("2027-03-14T05:00:00Z"))
        #expect(spring.map { calendar.startOfDay(for: $0.date) } == spring?.date)
        let fall = resolver.resolve("next sunday", now: DateFixture.date(2027, 11, 3, 12), preference: .upcoming)
        #expect(fall?.date == DateFixture.utc("2027-11-07T04:00:00Z"))
        #expect(fall.map { calendar.startOfDay(for: $0.date) } == fall?.date)
    }

    @Test func relativeHoursAreRealTime() {
        let now = DateFixture.utc("2027-03-14T06:30:00Z")  // 1:30 AM EST
        let result = resolver.resolve("in 2 hours", now: now, preference: .upcoming)
        #expect(result?.date == DateFixture.utc("2027-03-14T08:30:00Z"))
        #expect(calendar.component(.hour, from: result!.date) == 4)
    }
}
