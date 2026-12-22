import Foundation

/// When a repeat stops (add-calendar-editing slice 4). EventKit has exactly these three.
public enum CalendarRepeatEnd: Hashable, Sendable {
    case never
    case onDate(Date)
    case afterCount(Int)

    public init(_ end: RecurrenceRuleValue.End?) {
        switch end {
        case nil: self = .never
        case .date(let date): self = .onDate(date)
        case .count(let count): self = count >= 1 ? .afterCount(count) : .never
        }
    }

    public var value: RecurrenceRuleValue.End? {
        switch self {
        case .never: nil
        case .onDate(let date): .date(date)
        case .afterCount(let count): count >= 1 ? .count(count) : nil
        }
    }
}

/// The repeats the editor offers (add-calendar-editing slice 4, the spec's seven choices). Anything else a calendar
/// holds is `custom`: Halo shows its `RecurrenceSummary` and keeps the rule exactly as it was unless the person picks
/// another choice.
public enum CalendarRepeatChoice: String, Sendable, CaseIterable {
    case never, daily, weekdays, weekly, biweekly, monthly, yearly, custom

    /// The choices the editor's menu lists, in order. `custom` is shown only when the event already has such a rule.
    public static var offered: [CalendarRepeatChoice] {
        [.never, .daily, .weekdays, .weekly, .biweekly, .monthly, .yearly]
    }

    public var title: String {
        switch self {
        case .never: "Never"
        case .daily: "Every Day"
        case .weekdays: "Every Weekday"
        case .weekly: "Every Week"
        case .biweekly: "Every 2 Weeks"
        case .monthly: "Every Month"
        case .yearly: "Every Year"
        case .custom: RecurrenceSummary.custom
        }
    }

    /// Which choice a stored rule is. A rule with set positions, days of the month, months of the year or a week
    /// number on a weekday is `custom`, so Halo never rewrites it by accident.
    public init(_ recurrence: CalendarRecurrence?) {
        guard let recurrence else {
            self = .never
            return
        }
        guard case .rule(let rule) = recurrence, rule.interval >= 1, rule.setPositions.isEmpty,
            rule.daysOfMonth.isEmpty, rule.monthsOfYear.isEmpty, rule.days.allSatisfy({ $0.week == 0 })
        else {
            self = .custom
            return
        }
        let weekdays = rule.days.map(\.weekday).sorted()
        switch (rule.frequency, rule.interval) {
        case (.daily, 1) where weekdays.isEmpty: self = .daily
        case (.weekly, 1) where weekdays == Self.workWeek: self = .weekdays
        case (.weekly, 1) where weekdays.count <= 1: self = .weekly
        case (.weekly, 2) where weekdays.count <= 1: self = .biweekly
        case (.monthly, 1) where weekdays.isEmpty: self = .monthly
        case (.yearly, 1) where weekdays.isEmpty: self = .yearly
        default: self = .custom
        }
    }

    /// The rule to store for this choice, or nil for `never` and for `custom`, which keeps what the event had.
    public func recurrence(end: CalendarRepeatEnd = .never) -> CalendarRecurrence? {
        guard let rule = rule(end: end) else { return nil }
        return .rule(rule)
    }

    public func rule(end: CalendarRepeatEnd = .never) -> RecurrenceRuleValue? {
        switch self {
        case .never, .custom:
            return nil
        case .daily:
            return RecurrenceRuleValue(.daily, end: end.value)
        case .weekdays:
            return RecurrenceRuleValue(
                .weekly, days: Self.workWeek.map { RecurrenceRuleValue.Day($0) }, end: end.value)
        case .weekly:
            return RecurrenceRuleValue(.weekly, end: end.value)
        case .biweekly:
            return RecurrenceRuleValue(.weekly, interval: 2, end: end.value)
        case .monthly:
            return RecurrenceRuleValue(.monthly, end: end.value)
        case .yearly:
            return RecurrenceRuleValue(.yearly, end: end.value)
        }
    }

    /// Monday to Friday, in EventKit's weekday numbering (1 Sunday).
    static let workWeek = [2, 3, 4, 5, 6]
}

extension CalendarRepeatEnd {
    /// The end a stored rule has; `never` for a rule Halo does not describe.
    public init(of recurrence: CalendarRecurrence?) {
        guard case .rule(let rule)? = recurrence else {
            self = .never
            return
        }
        self.init(rule.end)
    }
}
