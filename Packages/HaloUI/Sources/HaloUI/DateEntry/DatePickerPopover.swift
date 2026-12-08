import AppKit
import Foundation

/// Where the picker reads the clock, the calendar and the two accessibility flags (add-date-picker D6). No picker
/// view reads them directly, so fixtures and tests pass `.fixed` and stay deterministic.
public struct DatePickerContext: Sendable {
    public var now: @Sendable () -> Date
    public var calendar: @Sendable () -> Calendar
    public var increaseContrast: @Sendable () -> Bool
    public var reduceMotion: @Sendable () -> Bool

    public init(
        now: @escaping @Sendable () -> Date, calendar: @escaping @Sendable () -> Calendar,
        increaseContrast: @escaping @Sendable () -> Bool, reduceMotion: @escaping @Sendable () -> Bool
    ) {
        self.now = now
        self.calendar = calendar
        self.increaseContrast = increaseContrast
        self.reduceMotion = reduceMotion
    }

    /// The Mac: the real clock, the user's calendar (first weekday, hour cycle, time zone) and the Accessibility
    /// display settings.
    public static let system = DatePickerContext(
        now: { Date() }, calendar: { .autoupdatingCurrent },
        increaseContrast: { NSWorkspace.shared.accessibilityDisplayShouldIncreaseContrast },
        reduceMotion: { NSWorkspace.shared.accessibilityDisplayShouldReduceMotion })

    /// A frozen clock and calendar, for fixtures and tests.
    public static func fixed(
        now: Date, calendar: Calendar, increaseContrast: Bool = false, reduceMotion: Bool = false
    ) -> DatePickerContext {
        DatePickerContext(
            now: { now }, calendar: { calendar }, increaseContrast: { increaseContrast },
            reduceMotion: { reduceMotion })
    }
}
