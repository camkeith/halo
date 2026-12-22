import Foundation

/// Every time of day Ask shows (add-ask D17, CLOCK TIMES): the Mac's locale and hour cycle decide, so a US Mac reads
/// "2:02 PM" and a British one "14:02". Durations stay durations ("0:12", "4.2 s"). Never a fixed hour pattern.
public struct AskTimeFormat: Sendable {
    public var locale: Locale
    public var calendar: Calendar

    /// A message older than this shows its date instead of its weekday, so a weekday never names two days.
    static let weekdayWindow: TimeInterval = 6 * 24 * 60 * 60

    public init(locale: Locale = .autoupdatingCurrent, calendar: Calendar = .autoupdatingCurrent) {
        self.locale = locale
        self.calendar = calendar
    }

    /// The time on a message: "2:02 PM" today, "Mon 2:02 PM" within the last six days, "Dec 7, 2:02 PM" before.
    public func time(_ date: Date, now: Date) -> String {
        if calendar.isDate(date, inSameDayAs: now) {
            return date.formatted(style(.dateTime.hour().minute()))
        }
        let age = now.timeIntervalSince(date)
        if age > 0, age < Self.weekdayWindow {
            return date.formatted(style(.dateTime.weekday(.abbreviated).hour().minute()))
        }
        // The date and the time are formatted apart: the combined skeleton joins them with "at", the approved copy
        // with a comma.
        let day = date.formatted(style(.dateTime.month(.abbreviated).day()))
        return "\(day), \(date.formatted(style(.dateTime.hour().minute())))"
    }

    /// The time of a passage in the prompt: "Monday, December 7, 2026, 2:02 PM". A small model read "Thu 10:00 AM" as
    /// the wrong Thursday, so a passage can name its day in full (add-context-retrieval D12).
    public func passage(_ date: Date) -> String {
        let day = date.formatted(style(Date.FormatStyle(date: .complete, time: .omitted)))
        return "\(day), \(date.formatted(style(.dateTime.hour().minute())))"
    }

    /// The full date and time: "Monday, December 7, 2026 at 2:02:11 PM".
    public func long(_ date: Date) -> String {
        date.formatted(style(Date.FormatStyle(date: .complete, time: .standard)))
    }

    /// A sent message's tooltip: "Sent Monday, December 7, 2026 at 2:02:11 PM".
    public func sentTooltip(_ date: Date) -> String {
        "Sent \(long(date))"
    }

    /// A finished reply's tooltip: "Finished Monday, December 7, 2026 at 2:02:13 PM. Took 1.9 s."
    public func finishedTooltip(_ date: Date, took seconds: TimeInterval) -> String {
        "Finished \(long(date)). Took \(self.seconds(seconds))."
    }

    /// A short duration in seconds with one decimal: "4.2 s".
    public func seconds(_ seconds: TimeInterval) -> String {
        let value = max(0, seconds).formatted(.number.precision(.fractionLength(1)).locale(locale))
        return "\(value) s"
    }

    /// A running timer: "0:12", "1:05", "62:00".
    public static func clock(_ seconds: TimeInterval) -> String {
        let whole = Int(max(0, seconds).rounded(.down))
        let minutes = whole / 60
        let rest = whole % 60
        return "\(minutes):\(rest < 10 ? "0" : "")\(rest)"
    }

    private func style(_ base: Date.FormatStyle) -> Date.FormatStyle {
        var style = base.locale(locale)
        style.calendar = calendar
        style.timeZone = calendar.timeZone
        return style
    }
}
