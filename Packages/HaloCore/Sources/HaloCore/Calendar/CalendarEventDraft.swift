import Foundation

/// Why a draft cannot be saved (add-calendar-editing D7). The editor shows one sentence per case.
public enum CalendarDraftProblem: String, Sendable {
    case endsBeforeStart
}

/// Which span of a repeating event a write applies to. EventKit offers only these two.
public enum CalendarSpan: String, Sendable, CaseIterable {
    case this, future
}

/// Everything Halo can change about one event (add-calendar-editing D7). A plain value, so the editor, the drag math
/// and the store all speak in drafts and no EventKit object or view state reaches the write path. Event text lives in
/// memory only and never reaches a log (D22).
public struct CalendarEventDraft: Hashable, Sendable {
    public var title: String
    public var calendarID: String
    public var start: Date
    public var end: Date
    public var isAllDay: Bool
    /// The event's own time zone; nil for a floating event and for an all-day one.
    public var timeZone: TimeZone?
    public var location: String?
    public var url: URL?
    public var notes: String?
    public var alerts: [CalendarAlert]
    public var availability: CalendarAvailability
    /// The repeat rule; nil when the event does not repeat.
    public var recurrence: CalendarRecurrence?

    public init(
        title: String = "", calendarID: String, start: Date, end: Date, isAllDay: Bool = false,
        timeZone: TimeZone? = nil, location: String? = nil, url: URL? = nil, notes: String? = nil,
        alerts: [CalendarAlert] = [], availability: CalendarAvailability = .busy,
        recurrence: CalendarRecurrence? = nil
    ) {
        self.title = title
        self.calendarID = calendarID
        self.start = start
        self.end = end
        self.isAllDay = isAllDay
        self.timeZone = timeZone
        self.location = location
        self.url = url
        self.notes = notes
        self.alerts = alerts
        self.availability = availability
        self.recurrence = recurrence
    }

    /// The draft of an occurrence as the grid draws it, with the fields only an explicit detail read carries. The
    /// detail is used only when it belongs to the same occurrence.
    public init(occurrence: CalendarOccurrence, detail: CalendarEventDetail? = nil) {
        let detail = detail?.key == occurrence.key ? detail : nil
        self.init(
            title: occurrence.title, calendarID: occurrence.calendarID, start: occurrence.start,
            end: occurrence.end, isAllDay: occurrence.isAllDay, timeZone: occurrence.timeZone,
            location: Self.text(occurrence.location), url: occurrence.url, notes: Self.text(detail?.notes),
            alerts: detail?.alerts ?? [], availability: occurrence.availability,
            recurrence: occurrence.recurrence)
    }

    /// An empty field and a missing one are the same event, so both read as nil and never look like a change.
    public static func text(_ value: String?) -> String? {
        value?.isEmpty == false ? value : nil
    }

    /// `change`'s edited fields laid over this draft; every other value stays.
    public func applying(_ change: CalendarEventChange) -> CalendarEventDraft {
        var result = self
        let to = change.to
        for field in change.changedFields {
            switch field {
            case .title: result.title = to.title
            case .calendar: result.calendarID = to.calendarID
            case .time:
                result.start = to.start
                result.end = to.end
                result.isAllDay = to.isAllDay
                result.timeZone = to.timeZone
            case .location: result.location = to.location
            case .url: result.url = to.url
            case .notes: result.notes = to.notes
            case .alerts: result.alerts = to.alerts
            case .availability: result.availability = to.availability
            case .recurrence: result.recurrence = to.recurrence
            }
        }
        return result
    }

    /// A timed draft keeps the absolute length; an all-day one keeps its number of days.
    public var duration: TimeInterval { max(0, end.timeIntervalSince(start)) }

    /// A timed event may have no length. An all-day one ends at the midnight after its last day, so it covers one.
    public func validate() -> CalendarDraftProblem? {
        end < start || (isAllDay && end == start) ? .endsBeforeStart : nil
    }
}

/// The fields that differ between two drafts and the values on each side (D7). Only these fields are written, so a
/// value Halo does not show, such as an alert it cannot describe or a custom repeat, keeps what it had.
public struct CalendarEventChange: Hashable, Sendable {
    /// One editable field. Start, end, all-day and the time zone move together as `.time`, because EventKit cannot
    /// take one of them alone without the others making sense.
    public enum Field: String, Sendable, CaseIterable {
        case title, calendar, time, location, url, notes, alerts, availability, recurrence
    }

    public var from: CalendarEventDraft
    public var to: CalendarEventDraft
    public let changedFields: Set<Field>

    public init(from: CalendarEventDraft, to: CalendarEventDraft) {
        self.from = from
        self.to = to
        changedFields = Self.fields(from: from, to: to)
    }

    public var isEmpty: Bool { changedFields.isEmpty }

    /// The change that puts the event back. Registered as Undo, and as Redo inside the undo handler (D12).
    public var inverse: CalendarEventChange { CalendarEventChange(from: to, to: from) }

    /// The fields this change would write whose present value is no longer what it was read as (D7 step 5). An empty
    /// set means the write is safe; anything else is `.changedElsewhere`.
    public func conflicts(with current: CalendarEventDraft) -> Set<Field> {
        changedFields.filter { !Self.equal($0, from, current) }
    }

    /// Whether this change moves the event's start, which is what shifts an absolute alert (D7 step 6).
    public var movesStart: Bool { changedFields.contains(.time) && from.start != to.start }

    private static func fields(from: CalendarEventDraft, to: CalendarEventDraft) -> Set<Field> {
        Set(Field.allCases.filter { !equal($0, from, to) })
    }

    private static func equal(_ field: Field, _ lhs: CalendarEventDraft, _ rhs: CalendarEventDraft) -> Bool {
        switch field {
        case .title: lhs.title == rhs.title
        case .calendar: lhs.calendarID == rhs.calendarID
        case .time:
            lhs.start == rhs.start && lhs.end == rhs.end && lhs.isAllDay == rhs.isAllDay
                && lhs.timeZone == rhs.timeZone
        case .location: lhs.location == rhs.location
        case .url: lhs.url == rhs.url
        case .notes: lhs.notes == rhs.notes
        // EventKit gives alerts back in its own order.
        case .alerts: counted(lhs.alerts) == counted(rhs.alerts)
        case .availability: lhs.availability == rhs.availability
        case .recurrence: lhs.recurrence == rhs.recurrence
        }
    }

    private static func counted(_ alerts: [CalendarAlert]) -> [CalendarAlert: Int] {
        Dictionary(alerts.map { ($0, 1) }, uniquingKeysWith: +)
    }
}
