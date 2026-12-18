import AppKit
import EventKit
import HaloCore

/// The only file that imports EventKit (lint guard 15, `eventKitConfinement`; add-calendar-views D9). It owns the
/// calendar's one `EKEventStore` and only copies EventKit fields into plain values; `CalendarEventMapper` derives the
/// rest. `CalendarStore` is its only caller and calls it only on its `halo.calendar` queue, which is what makes the
/// unchecked `Sendable` sound: no EventKit object is touched from two threads.
nonisolated final class EventKitBackend: CalendarGraphBackend, @unchecked Sendable {
    private let store = EKEventStore()

    func authorizationStatus() -> CalendarAccessState {
        switch EKEventStore.authorizationStatus(for: .event) {
        case .notDetermined: return .notDetermined
        case .restricted: return .restricted
        case .denied: return .denied
        case .fullAccess: return .fullAccess
        case .writeOnly: return .writeOnly
        @unknown default: return .denied
        }
    }

    func requestFullAccess() async throws -> Bool {
        try await withCheckedThrowingContinuation { continuation in
            store.requestFullAccessToEvents { granted, error in
                if let error { continuation.resume(throwing: error) } else { continuation.resume(returning: granted) }
            }
        }
    }

    func calendars() -> [EventKitCalendarFields] {
        store.calendars(for: .event).map(Self.fields)
    }

    func events(in interval: DateInterval, calendarIDs: [String]?) throws -> [any CalendarEventRecord] {
        var calendars: [EKCalendar]?
        if let calendarIDs {
            let wanted = Set(calendarIDs)
            calendars = store.calendars(for: .event).filter { wanted.contains($0.calendarIdentifier) }
            if calendars?.isEmpty ?? true { return [] }
        }
        let predicate = store.predicateForEvents(withStart: interval.start, end: interval.end, calendars: calendars)
        return store.events(matching: predicate).map(EventKitRecord.init)
    }

    func graphRecords(in interval: DateInterval, scope: CalendarGraphScope, check: () throws -> Void) throws
        -> [any CalendarGraphRecord]
    {
        let calendars = store.calendars(for: .event).filter {
            $0.calendarIdentifier == scope.calendarID && $0.source?.sourceIdentifier == scope.sourceID
        }
        guard calendars.count == 1 else { throw CalendarFetchFailed() }
        try check()
        let predicate = store.predicateForEvents(withStart: interval.start, end: interval.end, calendars: calendars)
        try check()
        var records = [any CalendarGraphRecord]()
        var failure: Error?
        // EventKit enumerates synchronously. Stop on the first excess event so the caller can split the interval.
        withoutActuallyEscaping(check) { check in
            store.enumerateEvents(matching: predicate) { event, stop in
                do {
                    try check()
                    guard records.count < CalendarStore.graphRecordLimit else { throw CalendarGraphPageTooLarge() }
                    records.append(EventKitGraphRecord(event))
                } catch {
                    failure = error
                    stop.pointee = true
                }
            }
        }
        if let failure { throw failure }
        try check()
        return records
    }

    func event(withIdentifier itemID: String) -> (any CalendarEventRecord)? {
        (store.calendarItem(withIdentifier: itemID) as? EKEvent).map(EventKitRecord.init)
    }

    func refreshSourcesIfNecessary() {
        store.refreshSourcesIfNecessary()
    }

    func reset() {
        store.reset()
    }

    @MainActor func observeChanges(_ onChange: @escaping @MainActor () -> Void) -> any CalendarChangeObservation {
        let center = NotificationCenter.default
        let token = center.addObserver(of: nil, for: EKEventStore.EventStoreChanged.self) { _ in onChange() }
        return Observation(center: center, token: token)
    }

    @MainActor private final class Observation: CalendarChangeObservation {
        private let center: NotificationCenter
        private var token: NotificationCenter.ObservationToken?

        init(center: NotificationCenter, token: NotificationCenter.ObservationToken) {
            self.center = center
            self.token = token
        }

        func cancel() {
            if let token { center.removeObserver(token) }
            token = nil
        }

        isolated deinit {
            cancel()
        }
    }

    private static func fields(_ calendar: EKCalendar) -> EventKitCalendarFields {
        let type: EventKitCalendarFields.CalendarType
        switch calendar.type {
        case .local: type = .local
        case .calDAV: type = .calDAV
        case .exchange: type = .exchange
        case .subscription: type = .subscription
        case .birthday: type = .birthday
        @unknown default: type = .local
        }
        let sourceType: EventKitCalendarFields.SourceType
        switch calendar.source?.sourceType {
        case .exchange: sourceType = .exchange
        case .calDAV: sourceType = .calDAV
        case .mobileMe: sourceType = .mobileMe
        case .subscribed: sourceType = .subscribed
        case .birthdays: sourceType = .birthdays
        case .local, .none: sourceType = .local
        @unknown default: sourceType = .local
        }
        let color = calendar.color ?? .gray
        return EventKitCalendarFields(
            id: calendar.calendarIdentifier, title: calendar.title, sourceID: calendar.source?.sourceIdentifier ?? "",
            sourceTitle: calendar.source?.title ?? "", sourceType: sourceType, type: type,
            isSubscribed: calendar.isSubscribed, allowsContentModifications: calendar.allowsContentModifications,
            color: CalendarColor(light: rgba(color, .aqua), dark: rgba(color, .darkAqua)))
    }

    /// The color's sRGB components as drawn in `appearance` (a calendar color may be dynamic).
    private static func rgba(_ color: NSColor, _ appearance: NSAppearance.Name) -> CalendarRGBA {
        var resolved = color.usingColorSpace(.sRGB)
        NSAppearance(named: appearance)?.performAsCurrentDrawingAppearance {
            resolved = color.usingColorSpace(.sRGB)
        }
        guard let resolved else { return CalendarRGBA(red: 0.5, green: 0.5, blue: 0.5) }
        return CalendarRGBA(
            red: Double(resolved.redComponent), green: Double(resolved.greenComponent),
            blue: Double(resolved.blueComponent), alpha: Double(resolved.alphaComponent))
    }
}

