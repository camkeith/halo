import Dispatch
import Foundation
import HaloCore
import HaloData

/// A calendar the user hid, matched by identifier, or by its account and title after a full sync changed the
/// identifier (review E12).
nonisolated struct HiddenCalendar: Hashable, Codable, Sendable {
    var id: String
    var sourceID: String
    var title: String

    init(_ calendar: CalendarInfo) {
        id = calendar.id
        sourceID = calendar.sourceID
        title = calendar.title
    }

    func resolvedID(in catalog: some Collection<CalendarInfo>) -> String? {
        if catalog.contains(where: { $0.id == id }) { return id }
        let candidates = catalog.filter { $0.sourceID == sourceID && $0.title == title }
        return candidates.count == 1 ? candidates.first?.id : nil
    }

    static func resolvedIDs(_ hidden: Set<Self>, in catalog: some Collection<CalendarInfo>) -> Set<String> {
        Set(hidden.compactMap { $0.resolvedID(in: catalog) })
    }
}

/// What a write left behind: the occurrence as it now is (nil after a removal) and the number of the last fetch
/// started before it, so any higher fetch read the calendar after the write (add-calendar-editing D8).
nonisolated struct CalendarWriteResult: Sendable, Equatable {
    var occurrence: CalendarOccurrence?
    var generation: Int
    /// What a removal took, notes and alerts included, so Undo can make it again.
    var removed: CalendarEventDraft?
}

/// How much of each event a fetch reads (review E2): `full` for Day, Week and Month; `light` (no participant summary
/// or notes) for Year shading and the search list. Neither reads names.
nonisolated enum CalendarReadDepth: Sendable {
    case full, light
}

/// One fetch's result: the interval it covers, its generation, its occurrences sorted by start, and the calendars as
/// read for it.
nonisolated struct CalendarFetch: Sendable {
    var generation: Int
    var interval: DateInterval
    var occurrences: [CalendarOccurrence]
    var calendars: [CalendarInfo] = []
}

nonisolated struct CalendarGraphPageTooLarge: Error {}
nonisolated struct CalendarFetchFailed: Error {}
nonisolated struct CalendarReadNotAuthorized: Error {
    let check: CalendarAccessCheck
}

/// What an authorization check found: the state, and whether full access changed since the last check (by any path,
/// so a grant through another store counts; review E6), after which the store has already called `reset()`.
nonisolated struct CalendarAccessCheck: Sendable, Equatable {
    var state: CalendarAccessState
    var fullAccessChanged: Bool
}

private nonisolated final class CalendarStoreExecutor: SerialExecutor {
    let queue = DispatchQueue(label: CalendarStore.queueLabel, qos: .utility)

    func enqueue(_ job: UnownedJob) {
        queue.async {
            job.runSynchronously(on: self.asUnownedSerialExecutor())
        }
    }

    func checkIsolated() {
        dispatchPrecondition(condition: .onQueue(queue))
    }
}

