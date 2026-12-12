import EventKit
import Foundation

/// One calendar event as `CalendarLink` needs it. Attendees are never read (add-meeting-capture D13).
struct CalendarEvent: Sendable, Equatable {
    var title: String
    /// `calendarItemExternalIdentifier`: the same for every occurrence of a recurring event.
    var seriesKey: String?
    /// The occurrence's own start date.
    var occurrenceDate: Date
    var start: Date
    var end: Date
    var isAllDay: Bool
    var url: URL?
    var location: String?
    var notes: String?
}

/// Where calendar events come from: EventKit in the app, `FakeCalendar` in tests. Reads only on demand (D13).
@MainActor protocol CalendarSource: AnyObject {
    /// Full access to events is granted. Reads the status only; never prompts.
    var hasFullAccess: Bool { get }
    /// Asks for full access (the first-use window and Settings › Meetings only); returns whether it was granted.
    func requestFullAccess() async -> Bool
    /// The events that overlap `start` to `end`, as `EKEventStore.events(matching:)` returns them.
    func events(from start: Date, to end: Date) -> [CalendarEvent]
}

/// The EventKit calendar.
@MainActor final class EventKitCalendar: CalendarSource {
    private let store = EKEventStore()

    var hasFullAccess: Bool { EKEventStore.authorizationStatus(for: .event) == .fullAccess }

    func requestFullAccess() async -> Bool {
        await withCheckedContinuation { continuation in
            store.requestFullAccessToEvents { granted, _ in continuation.resume(returning: granted) }
        }
    }

    func events(from start: Date, to end: Date) -> [CalendarEvent] {
        let predicate = store.predicateForEvents(withStart: start, end: end, calendars: nil)
        return store.events(matching: predicate).map { event in
            CalendarEvent(
                title: event.title ?? "", seriesKey: event.calendarItemExternalIdentifier,
                occurrenceDate: event.occurrenceDate ?? event.startDate, start: event.startDate, end: event.endDate,
                isAllDay: event.isAllDay, url: event.url, location: event.location, notes: event.notes)
        }
    }
}

/// What a meeting takes from its calendar event at creation (D13): the initial title, the series key, the
/// occurrence date, and the end time that drives auto-stop.
struct MeetingCalendarLink: Sendable, Equatable {
    var title: String
    var seriesKey: String?
    var occurrenceDate: Date
    var end: Date
}

/// Links meetings to the calendar (add-meeting-capture D13). Reads only on demand: at a meeting's start and when
/// the call detector asks about a process outside its known list. Without full access it reads nothing and never
/// prompts; nothing read for detection is kept.
@MainActor final class CalendarLink {
    /// An event qualifies when it has started or starts within this time.
    static let lookAhead: TimeInterval = 10 * 60
    /// Hosts that mark a meeting link in an event's URL, location or notes.
    static let meetingHosts = ["zoom.us", "meet.google.com", "teams.microsoft.com", "webex.com"]

    private let source: any CalendarSource
    private let now: () -> Date

    init(source: any CalendarSource = EventKitCalendar(), now: @escaping () -> Date = Date.init) {
        self.source = source
        self.now = now
    }

    var hasAccess: Bool { source.hasFullAccess }

    func requestAccess() async -> Bool { await source.requestFullAccess() }

    /// The event for a meeting starting now, or nil without access or without a qualifying event.
    func linkAtStart() -> MeetingCalendarLink? {
        guard let event = currentEvent() else { return nil }
        return MeetingCalendarLink(
            title: event.title, seriesKey: event.seriesKey, occurrenceDate: event.occurrenceDate, end: event.end)
    }

    /// Whether an event with a meeting link is in progress (or starts within 10 minutes): the call detector's
    /// calendar rule (D12). One read, only with access.
    func linkedEventInProgress() -> Bool {
        currentEvent().map(Self.hasMeetingLink) ?? false
    }

    private func currentEvent() -> CalendarEvent? {
        guard source.hasFullAccess else { return nil }
        let time = now()
        return Self.choose(source.events(from: time, to: time.addingTimeInterval(Self.lookAhead)), at: time)
    }

    /// The event in progress at `now`: started or starting within 10 minutes, not ended, not all-day; one with a
    /// meeting link wins, then the one whose start is nearest to `now`.
    static func choose(_ events: [CalendarEvent], at now: Date) -> CalendarEvent? {
        let qualifying = events.filter { event in
            !event.isAllDay && event.end > now && event.start <= now.addingTimeInterval(lookAhead)
        }
        let linked = qualifying.filter(hasMeetingLink)
        return (linked.isEmpty ? qualifying : linked).min { lhs, rhs in
            abs(lhs.start.timeIntervalSince(now)) < abs(rhs.start.timeIntervalSince(now))
        }
    }

    static func hasMeetingLink(_ event: CalendarEvent) -> Bool {
        let fields = [event.url?.absoluteString, event.location, event.notes].compactMap { $0?.lowercased() }
        return fields.contains { field in meetingHosts.contains { field.contains($0) } }
    }
}

/// Calendar access for Settings › Meetings' status row (D13): the authorization status only, never an event read.
enum CalendarAccess: Sendable, Equatable {
    case granted
    case denied
    case notDetermined

    @MainActor static func current() -> CalendarAccess {
        switch EKEventStore.authorizationStatus(for: .event) {
        case .fullAccess: .granted
        case .notDetermined: .notDetermined
        default: .denied
        }
    }
}
