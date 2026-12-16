import CoreGraphics
import Foundation
import Testing

@testable import HaloUI

@Suite struct MonthLayoutTests {
    private let la = CalendarTestSupport.losAngeles
    private let fixed = CalendarTestSupport.FixedMeasure()

    private func at(_ day: Int, _ hour: Int = 0, _ minute: Int = 0) -> Date {
        CalendarTestSupport.at(la, 2026, 12, day, hour, minute)
    }

    private func event(_ key: String, day: Int, hour: Int = 9, title: String? = nil) -> MonthItem<String> {
        MonthItem(key: key, start: at(day, hour), end: at(day, hour + 1), title: title ?? key, time: "\(hour) AM")
    }

    private func layout(
        _ items: [MonthItem<String>], month: Date? = nil, calendar: Calendar? = nil,
        size: CGSize = CGSize(width: 120, height: 100)
    ) -> MonthLayout<String> {
        MonthLayout(
            month: month ?? at(15), items: items, calendar: calendar ?? la, rules: CalendarTestSupport.rules,
            today: at(7, 14, 18), cellSize: size, measure: fixed)
    }

    private func cell(_ layout: MonthLayout<String>, _ day: Int) -> MonthDayCell<String> {
        layout.rows.flatMap { $0 }.first { $0.isInMonth && $0.dayNumber == day }!
    }

    @Test func sixRowsAlways() {
        // February 2026 starts on a Sunday and has 28 days: four weeks of its own, still six rows.
        let february = layout([], month: CalendarTestSupport.at(la, 2026, 2, 10))
        #expect(february.rows.count == 6 && february.rows.allSatisfy { $0.count == 7 })
        let december = layout([])
        #expect(december.rows.count == 6 && december.rows.allSatisfy { $0.count == 7 })
    }

    @Test func outOfMonthDaysAndToday() {
        let december = layout([])
        let first = december.rows[0][0]
        #expect(first.dayNumber == 29 && !first.isInMonth)
        #expect(december.rows[0][2].dayNumber == 1 && december.rows[0][2].isInMonth)
        #expect(december.rows.flatMap { $0 }.filter(\.isToday).map(\.dayNumber) == [7])
        let monday = LibraryTestSupport.calendar("America/Los_Angeles", firstWeekday: 2)
        #expect(layout([], calendar: monday).rows[0][0].dayNumber == 30)
    }

    @Test func titlesWrapToTwoLinesAtWordBoundaries() throws {
        let title = "Quarterly planning review session"
        let pill = try #require(cell(layout([event("q", day: 9, title: title)]), 9).pills.first)
        #expect(pill.titleLines == ["Quarterly", "planning\u{2026}"])
        #expect(pill.time == "9 AM")
        let words = Set(title.split(separator: " ").map(String.init))
        for line in pill.titleLines {
            for word in line.replacingOccurrences(of: "\u{2026}", with: "").split(separator: " ") {
                #expect(words.contains(String(word)))
            }
        }
        // A short title stays on one line, and a narrow cell drops the time before the title.
        let short = try #require(cell(layout([event("s", day: 9, title: "Lunch")]), 9).pills.first)
        #expect(short.titleLines == ["Lunch"] && short.height == 17)
        let narrow = try #require(
            cell(layout([event("s", day: 9, title: "Lunch")], size: CGSize(width: 60, height: 100)), 9).pills.first)
        #expect(narrow.time == nil)
    }

    @Test func aTitleIsCutAtAWordWhenTheSecondLineCannotHoldOne() throws {
        let item = MonthItem(
            key: "h", start: at(9), end: at(10), isAllDay: true, title: "Pearl Harbor Remembrance Day", time: "")
        // 72 pt of text: "Remembrance" (66) fits, "Remembrance" with its ellipsis (72) fits too; 70 pt holds neither.
        let wide = try #require(cell(layout([item], size: CGSize(width: 91, height: 100)), 9).pills.first)
        #expect(wide.titleLines == ["Pearl Harbor", "Remembrance\u{2026}"])
        let short = MonthItem(
            key: "s", start: at(9), end: at(10), isAllDay: true, title: "Harbor Remembrance Day", time: "")
        let narrow = try #require(cell(layout([short], size: CGSize(width: 89, height: 100)), 9).pills.first)
        #expect(narrow.titleLines == ["Harbor\u{2026}"])
    }

    /// The time leaves before a word of the title breaks: "Standup" beside "9:30 AM" had read "Standu" and "p".
    @Test(arguments: [90.0, 100, 120, 160])
    func theTimeGivesWayBeforeAWordBreaks(width: CGFloat) throws {
        var item = event("s", day: 9, title: "Dentist appointment")
        item.time = "9:30 AM"
        let pill = try #require(cell(layout([item], size: CGSize(width: width, height: 100)), 9).pills.first)
        #expect(pill.titleLines.allSatisfy { ["Dentist", "appointment", "Dentist appointment"].contains($0) })
        #expect((pill.time == nil) == (width < 130), "\(width): \(String(describing: pill.time))")
    }

    @Test func moreCountsTheHiddenEvents() {
        let six = (0..<6).map { event("e\($0)", day: 10, hour: 8 + $0) }
        let busy = cell(layout(six), 10)
        #expect(busy.pills.count == 3)
        #expect(busy.hiddenCount == 3)
        #expect(busy.moreLabel == "+3 more")
        #expect(busy.pills.map(\.key) == ["e0", "e1", "e2"])
        let calm = cell(layout(Array(six.prefix(3))), 10)
        #expect(calm.pills.count == 3 && calm.moreLabel == nil)
        let tall = cell(layout(six, size: CGSize(width: 120, height: 200)), 10)
        #expect(tall.hiddenCount == 0)
    }

    @Test func barsComeFirstAndContinueAcrossDays() throws {
        let trip = MonthItem(key: "trip", start: at(9), end: at(12), isAllDay: true, title: "Trip", time: "")
        let grid = layout([event("early", day: 10, hour: 7), trip])
        let middle = cell(grid, 10)
        #expect(middle.pills.map(\.key) == ["trip", "early"])
        let bar = try #require(middle.pills.first)
        #expect(bar.isBar && bar.continuesBefore && bar.continuesAfter && bar.time == nil)
        let start = try #require(cell(grid, 9).pills.first)
        #expect(!start.continuesBefore && start.continuesAfter)
        #expect(cell(grid, 12).pills.isEmpty)
    }
}

