import Foundation
import HaloCore
import Testing

@Suite struct DateResolverRangeTests {
    private let now = DateFixture.now  // Monday, December 7, 2026, 6:44:31 PM, New York
    private let calendar = DateFixture.calendar()
    private var us: DateResolver { DateResolver(calendar: calendar) }

    private func days(_ start: (Int, Int, Int), _ end: (Int, Int, Int)) -> DateInterval {
        DateFixture.interval(
            DateFixture.date(start.0, start.1, start.2), DateFixture.date(end.0, end.1, end.2))
    }

    private func range(_ text: String, _ preference: DateResolver.Preference, _ resolver: DateResolver? = nil)
        -> DateInterval?
    {
        (resolver ?? us).resolveRange(text, now: now, preference: preference)
    }

    /// The same interval under both preferences.
    private func both(_ text: String) -> DateInterval? {
        let upcoming = range(text, .upcoming)
        #expect(upcoming == range(text, .recent), "\(text)")
        return upcoming
    }

    @Test func periods() {
        #expect(both("last 7 days") == days((2026, 12, 1), (2026, 12, 8)))
        #expect(both("past 7 days") == days((2026, 12, 1), (2026, 12, 8)))
        #expect(both("last seven days") == days((2026, 12, 1), (2026, 12, 8)))
        #expect(both("past 2 weeks") == days((2026, 11, 24), (2026, 12, 8)))
        #expect(both("last 3 months") == days((2026, 9, 7), (2026, 12, 8)))
        #expect(both("last month") == days((2026, 11, 1), (2026, 12, 1)))
        #expect(both("next month") == days((2027, 1, 1), (2027, 2, 1)))
        #expect(both("this month") == days((2026, 12, 1), (2027, 1, 1)))
        #expect(both("this year") == days((2026, 1, 1), (2027, 1, 1)))
        #expect(both("last year") == days((2025, 1, 1), (2026, 1, 1)))
        #expect(both("today") == days((2026, 12, 7), (2026, 12, 8)))
        #expect(both("yesterday") == days((2026, 12, 6), (2026, 12, 7)))
    }

    @Test func weeksFollowFirstWeekday() {
        let sunday = DateResolver(calendar: DateFixture.calendar(firstWeekday: 1))
        let monday = DateResolver(calendar: DateFixture.calendar(firstWeekday: 2))
        #expect(range("this week", .recent, sunday) == days((2026, 12, 6), (2026, 12, 13)))
        #expect(range("this week", .recent, monday) == days((2026, 12, 7), (2026, 12, 14)))
        #expect(range("next week", .recent, sunday) == days((2026, 12, 13), (2026, 12, 20)))
        #expect(range("last week", .recent, monday) == days((2026, 11, 30), (2026, 12, 7)))
    }

    @Test func monthsTakeTheYearByPreference() {
        #expect(range("March", .upcoming) == days((2027, 3, 1), (2027, 4, 1)))
        #expect(range("March", .recent) == days((2026, 3, 1), (2026, 4, 1)))
        #expect(both("March 2026") == days((2026, 3, 1), (2026, 4, 1)))
        #expect(both("December") == days((2026, 12, 1), (2027, 1, 1)))
    }

