import Foundation
import HaloCore
import Testing

/// The Alerts row's words (add-calendar-views D13 row 7).
@Suite struct AlertSummaryTests {
    private func calendar(_ locale: String = "en_US") -> Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "America/Los_Angeles")!
        calendar.locale = Locale(identifier: locale)
        return calendar
    }

    private func date(_ day: Int, _ hour: Int = 0) -> Date {
        calendar().date(from: DateComponents(year: 2026, month: 12, day: day, hour: hour))!
    }

    @Test(
        arguments: [
            (0, "At time of event"), (-600, "10 minutes before"), (-60, "1 minute before"), (-3_600, "1 hour before"),
            (-5_400, "90 minutes before"), (-86_400, "1 day before"), (-1_209_600, "2 weeks before"),
            (300, "5 minutes after"),
        ] as [(TimeInterval, String)])
    func timedAlerts(offset: TimeInterval, words: String) {
        let text = AlertSummary.text([.relative(offset)], start: date(7, 14), isAllDay: false, calendar: calendar())
        #expect(text == words)
    }

    @Test func allDayAlertsNameTheDayAndTheClockTime() {
        func text(_ offset: TimeInterval, _ locale: String = "en_US") -> String? {
            AlertSummary.text([.relative(offset)], start: date(7), isAllDay: true, calendar: calendar(locale))
        }
        #expect(text(-15 * 3_600) == "1 day before at 9:00 AM")
        #expect(text(9 * 3_600) == "On the day at 9:00 AM")
        #expect(text(-15 * 3_600, "en_GB") == "1 day before at 9:00")
    }

    @Test func severalAlertsReadEarliestFirst() {
        let alerts: [CalendarAlert] = [.unsupported, .relative(-600), .absolute(date(6, 9))]
        #expect(
            AlertSummary.text(alerts, start: date(7, 14), isAllDay: false, calendar: calendar())
                == "December 6, 2026 at 9:00 AM, 10 minutes before, Opens a file (set in Calendar)")
        #expect(AlertSummary.text([], start: date(7), isAllDay: false, calendar: calendar()) == nil)
    }
}
