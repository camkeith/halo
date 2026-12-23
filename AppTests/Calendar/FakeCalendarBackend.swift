import Foundation
import HaloCore
import Synchronization

@testable import Halo

/// One calendar database shared by fake stores, as every `EKEventStore` in a process shares the Mac's calendar: a grant
/// or a change made through one fake shows in the others (add-calendar-views CD 7.2). Never the real calendar.
final class FakeCalendarDatabase: Sendable {
    struct Event: Sendable {
        var fields: EventKitEventFields
        var participants = EventKitParticipants(organizer: nil, attendees: [])
        var currentUserStatus: EventKitParticipantSummary.Status?
        var notes: String?
        var alarms: [CalendarAlert] = []
    }

    struct State {
        var authorization: CalendarAccessState = .fullAccess
        /// What a full-access request leaves the authorization at.
        var grant: CalendarAccessState = .fullAccess
        var calendars: [EventKitCalendarFields] = []
        var events: [Event] = []
        /// EventKit's default calendar for new events.
        var defaultCalendarID: String?
    }

    let state = Mutex(State())

    init(calendars: [EventKitCalendarFields] = [FakeCalendar.work], authorization: CalendarAccessState = .fullAccess) {
        state.withLock {
            $0.calendars = calendars
            $0.authorization = authorization
        }
    }

    func add(_ events: Event...) {
        add(events)
    }

    func add(_ events: [Event]) {
        state.withLock { $0.events.append(contentsOf: events) }
    }

    func remove(itemID: String) {
        state.withLock { $0.events.removeAll { $0.fields.itemID == itemID } }
    }

    /// Changes every stored occurrence of `itemID`.
    func update(itemID: String, _ body: (inout Event) -> Void) {
        state.withLock { state in
            for index in state.events.indices where state.events[index].fields.itemID == itemID {
                body(&state.events[index])
            }
        }
    }

    func setAuthorization(_ value: CalendarAccessState) {
        state.withLock { $0.authorization = value }
    }
}

/// The test double for `EventKitBackend` (CD 7.2): posts changes, deletes or moves events under an open popover, flips
/// authorization, returns read-only calendars, invitations, floating, all-day, multi-day and detached events, fails
/// fetches and adds a configurable fetch delay. It counts every read and the queue each ran on.
final class FakeCalendarBackend: CalendarGraphBackend, Sendable {
    struct Counters {
        /// `events(in:calendarIDs:)` calls, with their intervals and calendar filters.
        var fetches: [(interval: DateInterval, calendarIDs: [String]?)] = []
        var authorizationReads = 0
        var graphScopes: [CalendarGraphScope] = []
        var graphIdentityReads = 0
        var graphInvitationReads = 0
        var afterGraphInvitation: (@Sendable () -> Void)?
        var identifierReads = 0
        var calendarReads = 0
        var attendeeReads = 0
        var participantSummaryReads = 0
        var noteReads = 0
        var alarmReads = 0
        var resets = 0
        var sourceRefreshes = 0
        var accessRequests = 0
        /// The dispatch queue label of every read.
        var readQueues: [String] = []
        var mainThreadReads = 0
        var failFetches = false
        var fetchDelay: Duration = .zero
        var beforeNextEventSnapshot: (@Sendable () -> Void)?
        var afterNextEventSnapshot: (@Sendable () -> Void)?
        var afterNextIdentifierSnapshot: (@Sendable () -> Void)?
        var afterNextParticipantSnapshot: (@Sendable () -> Void)?
        var omitItemFromNextFetch: String?
        var refreshReads = 0
        /// One entry per write that reached the backend.
        var writes: [String] = []
        var rollbacks = 0
        /// The next write throws this and changes nothing.
        var failNextWrite: CalendarWriteError?
    }

    let database: FakeCalendarDatabase
    let counters = Mutex(Counters())
    let observers = FakeObservers()

    init(database: FakeCalendarDatabase = FakeCalendarDatabase()) {
        self.database = database
    }