    @Test func yearlessWholeMonthSpansChooseOneOccurrence() {
        let winter = days((2026, 12, 1), (2027, 4, 1))
        #expect(both("December to March") == winter)
        #expect(both("March to December") == days((2026, 3, 1), (2027, 1, 1)))

        let january = DateFixture.date(2027, 1, 1)
        #expect(us.resolveRange("December to March", now: january, preference: .upcoming) == winter)
        #expect(us.resolveRange("December to March", now: january, preference: .recent) == winter)

        let april = DateFixture.date(2027, 4, 1)
        #expect(us.resolveRange("December to March", now: april, preference: .recent) == winter)
        #expect(
            us.resolveRange("December to March", now: april, preference: .upcoming)
                == days((2027, 12, 1), (2028, 4, 1)))
    }

    @Test func spans() {
        #expect(both("Dec 1 to 7") == days((2026, 12, 1), (2026, 12, 8)))
        #expect(both("Dec 1-7") == days((2026, 12, 1), (2026, 12, 8)))
        #expect(both("Dec 1\u{2013}7") == days((2026, 12, 1), (2026, 12, 8)))
        #expect(both("1 to 7 Dec") == days((2026, 12, 1), (2026, 12, 8)))
        #expect(both("from Dec 1 to Dec 7") == days((2026, 12, 1), (2026, 12, 8)))
        #expect(both("Dec 1 - Dec 7") == days((2026, 12, 1), (2026, 12, 8)))
        #expect(both("Mon-Fri") == days((2026, 12, 7), (2026, 12, 12)))
        #expect(both("Dec 9 to Dec 1") == days((2026, 12, 1), (2026, 12, 10)))
        #expect(range("Nov 28 through Dec 3", .recent) == days((2026, 11, 28), (2026, 12, 4)))
        #expect(range("Nov 28 through Dec 3", .upcoming) == days((2027, 11, 28), (2027, 12, 4)))
        #expect(range("Dec 28 to Jan 3", .upcoming) == days((2026, 12, 28), (2027, 1, 4)))
        #expect(both("Dec 1, 2025 to Jan 5, 2026") == days((2025, 12, 1), (2026, 1, 6)))
        #expect(both("12/1-12/7") == days((2026, 12, 1), (2026, 12, 8)))
        #expect(both("2026-11-02 to 2026-11-08") == days((2026, 11, 2), (2026, 11, 9)))
        #expect(both("today to Dec 9") == days((2026, 12, 7), (2026, 12, 10)))
        #expect(both("Nov 28 to today") == days((2026, 11, 28), (2026, 12, 8)))
        #expect(both("tomorrow through fri") == days((2026, 12, 8), (2026, 12, 12)))
    }

    @Test func singleDays() {
        #expect(range("fri", .upcoming) == days((2026, 12, 11), (2026, 12, 12)))
        #expect(range("fri", .recent) == days((2026, 12, 4), (2026, 12, 5)))
        #expect(range("Dec 9", .recent) == days((2025, 12, 9), (2025, 12, 10)))
        #expect(both("2026-12-09") == days((2026, 12, 9), (2026, 12, 10)))
    }

    @Test func unreadable() {
        for text in ["blue moon", "", "3pm", "tomorrow 3pm", "Dec 1 to", "to Dec 7", "last 0 days", "Feb 30 to Mar 2"] {
            #expect(range(text, .recent) == nil, "\(text)")
        }
    }

    @Test func rangePresets() {
        let expected: [(DateRangePreset, String, DateInterval)] = [
            (.today, "Today", days((2026, 12, 7), (2026, 12, 8))),
            (.thisWeek, "This week", days((2026, 12, 6), (2026, 12, 13))),
            (.last7Days, "Last 7 days", days((2026, 12, 1), (2026, 12, 8))),
            (.thisMonth, "This month", days((2026, 12, 1), (2027, 1, 1))),
            (.last30Days, "Last 30 days", days((2026, 11, 8), (2026, 12, 8))),
        ]
        #expect(expected.map(\.0) == DateRangePreset.allCases)
        for (preset, title, interval) in expected {
            #expect(preset.title == title)
            #expect(preset.interval(now: now, calendar: calendar) == interval, "\(title)")
        }
        // The resolver's phrases and the chips share one implementation.
        #expect(range("this week", .recent) == DateRangePreset.thisWeek.interval(now: now, calendar: calendar))
        #expect(range("last 30 days", .recent) == DateRangePreset.last30Days.interval(now: now, calendar: calendar))
        let monday = DateFixture.calendar(firstWeekday: 2)
        #expect(
            DateRangePreset.thisWeek.interval(now: now, calendar: monday) == days((2026, 12, 7), (2026, 12, 14)))
    }

    @Test func rollingRangesMatchPresetsAcrossSkippedMidnight() {
        let calendar = DateFixture.calendar("America/Sao_Paulo")
        let resolver = DateResolver(calendar: calendar)
        let transition = DateFixture.utc("2018-11-04T15:00:00Z")
        let nextDay = DateFixture.utc("2018-11-05T02:00:00Z")
        let skippedMidnight = DateFixture.utc("2018-11-04T03:00:00Z")
        let cases: [(DateRangePreset, [String], Date, DateInterval)] = [
            (
                .last7Days, ["last 7 days", "past seven days"], transition,
                DateInterval(start: DateFixture.utc("2018-10-29T03:00:00Z"), end: nextDay)
            ),
            (
                .last30Days, ["last 30 days", "past 30 days"], transition,
                DateInterval(start: DateFixture.utc("2018-10-06T03:00:00Z"), end: nextDay)
            ),
            (
                .last7Days, ["last 7 days", "past seven days"], DateFixture.utc("2018-11-10T15:00:00Z"),
                DateInterval(start: skippedMidnight, end: DateFixture.utc("2018-11-11T02:00:00Z"))
            ),
            (
                .last30Days, ["last 30 days", "past 30 days"], DateFixture.utc("2018-12-03T15:00:00Z"),
                DateInterval(start: skippedMidnight, end: DateFixture.utc("2018-12-04T02:00:00Z"))
            ),
        ]
        for (preset, phrases, now, expected) in cases {
            #expect(preset.interval(now: now, calendar: calendar) == expected, "\(preset.title) at \(now)")
            for phrase in phrases {
                #expect(resolver.resolveRange(phrase, now: now, preference: .recent) == expected, "\(phrase)")
                #expect(resolver.resolveRange(phrase, now: now, preference: .upcoming) == expected, "\(phrase)")
            }
        }
        #expect(
            resolver.resolveRange("past 2 days", now: transition, preference: .recent)
                == DateInterval(start: DateFixture.utc("2018-11-03T03:00:00Z"), end: nextDay))
    }

    @Test func datePresets() {
        let expected: [(DatePreset, String, Date)] = [
            (.today, "Today", DateFixture.date(2026, 12, 7)),
            (.tomorrow, "Tomorrow", DateFixture.date(2026, 12, 8)),
            (.nextMonday, "Next Monday", DateFixture.date(2026, 12, 14)),
            (.inAWeek, "In a week", DateFixture.date(2026, 12, 14)),
        ]
        #expect(expected.map(\.0) == DatePreset.allCases)
        for (preset, title, day) in expected {
            #expect(preset.title == title)
            #expect(preset.day(now: now, calendar: calendar) == day, "\(title)")
        }
        let wednesday = DateFixture.date(2026, 12, 9, 10)
        #expect(DatePreset.nextMonday.day(now: wednesday, calendar: calendar) == DateFixture.date(2026, 12, 14))
        #expect(
            us.resolve("next monday", now: now, preference: .upcoming)?.date
                == DatePreset.nextMonday.day(now: now, calendar: calendar))
    }
}
