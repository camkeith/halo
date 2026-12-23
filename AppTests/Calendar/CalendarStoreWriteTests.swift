import Foundation
import HaloCore
import Testing

@testable import Halo

/// `CalendarStore`'s writes (add-calendar-editing D7), over the fake backend. Never the real calendar.
@Suite struct CalendarStoreWriteTests {
    private let week = DateInterval(start: FakeCalendar.date(7), end: FakeCalendar.date(14))

    private struct Fixture {
        let database: FakeCalendarDatabase
        let backend: FakeCalendarBackend
        let store: CalendarStore
    }

    private func fixture(_ events: [FakeCalendarDatabase.Event], calendars: [EventKitCalendarFields]? = nil) -> Fixture
    {
        let database = FakeCalendarDatabase(calendars: calendars ?? [FakeCalendar.work])
        database.add(events)
        let backend = FakeCalendarBackend(database: database)
        return Fixture(database: database, backend: backend, store: CalendarStore(backend: backend))
    }

    private func occurrences(_ fixture: Fixture) async throws -> [CalendarOccurrence] {
        try await fixture.store.fetch(week, hidden: [], depth: .full).occurrences
    }

    private func titles(_ fixture: Fixture) -> [String] {
        fixture.database.state.withLock { state in
            state.events.sorted { $0.fields.start < $1.fields.start }.map(\.fields.title)
        }
    }

    private func renaming(_ occurrence: CalendarOccurrence, to title: String) -> CalendarEventChange {
        let from = CalendarEventDraft(occurrence: occurrence)
        var to = from
        to.title = title
        return CalendarEventChange(from: from, to: to)
    }

    private func failure<Value: Sendable>(_ body: () async throws -> Value) async -> CalendarWriteError? {
        do {
            _ = try await body()
            return nil
        } catch {
            return error as? CalendarWriteError
        }
    }

    private var series: [FakeCalendarDatabase.Event] {
        FakeCalendar.weekly(
            "s", starts: [FakeCalendar.date(7, 9), FakeCalendar.date(9, 9), FakeCalendar.date(11, 9)])
    }

    @Test func aWriteReachesTheShownOccurrenceOfASeries() async throws {
        let fixture = fixture(series)
        let third = try await occurrences(fixture)[2]
        _ = try await fixture.store.write(renaming(third, to: "Retro"), to: third, span: .this)
        #expect(titles(fixture) == ["Standup", "Standup", "Retro"])
        #expect(fixture.backend.writes == ["apply this title"])
    }

    @Test func anEventDeletedElsewhereIsNeverSavedAgain() async throws {
        let fixture = fixture([FakeCalendar.event(FakeCalendar.fields("a", start: FakeCalendar.date(8, 9)))])
        let event = try #require(try await occurrences(fixture).first)
        fixture.database.remove(itemID: "a")
        let change = renaming(event, to: "Lunch")
        #expect(await failure { try await fixture.store.write(change, to: event, span: .this) } == .gone)
        #expect(fixture.backend.writes.isEmpty)
        #expect(titles(fixture).isEmpty)
    }

    @Test func aFieldChangedElsewhereWritesNothing() async throws {
        let fixture = fixture([FakeCalendar.event(FakeCalendar.fields("a", start: FakeCalendar.date(8, 9)))])
        let event = try #require(try await occurrences(fixture).first)
        fixture.database.update(itemID: "a") { $0.fields.title = "Changed there" }
        let change = renaming(event, to: "Lunch")
        let error = await failure { try await fixture.store.write(change, to: event, span: .this) }
        guard case .changedElsewhere(let current) = error else {
            Issue.record("expected changedElsewhere")
            return
        }
        #expect(current.title == "Changed there")
        #expect(fixture.backend.writes.isEmpty)
    }

    @Test func aChangeElsewhereToAnotherFieldDoesNotBlockTheWrite() async throws {
        let fixture = fixture([FakeCalendar.event(FakeCalendar.fields("a", start: FakeCalendar.date(8, 9)))])
        let event = try #require(try await occurrences(fixture).first)
        fixture.database.update(itemID: "a") { $0.fields.location = "Room 2" }
        _ = try await fixture.store.write(renaming(event, to: "Lunch"), to: event, span: .this)
        let location = fixture.database.state.withLock { $0.events[0].fields.location }
        #expect(location == "Room 2")
        #expect(titles(fixture) == ["Lunch"])
    }

