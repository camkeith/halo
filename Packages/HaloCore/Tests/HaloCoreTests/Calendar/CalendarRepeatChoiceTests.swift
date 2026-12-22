import Foundation
import HaloCore
import Testing

@Suite struct CalendarRepeatChoiceTests {
    @Test(arguments: CalendarRepeatChoice.offered)
    func everyOfferedChoiceSurvivesTheRoundTrip(choice: CalendarRepeatChoice) {
        let recurrence = choice.recurrence()
        #expect(CalendarRepeatChoice(recurrence) == choice)
        if choice == .never {
            #expect(recurrence == nil)
        } else {
            #expect(recurrence != nil)
        }
    }

    @Test(arguments: CalendarRepeatChoice.offered.filter { $0 != .never })
    func anEndSurvivesTheRoundTrip(choice: CalendarRepeatChoice) {
        let date = Date(timeIntervalSince1970: 1_800_000_000)
        for end in [CalendarRepeatEnd.never, .onDate(date), .afterCount(10)] {
            let recurrence = choice.recurrence(end: end)
            #expect(CalendarRepeatChoice(recurrence) == choice)
            #expect(CalendarRepeatEnd(of: recurrence) == end)
        }
    }

    @Test func everyWeekdayIsMondayToFriday() {
        let rule = CalendarRepeatChoice.weekdays.rule()
        #expect(rule?.frequency == .weekly)
        #expect(rule?.interval == 1)
        #expect(rule?.days.map(\.weekday).sorted() == [2, 3, 4, 5, 6])
    }

    @Test func everyTwoWeeksKeepsItsInterval() {
        #expect(CalendarRepeatChoice.biweekly.rule()?.interval == 2)
    }

    @Test func noRepeatIsNever() {
        #expect(CalendarRepeatChoice(nil) == .never)
        #expect(CalendarRepeatEnd(of: nil) == .never)
    }

    @Test func theLastWeekdayOfTheMonthStaysCustom() {
        let rule = RecurrenceRuleValue(
            .monthly, days: [2, 3, 4, 5, 6].map { RecurrenceRuleValue.Day($0) },
            setPositions: [-1])
        #expect(CalendarRepeatChoice(.rule(rule)) == .custom)
        #expect(CalendarRepeatChoice.custom.rule() == nil, "Custom keeps the rule the event already had.")
        #expect(CalendarRepeatChoice.custom.recurrence() == nil)
    }

    @Test func aRuleHaloCannotOfferIsCustom() {
        let rules: [RecurrenceRuleValue] = [
            RecurrenceRuleValue(.daily, interval: 3),
            RecurrenceRuleValue(.weekly, interval: 1, days: [.init(2), .init(4)]),
            RecurrenceRuleValue(.monthly, daysOfMonth: [1, 15]),
            RecurrenceRuleValue(.yearly, monthsOfYear: [3, 9]),
            RecurrenceRuleValue(.monthly, days: [.init(2, week: 2)]),
        ]
        for rule in rules { #expect(CalendarRepeatChoice(.rule(rule)) == .custom, "\(rule)") }
        #expect(CalendarRepeatChoice(.custom) == .custom)
    }

    @Test func aWeeklyRuleOnItsOwnDayIsEveryWeek() {
        let rule = RecurrenceRuleValue(.weekly, days: [.init(3)])
        #expect(CalendarRepeatChoice(.rule(rule)) == .weekly)
    }

    @Test func titlesAreTheSevenTheSpecNames() {
        #expect(
            CalendarRepeatChoice.offered.map(\.title) == [
                "Never", "Every Day", "Every Weekday", "Every Week", "Every 2 Weeks", "Every Month", "Every Year",
            ])
        #expect(CalendarRepeatChoice.custom.title == RecurrenceSummary.custom)
    }

    @Test func anEndWithNoOccurrencesIsNever() {
        #expect(CalendarRepeatEnd(.count(0)) == .never)
        #expect(CalendarRepeatEnd.afterCount(0).value == nil)
    }
}
