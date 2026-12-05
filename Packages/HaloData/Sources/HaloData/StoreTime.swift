import Foundation

enum StoreTime {
    static let retentionSeconds: TimeInterval = 30 * 86_400

    static func string(from date: Date) -> String {
        formatter().string(from: date)
    }

    static func date(from string: String) -> Date? {
        formatter().date(from: string)
    }

    static func expires(after date: Date) -> String {
        string(from: date.addingTimeInterval(retentionSeconds))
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
