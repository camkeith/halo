import Foundation

/// One calendar as qualified by its provider account. Titles and external event IDs cannot identify it.
public struct CalendarGraphScope: Hashable, Sendable {
    public let sourceID: String
    public let calendarID: String

    public init(sourceID: String, calendarID: String) {
        self.sourceID = sourceID
        self.calendarID = calendarID
    }

    public var isValid: Bool {
        [sourceID, calendarID].allSatisfy { !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
    }
}

/// The wall-clock date and time of a moment in one time zone, to the minute: the date part of a floating or all-day
/// occurrence's key, which EventKit resolves in the default time zone (add-calendar-views D9, review E4).
public struct CalendarWallClock: Hashable, Sendable {
    public var year: Int
    public var month: Int
    public var day: Int
    public var hour: Int
    public var minute: Int

    public init(year: Int, month: Int, day: Int, hour: Int, minute: Int) {
        self.year = year
        self.month = month
        self.day = day
        self.hour = hour
        self.minute = minute
    }

    /// The wall clock of `date` in `timeZone` (Gregorian).
    public init(_ date: Date, in timeZone: TimeZone) {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = timeZone
        let parts = calendar.dateComponents([.year, .month, .day, .hour, .minute], from: date)
        self.init(
            year: parts.year ?? 0, month: parts.month ?? 0, day: parts.day ?? 0, hour: parts.hour ?? 0,
            minute: parts.minute ?? 0)
    }
}

/// The identity of one occurrence on the grid (D9, review E4). A repeating or detached occurrence is its item id plus
/// its `occurrenceDate` (the original date, which a detached occurrence keeps); a non-repeating event is its item id
/// alone, so moving it never changes its key. For a floating or all-day repeating occurrence the date part is its
/// wall-clock components, so the key survives a time zone change.
public struct OccurrenceKey: Hashable, Sendable {
    public enum Instance: Hashable, Sendable {
        /// A non-repeating event.
        case single
        /// One occurrence of a timed repeating event, by its absolute occurrence date.
        case occurrence(Date)
        /// One occurrence of a floating or all-day repeating event, by its wall-clock occurrence date.
        case wallClock(CalendarWallClock)
    }

    /// `calendarItemIdentifier`.
    public var itemID: String
    public var instance: Instance

    public init(itemID: String, instance: Instance) {
        self.itemID = itemID
        self.instance = instance
    }

    /// The key for an occurrence as EventKit reports it. `fetchZone` is the default time zone the fetch ran in, in
    /// which EventKit resolved a floating or all-day occurrence date.
    public static func make(
        itemID: String, repeats: Bool, isDetached: Bool, occurrenceDate: Date?, isFloatingOrAllDay: Bool,
        fetchZone: TimeZone
    ) -> OccurrenceKey {
        guard repeats || isDetached, let occurrenceDate else { return OccurrenceKey(itemID: itemID, instance: .single) }
        if isFloatingOrAllDay {
            return OccurrenceKey(itemID: itemID, instance: .wallClock(CalendarWallClock(occurrenceDate, in: fetchZone)))
        }
        return OccurrenceKey(itemID: itemID, instance: .occurrence(occurrenceDate))
    }
}

/// One color component set, each channel 0 to 1.
public struct CalendarRGBA: Hashable, Sendable {
    public var red: Double
    public var green: Double
    public var blue: Double
    public var alpha: Double

    public init(red: Double, green: Double, blue: Double, alpha: Double = 1) {
        self.red = red
        self.green = green
        self.blue = blue
        self.alpha = alpha
    }
}

/// A calendar's color resolved for each appearance. User data, shown exactly as given (D5, L11).
public struct CalendarColor: Hashable, Sendable {
    public var light: CalendarRGBA
    public var dark: CalendarRGBA

    public init(light: CalendarRGBA, dark: CalendarRGBA) {
        self.light = light
        self.dark = dark
    }
}

/// One calendar as the sidebar, the hidden-calendars popover and the popover's Calendar row show it.
public struct CalendarInfo: Hashable, Sendable, Identifiable {
    public enum Kind: String, Sendable {
        case standard, subscribed, birthdays, holidays, suggestions
    }

