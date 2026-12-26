import EventKit
import Foundation
import HaloCore
import HaloData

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
    var graphIdentity: CalendarEventMapper.GraphIdentity?
}

/// Where calendar events come from: EventKit in the app, `FakeCalendar` in tests. Reads only on demand (D13).
@MainActor protocol CalendarSource: AnyObject {
    /// Full access to events is granted. Reads the status only; never prompts.
    var hasFullAccess: Bool { get }
    var hasWriteOnlyAccess: Bool { get }
    /// Asks for full access (the first-use window and Settings › Meetings only); returns whether it was granted.
    func requestFullAccess() async -> Bool
    /// The events that overlap `start` to `end`, as `EKEventStore.events(matching:)` returns them.
    func events(from start: Date, to end: Date, permit: MeetingCalendarPermit?) -> [CalendarEvent]
}

/// The EventKit calendar.
@MainActor final class EventKitCalendar: CalendarSource {
    private let store = EKEventStore()

    var hasFullAccess: Bool { EKEventStore.authorizationStatus(for: .event) == .fullAccess }
    var hasWriteOnlyAccess: Bool { EKEventStore.authorizationStatus(for: .event) == .writeOnly }

    func requestFullAccess() async -> Bool {
        await withCheckedContinuation { continuation in
            store.requestFullAccessToEvents { granted, _ in continuation.resume(returning: granted) }
        }
    }

    func events(from start: Date, to end: Date, permit: MeetingCalendarPermit?) -> [CalendarEvent] {
        let predicate = store.predicateForEvents(withStart: start, end: end, calendars: nil)
        return store.events(matching: predicate).map { event in
            CalendarEvent(
                title: event.title ?? "", seriesKey: event.calendarItemExternalIdentifier,
                occurrenceDate: event.occurrenceDate ?? event.startDate, start: event.startDate, end: event.endDate,
                isAllDay: event.isAllDay, url: event.url, location: event.location, notes: event.notes,
                graphIdentity: permit.flatMap { Self.identity(event, permit: $0) })
        }
    }

    private static func identity(_ event: EKEvent, permit: MeetingCalendarPermit)
        -> CalendarEventMapper.GraphIdentity?
    {
        guard let calendar = event.calendar, let source = calendar.source else { return nil }
        let scope = CalendarGraphScope(sourceID: source.sourceIdentifier, calendarID: calendar.calendarIdentifier)
        guard permit.allows(scope) else { return nil }
        return CalendarEventMapper.graphIdentity(
            scope: scope, itemID: event.calendarItemIdentifier, repeating: event.hasRecurrenceRules || event.isDetached,
            original: event.occurrenceDate)
    }
}

/// What a meeting takes from its calendar event at creation (D13): the initial title, the series key, the
/// occurrence date, and the end time that drives auto-stop.
struct MeetingCalendarLink: Sendable, Equatable {
    var title: String
    var seriesKey: String?
    var occurrenceDate: Date
    var end: Date
    var proof: MeetingCalendarProof?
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
    var hasWriteOnlyAccess: Bool { source.hasWriteOnlyAccess }

    func requestAccess() async -> Bool { await source.requestFullAccess() }

    /// The event for a meeting starting now, or nil without access or without a qualifying event.
    func linkAtStart(permit: MeetingCalendarPermit? = nil) -> MeetingCalendarLink? {
        guard source.hasFullAccess else { return nil }
        let time = now()
        let events = source.events(from: time, to: time.addingTimeInterval(Self.lookAhead), permit: permit)
        guard let event = Self.choose(events, at: time) else { return nil }
        let proof = permit.flatMap { Self.proof(for: event, in: events, at: time, permit: $0) }
        return MeetingCalendarLink(
            title: event.title, seriesKey: event.seriesKey, occurrenceDate: event.occurrenceDate, end: event.end,
            proof: source.hasFullAccess ? proof : nil)
    }

    private static func proof(
        for event: CalendarEvent, in events: [CalendarEvent], at time: Date, permit: MeetingCalendarPermit
    ) -> MeetingCalendarProof? {
        guard let identity = event.graphIdentity,
            events.filter({ $0.graphIdentity == identity }).count == 1,
            candidates(events, at: time).count == 1
        else { return nil }
        let original: Date?
        switch identity.instance {
        case .single: original = nil
        case .occurrence(let date): original = date
        case .wallClock: return nil
        }
        let key = identity.event
        return MeetingCalendarProof(
            permit: permit, scope: CalendarGraphScope(sourceID: key.sourceID, calendarID: key.calendarID),
            itemID: key.itemID, original: original)
    }

    /// The call detector reads once, only when the owner enables Calendar detection and grants Calendar access.
    func linkedEventInProgress(whenCalendarDetectionEnabled: Bool) -> Bool {
        guard whenCalendarDetectionEnabled else { return false }
        return currentEvent().map(Self.hasMeetingLink) ?? false
    }

    private func currentEvent() -> CalendarEvent? {
        guard source.hasFullAccess else { return nil }
        let time = now()
        return Self.choose(
            source.events(from: time, to: time.addingTimeInterval(Self.lookAhead), permit: nil), at: time)
    }

    /// The event in progress at `now`: started or starting within 10 minutes, not ended, not all-day; one with a
    /// meeting link wins, then the one whose start is nearest to `now`.
    static func choose(_ events: [CalendarEvent], at now: Date) -> CalendarEvent? {
        candidates(events, at: now).min { lhs, rhs in
            abs(lhs.start.timeIntervalSince(now)) < abs(rhs.start.timeIntervalSince(now))
        }
    }

    private static func candidates(_ events: [CalendarEvent], at now: Date) -> [CalendarEvent] {
        let qualifying = events.filter { event in
            !event.isAllDay && event.end > now && event.start <= now.addingTimeInterval(lookAhead)
        }
        let linked = qualifying.filter(hasMeetingLink)
        return linked.isEmpty ? qualifying : linked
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