    var fetchCount: Int { counters.withLock { $0.fetches.count } }

    func authorizationStatus() -> CalendarAccessState {
        counters.withLock { $0.authorizationReads += 1 }
        return database.state.withLock { $0.authorization }
    }

    func requestFullAccess() async throws -> Bool {
        counters.withLock { $0.accessRequests += 1 }
        return database.state.withLock { state in
            if state.authorization == .notDetermined { state.authorization = state.grant }
            return state.authorization == .fullAccess
        }
    }

    func calendars() -> [EventKitCalendarFields] {
        noteRead { $0.calendarReads += 1 }
        return database.state.withLock { $0.calendars }
    }

    func events(in interval: DateInterval, calendarIDs: [String]?) throws -> [any CalendarEventRecord] {
        let (fail, delay, beforeSnapshot, afterSnapshot, omittedItem) = counters.withLock { counters in
            counters.fetches.append((interval, calendarIDs))
            let beforeSnapshot = counters.beforeNextEventSnapshot
            counters.beforeNextEventSnapshot = nil
            let hook = counters.afterNextEventSnapshot
            counters.afterNextEventSnapshot = nil
            let omittedItem = counters.omitItemFromNextFetch
            counters.omitItemFromNextFetch = nil
            return (counters.failFetches, counters.fetchDelay, beforeSnapshot, hook, omittedItem)
        }
        noteRead { _ in }
        if delay > .zero { Thread.sleep(forTimeInterval: Double(delay.milliseconds) / 1000) }
        if fail { throw CalendarFetchFailed() }
        beforeSnapshot?()
        let events = database.state.withLock { $0.events }
        afterSnapshot?()
        return
            events
            .filter { event in
                event.fields.itemID != omittedItem && (calendarIDs?.contains(event.fields.calendarID) ?? true)
                    && Self.overlaps(event.fields, interval)
            }
            .sorted { $0.fields.start < $1.fields.start }
            .map { FakeEventRecord(backend: self, fields: $0.fields) }
    }

    func graphRecords(in interval: DateInterval, scope: CalendarGraphScope, check: () throws -> Void) throws
        -> [any CalendarGraphRecord]
    {
        noteRead { $0.calendarReads += 1 }
        let matches = database.state.withLock {
            $0.calendars.filter { $0.id == scope.calendarID && $0.sourceID == scope.sourceID }
        }
        guard matches.count == 1 else { throw CalendarFetchFailed() }
        try check()
        noteRead { $0.graphScopes.append(scope) }
        let events = database.state.withLock {
            $0.events.filter { $0.fields.calendarID == scope.calendarID && Self.overlaps($0.fields, interval) }
        }
        guard events.count <= CalendarStore.graphRecordLimit else { throw CalendarGraphPageTooLarge() }
        return events.map { FakeGraphRecord(backend: self, event: $0) }
    }

    func event(withIdentifier itemID: String) -> (any CalendarEventRecord)? {
        noteRead { $0.identifierReads += 1 }
        let first = database.state.withLock { state in
            state.events.filter { $0.fields.itemID == itemID }.min { $0.fields.start < $1.fields.start }
        }
        let hook = counters.withLock { counters in
            let hook = counters.afterNextIdentifierSnapshot
            counters.afterNextIdentifierSnapshot = nil
            return hook
        }
        hook?()
        return first.map { FakeEventRecord(backend: self, fields: $0.fields) }
    }

    func refreshSourcesIfNecessary() {
        counters.withLock { $0.sourceRefreshes += 1 }
    }

    func reset() {
        counters.withLock { $0.resets += 1 }
    }

    @MainActor func observeChanges(_ onChange: @escaping @MainActor () -> Void) -> any CalendarChangeObservation {
        observers.add(onChange)
    }

    /// Posts the change message to every observer, as EventKit does after any change.
    @MainActor func postChange() {
        observers.post()
    }