    /// The account's source type.
    public enum AccountType: String, Sendable {
        case local, exchange, calDAV, iCloud, subscribed, birthdays, other
    }

    /// `calendarIdentifier`.
    public var id: String
    public var title: String
    /// `source.sourceIdentifier`: with the title, the fallback match for a hidden calendar after a re-sync (E12).
    public var sourceID: String
    public var accountTitle: String
    public var accountType: AccountType
    public var color: CalendarColor
    public var isWritable: Bool
    public var kind: Kind
    /// The Show as values the calendar takes (add-calendar-editing 2.3); empty hides the row and nothing is written.
    public var supportedAvailabilities: [CalendarAvailability]

    public init(
        id: String, title: String, sourceID: String, accountTitle: String, accountType: AccountType,
        color: CalendarColor, isWritable: Bool, kind: Kind, supportedAvailabilities: [CalendarAvailability] = []
    ) {
        self.id = id
        self.title = title
        self.sourceID = sourceID
        self.accountTitle = accountTitle
        self.accountType = accountType
        self.color = color
        self.isWritable = isWritable
        self.kind = kind
        self.supportedAvailabilities = supportedAvailabilities
    }
}

/// Free, busy and the other "Show as" values (D13 row 8).
public enum CalendarAvailability: String, Sendable {
    case busy, free, tentative, unavailable, notSupported
}

/// The event's own status, set by its organizer.
public enum CalendarEventStatus: String, Sendable {
    case none, confirmed, tentative, canceled
}

/// The user's own reply to an event (L7); `none` when the user is not an invitee.
public enum CalendarReplyStatus: String, Sendable {
    case none, needsReply, accepted, tentative, declined
}

/// Why Halo and Calendar cannot change an event here (D13 footer).
public enum CalendarReadOnlyReason: String, Sendable {
    /// A subscribed calendar.
    case subscribed
    case holidays
    /// Birthdays from Contacts.
    case birthdays
    /// Siri Suggestions or found in apps.
    case suggestions
    /// Someone else organizes the event; the reply is changed in Calendar.
    case invitation
    /// Any other calendar that allows no changes.
    case calendar
}

/// One occurrence as the grid, blocks and the now and next line draw it (CD 4.1, D9). A `Sendable` value: no EventKit
/// object leaves the store. Event text lives in memory only and is never logged (D22).
public struct CalendarOccurrence: Hashable, Sendable, Identifiable {
    public var key: OccurrenceKey
    /// The occurrence's original date; equal to `start` for a non-repeating event.
    public var occurrenceDate: Date
    /// The first occurrence's start, for a repeating event.
    public var seriesStart: Date?
    /// `calendarItemExternalIdentifier`: the same for every occurrence of a series.
    public var externalID: String?
    public var calendarID: String
    public var color: CalendarColor
    public var title: String
    public var start: Date
    public var end: Date
    public var isAllDay: Bool
    /// The event's own time zone; nil for a floating event.
    public var timeZone: TimeZone?
    /// The fetch zone that encoded the wall-clock dates of a floating or all-day event. Nil for zoned events
    /// and for values already expressed in the display zone.
    public var fetchZone: TimeZone?
    public var location: String?
    public var url: URL?
    public var hasNotes: Bool
    public var hasInvitees: Bool
    public var hasAlarms: Bool
    /// The repeat rule; nil for a non-repeating event.
    public var recurrence: CalendarRecurrence?
    public var isDetached: Bool
    public var availability: CalendarAvailability
    public var status: CalendarEventStatus
    public var ownStatus: CalendarReplyStatus
    /// Someone else organizes the event and the user is invited (L7).
    public var isInvitation: Bool
    /// Why the event is read only, or nil when it can be changed in Calendar.
    public var readOnlyReason: CalendarReadOnlyReason?
    /// The host of the first call link in the URL, location or notes (`CallLinkHost`).
    public var callLinkHost: String?
    /// That call link alone (never the notes it came from, review E8).
    public var callLinkURL: URL?

