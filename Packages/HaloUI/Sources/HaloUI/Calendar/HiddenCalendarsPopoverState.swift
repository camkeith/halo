import Foundation

/// The words of the hidden button and the hidden-calendars popover's header (add-calendar-views D18, review I9):
/// "1 calendar hidden", "2 calendars hidden", "Dictations hidden", "Dictations and Meetings hidden",
/// "2 calendars and Dictations hidden". Pure.
public enum HiddenSummary {
    /// `kinds` are the hidden Halo kinds' plural names in display order. Nil when nothing is hidden.
    public static func text(calendars: Int, kinds: [String]) -> String? {
        var parts: [String] = []
        if calendars == 1 { parts.append("1 calendar") }
        if calendars > 1 { parts.append("\(calendars.formatted()) calendars") }
        parts += kinds
        guard let last = parts.last else { return nil }
        let joined = parts.count == 1 ? last : parts.dropLast().joined(separator: ", ") + " and " + last
        return "\(joined) hidden"
    }
}

/// The hidden-calendars popover's rows (D18). The rows are the ones hidden when it opened, grouped by account in the
/// order the accounts first appear; a row the user checks stays in the list, now checked, until the popover closes,
/// so the list never jumps under the pointer, while the header count follows what is still hidden. Pure.
public struct HiddenCalendarsPopoverState<CalendarID: Hashable & Sendable, Kind: Hashable & Sendable>: Equatable,
    Sendable
{
    public struct Calendar: Equatable, Sendable {
        public var id: CalendarID
        public var title: String
        public var accountID: String
        public var accountTitle: String

        public init(id: CalendarID, title: String, accountID: String, accountTitle: String) {
            self.id = id
            self.title = title
            self.accountID = accountID
            self.accountTitle = accountTitle
        }
    }

    public struct Account: Equatable, Sendable {
        public var id: String
        public var title: String
        public var calendars: [Calendar]
    }

    /// The calendars hidden at open, by account.
    public let accounts: [Account]
    /// The Halo kinds hidden at open, in the order given.
    public let kinds: [Kind]

    /// `calendars` are every calendar in display order; `hidden` and `hiddenKinds` are what is hidden now.
    public init(calendars: [Calendar], hidden: Set<CalendarID>, hiddenKinds: [Kind]) {
        // Accounts that share a title share one header: macOS names both the Birthdays and the Subscribed source
        // "Other", and two headers reading "Other" would look like a mistake. The header keeps the first source id.
        var order: [String] = []
        var groups: [String: Account] = [:]
        for calendar in calendars where hidden.contains(calendar.id) {
            if groups[calendar.accountTitle] == nil {
                order.append(calendar.accountTitle)
                groups[calendar.accountTitle] = Account(
                    id: calendar.accountID, title: calendar.accountTitle, calendars: [])
            }
            groups[calendar.accountTitle]?.calendars.append(calendar)
        }
        accounts = order.compactMap { groups[$0] }
        kinds = hiddenKinds
    }

    /// Every row in visual order, for the list's arrows and its first-row selection (B1).
    public enum Row: Hashable, Sendable {
        case calendar(CalendarID)
        case kind(Kind)
    }

    public var rows: [Row] { accounts.flatMap { $0.calendars.map { Row.calendar($0.id) } } + kinds.map(Row.kind) }

    /// The row selected when the popover opens: the first one (D18, B1).
    public var initialSelection: Row? { rows.first }

    /// The row after or before `row` by `step`, clamped to the list (↑ ↓ never leave it).
    public func move(from row: Row?, by step: Int) -> Row? {
        let rows = rows
        guard !rows.isEmpty else { return nil }
        guard let row, let index = rows.firstIndex(of: row) else { return rows.first }
        return rows[min(max(index + step, 0), rows.count - 1)]
    }

    /// The header for what is hidden now: the count updates as rows are checked, the rows stay.
    public static func header(hiddenCalendars: Int, hiddenKinds: [String]) -> String? {
        HiddenSummary.text(calendars: hiddenCalendars, kinds: hiddenKinds)
    }
}