    /// Records the queue and thread of one read.
    fileprivate func noteRead(_ body: (inout Counters) -> Void) {
        let label = String(cString: __dispatch_queue_get_label(nil))
        let main = Thread.isMainThread
        counters.withLock { counters in
            body(&counters)
            counters.readQueues.append(label)
            if main { counters.mainThreadReads += 1 }
        }
    }

    fileprivate func stored(_ itemID: String, occurrenceDate: Date?) -> FakeCalendarDatabase.Event? {
        database.state.withLock { state in
            state.events.first { $0.fields.itemID == itemID && $0.fields.occurrenceDate == occurrenceDate }
                ?? state.events.first { $0.fields.itemID == itemID }
        }
    }

    static func overlaps(_ fields: EventKitEventFields, _ interval: DateInterval) -> Bool {
        if fields.end <= fields.start { return fields.start >= interval.start && fields.start < interval.end }
        return fields.start < interval.end && fields.end > interval.start
    }
}

/// The change observers registered on the main actor.
@MainActor final class FakeObservers {
    private var handlers: [UUID: @MainActor () -> Void] = [:]

    nonisolated init() {}

    var count: Int { handlers.count }

    func add(_ handler: @escaping @MainActor () -> Void) -> any CalendarChangeObservation {
        let id = UUID()
        handlers[id] = handler
        return Token { [weak self] in self?.handlers[id] = nil }
    }

    func post() {
        for handler in handlers.values { handler() }
    }

    final class Token: CalendarChangeObservation {
        private var remove: (() -> Void)?

        init(_ remove: @escaping () -> Void) {
            self.remove = remove
        }

        func cancel() {
            remove?()
            remove = nil
        }
    }
}

/// The writes, with EventKit's spans: `.future` changes this occurrence and every later one, splitting the series
/// into a new item when earlier ones stay.
extension FakeCalendarBackend: CalendarWriteBackend {
    var writes: [String] { counters.withLock { $0.writes } }

    private func begin(_ name: String) throws(CalendarWriteError) {
        noteRead { _ in }
        let failure = counters.withLock { counters in
            let failure = counters.failNextWrite
            counters.failNextWrite = nil
            if failure == nil { counters.writes.append(name) } else { counters.rollbacks += 1 }
            return failure
        }
        if let failure { throw failure }
    }

    func defaultCalendarID() -> String? {
        database.state.withLock { $0.defaultCalendarID }
    }

    func create(_ draft: CalendarEventDraft) throws(CalendarWriteError) -> any CalendarEventRecord {
        try begin("create")
        let itemID = "new-\(writes.count)"
        let alarms = Self.alarms([], setTo: draft.alerts)
        var fields = FakeCalendar.fields(
            itemID, calendar: draft.calendarID, title: draft.title, start: draft.start, end: draft.end,
            allDay: draft.isAllDay, timeZone: draft.timeZone, location: draft.location, url: draft.url,
            hasNotes: draft.notes != nil, hasAlarms: !alarms.isEmpty)
        fields.recurrence = draft.recurrence
        fields.hasRecurrenceRules = draft.recurrence != nil
        if draft.recurrence != nil { fields.occurrenceDate = draft.start }
        // One stored occurrence for each day of "daily, after N times"; any other repeat has its first one only.
        var days = 1
        if case .rule(let rule)? = draft.recurrence, rule.frequency == .daily, case .count(let count)? = rule.end {
            days = count
        }
        for day in 0..<days {
            var occurrence = fields
            func moved(_ date: Date) -> Date { Calendar.current.date(byAdding: .day, value: day, to: date) ?? date }
            occurrence.start = moved(fields.start)
            occurrence.end = moved(fields.end)
            occurrence.occurrenceDate = fields.occurrenceDate.map(moved)
            database.add(FakeCalendar.event(occurrence, notes: draft.notes, alarms: alarms))
        }
        return FakeEventRecord(backend: self, fields: fields)
    }

