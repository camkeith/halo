import Foundation
import HaloCore

/// The EventKit calls `CalendarStore` makes, as plain values (add-calendar-views D9). `EventKitBackend` is the only
/// conformance in the app; tests pass `FakeCalendarBackend`. Every method but `requestFullAccess()` and
/// `observeChanges(_:)` is called only on the store's `halo.calendar` queue.
nonisolated protocol CalendarBackend: AnyObject, Sendable {
    func authorizationStatus() -> CalendarAccessState
    /// Asks for full access to events; true when granted.
    func requestFullAccess() async throws -> Bool
    /// Every event calendar, freshly read (EventKit objects are stale after a change message, review E14).
    func calendars() -> [EventKitCalendarFields]
    /// The events overlapping `interval` in the calendars with `calendarIDs` (nil: every calendar). `calendarIDs` is
    /// never empty.
    func events(in interval: DateInterval, calendarIDs: [String]?) throws -> [any CalendarEventRecord]
    /// The item with this `calendarItemIdentifier`; for a repeating event, EventKit returns its first occurrence.
    func event(withIdentifier itemID: String) -> (any CalendarEventRecord)?
    func refreshSourcesIfNecessary()
    func reset()
    /// Observes the event store's change message on the main actor for every store in the process (review E1).
    @MainActor func observeChanges(_ onChange: @escaping @MainActor () -> Void) -> any CalendarChangeObservation
}

/// A separate capability so the graph cannot accidentally request a full event or participant details.
nonisolated protocol CalendarGraphBackend: CalendarBackend {
    func graphRecords(in interval: DateInterval, scope: CalendarGraphScope, check: () throws -> Void) throws
        -> [any CalendarGraphRecord]
}

nonisolated protocol CalendarGraphRecord: AnyObject {
    func graphIdentity(in scope: CalendarGraphScope) -> CalendarEventMapper.GraphIdentity?
    func graphInvitation(for identity: CalendarEventMapper.GraphIdentity) -> CalendarGraphInvitation?
}

/// Mixed-source evidence of an invitation only. No participant addresses or replies leave the backend.
nonisolated struct CalendarGraphInvitation: Sendable {
    let identity: CalendarEventMapper.GraphIdentity
    let title: String
    let interval: DateInterval
    let timeZone: TimeZone?
    let inviteeNames: [String]
}

/// One fetched event behind the store. Not `Sendable`, so the compiler keeps it inside `CalendarStore` (E7).
nonisolated protocol CalendarEventRecord: AnyObject {
    /// The fields every read copies; cheap to read.
    var fields: EventKitEventFields { get }
    /// Only the user's own reply status and whether someone else organized the event. No names or addresses.
    func participantSummary() -> EventKitParticipantSummary
    /// Organizer and invitee identities, with no reply statuses. Only for an explicit detail read.
    func participants() -> EventKitParticipants
    /// The notes. The store asks only when `fields.hasNotes`.
    func notes() -> String?
    /// The alerts. Never read in a bulk fetch.
    func alarms() -> [CalendarAlert]
    /// EventKit's `refresh()`: false when the event no longer exists.
    func refresh() -> Bool
}

/// An active change observation; `cancel()` removes it.
@MainActor protocol CalendarChangeObservation: AnyObject {
    func cancel()
}

/// One calendar's EventKit fields, copied.
nonisolated struct EventKitCalendarFields: Hashable, Sendable {
    enum CalendarType: Hashable, Sendable {
        case local, calDAV, exchange, subscription, birthday
    }

    enum SourceType: Hashable, Sendable {
        case local, exchange, calDAV, mobileMe, subscribed, birthdays
    }

    var id: String
    var title: String
    var sourceID: String
    var sourceTitle: String
    var sourceType: SourceType
    var type: CalendarType
    var isSubscribed: Bool
    var allowsContentModifications: Bool
    /// The calendar's color resolved in the light and dark appearances.
    var color: CalendarColor
    /// From `supportedEventAvailabilities`.
    var supportedAvailabilities: [CalendarAvailability] = []
}

/// One event occurrence's EventKit fields, copied. The notes and participants are read separately, only when the
/// `has…` flags say they exist (review E2).
nonisolated struct EventKitEventFields: Hashable, Sendable {
    /// `calendarItemIdentifier`.
    var itemID: String
    /// `calendarItemExternalIdentifier`.
    var externalID: String?
    var calendarID: String
    var title: String
    var start: Date
    var end: Date
    var isAllDay: Bool
    /// nil for a floating event.
    var timeZone: TimeZone?
    /// EventKit's `occurrenceDate`: documented for repeating events, kept by a detached one.
    var occurrenceDate: Date?
    var isDetached: Bool
    var hasRecurrenceRules: Bool
    var recurrence: CalendarRecurrence?
    var location: String?
    var url: URL?
    var hasNotes: Bool
    var hasAttendees: Bool
    var hasAlarms: Bool
    var availability: CalendarAvailability
    var status: CalendarEventStatus
}

/// The only participant fields a bulk read may copy.
nonisolated struct EventKitParticipantSummary: Hashable, Sendable {
    enum Status: Hashable, Sendable {
        case unknown, pending, accepted, declined, tentative, delegated, completed, inProcess
    }

    var organizerIsSomeoneElse: Bool
    var currentUserStatus: Status?
}

/// A participant's identity for event details, without a reply status.
nonisolated struct EventKitParticipantFields: Hashable, Sendable {
    var name: String?
    /// The participant's URL, usually `mailto:`.
    var url: URL?
    var isCurrentUser: Bool
}

/// An event's organizer and attendees.
nonisolated struct EventKitParticipants: Hashable, Sendable {
    var organizer: EventKitParticipantFields?
    var attendees: [EventKitParticipantFields]
}

/// The writes `CalendarStore` makes (add-calendar-editing D7). Only `EventKitBackend` conforms in the app. A separate
/// capability so a reader, such as the Sources graph, cannot write by accident. Every method is called only on the
/// store's `halo.calendar` queue. Dates arrive as they are stored (`CalendarWriteTimes`), never as the grid draws them.
nonisolated protocol CalendarWriteBackend: CalendarBackend {
    /// EventKit's `defaultCalendarForNewEvents`.
    func defaultCalendarID() -> String?
    /// Saves a new event and returns it.
    func create(_ draft: CalendarEventDraft) throws(CalendarWriteError) -> any CalendarEventRecord
    /// Writes only `change.changedFields` to a record this backend returned. On an error the record's unsaved edits
    /// are dropped.
    func apply(_ change: CalendarEventChange, to record: any CalendarEventRecord, span: CalendarSpan)
        throws(CalendarWriteError)
    /// Removing what is already gone succeeds.
    func remove(_ record: any CalendarEventRecord, span: CalendarSpan) throws(CalendarWriteError)
}

/// Why a write changed nothing. No case carries EventKit's message, which can name the event or the account.
nonisolated enum CalendarWriteError: Error, Equatable {
    case accessLost
    case gone
    case ambiguous
    case readOnly
    /// A field about to be written is no longer what it was read as; carries the event as it is now.
    case changedElsewhere(CalendarEventDraft)
    case invalidDates
    /// The account or EventKit refused, by `EKError` code.
    case refused(code: Int)
    case unsupported

    var reason: CalendarLogLine.Failure {
        switch self {
        case .accessLost: .accessLost
        case .gone: .gone
        case .ambiguous: .ambiguous
        case .readOnly: .readOnly
        case .changedElsewhere: .changedElsewhere
        case .invalidDates: .invalidDates
        case .refused: .refused
        case .unsupported: .unsupported
        }
    }
}