@Suite struct YearLayoutTests {
    private let la = CalendarTestSupport.losAngeles

    private func layout(counts: [Date: Int] = [:], width: CGFloat = 1000) -> YearLayout {
        YearLayout(
            year: CalendarTestSupport.at(la, 2026, 6, 1), counts: counts, calendar: la,
            today: CalendarTestSupport.at(la, 2026, 12, 7, 14), width: width)
    }

    @Test func twelveMonthsOfSixRows() {
        let year = layout()
        #expect(year.months.count == 12)
        #expect(year.months.first?.title == "January" && year.months.last?.title == "December")
        #expect(year.months.allSatisfy { $0.days.count == 42 })
        #expect(year.months.flatMap(\.days).filter(\.isToday).count == 1)
    }

    @Test func fourNeutralDensitySteps() {
        let day = { (d: Int) in CalendarTestSupport.at(self.la, 2026, 3, d) }
        let year = layout(counts: [day(2): 1, day(3): 3, day(4): 5, day(5): 2, day(6): 12])
        let march = year.months[2].days.filter(\.isInMonth)
        #expect(march.prefix(6).map(\.shade) == [0, 1, 2, 3, 1, 3])
        #expect([0, 1, 2, 3, 4, 5, 9].map(YearLayout.shade(forCount:)) == [0, 1, 1, 2, 2, 3, 3])
        // Out-of-month days are never shaded, even when the count dictionary has them.
        let april = year.months[3].days.filter { !$0.isInMonth }
        #expect(april.allSatisfy { $0.shade == 0 })
        let tokens = (0...3).map(YearLayout.shadeToken)
        let gold = [
            HaloTokens.Color.goldInk, HaloTokens.Color.goldWash, HaloTokens.Color.markLight,
            HaloTokens.Color.markShadow,
        ]
        #expect(tokens.allSatisfy { !gold.contains($0) })
        #expect(Set(tokens.map(\.light)).count == 4)
        // Each step is further from ground than the last, in both appearances.
        for keyPath in [\ColorToken.light, \ColorToken.dark] {
            let ground = Self.luminance(tokens[0][keyPath: keyPath])
            let distances = tokens.map { abs(Self.luminance($0[keyPath: keyPath]) - ground) }
            #expect(distances == distances.sorted() && Set(distances).count == 4)
        }
    }

    @Test func fourByThreeOrThreeByFourUnder900() {
        #expect(layout(width: 1000).columns == 4 && layout(width: 1000).rows == 3)
        #expect(layout(width: 900).columns == 4)
        #expect(layout(width: 899).columns == 3 && layout(width: 899).rows == 4)
    }

    private static func luminance(_ rgb: UInt32) -> Double {
        let red = Double((rgb >> 16) & 0xff)
        let green = Double((rgb >> 8) & 0xff)
        let blue = Double(rgb & 0xff)
        return 0.2126 * red + 0.7152 * green + 0.0722 * blue
    }
}