/// Graph records expose no Calendar detail or bulk field accessor.
nonisolated private final class EventKitGraphRecord: CalendarGraphRecord {
    private let event: EKEvent

    init(_ event: EKEvent) {
        self.event = event
    }

    func graphIdentity(in scope: CalendarGraphScope) -> CalendarEventMapper.GraphIdentity? {
        guard event.calendar?.calendarIdentifier == scope.calendarID,
            event.calendar?.source?.sourceIdentifier == scope.sourceID
        else { return nil }
        return CalendarEventMapper.graphIdentity(
            scope: scope, itemID: event.calendarItemIdentifier, repeating: event.hasRecurrenceRules || event.isDetached,
            original: event.occurrenceDate)
    }

    func graphInvitation(for identity: CalendarEventMapper.GraphIdentity) -> CalendarGraphInvitation? {
        guard event.status != .canceled, event.hasAttendees, let attendees = event.attendees,
            !attendees.contains(where: { $0.isCurrentUser && $0.participantStatus == .declined }),
            let start = event.startDate, let end = event.endDate
        else { return nil }
        return CalendarEventMapper.graphInvitation(
            identity: identity, title: event.title ?? "", start: start, end: end, timeZone: event.timeZone,
            names: attendees.compactMap { $0.isCurrentUser ? nil : $0.name })
    }
}