/// The calendar's one EventKit owner (add-calendar-views D9). An actor on a serial utility queue, so EventKit's
/// synchronous reads never block the cooperative pool (review E3). Every EventKit object stays inside it: callers get
/// `CalendarOccurrence`, `CalendarInfo` and `CalendarEventDetail` values (E7). Logs carry counts only (D22).
actor CalendarStore {
    nonisolated static let queueLabel = "halo.calendar"

    private let executor = CalendarStoreExecutor()
    nonisolated var queue: DispatchQueue { executor.queue }
    nonisolated var unownedExecutor: UnownedSerialExecutor { executor.asUnownedSerialExecutor() }

    private let backend: any CalendarBackend
    private var calendarsByID: [String: CalendarInfo] = [:]
    private var calendarsStale = true
    private var hadFullAccess: Bool?
    private var generation = 0
    /// The last object each open popover's occurrence resolved to, for `refresh()` (D14).
    private var held: [UUID: any CalendarEventRecord] = [:]

    init(backend: any CalendarBackend) {
        self.backend = backend
    }

    // MARK: Authorization

    /// Reads the authorization status. When full access was gained or lost since the last check, EventKit's caches
    /// are stale (a grant through another store leaves this one empty), so the store resets.
    func checkAccess() -> CalendarAccessCheck {
        let state = backend.authorizationStatus()
        let full = state == .fullAccess
        let changed = hadFullAccess.map { $0 != full } ?? false
        hadFullAccess = full
        if changed {
            backend.reset()
            held.removeAll()
            calendarsByID.removeAll()
            calendarsStale = true
        }
        return CalendarAccessCheck(state: state, fullAccessChanged: changed)
    }

    /// Asks for full access, then checks, which resets after a grant (D11).
    func requestFullAccess() async -> CalendarAccessCheck {
        if hadFullAccess == nil { _ = checkAccess() }
        _ = try? await backend.requestFullAccess()
        return checkAccess()
    }

    /// The change message arrived: every EventKit object read before it is stale (review E14).
    func storeDidChange() {
        calendarsStale = true
    }

    func refreshSourcesIfNecessary() {
        guard hasReadAccess() else { return }
        backend.refreshSourcesIfNecessary()
    }

    /// Registers the change observer on the main actor for every store in the process (`of: nil`, review E1), so the
    /// store object never leaves this actor.
    @MainActor func observeChanges(_ onChange: @escaping @MainActor () -> Void) -> any CalendarChangeObservation {
        backend.observeChanges(onChange)
    }

    // MARK: Reads

    func calendars() -> [CalendarInfo] {
        guard hasReadAccess() else { return [] }
        refreshCalendarsIfStale()
        return hasReadAccess() ? sortedCalendars() : []
    }

    /// The occurrences overlapping `interval` in the calendars not hidden. No EventKit read runs when every calendar
    /// is hidden (eventkit M2). Each fetch takes the next generation.
    func fetch(_ interval: DateInterval, hidden: Set<HiddenCalendar>, depth: CalendarReadDepth) throws
        -> CalendarFetch
    {
        try requireReadAccess()
        generation += 1
        let started = ContinuousClock.now
        // The catalog can change without a notification while Calendar is offscreen. Resolve visibility
        // against a fresh catalog before asking EventKit for any event rows.
        refreshCalendars()
        try requireReadAccess()
        let hiddenIDs = HiddenCalendar.resolvedIDs(hidden, in: calendarsByID.values)
        let shown = calendarsByID.keys.filter { !hiddenIDs.contains($0) }
        var occurrences: [CalendarOccurrence] = []
        if !shown.isEmpty {
            let calendarIDs = hidden.isEmpty ? nil : shown.sorted()
            let fetchZone = TimeZone.current
            guard let records = try? backend.events(in: interval, calendarIDs: calendarIDs) else {
                try requireReadAccess()
                throw CalendarFetchFailed()
            }
            try requireReadAccess()
            occurrences = mapRecords(records, depth: depth, fetchZone: fetchZone)
        }
        try requireReadAccess()
        let elapsed = ContinuousClock.now - started
        let line = CalendarLogLine.fetch(
            events: occurrences.count, milliseconds: elapsed.milliseconds, generation: generation)
        HaloLog.calendar.info("\(line, privacy: .public)")
        return CalendarFetch(
            generation: generation, interval: interval, occurrences: occurrences, calendars: sortedCalendars())
    }

    /// Every occurrence overlapping `interval` in every calendar, fully read: the read meeting capture's
    /// `CalendarLink` becomes a client of in add-calendar-links (D9 contract).
    func occurrences(overlapping interval: DateInterval) -> [CalendarOccurrence] {
        guard hasReadAccess() else { return [] }
        refreshCalendarsIfStale()
        guard hasReadAccess() else { return [] }
        let fetchZone = TimeZone.current
        let records = (try? backend.events(in: interval, calendarIDs: nil)) ?? []
        guard hasReadAccess() else { return [] }
        let occurrences = mapRecords(records, depth: .full, fetchZone: fetchZone)
        return hasReadAccess() ? occurrences : []
    }

    nonisolated static let graphRecordLimit = 512

    func graphPage(using permit: CalendarGraphReadPermit) throws -> [CalendarGraphInvitation] {
        try graphPage(in: permit.interval, scope: permit.scope) { try permit.check() }
    }

    /// The caller freezes the authorized history window and supplies a live grant and recovery check for
    /// this exact scope and interval. Retry a dense page with shorter intervals, never a truncated result.
    func graphPage(
        in interval: DateInterval, scope: CalendarGraphScope, admit: @Sendable () throws -> Void
    ) throws -> [CalendarGraphInvitation] {
        guard scope.isValid, interval.duration > 0, let provider = backend as? any CalendarGraphBackend else {
            throw CalendarFetchFailed()
        }
        guard interval.duration <= 31 * 86_400 else { throw CalendarGraphPageTooLarge() }
        func check() throws {
            try Task.checkCancellation()
            try admit()
            try requireReadAccess()
        }
        try check()
        let records = try provider.graphRecords(in: interval, scope: scope, check: check)
        // Count every identity before eligibility filtering. A canceled duplicate still makes a match ambiguous.
        var candidates: [(CalendarEventMapper.GraphIdentity, any CalendarGraphRecord)] = []
        var seen = Set<CalendarEventMapper.GraphIdentity>()
        var ambiguous = Set<CalendarEventMapper.GraphIdentity>()
        for record in records {
            try check()
            guard let identity = record.graphIdentity(in: scope) else { continue }
            if seen.insert(identity).inserted {
                candidates.append((identity, record))
            } else {
                ambiguous.insert(identity)
            }
        }
        var page: [CalendarGraphInvitation] = []
        for (identity, record) in candidates where !ambiguous.contains(identity) {
            try check()
            if let invitation = record.graphInvitation(for: identity) { page.append(invitation) }
        }
        try check()
        return page
    }

    /// The popover's extra fields for exactly this occurrence, or nil when it no longer resolves to exactly one
    /// (review E1). Calendar views read names only here (L7). The store keeps the object, never the names.
    func detail(for occurrence: CalendarOccurrence, presentation: UUID? = nil, hidden: Set<HiddenCalendar> = [])
        throws(CalendarReadNotAuthorized)
        -> CalendarEventDetail?
    {
        guard !Task.isCancelled else { return nil }
        try requireReadAccess()
        let fetchZone = TimeZone.current
        let match = try? locate(occurrence, fetchZone: fetchZone)
        try requireReadAccess()
        guard !Task.isCancelled, let record = match, try !isHidden(record, by: hidden) else { return nil }
        if let presentation { held[presentation] = record }
        let fields = record.fields
        let detail = CalendarEventMapper.detail(
            key: CalendarEventMapper.key(fields, fetchZone: fetchZone),
            participants: fields.hasAttendees ? record.participants() : nil,
            notes: fields.hasNotes ? record.notes() : nil,
            alarms: fields.hasAlarms ? record.alarms() : [])
        try requireReadAccess()
        return Task.isCancelled ? nil : detail
    }

    /// What an open popover's occurrence is now (D14). Deleted only when it no longer resolves and the last object's
    /// `refresh()` is false (E2); when `refresh()` succeeds the event still exists, so it moved: a whole series moved
    /// changes every `occurrenceDate`, and the occurrence is the one of the same item on the same day (review E4),
    /// else the refreshed object itself.
    func resolve(_ occurrence: CalendarOccurrence, presentation: UUID? = nil, hidden: Set<HiddenCalendar> = [])
        throws(CalendarReadNotAuthorized)
        -> PopoverResolve
    {
        guard !Task.isCancelled else { return .unresolved }
        try requireReadAccess()
        let result = try resolveAuthorizedOccurrence(occurrence, presentation: presentation, hidden: hidden)
        try requireReadAccess()
        return Task.isCancelled ? .unresolved : result
    }

    private func resolveAuthorizedOccurrence(
        _ occurrence: CalendarOccurrence, presentation: UUID?, hidden: Set<HiddenCalendar>
    )
        throws(CalendarReadNotAuthorized) -> PopoverResolve
    {
        let fetchZone = TimeZone.current
        var seriesStarts: [SeriesIdentity: Date?] = [:]
        let match: (any CalendarEventRecord)?
        do {
            match = try locate(occurrence, fetchZone: fetchZone)
        } catch {
            // A failed lookup is not the same as a confirmed absence.
            return .unresolved
        }
        try requireReadAccess()
        if let record = match {
            guard try !isHidden(record, by: hidden) else { return .hidden }
            if let presentation { held[presentation] = record }
            let now = map(record, depth: .full, fetchZone: fetchZone, seriesStarts: &seriesStarts)
            if now.start != occurrence.start || now.end != occurrence.end { return .moved(now) }
            if now.isReadOnly && !occurrence.isReadOnly { return .readOnly(now) }
            return .present(now)
        }
        guard let presentation, let last = held[presentation] else { return .unresolved }
        guard last.refresh() else { return .deleted }
        try requireReadAccess()
        let record = sameDayOccurrence(of: occurrence, fetchZone: fetchZone) ?? last
        // A replacement local ID must pass the unique external-ID lookup above, not just refresh().
        guard record.fields.itemID == occurrence.key.itemID else { return .unresolved }
        guard try !isHidden(record, by: hidden) else { return .hidden }
        held[presentation] = record
        return .moved(map(record, depth: .full, fetchZone: fetchZone, seriesStarts: &seriesStarts))
    }

    private func isHidden(_ record: any CalendarEventRecord, by hidden: Set<HiddenCalendar>)
        throws(CalendarReadNotAuthorized) -> Bool
    {
        guard !hidden.isEmpty else { return false }
        refreshCalendars()
        try requireReadAccess()
        let id = record.fields.calendarID
        guard calendarsByID[id] != nil else { return true }
        return HiddenCalendar.resolvedIDs(hidden, in: calendarsByID.values).contains(id)
    }

    /// This presentation closed: drop its object without affecting a reopened popover for the same key.
    func forget(_ presentation: UUID) {
        held[presentation] = nil
    }

    // MARK: Writes (add-calendar-editing D7)

    // Each write is one actor turn with no await, so nothing can change the store between the compare and the save.

    /// EventKit's default calendar when Halo can write to it, else the first writable one, else nil (D16).
    func defaultCalendarID() -> String? {
        guard hasReadAccess() else { return nil }
        refreshCalendars()
        if let id = (backend as? any CalendarWriteBackend)?.defaultCalendarID(), isWritable(id) { return id }
        return sortedCalendars().first { isWritable($0.id) }?.id
    }

    func create(_ draft: CalendarEventDraft) throws(CalendarWriteError) -> CalendarWriteResult {
        let writer = try writeBackend()
        refreshCalendars()
        guard isWritable(draft.calendarID) else { throw .readOnly }
        guard draft.validate() == nil else { throw .invalidDates }
        let record = try writer.create(draft)
        return result(of: record)
    }

    /// Writes `change` to exactly this occurrence, unless a field it would write has changed since it was read. A
    /// moved start takes the event's absolute alerts with it.
    func write(_ change: CalendarEventChange, to occurrence: CalendarOccurrence, span: CalendarSpan)
        throws(CalendarWriteError) -> CalendarWriteResult
    {
        let writer = try writeBackend()
        let (record, current) = try writableRecord(occurrence)
        guard change.conflicts(with: current).isEmpty else { throw .changedElsewhere(current) }
        if change.changedFields.contains(.calendar), !isWritable(change.to.calendarID) { throw .readOnly }
        var desired = current.applying(change)
        guard desired.validate() == nil else { throw .invalidDates }
        if !change.changedFields.contains(.alerts) {
            desired.alerts = CalendarWriteTimes.shifting(
                current.alerts, by: desired.start.timeIntervalSince(current.start))
        }
        let effective = CalendarEventChange(from: current, to: desired)
        if !effective.isEmpty { try writer.apply(effective, to: record, span: span) }
        return result(of: record)
    }

    /// Removes the occurrence, unless its title, calendar, time or repeat changed since `expected` was read. Only the
    /// end of a repeat may differ: changing or deleting "All Future Events" ends the events before them. With
    /// `refusingGuests` (the Undo of an added event) an event that has gained guests stays, because removing it
    /// could tell them.
    func remove(
        _ occurrence: CalendarOccurrence, expected: CalendarEventDraft, span: CalendarSpan,
        refusingGuests: Bool = false
    ) throws(CalendarWriteError) -> CalendarWriteResult {
        let writer = try writeBackend()
        let (record, current) = try writableRecord(occurrence)
        var expected = expected
        if case .rule(var rule)? = expected.recurrence, case .rule(let now)? = current.recurrence {
            rule.end = now.end
            expected.recurrence = .rule(rule)
        }
        let compared: Set<CalendarEventChange.Field> = [.title, .calendar, .time, .recurrence]
        guard CalendarEventChange(from: expected, to: current).changedFields.isDisjoint(with: compared),
            !(refusingGuests && record.fields.hasAttendees)
        else { throw .changedElsewhere(current) }
        try writer.remove(record, span: span)
        return CalendarWriteResult(occurrence: nil, generation: generation, removed: current)
    }

    private func writeBackend() throws(CalendarWriteError) -> any CalendarWriteBackend {
        guard hasReadAccess() else { throw .accessLost }
        guard let writer = backend as? any CalendarWriteBackend else { throw .unsupported }
        return writer
    }

    private func isWritable(_ calendarID: String) -> Bool {
        guard let calendar = calendarsByID[calendarID] else { return false }
        return calendar.isWritable && calendar.kind == .standard
    }

    /// The one object for this occurrence, still there and changeable, with the event as it is now.
    private func writableRecord(_ occurrence: CalendarOccurrence)
        throws(CalendarWriteError) -> (record: any CalendarEventRecord, current: CalendarEventDraft)
    {
        refreshCalendars()
        let fetchZone = TimeZone.current
        let match: (any CalendarEventRecord)?
        do {
            match = try locate(occurrence, fetchZone: fetchZone)
        } catch is AmbiguousOccurrence {
            throw .ambiguous
        } catch {
            throw .refused(code: 0)
        }
        // `refresh()` first: saving an event deleted elsewhere would bring it back.
        guard let record = match, record.refresh() else { throw .gone }
        let fields = record.fields
        let invited = fields.hasAttendees && record.participantSummary().organizerIsSomeoneElse
        guard let calendar = calendarsByID[fields.calendarID],
            CalendarEventMapper.readOnlyReason(calendar: calendar, organizerIsSomeoneElse: invited) == nil
        else { throw .readOnly }
        var seriesStarts: [SeriesIdentity: Date?] = [:]
        let now = map(record, depth: .full, fetchZone: fetchZone, seriesStarts: &seriesStarts)
        let detail = CalendarEventMapper.detail(
            key: now.key, participants: nil, notes: fields.hasNotes ? record.notes() : nil,
            alarms: fields.hasAlarms ? record.alarms() : [])
        return (record, CalendarEventDraft(occurrence: now, detail: detail))
    }

    private func result(of record: any CalendarEventRecord) -> CalendarWriteResult {
        var seriesStarts: [SeriesIdentity: Date?] = [:]
        return CalendarWriteResult(
            occurrence: map(record, depth: .full, fetchZone: .current, seriesStarts: &seriesStarts),
            generation: generation)
    }

    // MARK: Private

    private func hasReadAccess() -> Bool {
        checkAccess().state == .fullAccess
    }

    private func requireReadAccess() throws(CalendarReadNotAuthorized) {
        let check = checkAccess()
        guard check.state == .fullAccess else { throw CalendarReadNotAuthorized(check: check) }
    }

    private func sortedCalendars() -> [CalendarInfo] {
        calendarsByID.values.sorted { ($0.accountTitle, $0.title, $0.id) < ($1.accountTitle, $1.title, $1.id) }
    }

    private func refreshCalendarsIfStale() {
        guard calendarsStale else { return }
        refreshCalendars()
    }

    private func refreshCalendars() {
        calendarsStale = false
        let infos = backend.calendars().map(CalendarEventMapper.calendarInfo)
        calendarsByID = Dictionary(infos.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
    }

    private struct SeriesIdentity: Hashable {
        let itemID: String
        let calendarID: String
        let externalID: String?

        init(_ fields: EventKitEventFields) {
            itemID = fields.itemID
            calendarID = fields.calendarID
            externalID = fields.externalID
        }
    }

    private func seriesStart(for fields: EventKitEventFields, cached: inout [SeriesIdentity: Date?]) -> Date? {
        guard fields.hasRecurrenceRules || fields.isDetached else { return nil }
        let identity = SeriesIdentity(fields)
        if let hit = cached[identity] { return hit }
        var start: Date?
        if let first = backend.event(withIdentifier: fields.itemID)?.fields,
            first.hasRecurrenceRules, !first.isDetached, SeriesIdentity(first) == identity
        {
            start = first.start
        }
        // Keep negative results too, but only for this read. A later fetch may see changed series data.
        cached.updateValue(start, forKey: identity)
        return start
    }

    private func mapRecords(_ records: [any CalendarEventRecord], depth: CalendarReadDepth, fetchZone: TimeZone)
        -> [CalendarOccurrence]
    {
        var seriesStarts: [SeriesIdentity: Date?] = [:]
        return records.map { map($0, depth: depth, fetchZone: fetchZone, seriesStarts: &seriesStarts) }
            .sorted { $0.start < $1.start }
    }

    /// Full reads take only the participant summary and scan notes for call links, when present. Light reads skip
    /// both. Neither reads participant names, addresses or alarms.
    private func map(
        _ record: any CalendarEventRecord, depth: CalendarReadDepth, fetchZone: TimeZone,
        seriesStarts: inout [SeriesIdentity: Date?]
    ) -> CalendarOccurrence {
        let fields = record.fields
        let full = depth == .full
        return CalendarEventMapper.occurrence(
            fields, calendar: calendarsByID[fields.calendarID],
            participants: full && fields.hasAttendees ? record.participantSummary() : nil,
            notes: full && fields.hasNotes ? record.notes() : nil, fetchZone: fetchZone,
            seriesStart: full ? seriesStart(for: fields, cached: &seriesStarts) : nil)
    }

    /// Exactly this occurrence (review E1): never the first occurrence EventKit returns for an identifier, found by a
    /// fetch around its dates and its key; a dropped local identifier falls back to the external identifier with the
    /// same occurrence date. Zero or several matches resolve to nothing.
    private func locate(_ occurrence: CalendarOccurrence, fetchZone: TimeZone) throws -> (any CalendarEventRecord)? {
        let key = occurrence.key
        if case .single = key.instance, let record = backend.event(withIdentifier: key.itemID),
            CalendarEventMapper.key(record.fields, fetchZone: fetchZone) == key
        {
            return record
        }
        let day: TimeInterval = 86_400
        let window = DateInterval(
            start: min(occurrence.start, occurrence.occurrenceDate).addingTimeInterval(-day),
            end: max(occurrence.end, occurrence.occurrenceDate).addingTimeInterval(day))
        let records = try backend.events(in: window, calendarIDs: nil)
        let byKey = records.filter { CalendarEventMapper.key($0.fields, fetchZone: fetchZone) == key }
        if byKey.count == 1 { return byKey[0] }
        if byKey.count > 1 { throw AmbiguousOccurrence() }
        guard let externalID = occurrence.externalID else { return nil }
        let byExternal = records.filter { record in
            let fields = record.fields
            guard fields.externalID == externalID,
                CalendarEventMapper.key(fields, fetchZone: fetchZone).instance == key.instance
            else { return false }
            // A single event's local key intentionally has no date. The external ID alone is not enough.
            return key.instance != .single || fields.start == occurrence.occurrenceDate
        }
        if byExternal.count > 1 { throw AmbiguousOccurrence() }
        return byExternal.first
    }

    private struct AmbiguousOccurrence: Error {}

    /// The one occurrence of the same item on the calendar day of `occurrence`'s original date, after a series moved.
    private func sameDayOccurrence(of occurrence: CalendarOccurrence, fetchZone: TimeZone)
        -> (any CalendarEventRecord)?
    {
        var calendar = Calendar.current
        calendar.timeZone = fetchZone
        let dayStart = calendar.startOfDay(for: occurrence.occurrenceDate)
        guard let dayEnd = calendar.date(byAdding: .day, value: 1, to: dayStart),
            let records = try? backend.events(in: DateInterval(start: dayStart, end: dayEnd), calendarIDs: nil)
        else { return nil }
        let matches = records.filter { $0.fields.itemID == occurrence.key.itemID }
        guard matches.count == 1 else { return nil }
        return matches[0]
    }
}

extension Duration {
    /// Whole milliseconds, for log lines.
    nonisolated var milliseconds: Int {
        let (seconds, attoseconds) = components
        return Int(seconds) * 1000 + Int(attoseconds / 1_000_000_000_000_000)
    }
}
