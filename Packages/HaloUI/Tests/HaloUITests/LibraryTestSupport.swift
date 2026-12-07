import Foundation

@testable import HaloUI

/// Fixed calendars and instants for the library suites (design.md D15).
enum LibraryTestSupport {
    /// 2026-12-04T15:00:00Z, a Friday morning in Los Angeles.
    static let now = instant("2026-12-04T15:00:00Z")

    static let fixtureRegistry = LibrarySectionRegistry(shipped: [.home, .notes, .dictations, .folders, .tags, .trash])

    /// Home and Dictations only, as builds before add-notes-editor shipped: the rules for a kind that is not shown.
    static let dictationsOnly = LibrarySectionRegistry(shipped: [.home, .dictations])

    static func calendar(_ zone: String, locale: String = "en_US", firstWeekday: Int? = nil) -> Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: zone)!
        calendar.locale = Locale(identifier: locale)
        if let firstWeekday { calendar.firstWeekday = firstWeekday }
        return calendar
    }

    static func instant(_ text: String) -> Date {
        try! Date(text, strategy: .iso8601)
    }

    /// A local wall-clock time in `calendar`'s zone.
    static func local(_ calendar: Calendar, _ year: Int, _ month: Int, _ day: Int, _ hour: Int = 12, _ minute: Int = 0)
        -> Date
    {
        calendar.date(from: DateComponents(year: year, month: month, day: day, hour: hour, minute: minute))!
    }

    static func defaults() -> UserDefaults {
        let name = "io.github.camkeith.halo.tests.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: name)!
        defaults.removePersistentDomain(forName: name)
        return defaults
    }
}