/// One `EKEvent` behind the store; never leaves `CalendarStore` (it is not `Sendable`).
nonisolated private final class EventKitRecord: CalendarEventRecord {
    private let event: EKEvent

    init(_ event: EKEvent) {
        self.event = event
    }

    var fields: EventKitEventFields {
        EventKitEventFields(
            itemID: event.calendarItemIdentifier, externalID: event.calendarItemExternalIdentifier,
            calendarID: event.calendar?.calendarIdentifier ?? "", title: event.title ?? "", start: event.startDate,
            end: event.endDate, isAllDay: event.isAllDay, timeZone: event.timeZone,
            occurrenceDate: event.occurrenceDate, isDetached: event.isDetached,
            hasRecurrenceRules: event.hasRecurrenceRules,
            recurrence: event.hasRecurrenceRules ? Self.recurrence(event.recurrenceRules ?? []) : nil,
            location: event.location, url: event.url, hasNotes: event.hasNotes, hasAttendees: event.hasAttendees,
            hasAlarms: event.hasAlarms, availability: Self.availability(event.availability),
            status: Self.status(event.status))
    }

    func participantSummary() -> EventKitParticipantSummary {
        let organizerIsSomeoneElse = event.organizer.map { !$0.isCurrentUser } ?? false
        let currentUserStatus = event.attendees?.first(where: \.isCurrentUser).map {
            Self.replyStatus($0.participantStatus)
        }
        return EventKitParticipantSummary(
            organizerIsSomeoneElse: organizerIsSomeoneElse, currentUserStatus: currentUserStatus)
    }

    func participants() -> EventKitParticipants {
        EventKitParticipants(
            organizer: event.organizer.map(Self.participant), attendees: (event.attendees ?? []).map(Self.participant))
    }

    func notes() -> String? {
        event.notes
    }

    func alarms() -> [CalendarAlert] {
        (event.alarms ?? []).map { alarm in
            if alarm.type == .procedure { return .unsupported }
            if let date = alarm.absoluteDate { return .absolute(date) }
            return .relative(alarm.relativeOffset)
        }
    }

    func refresh() -> Bool {
        event.refresh()
    }

    private static func participant(_ participant: EKParticipant) -> EventKitParticipantFields {
        let isCurrentUser = participant.isCurrentUser
        return EventKitParticipantFields(
            name: isCurrentUser ? nil : participant.name, url: isCurrentUser ? nil : participant.url,
            isCurrentUser: isCurrentUser)
    }

    private static func replyStatus(_ status: EKParticipantStatus) -> EventKitParticipantSummary.Status {
        switch status {
        case .unknown: return .unknown
        case .pending: return .pending
        case .accepted: return .accepted
        case .declined: return .declined
        case .tentative: return .tentative
        case .delegated: return .delegated
        case .completed: return .completed
        case .inProcess: return .inProcess
        @unknown default: return .unknown
        }
    }

    private static func availability(_ value: EKEventAvailability) -> CalendarAvailability {
        switch value {
        case .busy: return .busy
        case .free: return .free
        case .tentative: return .tentative
        case .unavailable: return .unavailable
        case .notSupported: return .notSupported
        @unknown default: return .notSupported
        }
    }

    private static func status(_ value: EKEventStatus) -> CalendarEventStatus {
        switch value {
        case .none: return .none
        case .confirmed: return .confirmed
        case .tentative: return .tentative
        case .canceled: return .canceled
        @unknown default: return .none
        }
    }

    /// One rule as plain values; more than one rule is `custom` (the summary cannot say it in one line).
    private static func recurrence(_ rules: [EKRecurrenceRule]) -> CalendarRecurrence {
        guard rules.count == 1, let rule = rules.first else { return .custom }
        let frequency: RecurrenceRuleValue.Frequency
        switch rule.frequency {
        case .daily: frequency = .daily
        case .weekly: frequency = .weekly
        case .monthly: frequency = .monthly
        case .yearly: frequency = .yearly
        @unknown default: return .custom
        }
        var end: RecurrenceRuleValue.End?
        if let recurrenceEnd = rule.recurrenceEnd {
            if let date = recurrenceEnd.endDate {
                end = .date(date)
            } else {
                end = .count(recurrenceEnd.occurrenceCount)
            }
        }
        return .rule(
            RecurrenceRuleValue(
                frequency, interval: rule.interval,
                days: (rule.daysOfTheWeek ?? []).map {
                    RecurrenceRuleValue.Day($0.dayOfTheWeek.rawValue, week: $0.weekNumber)
                },
                daysOfMonth: (rule.daysOfTheMonth ?? []).map(\.intValue),
                monthsOfYear: (rule.monthsOfTheYear ?? []).map(\.intValue),
                setPositions: (rule.setPositions ?? []).map(\.intValue), end: end))
    }
}