    /// The earlier part of a series that was split, or lost its later events, now ends before them.
    private static func end(_ event: inout FakeCalendarDatabase.Event, before date: Date?) {
        guard let date, case .rule(var rule)? = event.fields.recurrence else { return }
        rule.end = .date(date.addingTimeInterval(-1))
        event.fields.recurrence = .rule(rule)
    }

    func apply(_ change: CalendarEventChange, to record: any CalendarEventRecord, span: CalendarSpan)
        throws(CalendarWriteError)
    {
        try begin("apply \(span.rawValue) \(change.changedFields.map(\.rawValue).sorted().joined(separator: ","))")
        let target = record.fields
        let to = change.to
        let shift = to.start.timeIntervalSince(change.from.start)
        let length = to.end.timeIntervalSince(to.start)
        database.state.withLock { state in
            let same = state.events.indices.filter { state.events[$0].fields.itemID == target.itemID }
            let chosen = same.filter { index in
                let date = state.events[index].fields.occurrenceDate
                return span == .this
                    ? date == target.occurrenceDate
                    : (date ?? .distantPast) >= (target.occurrenceDate ?? .distantPast)
            }
            let split = span == .future && chosen.count < same.count
            if split {
                for index in same where !chosen.contains(index) {
                    Self.end(&state.events[index], before: target.occurrenceDate)
                }
            }
            for index in chosen {
                var event = state.events[index]
                for field in change.changedFields {
                    switch field {
                    case .title: event.fields.title = to.title
                    case .calendar: event.fields.calendarID = to.calendarID
                    case .time:
                        event.fields.start = event.fields.start.addingTimeInterval(shift)
                        event.fields.end = event.fields.start.addingTimeInterval(length)
                        event.fields.isAllDay = to.isAllDay
                        event.fields.timeZone = to.timeZone
                    case .location: event.fields.location = to.location
                    case .url: event.fields.url = to.url
                    case .notes:
                        event.notes = to.notes
                        event.fields.hasNotes = to.notes != nil
                    case .alerts:
                        event.alarms = Self.alarms(event.alarms, setTo: to.alerts)
                        event.fields.hasAlarms = !event.alarms.isEmpty
                    case .availability: event.fields.availability = to.availability
                    case .recurrence:
                        event.fields.recurrence = to.recurrence
                        event.fields.hasRecurrenceRules = to.recurrence != nil
                        event.fields.occurrenceDate = to.recurrence == nil ? nil : event.fields.start
                    }
                }
                if split { event.fields.itemID = target.itemID + "-split" }
                if span == .this, event.fields.hasRecurrenceRules, !change.changedFields.contains(.recurrence) {
                    event.fields.isDetached = true
                }
                state.events[index] = event
            }
        }
        if let fake = record as? FakeEventRecord {
            let split = fake.fields.itemID + "-split"
            let isSplit =
                span == .future && stored(split, occurrenceDate: fake.fields.occurrenceDate)?.fields.itemID == split
            fake.reload(itemID: isSplit ? split : fake.fields.itemID, occurrenceDate: fake.fields.occurrenceDate)
        }
    }

    /// As `EventKitBackend.setAlerts`: an alarm no longer wanted goes, a new one is added at the end, and one Halo
    /// cannot describe is neither removed nor made.
    private static func alarms(_ present: [CalendarAlert], setTo alerts: [CalendarAlert]) -> [CalendarAlert] {
        var added = alerts.filter { $0 != .unsupported }
        let kept = present.filter { alarm in
            if alarm == .unsupported { return true }
            guard let index = added.firstIndex(of: alarm) else { return false }
            added.remove(at: index)
            return true
        }
        return kept + added
    }