    public var id: OccurrenceKey { key }
    public var isReadOnly: Bool { readOnlyReason != nil }

    public init(
        key: OccurrenceKey, occurrenceDate: Date, seriesStart: Date? = nil, externalID: String? = nil,
        calendarID: String, color: CalendarColor, title: String, start: Date, end: Date, isAllDay: Bool = false,
        timeZone: TimeZone? = nil, location: String? = nil, url: URL? = nil, hasNotes: Bool = false,
        hasInvitees: Bool = false, hasAlarms: Bool = false, recurrence: CalendarRecurrence? = nil,
        isDetached: Bool = false, availability: CalendarAvailability = .busy, status: CalendarEventStatus = .none,
        ownStatus: CalendarReplyStatus = .none, isInvitation: Bool = false,
        readOnlyReason: CalendarReadOnlyReason? = nil, callLinkHost: String? = nil, callLinkURL: URL? = nil,
        fetchZone: TimeZone? = nil
    ) {
        self.key = key
        self.occurrenceDate = occurrenceDate
        self.seriesStart = seriesStart
        self.externalID = externalID
        self.calendarID = calendarID
        self.color = color
        self.title = title
        self.start = start
        self.end = end
        self.isAllDay = isAllDay
        self.timeZone = timeZone
        self.fetchZone = fetchZone
        self.location = location
        self.url = url
        self.hasNotes = hasNotes
        self.hasInvitees = hasInvitees
        self.hasAlarms = hasAlarms
        self.recurrence = recurrence
        self.isDetached = isDetached
        self.availability = availability
        self.status = status
        self.ownStatus = ownStatus
        self.isInvitation = isInvitation
        self.readOnlyReason = readOnlyReason
        self.callLinkHost = callLinkHost
        self.callLinkURL = callLinkURL
    }
}

/// One invitee as the popover lists it: the name, or the address from the participant's URL when EventKit has no
/// name. Read only while the event's details are shown and dropped after (L7, D22).
public struct CalendarInvitee: Hashable, Sendable {
    public var displayName: String
    public var isOrganizer: Bool

    public init(displayName: String, isOrganizer: Bool = false) {
        self.displayName = displayName
        self.isOrganizer = isOrganizer
    }
}

/// One alert (D13 row 7).
public enum CalendarAlert: Hashable, Sendable {
    /// Seconds from the start; negative is before.
    case relative(TimeInterval)
    case absolute(Date)
    /// An alert EventKit cannot describe (a procedure alert).
    case unsupported
}

/// The event popover's fields beyond the occurrence, read on demand for one exact occurrence (D13).
public struct CalendarEventDetail: Hashable, Sendable {
    public var key: OccurrenceKey
    public var notes: String?
    /// The organizer's name for an invitation, else nil.
    public var organizerName: String?
    /// Every invitee but the user.
    public var invitees: [CalendarInvitee]
    public var alerts: [CalendarAlert]

    public init(
        key: OccurrenceKey, notes: String? = nil, organizerName: String? = nil, invitees: [CalendarInvitee] = [],
        alerts: [CalendarAlert] = []
    ) {
        self.key = key
        self.notes = notes
        self.organizerName = organizerName
        self.invitees = invitees
        self.alerts = alerts
    }
}

/// The calendar authorization Halo has (D11). The raw value is the log code.
public enum CalendarAccessState: String, Sendable, CaseIterable {
    case notDetermined, fullAccess, writeOnly, denied, restricted
}

/// What an open popover's occurrence resolves to after a change (D14).
public enum PopoverResolve: Hashable, Sendable {
    case accessLost
    case hidden
    /// The lookup could not confirm what happened to this occurrence.
    case unresolved
    /// Still there; its values may have changed.
    case present(CalendarOccurrence)
    /// Moved; carries the occurrence at its new place.
    case moved(CalendarOccurrence)
    /// Still there but its calendar no longer allows changes.
    case readOnly(CalendarOccurrence)
    /// Deleted: the re-resolve failed and `refresh()` returned false.
    case deleted
}
