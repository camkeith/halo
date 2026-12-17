import Foundation

enum StoreTime {
    static let retentionSeconds: TimeInterval = 30 * 86_400
    /// `expires_at` for a dictation kept forever. The column is `NOT NULL`.
    static let forever = "9999-12-31T23:59:59Z"

    static func string(from date: Date) -> String {
        formatter().string(from: date)
    }

    /// The Dictations cursor compares the stored UTC second, its fraction and the session ID.
    static func dictationStart(_ date: Date) -> (second: String, fraction: TimeInterval) {
        let time = date.timeIntervalSinceReferenceDate
        let whole = floor(time)
        return (string(from: Date(timeIntervalSinceReferenceDate: whole)), time - whole)
    }

    /// Parses the stored form. It runs once per listed row, so it uses one immutable value-type style instead of a
    /// new formatter per call (improve-timeline Q2: a formatter per row made 10,000 rows take about a second).
    static func date(from string: String) -> Date? {
        try? parser.parse(string)
    }

    /// Retrieval observations and spans compare fixed-width, millisecond UTC strings.
    static func retrievalStamp(from date: Date, rounding: FloatingPointRoundingRule = .toNearestOrAwayFromZero)
        -> String
    {
        let nearest = (date.timeIntervalSinceReferenceDate * 1_000).rounded()
        let instant = Date(timeIntervalSinceReferenceDate: nearest / 1_000)
        let milliseconds: Double
        switch rounding {
        case .up: milliseconds = instant < date ? nearest + 1 : nearest
        case .down: milliseconds = instant > date ? nearest - 1 : nearest
        default: milliseconds = nearest
        }
        let second = floor(milliseconds / 1_000)
        let fraction = Int(milliseconds - second * 1_000)
        let prefix = Date(timeIntervalSinceReferenceDate: second).formatted(parser).dropLast()
        return prefix + "." + String(format: "%03d", fraction) + "Z"
    }

    static func retrievalDate(from stamp: String) -> Date? {
        try? Date.ISO8601FormatStyle(includingFractionalSeconds: true).parse(stamp)
    }

    /// `yyyy-MM-dd'T'HH:mm:ss'Z'` in UTC, the form `string(from:)` writes.
    private static let parser = Date.ISO8601FormatStyle()

    static func expires(after date: Date) -> String {
        string(from: date.addingTimeInterval(retentionSeconds))
    }

    /// UTC calendar months, same clock time. `2026-01-15T12:00:00Z` plus 12 months is `2027-01-15T12:00:00Z`.
    static func addingMonths(_ months: Int, to date: Date) -> Date? {
        guard let timeZone = TimeZone(secondsFromGMT: 0) else { return nil }
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = timeZone
        calendar.locale = Locale(identifier: "en_US_POSIX")
        return calendar.date(byAdding: .month, value: months, to: date)
    }

    /// A new formatter each call. `DateFormatter` is not safe to share across the parallel test processes' stores.
    private static func formatter() -> DateFormatter {
        let formatter = DateFormatter()
        formatter.calendar = Calendar(identifier: .gregorian)
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(secondsFromGMT: 0)
        formatter.dateFormat = "yyyy-MM-dd'T'HH:mm:ss'Z'"
        return formatter
    }
}