    func remove(_ record: any CalendarEventRecord, span: CalendarSpan) throws(CalendarWriteError) {
        try begin("remove \(span.rawValue)")
        let target = record.fields
        database.state.withLock { state in
            state.events.removeAll { event in
                guard event.fields.itemID == target.itemID else { return false }
                return span == .this
                    ? event.fields.occurrenceDate == target.occurrenceDate
                    : (event.fields.occurrenceDate ?? .distantPast) >= (target.occurrenceDate ?? .distantPast)
            }
            guard span == .future else { return }
            for index in state.events.indices where state.events[index].fields.itemID == target.itemID {
                Self.end(&state.events[index], before: target.occurrenceDate)
            }
        }
    }
}

/// Deliberately lacks the general event fields, notes and participant-detail accessors.
private final class FakeGraphRecord: CalendarGraphRecord {
    private let backend: FakeCalendarBackend
    private let event: FakeCalendarDatabase.Event

    init(backend: FakeCalendarBackend, event: FakeCalendarDatabase.Event) {
        self.backend = backend
        self.event = event
    }

    func graphIdentity(in scope: CalendarGraphScope) -> CalendarEventMapper.GraphIdentity? {
        backend.noteRead { $0.graphIdentityReads += 1 }
        let fields = event.fields
        return CalendarEventMapper.graphIdentity(
            scope: scope, itemID: fields.itemID, repeating: fields.hasRecurrenceRules || fields.isDetached,
            original: fields.occurrenceDate)
    }

    func graphInvitation(for identity: CalendarEventMapper.GraphIdentity) -> CalendarGraphInvitation? {
        backend.noteRead { $0.graphInvitationReads += 1 }
        let fields = event.fields
        guard fields.status != .canceled, fields.hasAttendees, event.currentUserStatus != .declined else { return nil }
        let invitation = CalendarEventMapper.graphInvitation(
            identity: identity, title: fields.title, start: fields.start, end: fields.end, timeZone: fields.timeZone,
            names: event.participants.attendees.compactMap { $0.isCurrentUser ? nil : $0.name })
        let hook = backend.counters.withLock { $0.afterGraphInvitation }
        hook?()
        return invitation
    }
}

/// One fetched fake event. Its fields are a snapshot, as an `EKEvent`'s are until `refresh()`.
final class FakeEventRecord: CalendarEventRecord {
    private let backend: FakeCalendarBackend
    private(set) var fields: EventKitEventFields

    init(backend: FakeCalendarBackend, fields: EventKitEventFields) {
        self.backend = backend
        self.fields = fields
    }

    /// An `EKEvent` shows its own saved values.
    func reload(itemID: String, occurrenceDate: Date?) {
        if let event = backend.stored(itemID, occurrenceDate: occurrenceDate) { fields = event.fields }
    }

    func participantSummary() -> EventKitParticipantSummary {
        backend.noteRead { $0.participantSummaryReads += 1 }
        let event = backend.stored(fields.itemID, occurrenceDate: fields.occurrenceDate)
        return EventKitParticipantSummary(
            organizerIsSomeoneElse: event?.participants.organizer.map { !$0.isCurrentUser } ?? false,
            currentUserStatus: event?.currentUserStatus)
    }

    func participants() -> EventKitParticipants {
        backend.noteRead { $0.attendeeReads += 1 }
        let participants = backend.stored(fields.itemID, occurrenceDate: fields.occurrenceDate)?.participants
        let hook = backend.counters.withLock { counters in
            let hook = counters.afterNextParticipantSnapshot
            counters.afterNextParticipantSnapshot = nil
            return hook
        }
        hook?()
        return participants ?? EventKitParticipants(organizer: nil, attendees: [])
    }

    func notes() -> String? {
        backend.noteRead { $0.noteReads += 1 }
        return backend.stored(fields.itemID, occurrenceDate: fields.occurrenceDate)?.notes
    }

    func alarms() -> [CalendarAlert] {
        backend.noteRead { $0.alarmReads += 1 }
        return backend.stored(fields.itemID, occurrenceDate: fields.occurrenceDate)?.alarms ?? []
    }

