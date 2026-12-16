import Foundation
import HaloCore
import Testing

@Suite struct RecurrenceSummaryTests {
    static let losAngeles = TimeZone(identifier: "America/Los_Angeles")!
    static let unitedStates = Locale(identifier: "en_US")
    static let germany = Locale(identifier: "de_DE")

    static func text(_ rule: RecurrenceRuleValue, _ locale: Locale = unitedStates) -> String {
        RecurrenceSummary.text(.rule(rule), locale: locale, timeZone: losAngeles)
    }

    static let marchThird: Date = {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = losAngeles
        return calendar.date(from: DateComponents(year: 2027, month: 3, day: 3, hour: 23, minute: 59))!
    }()

    @Test func weekly() {
        for locale in [Self.unitedStates, Self.germany] {
            #expect(Self.text(.init(.weekly, days: [.init(3)]), locale) == "Every week on Tuesday")
            #expect(
                Self.text(.init(.weekly, interval: 2, days: [.init(5), .init(2)]), locale)
                    == "Every 2 weeks on Monday and Thursday")
            #expect(Self.text(.init(.weekly), locale) == "Every week")
            #expect(
                Self.text(.init(.weekly, days: [2, 3, 4, 5, 6].map { .init($0) }), locale) == "Every weekday")
        }
        #expect(
            Self.text(.init(.weekly, days: [.init(2), .init(4), .init(6)]))
                == "Every week on Monday, Wednesday, and Friday")
    }

    @Test func monthlyAndYearly() {
        for locale in [Self.unitedStates, Self.germany] {
            #expect(
                Self.text(.init(.monthly, days: [2, 3, 4, 5, 6].map { .init($0) }, setPositions: [-1]), locale)
                    == "Every month on the last weekday")
            #expect(Self.text(.init(.yearly), locale) == "Every year")
            #expect(Self.text(.init(.monthly), locale) == "Every month")
            #expect(Self.text(.init(.monthly, daysOfMonth: [15]), locale) == "Every month on the 15th")
            #expect(
                Self.text(.init(.monthly, days: [.init(3, week: 2)]), locale) == "Every month on the second Tuesday")
            #expect(
                Self.text(.init(.monthly, interval: 3, daysOfMonth: [-1]), locale) == "Every 3 months on the last day")
            #expect(
                Self.text(.init(.yearly, days: [.init(1, week: 2)], monthsOfYear: [5]), locale)
                    == "Every year on the second Sunday of May")
            #expect(Self.text(.init(.daily, interval: 2), locale) == "Every 2 days")
        }
    }

    @Test func ends() {
        #expect(
            Self.text(.init(.weekly, days: [.init(3)], end: .date(Self.marchThird)))
                == "Every week on Tuesday, until March 3, 2027")
        #expect(Self.text(.init(.weekly, days: [.init(3)], end: .count(10))) == "Every week on Tuesday, 10 times")
        #expect(Self.text(.init(.yearly, end: .count(1))) == "Every year, once")
        // The words stay English; the date follows the region, as Calendar does on an English Mac in Germany.
        let german = Self.text(.init(.weekly, days: [.init(3)], end: .date(Self.marchThird)), Self.germany)
        #expect(german.hasPrefix("Every week on Tuesday, until 3"))
        #expect(german.contains("March 2027"))
        #expect(!german.contains("März"))
        #expect(
            Self.text(.init(.weekly, days: [.init(3)], end: .count(10)), Self.germany)
                == "Every week on Tuesday, 10 times")
    }

    @Test func customForWhatOneLineCannotSay() {
        for locale in [Self.unitedStates, Self.germany] {
            #expect(RecurrenceSummary.text(.custom, locale: locale, timeZone: Self.losAngeles) == "Custom")
            #expect(Self.text(.init(.monthly, days: [.init(3, week: 7)]), locale) == "Custom")
            #expect(Self.text(.init(.weekly, daysOfMonth: [3]), locale) == "Custom")
            #expect(Self.text(.init(.monthly, days: [.init(3, week: 1), .init(5, week: 3)]), locale) == "Custom")
            #expect(Self.text(.init(.weekly, interval: 0), locale) == "Custom")
        }
    }
}