    @Test func readOnlyInvitationAndUnknownCalendarsAreNotWritten() async throws {
        let calendars = [
            FakeCalendar.work, FakeCalendar.calendar("ro", title: "Read", writable: false),
            FakeCalendar.calendar("sub", title: "Sub", isSubscribed: true),
        ]
        let fixture = fixture(
            [
                FakeCalendar.event(FakeCalendar.fields("ro", calendar: "ro", start: FakeCalendar.date(8, 9))),
                FakeCalendar.event(FakeCalendar.fields("sub", calendar: "sub", start: FakeCalendar.date(8, 10))),
                FakeCalendar.event(
                    FakeCalendar.fields("invite", start: FakeCalendar.date(8, 11), hasAttendees: true),
                    participants: EventKitParticipants(
                        organizer: FakeCalendar.person("Jon", email: "jon@example.com"), attendees: [])),
                FakeCalendar.event(FakeCalendar.fields("lost", calendar: "gone", start: FakeCalendar.date(8, 12))),
            ], calendars: calendars)
        let events = try await occurrences(fixture)
        #expect(events.count == 4)
        for event in events {
            let change = renaming(event, to: "New")
            #expect(await failure { try await fixture.store.write(change, to: event, span: .this) } == .readOnly)
            let expected = CalendarEventDraft(occurrence: event)
            #expect(
                await failure { try await fixture.store.remove(event, expected: expected, span: .this) }
                    == .readOnly)
        }
        #expect(fixture.backend.writes.isEmpty)
    }

    @Test func movingToAReadOnlyCalendarWritesNothing() async throws {
        let fixture = fixture(
            [FakeCalendar.event(FakeCalendar.fields("a", start: FakeCalendar.date(8, 9)))],
            calendars: [FakeCalendar.work, FakeCalendar.calendar("ro", title: "Read", writable: false)])
        let event = try #require(try await occurrences(fixture).first)
        let from = CalendarEventDraft(occurrence: event)
        var to = from
        to.calendarID = "ro"
        let change = CalendarEventChange(from: from, to: to)
        #expect(await failure { try await fixture.store.write(change, to: event, span: .this) } == .readOnly)
        #expect(await failure { try await fixture.store.create(to) } == .readOnly)
        #expect(fixture.backend.writes.isEmpty)
    }

    @Test func aMovedStartTakesItsAbsoluteAlertAndTheInversePutsItBack() async throws {
        let alert = FakeCalendar.date(8, 8, 30)
        let fixture = fixture([
            FakeCalendar.event(
                FakeCalendar.fields("a", start: FakeCalendar.date(8, 9), hasAlarms: true),
                alarms: [.absolute(alert), .relative(-300), .unsupported])
        ])
        let event = try #require(try await occurrences(fixture).first)
        let from = CalendarEventDraft(occurrence: event)
        var to = from
        to.start = from.start.addingTimeInterval(3600)
        to.end = from.end.addingTimeInterval(3600)
        let change = CalendarEventChange(from: from, to: to)
        let moved = try await fixture.store.write(change, to: event, span: .this)
        func alarms() -> Set<CalendarAlert> { Set(fixture.database.state.withLock { $0.events[0].alarms }) }
        #expect(alarms() == [.absolute(alert.addingTimeInterval(3600)), .relative(-300), .unsupported])
        _ = try await fixture.store.write(change.inverse, to: try #require(moved.occurrence), span: .this)
        #expect(alarms() == [.absolute(alert), .relative(-300), .unsupported])
    }

    @Test func aRefusedSaveLeavesTheCalendarUnchanged() async throws {
        let fixture = fixture([FakeCalendar.event(FakeCalendar.fields("a", start: FakeCalendar.date(8, 9)))])
        let event = try #require(try await occurrences(fixture).first)
        fixture.backend.counters.withLock { $0.failNextWrite = .refused(code: 5) }
        let change = renaming(event, to: "Lunch")
        #expect(await failure { try await fixture.store.write(change, to: event, span: .this) } == .refused(code: 5))
        #expect(titles(fixture) == ["Event"])
        #expect(fixture.backend.counters.withLock { $0.resets } == 0)
    }

    @Test func removeComparesFirstAndRefusesNewGuests() async throws {
        let fixture = fixture([FakeCalendar.event(FakeCalendar.fields("a", start: FakeCalendar.date(8, 9)))])
        let event = try #require(try await occurrences(fixture).first)
        let expected = CalendarEventDraft(occurrence: event)
        fixture.database.update(itemID: "a") { $0.fields.hasAttendees = true }
        let refused = await failure {
            try await fixture.store.remove(event, expected: expected, span: .this, refusingGuests: true)
        }
        #expect(refused != nil)
        fixture.database.update(itemID: "a") {
            $0.fields.hasAttendees = false
            $0.fields.title = "Other"
        }
        #expect(await failure { try await fixture.store.remove(event, expected: expected, span: .this) } != nil)
        #expect(fixture.backend.writes.isEmpty)
        fixture.database.update(itemID: "a") { $0.fields.title = "Event" }
        _ = try await fixture.store.remove(event, expected: expected, span: .this)
        #expect(titles(fixture).isEmpty)
    }

    /// A series may end sooner than it did; any other change of its repeat stops the delete.
    @Test func removeComparesTheRepeatWithoutItsEnd() async throws {
        let fixture = fixture(series)
        let first = try #require(try await occurrences(fixture).first)
        let expected = CalendarEventDraft(occurrence: first)
        let end = RecurrenceRuleValue.End.date(FakeCalendar.date(12))
        fixture.database.update(itemID: "s") {
            $0.fields.recurrence = .rule(RecurrenceRuleValue(.weekly, interval: 2, end: end))
        }
        #expect(await failure { try await fixture.store.remove(first, expected: expected, span: .future) } != nil)
        fixture.database.update(itemID: "s") { $0.fields.recurrence = .rule(RecurrenceRuleValue(.weekly, end: end)) }
        _ = try await fixture.store.remove(first, expected: expected, span: .future)
        #expect(titles(fixture).isEmpty)
    }

    @Test func withoutFullAccessNothingIsWritten() async throws {
        let fixture = fixture([FakeCalendar.event(FakeCalendar.fields("a", start: FakeCalendar.date(8, 9)))])
        let event = try #require(try await occurrences(fixture).first)
        fixture.database.setAuthorization(.writeOnly)
        let change = renaming(event, to: "Lunch")
        #expect(await failure { try await fixture.store.write(change, to: event, span: .this) } == .accessLost)
        #expect(fixture.backend.writes.isEmpty)
    }

    @Test func theDefaultCalendarIsEventKitsWhenWritableElseTheFirstWritable() async {
        let fixture = fixture(
            [],
            calendars: [
                FakeCalendar.calendar("ro", title: "A", writable: false), FakeCalendar.calendar("home", title: "B"),
                FakeCalendar.work,
            ])
        fixture.database.state.withLock { $0.defaultCalendarID = "work" }
        #expect(await fixture.store.defaultCalendarID() == "work")
        fixture.database.state.withLock { $0.defaultCalendarID = "ro" }
        #expect(await fixture.store.defaultCalendarID() == "home")
    }

    @Test func writesRunOnTheCalendarQueue() async throws {
        let fixture = fixture([FakeCalendar.event(FakeCalendar.fields("a", start: FakeCalendar.date(8, 9)))])
        let event = try #require(try await occurrences(fixture).first)
        _ = try await fixture.store.write(renaming(event, to: "Lunch"), to: event, span: .this)
        let (queues, main) = fixture.backend.counters.withLock { ($0.readQueues, $0.mainThreadReads) }
        #expect(queues.allSatisfy { $0 == "halo.calendar" })
        #expect(main == 0)
    }

    @Test func eventKitErrorsMapToCodesOnly() {
        func map(_ code: Int, domain: String = "EKErrorDomain") -> CalendarWriteError? {
            EventKitBackend.writeError(NSError(domain: domain, code: code))
        }
        // EKError: eventNotMutable 0, noStartDate 2, datesInverted 4, calendarReadOnly 6, notAuthorized 29.
        #expect(map(0) == .readOnly)
        #expect(map(6) == .readOnly)
        #expect(map(2) == .invalidDates)
        #expect(map(4) == .invalidDates)
        #expect(map(29) == .accessLost)
        #expect(map(10) == .refused(code: 10))
        #expect(map(9999) == .refused(code: 9999))
        #expect(map(1, domain: "other") == .refused(code: 1))
        #expect(map(1, domain: "Foundation._GenericObjCError") == nil)
    }
}