    /// True while the item exists; the fields then become the stored occurrence on the same day, else the first.
    func refresh() -> Bool {
        backend.noteRead { $0.refreshReads += 1 }
        let calendar = Calendar.current
        let events = backend.database.state.withLock { state in
            state.events.filter { $0.fields.itemID == fields.itemID }
        }
        guard !events.isEmpty else { return false }
        let sameDay = events.first { calendar.isDate($0.fields.start, inSameDayAs: fields.start) }
        fields = (sameDay ?? events.min { $0.fields.start < $1.fields.start }!).fields
        return true
    }
}

/// Calendars and events for the fakes.
enum FakeCalendar {
    static let blue = CalendarColor(
        light: CalendarRGBA(red: 0.1, green: 0.4, blue: 0.9), dark: CalendarRGBA(red: 0.3, green: 0.6, blue: 1))

    static let work = calendar("work", title: "Work")

    static func calendar(
        _ id: String, title: String, type: EventKitCalendarFields.CalendarType = .calDAV,
        sourceID: String = "icloud", isSubscribed: Bool = false, writable: Bool = true, color: CalendarColor = blue
    ) -> EventKitCalendarFields {
        EventKitCalendarFields(
            id: id, title: title, sourceID: sourceID, sourceTitle: "iCloud", sourceType: .calDAV, type: type,
            isSubscribed: isSubscribed, allowsContentModifications: writable, color: color)
    }

    /// A local-time moment on December `day`, 2026 in the Mac's zone.
    static func date(_ day: Int, _ hour: Int = 0, _ minute: Int = 0, month: Int = 12) -> Date {
        Calendar.current.date(from: DateComponents(year: 2026, month: month, day: day, hour: hour, minute: minute))!
    }

    static func fields(
        _ itemID: String, calendar: String = "work", title: String = "Event", start: Date, minutes: Int = 60,
        end: Date? = nil, allDay: Bool = false, timeZone: TimeZone? = .current, occurrenceDate: Date? = nil,
        repeats: Bool = false, detached: Bool = false, externalID: String? = nil, location: String? = nil,
        url: URL? = nil, hasNotes: Bool = false, hasAttendees: Bool = false, hasAlarms: Bool = false
    ) -> EventKitEventFields {
        EventKitEventFields(
            itemID: itemID, externalID: externalID ?? "ext-\(itemID)", calendarID: calendar, title: title,
            start: start, end: end ?? start.addingTimeInterval(Double(minutes) * 60), isAllDay: allDay,
            timeZone: allDay ? nil : timeZone, occurrenceDate: repeats || detached ? (occurrenceDate ?? start) : nil,
            isDetached: detached, hasRecurrenceRules: repeats,
            recurrence: repeats ? .rule(RecurrenceRuleValue(.weekly)) : nil, location: location, url: url,
            hasNotes: hasNotes, hasAttendees: hasAttendees, hasAlarms: hasAlarms, availability: .busy, status: .none)
    }

    static func event(
        _ fields: EventKitEventFields, participants: EventKitParticipants = .init(organizer: nil, attendees: []),
        currentUserStatus: EventKitParticipantSummary.Status? = nil, notes: String? = nil, alarms: [CalendarAlert] = []
    ) -> FakeCalendarDatabase.Event {
        FakeCalendarDatabase.Event(
            fields: fields, participants: participants, currentUserStatus: currentUserStatus, notes: notes,
            alarms: alarms)
    }

    /// A weekly series: one stored occurrence per start, each keyed by its own original date.
    static func weekly(_ itemID: String, title: String = "Standup", starts: [Date], minutes: Int = 30)
        -> [FakeCalendarDatabase.Event]
    {
        starts.map { event(fields(itemID, title: title, start: $0, minutes: minutes, repeats: true)) }
    }

    static func person(_ name: String?, email: String, me: Bool = false) -> EventKitParticipantFields {
        EventKitParticipantFields(name: name, url: URL(string: "mailto:\(email)"), isCurrentUser: me)
    }
}
