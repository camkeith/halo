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
            color: CalendarColor(light: rgba(color, .aqua), dark: rgba(color, .darkAqua)),
            supportedAvailabilities: supportedAvailabilities(calendar.supportedEventAvailabilities))
    }

    private static func supportedAvailabilities(_ mask: EKCalendarEventAvailabilityMask) -> [CalendarAvailability] {
        let values: [(EKCalendarEventAvailabilityMask, CalendarAvailability)] = [
            (.busy, .busy), (.free, .free), (.tentative, .tentative), (.unavailable, .unavailable),
        ]
        return values.compactMap { mask.contains($0.0) ? $0.1 : nil }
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

/// The writes (add-calendar-editing D7). Only records this backend made are saved: saving an event of another store
/// raises an Objective-C exception that Swift cannot catch.
extension EventKitBackend: CalendarWriteBackend {
    func defaultCalendarID() -> String? {
        store.defaultCalendarForNewEvents?.calendarIdentifier
    }

    func create(_ draft: CalendarEventDraft) throws(CalendarWriteError) -> any CalendarEventRecord {
        let event = EKEvent(eventStore: store)
        // A new event takes only the alerts the editor showed (design L3).
        var fields: Set<CalendarEventChange.Field> = [.calendar, .title, .time, .location, .url, .notes, .alerts]
        fields.insert(.availability)
        if draft.recurrence != nil { fields.insert(.recurrence) }
        do {
            event.alarms = nil
            try write(fields, of: draft, to: event)
            try save(event, span: .this)
        } catch {
            event.rollback()
            throw error
        }
        return EventKitRecord(event)
    }

    func apply(_ change: CalendarEventChange, to record: any CalendarEventRecord, span: CalendarSpan)
        throws(CalendarWriteError)
    {
        guard let event = (record as? EventKitRecord)?.event else { throw .unsupported }
        do {
            try write(change.changedFields, of: change.to, to: event)
            try save(event, span: span)
        } catch {
            event.rollback()
            throw error
        }
    }

    func remove(_ record: any CalendarEventRecord, span: CalendarSpan) throws(CalendarWriteError) {
        guard let event = (record as? EventKitRecord)?.event else { throw .unsupported }
        do {
            try store.remove(event, span: Self.span(span), commit: true)
        } catch {
            guard let mapped = Self.writeError(error) else { return }
            event.rollback()
            throw mapped
        }
    }

    /// One `EKError` as Halo's write error; nil when EventKit returned false with no error, which means there was
    /// nothing to save or remove. An unknown code is `.refused`. The message is dropped: it can name the event.
    static func writeError(_ error: any Error) -> CalendarWriteError? {
        let error = error as NSError
        if error.domain == "Foundation._GenericObjCError" { return nil }
        guard error.domain == EKErrorDomain else { return .refused(code: error.code) }
        switch EKError.Code(rawValue: error.code) {
        case .eventStoreNotAuthorized:
            return .accessLost
        case .eventNotMutable, .calendarReadOnly, .calendarIsImmutable, .calendarDoesNotAllowEvents,
            .sourceDoesNotAllowEvents, .invitesCannotBeMoved, .calendarSourceCannotBeModified:
            return .readOnly
        case .noStartDate, .noEndDate, .datesInverted, .startDateTooFarInFuture:
            return .invalidDates
        default:
            return .refused(code: error.code)
        }
    }

    private static func span(_ span: CalendarSpan) -> EKSpan {
        switch span {
        case .this: .thisEvent
        case .future: .futureEvents
        }
    }

    private func save(_ event: EKEvent, span: CalendarSpan) throws(CalendarWriteError) {
        do {
            try store.save(event, span: Self.span(span), commit: true)
        } catch {
            if let mapped = Self.writeError(error) { throw mapped }
        }
    }

    /// Sets only `changed`, so a value Halo does not show keeps what it had.
    private func write(_ changed: Set<CalendarEventChange.Field>, of draft: CalendarEventDraft, to event: EKEvent)
        throws(CalendarWriteError)
    {
        if changed.contains(.calendar) {
            guard let calendar = store.calendar(withIdentifier: draft.calendarID) else { throw .readOnly }
            event.calendar = calendar
        }
        if changed.contains(.title) { event.title = draft.title }
        if changed.contains(.time) {
            event.isAllDay = draft.isAllDay
            event.timeZone = draft.isAllDay ? nil : draft.timeZone
            event.startDate = draft.start
            event.endDate = draft.end
        }
        if changed.contains(.location) { event.location = draft.location }
        if changed.contains(.url) { event.url = draft.url }
        if changed.contains(.notes) { event.notes = draft.notes }
        if changed.contains(.alerts) { Self.setAlerts(draft.alerts, on: event) }
        if changed.contains(.availability), let value = Self.availability(draft.availability, in: event.calendar) {
            event.availability = value
        }
        if changed.contains(.recurrence) {
            let rule: EKRecurrenceRule?
            switch draft.recurrence {
            case nil: rule = nil
            case .rule(let value): rule = Self.rule(value)
            case .custom: throw .unsupported
            }
            for old in event.recurrenceRules ?? [] { event.removeRecurrenceRule(old) }
            if let rule { event.addRecurrenceRule(rule) }
        }
    }

    /// Removes the alarms no longer wanted and adds the new ones. An alarm Halo cannot describe is never touched.
    private static func setAlerts(_ alerts: [CalendarAlert], on event: EKEvent) {
        var wanted = alerts.filter { $0 != .unsupported }
        for alarm in event.alarms ?? [] {
            let current = EventKitRecord.alert(alarm)
            guard current != .unsupported else { continue }
            if let index = wanted.firstIndex(of: current) {
                wanted.remove(at: index)
            } else {
                event.removeAlarm(alarm)
            }
        }
        for alert in wanted {
            switch alert {
            case .relative(let offset): event.addAlarm(EKAlarm(relativeOffset: offset))
            case .absolute(let date): event.addAlarm(EKAlarm(absoluteDate: date))
            case .unsupported: break
            }
        }
    }

    /// nil when the calendar does not take this value, so it is not written.
    private static func availability(_ value: CalendarAvailability, in calendar: EKCalendar?) -> EKEventAvailability? {
        let supported = calendar?.supportedEventAvailabilities ?? []
        switch value {
        case .busy: return supported.contains(.busy) ? .busy : nil
        case .free: return supported.contains(.free) ? .free : nil
        case .tentative: return supported.contains(.tentative) ? .tentative : nil
        case .unavailable: return supported.contains(.unavailable) ? .unavailable : nil
        case .notSupported: return nil
        }
    }

    private static func rule(_ value: RecurrenceRuleValue) -> EKRecurrenceRule {
        let frequency: EKRecurrenceFrequency =
            switch value.frequency {
            case .daily: .daily
            case .weekly: .weekly
            case .monthly: .monthly
            case .yearly: .yearly
            }
        let end: EKRecurrenceEnd? =
            switch value.end {
            case nil: nil
            case .date(let date): EKRecurrenceEnd(end: date)
            case .count(let count): EKRecurrenceEnd(occurrenceCount: count)
            }
        let days = value.days.compactMap { day -> EKRecurrenceDayOfWeek? in
            EKWeekday(rawValue: day.weekday).map { EKRecurrenceDayOfWeek($0, weekNumber: day.week) }
        }
        func numbers(_ values: [Int]) -> [NSNumber]? { values.isEmpty ? nil : values.map { NSNumber(value: $0) } }
        return EKRecurrenceRule(
            recurrenceWith: frequency, interval: max(1, value.interval), daysOfTheWeek: days.isEmpty ? nil : days,
            daysOfTheMonth: numbers(value.daysOfMonth), monthsOfTheYear: numbers(value.monthsOfYear),
            weeksOfTheYear: nil, daysOfTheYear: nil, setPositions: numbers(value.setPositions), end: end)
    }
}

#if DEBUG
    /// The check of EventKit itself (add-calendar-editing 1.1). It runs only when exactly one writable calendar is
    /// named "Halo Sync Test", writes only there, removes what it made and reports codes, counts and booleans.
    extension EventKitBackend {
        static let probeCalendarTitle = "Halo Sync Test"

        func writeProbe(now: Date = Date()) -> [String: String] {
            let matches = store.calendars(for: .event).filter {
                $0.title == Self.probeCalendarTitle && $0.allowsContentModifications
            }
            guard matches.count == 1, let target = matches.first else {
                return ["refused": "writableCalendarsNamedHaloSyncTest=\(matches.count)"]
            }
            var report: [String: String] = [:]
            var made: [EKEvent] = []
            let calendar = Calendar.current
            let tomorrow = calendar.date(byAdding: .day, value: 1, to: calendar.startOfDay(for: now)) ?? now
            func day(_ offset: Int, hour: Int = 0) -> Date {
                let date = calendar.date(byAdding: .day, value: offset, to: tomorrow) ?? tomorrow
                return calendar.date(byAdding: .hour, value: hour, to: date) ?? date
            }
            func make(_ start: Date, _ end: Date, allDay: Bool = false, daily: Int? = nil) throws -> EKEvent {
                let event = EKEvent(eventStore: store)
                event.calendar = target
                event.title = "Halo probe"
                event.isAllDay = allDay
                event.startDate = start
                event.endDate = end
                if let daily {
                    event.addRecurrenceRule(
                        EKRecurrenceRule(
                            recurrenceWith: .daily, interval: 1, end: EKRecurrenceEnd(occurrenceCount: daily)))
                }
                try store.save(event, span: .thisEvent, commit: true)
                made.append(event)
                return event
            }
            /// The occurrences of one series, oldest first.
            func series(_ externalID: String?, from: Int) -> [EKEvent] {
                let predicate = store.predicateForEvents(withStart: day(from), end: day(from + 12), calendars: [target])
                return store.events(matching: predicate)
                    .filter { $0.calendarItemExternalIdentifier == externalID }
                    .sorted { $0.startDate < $1.startDate }
            }
            do {
                // (a) Where EventKit puts the end of an all-day event, in seconds after its start.
                for days in [1, 2] {
                    let event = try make(day(days * 2), day(days * 3), allDay: true)
                    _ = event.refresh()
                    report["a.allDay\(days).endAfterStartSeconds"] =
                        "\(Int(event.endDate.timeIntervalSince(event.startDate)))"
                }
                // (e) and (b): a new event's alerts, then a move.
                let single = try make(day(1, hour: 9), day(1, hour: 10))
                report["e.defaultAlerts"] = "\(single.alarms?.count ?? 0)"
                let (itemID, occurrence) = (single.calendarItemIdentifier, single.occurrenceDate)
                single.startDate = day(1, hour: 11)
                single.endDate = day(1, hour: 12)
                try store.save(single, span: .thisEvent, commit: true)
                report["b.sameItemID"] = "\(single.calendarItemIdentifier == itemID)"
                report["b.sameOccurrenceDate"] = "\(single.occurrenceDate == occurrence)"
                // (d) Rollback of an unsaved change.
                single.title = "Halo probe changed"
                single.rollback()
                report["d.rollbackRestores"] = "\(single.title == "Halo probe")"
                // (g) and (c): a changed occurrence, then spans.
                let first = try make(day(20, hour: 9), day(20, hour: 10), daily: 6)
                let externalID = first.calendarItemExternalIdentifier
                let seriesID = first.calendarItemIdentifier
                var events = series(externalID, from: 20)
                report["c.occurrences"] = "\(events.count)"
                if events.count >= 4 {
                    let second = events[1]
                    second.title = "Halo probe exception"
                    try store.save(second, span: .thisEvent, commit: true)
                    report["g.sameItemID"] = "\(second.calendarItemIdentifier == seriesID)"
                    report["g.sameExternalID"] = "\(second.calendarItemExternalIdentifier == externalID)"
                    let head = series(externalID, from: 20)[0]
                    head.location = "Halo probe"
                    try store.save(head, span: .futureEvents, commit: true)
                    head.location = nil
                    try store.save(head, span: .futureEvents, commit: true)
                    events = series(externalID, from: 20)
                    report["c.exceptionSurvivesSeriesSaveAndInverse"] =
                        "\(events.count > 1 && events[1].title == "Halo probe exception")"
                    if events.count >= 4 {
                        let fourth = events[3]
                        fourth.location = "Halo probe split"
                        try store.save(fourth, span: .futureEvents, commit: true)
                        made.append(fourth)
                        report["c.splitKeepsItemID"] = "\(fourth.calendarItemIdentifier == seriesID)"
                        report["c.splitKeepsExternalID"] = "\(fourth.calendarItemExternalIdentifier == externalID)"
                    }
                }
                // (f) needs a second throwaway calendar, which this probe never writes to.
                report["f.calendarMoveChangesIdentifier"] = "notTested"
            } catch {
                report["error"] = "\((error as NSError).code)"
            }
            // (h) Halo's own create, change and Undo. A field EventKit reads back differently from what was saved
            // would make the compare before Undo refuse with "changed in another app" (D7).
            for (name, draft) in probeDrafts(calendarID: target.calendarIdentifier, day: day) {
                do {
                    let record = try create(draft)
                    if let event = (record as? EventKitRecord)?.event { made.append(event) }
                    let saved = readBack(record)
                    report["h.\(name).readsBackDifferently"] = Self.differing(draft, saved)
                    var moved = saved
                    moved.title = "Halo probe changed"
                    moved.start = calendar.date(byAdding: .day, value: 1, to: saved.start) ?? saved.start
                    moved.end = calendar.date(byAdding: .day, value: 1, to: saved.end) ?? saved.end
                    let change = CalendarEventChange(from: saved, to: moved)
                    let span: CalendarSpan = draft.recurrence == nil ? .this : .future
                    try apply(change, to: record, span: span)
                    report["h.\(name).changeReadsBackDifferently"] = Self.differing(moved, readBack(record))
                    try apply(change.inverse, to: record, span: span)
                    report["h.\(name).undoLeavesDifferent"] = Self.differing(saved, readBack(record))
                } catch {
                    report["h.\(name).error"] = error.reason.rawValue
                }
            }
            var removeFailures = 0
            for event in made.reversed() where event.refresh() {
                do {
                    try store.remove(event, span: .futureEvents, commit: true)
                } catch {
                    removeFailures += 1
                }
            }
            report["cleanup.removeFailures"] = "\(removeFailures)"
            return report
        }

        /// One draft of each kind the editor makes, with dates as they are stored.
        private func probeDrafts(calendarID: String, day: (Int, Int) -> Date) -> [(String, CalendarEventDraft)] {
            func draft(_ start: Date, _ end: Date, allDay: Bool = false, zone: TimeZone? = nil) -> CalendarEventDraft {
                CalendarEventDraft(
                    title: "Halo probe", calendarID: calendarID, start: start, end: end, isAllDay: allDay,
                    timeZone: zone, location: "Halo probe", url: URL(string: "https://example.com/halo"),
                    notes: "Halo probe", alerts: [.relative(allDay ? -54_000 : -900)])
            }
            var weekly = draft(day(48, 9), day(48, 10), zone: .current)
            weekly.recurrence = CalendarRepeatChoice.weekly.recurrence(end: .afterCount(3))
            return [
                ("timed", draft(day(40, 9), day(40, 10), zone: .current)),
                ("floating", draft(day(41, 9), day(41, 10))),
                ("allDay", draft(day(42, 0), day(43, 0), allDay: true)),
                ("twoDays", draft(day(44, 0), day(46, 0), allDay: true)),
                ("weekly", weekly),
            ]
        }

        private func readBack(_ record: any CalendarEventRecord) -> CalendarEventDraft {
            _ = record.refresh()
            let now = CalendarEventMapper.occurrence(
                record.fields, calendar: nil, participants: nil, notes: nil, fetchZone: .current)
            let detail = CalendarEventMapper.detail(
                key: now.key, participants: nil, notes: record.notes(), alarms: record.alarms())
            return CalendarEventDraft(occurrence: now, detail: detail)
        }

        /// Field names only, never a value.
        private static func differing(_ from: CalendarEventDraft, _ to: CalendarEventDraft) -> String {
            let fields = CalendarEventChange(from: from, to: to).changedFields.map(\.rawValue).sorted()
            return fields.isEmpty ? "none" : fields.joined(separator: ",")
        }
    }
#endif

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
    fileprivate let event: EKEvent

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
        (event.alarms ?? []).map(Self.alert)
    }

    fileprivate static func alert(_ alarm: EKAlarm) -> CalendarAlert {
        if alarm.type == .procedure { return .unsupported }
        if let date = alarm.absoluteDate { return .absolute(date) }
        return .relative(alarm.relativeOffset)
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
