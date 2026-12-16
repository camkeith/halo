import Foundation
import HaloCore

@testable import HaloUI

/// Shared fixtures for the calendar suites: Los Angeles in en_US, and HaloCore's real time rules.
enum CalendarTestSupport {
    static let losAngeles = LibraryTestSupport.calendar("America/Los_Angeles")

    static let rules = TimeGridRules(
        minuteSpan: { CalendarTimeRules.minuteSpan(start: $0, end: $1, onDay: $2, in: $3) },
        allDaySpan: { start, end, calendar in
            let span = CalendarTimeRules.allDaySpan(start: start, end: end, in: calendar)
            return (span.firstDay, span.dayCount)
        })

    static func at(_ calendar: Calendar, _ year: Int, _ month: Int, _ day: Int, _ hour: Int = 0, _ minute: Int = 0)
        -> Date
    {
        LibraryTestSupport.local(calendar, year, month, day, hour, minute)
    }

    /// `count` consecutive day starts from `first`.
    static func days(_ calendar: Calendar, from first: Date, count: Int) -> [Date] {
        (0..<count).map { calendar.date(byAdding: .day, value: $0, to: calendar.startOfDay(for: first))! }
    }

    /// A fixed-width text measurer, so the block text rules are tested apart from font metrics: every character is
    /// `characterWidth` wide and lines are 15, 14 and 14 pt for the title, time and location.
    struct FixedMeasure: EventBlockTextMeasuring {
        var characterWidth: CGFloat = 6
        var glyphWidth: CGFloat = 12

        func width(of text: String, role: EventBlockTextRole) -> CGFloat { CGFloat(text.count) * characterWidth }
        func lineHeight(of role: EventBlockTextRole) -> CGFloat { role == .title ? 15 : 14 }
    }
}
