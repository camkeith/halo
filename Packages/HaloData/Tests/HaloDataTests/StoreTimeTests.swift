import Foundation
import Testing

@testable import HaloData

@Suite struct StoreTimeTests {
    /// Stored stamps are compared as text, so a faster formatter must write exactly what `DateFormatter` wrote.
    @Test func stampsMatchTheFormatterThatWroteOlderLibraries() {
        let formatter = DateFormatter()
        formatter.calendar = Calendar(identifier: .gregorian)
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(secondsFromGMT: 0)
        formatter.dateFormat = "yyyy-MM-dd'T'HH:mm:ss'Z'"
        var generator = SystemRandomNumberGenerator()
        var dates = [0, 0.25, 0.999, -0.001, -0.5, 1_709_164_799.5, 1_709_251_199.999, 1_709_251_199.999_999].map(
            Date.init(timeIntervalSince1970:))
        dates += (0..<50_000).map { _ in
            // 1970 to 2199.
            Date(timeIntervalSince1970: Double.random(in: 0..<7_258_118_400, using: &generator))
        }
        for date in dates {
            #expect(StoreTime.string(from: date) == formatter.string(from: date), "\(date.timeIntervalSince1970)")
        }
    }
}
