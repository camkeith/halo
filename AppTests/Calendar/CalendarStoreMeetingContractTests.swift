import Dispatch
import Foundation
import HaloCore
import HaloData
import Testing

@testable import Halo

/// The shape add-meeting-capture's `CalendarLink` needs once it becomes a `CalendarService` client in
/// add-calendar-links (add-calendar-views D9, review E7): the event in progress at a meeting's start, read off the main
/// thread.
@MainActor @Suite struct CalendarStoreMeetingContractTests {
    @Test func theEventInProgressAtAMeetingsStart() async throws {
        let database = FakeCalendarDatabase()
        let threePM = FakeCalendar.date(7, 15)
        database.add(
            FakeCalendar.weekly(
                "design", title: "Design review", starts: [FakeCalendar.date(30, 15, month: 11), threePM], minutes: 60
            )
            .map { event in
                var event = event
                event.fields.location = "zoom.us/j/123"
                return event
            })
        database.add(FakeCalendar.event(FakeCalendar.fields("lunch", title: "Lunch", start: FakeCalendar.date(7, 12))))
        let backend = FakeCalendarBackend(database: database)
        let service = CalendarService(
            store: CalendarStore(backend: backend), center: NotificationCenter(), workspaceCenter: NotificationCenter())

        let meetingStart = FakeCalendar.date(7, 15, 1)
        let around = DateInterval(start: meetingStart.addingTimeInterval(-300), duration: 600)
        let found = await service.occurrences(overlapping: around)
        let event = try #require(found.first { $0.start <= meetingStart && $0.end > meetingStart })
        #expect(found.count == 1)
        #expect(event.title == "Design review")
        #expect(event.externalID == "ext-design")
        #expect(event.key == OccurrenceKey(itemID: "design", instance: .occurrence(threePM)))
        #expect(event.occurrenceDate == threePM)
        #expect(event.seriesStart == FakeCalendar.date(30, 15, month: 11))
        #expect(event.start == threePM)
        #expect(event.end == FakeCalendar.date(7, 16))
        #expect(!event.isAllDay)
        #expect(event.callLinkHost == "zoom.us")
        #expect(event.callLinkURL == URL(string: "https://zoom.us/j/123"))
        #expect(backend.counters.withLock { $0.mainThreadReads } == 0)
    }

    @Test func aNonRepeatingEventsOccurrenceDateIsItsStart() async throws {
        let database = FakeCalendarDatabase()
        let start = FakeCalendar.date(7, 15)
        database.add(
            FakeCalendar.event(
                FakeCalendar.fields(
                    "one", title: "Interview", start: start, url: URL(string: "https://meet.google.com/x"))))
        let service = CalendarService(
            store: CalendarStore(backend: FakeCalendarBackend(database: database)), center: NotificationCenter(),
            workspaceCenter: NotificationCenter())
        let found = await service.occurrences(overlapping: DateInterval(start: start, duration: 60))
        let event = try #require(found.first)
        #expect(event.key == OccurrenceKey(itemID: "one", instance: .single))
        #expect(event.occurrenceDate == start)
        #expect(event.seriesStart == nil)
        #expect(event.callLinkHost == "meet.google.com")
    }

    @Test func fullFetchLooksUpSeriesStartOncePerSeries() async throws {
        let first = FakeCalendar.date(30, 15, month: 11)
        let second = FakeCalendar.date(7, 15)
        let third = FakeCalendar.date(14, 15)
        let database = FakeCalendarDatabase()
        database.add(FakeCalendar.weekly("series", title: "Weekly", starts: [first, second, third], minutes: 60))
        let backend = FakeCalendarBackend(database: database)
        let store = CalendarStore(backend: backend)
        let interval = DateInterval(start: second, end: third.addingTimeInterval(3600))

        let full = try await store.fetch(interval, hidden: [], depth: .full)
        #expect(full.occurrences.map(\.start) == [second, third])
        #expect(full.occurrences.map(\.seriesStart) == [first, first])
        #expect(backend.counters.withLock { $0.identifierReads } == 1)

        let light = try await store.fetch(interval, hidden: [], depth: .light)
        #expect(light.occurrences.allSatisfy { $0.seriesStart == nil })
        #expect(backend.counters.withLock { $0.identifierReads } == 1)
    }

    @Test func anUnverifiedSeriesStartRemainsUnknown() async {
        let other = FakeCalendar.calendar("other", title: "Other")
        let database = FakeCalendarDatabase(calendars: [FakeCalendar.work, other])
        let earlier = FakeCalendar.date(30, 15, month: 11)
        let later = FakeCalendar.date(7, 15)
        database.add(
            FakeCalendar.event(FakeCalendar.fields("same-id", calendar: "other", start: earlier, repeats: true)),
            FakeCalendar.event(FakeCalendar.fields("same-id", start: later, repeats: true)),
            FakeCalendar.event(FakeCalendar.fields("detached", start: later, detached: true)))
        let store = CalendarStore(backend: FakeCalendarBackend(database: database))
        let found = await store.occurrences(overlapping: DateInterval(start: later, duration: 60))

        #expect(found.count == 2)
        #expect(found.allSatisfy { $0.seriesStart == nil })
    }
}

@Suite struct CalendarGraphPageTests {
    private struct GateClosed: Error {}
    private let scope = CalendarGraphScope(sourceID: "icloud", calendarID: "work")
    private let interval = DateInterval(start: FakeCalendar.date(7), end: FakeCalendar.date(8))

    private func invitation(_ id: String) -> FakeCalendarDatabase.Event {
        FakeCalendar.event(
            FakeCalendar.fields(
                id, title: "Review", start: FakeCalendar.date(7, 15), location: "Private",
                url: URL(string: "https://example.com"), hasNotes: true, hasAttendees: true, hasAlarms: true),
            participants: EventKitParticipants(
                organizer: FakeCalendar.person("Organizer", email: "organizer@example.com"),
                attendees: [
                    FakeCalendar.person("Owner", email: "me@example.com", me: true),
                    FakeCalendar.person(" Sam ", email: "sam@example.com"),
                    FakeCalendar.person(nil, email: "private@example.com"),
                    FakeCalendar.person("address@example.com", email: "address@example.com"),
                ]), notes: "Private notes", alarms: [.relative(-300)])
    }

    @Test func graphReadsOnlyQualifiedUniqueInvitations() async throws {
        let other = FakeCalendar.calendar("home", title: "Work")
        let database = FakeCalendarDatabase(calendars: [FakeCalendar.work, other])
        var moved = invitation("review")
        moved.fields.isDetached = true
        moved.fields.occurrenceDate = FakeCalendar.date(5)
        var elsewhere = moved
        elsewhere.fields.calendarID = "home"
        var declined = invitation("declined")
        declined.currentUserStatus = .declined
        var canceled = invitation("canceled")
        canceled.fields.status = .canceled
        var alone = invitation("alone")
        alone.participants.attendees.removeLast(3)
        var unknown = invitation("unknown")
        unknown.fields.hasRecurrenceRules = true
        var duplicate = invitation("duplicate")
        duplicate.fields.status = .canceled
        database.add(moved, elsewhere, declined, canceled, alone, unknown, invitation("duplicate"), duplicate)
        let backend = FakeCalendarBackend(database: database)
        let store = CalendarStore(backend: backend)
        let page = try await store.graphPage(in: interval, scope: scope) {}
        let result = try #require(page.first)
        #expect(page.count == 1)
        #expect(result.identity.event == .init(sourceID: "icloud", calendarID: "work", itemID: "review"))
        #expect(result.identity.instance == .occurrence(FakeCalendar.date(5)))
        #expect(result.interval == DateInterval(start: moved.fields.start, end: moved.fields.end))
        #expect(result.timeZone == moved.fields.timeZone)
        #expect(result.title == "Review")
        #expect(result.inviteeNames == ["Sam"])
        let reads = backend.counters.withLock { $0 }
        #expect(reads.graphScopes == [scope])
        #expect(reads.graphIdentityReads == 7)
        #expect(reads.graphInvitationReads == 4)
        #expect(reads.fetches.isEmpty && reads.identifierReads == 0)
        #expect(reads.attendeeReads == 0 && reads.participantSummaryReads == 0)
        #expect(reads.noteReads == 0 && reads.alarmReads == 0)
        #expect(reads.readQueues.allSatisfy { $0 == CalendarStore.queueLabel })
    }

    @Test func graphRequiresAdmissionAndBoundedScopeBeforeReading() async {
        let backend = FakeCalendarBackend()
        let store = CalendarStore(backend: backend)
        await #expect(throws: GateClosed.self) {
            try await store.graphPage(in: interval, scope: scope) { throw GateClosed() }
        }
        await #expect(throws: CalendarFetchFailed.self) {
            try await store.graphPage(in: interval, scope: .init(sourceID: " ", calendarID: "work")) {}
        }
        await #expect(throws: CalendarGraphPageTooLarge.self) {
            try await store.graphPage(in: DateInterval(start: interval.start, duration: 32 * 86_400), scope: scope) {}
        }
        #expect(backend.counters.withLock { $0.authorizationReads == 0 && $0.readQueues.isEmpty })
        await #expect(throws: CalendarFetchFailed.self) {
            try await store.graphPage(in: interval, scope: .init(sourceID: "different", calendarID: "work")) {}
        }
        #expect(backend.counters.withLock { $0.graphScopes.isEmpty })
        backend.database.setAuthorization(.writeOnly)
        await #expect(throws: CalendarReadNotAuthorized.self) {
            try await store.graphPage(in: interval, scope: scope) {}
        }
        #expect(backend.counters.withLock { $0.calendarReads == 1 && $0.accessRequests == 0 })
    }

    @Test(arguments: [false, true])
    func grantLossStopsBeforeEventFetchOrFirstIdentity(afterFetch: Bool) async {
        let backend = FakeCalendarBackend()
        backend.database.add(invitation("private"))
        let store = CalendarStore(backend: backend)
        await #expect(throws: GateClosed.self) {
            try await store.graphPage(in: interval, scope: scope) {
                let invalid = backend.counters.withLock { afterFetch ? !$0.graphScopes.isEmpty : $0.calendarReads > 0 }
                if invalid { throw GateClosed() }
            }
        }
        #expect(backend.counters.withLock { $0.graphScopes.count } == (afterFetch ? 1 : 0))
        #expect(backend.counters.withLock { $0.graphIdentityReads == 0 })
    }

    @Test func graphRejectsOverflowBeforeRecordReads() async {
        let backend = FakeCalendarBackend()
        backend.database.add(Array(repeating: invitation("dense"), count: CalendarStore.graphRecordLimit + 1))
        let store = CalendarStore(backend: backend)
        await #expect(throws: CalendarGraphPageTooLarge.self) {
            try await store.graphPage(in: interval, scope: scope) {}
        }
        #expect(backend.counters.withLock { $0.graphIdentityReads == 0 })
    }

    @Test(arguments: [1, 2])
    func graphStopsOnGrantOrPermissionLossEvenAtPublication(count: Int) async {
        let backend = FakeCalendarBackend()
        backend.database.add((0..<count).map { invitation(String($0)) })
        let store = CalendarStore(backend: backend)
        await #expect(throws: GateClosed.self) {
            try await store.graphPage(in: interval, scope: scope) {
                if backend.counters.withLock({ $0.graphInvitationReads > 0 }) { throw GateClosed() }
            }
        }
        #expect(backend.counters.withLock { $0.graphInvitationReads == 1 })
        let database = backend.database
        backend.counters.withLock { $0.afterGraphInvitation = { database.setAuthorization(.denied) } }
        await #expect(throws: CalendarReadNotAuthorized.self) {
            try await store.graphPage(in: interval, scope: scope) {}
        }
        #expect(backend.counters.withLock { $0.graphInvitationReads == 2 })
    }

    @MainActor @Test func durableRevocationStopsAnAdmittedProviderPage() async throws {
        let fixture = try await LibraryTestStore()
        defer { fixture.remove() }
        let library = fixture.store
        let grant = try await library.grantCalendarGraphAccess(
            scopes: [scope], endingAt: interval.end, calendar: .current)
        let permit = try await library.admitCalendarGraphPage(
            revision: grant.revision, scope: scope, interval: interval)
        let backend = FakeCalendarBackend()
        backend.database.add(invitation("first"), invitation("second"))
        let resume = DispatchSemaphore(value: 0)
        defer { resume.signal() }
        backend.counters.withLock {
            $0.afterGraphInvitation = { _ = resume.wait(timeout: .now() + waitLimit(.seconds(10)) / .seconds(1)) }
        }
        let store = CalendarStore(backend: backend)
        let read = Task { try await store.graphPage(using: permit) }
        defer { read.cancel() }
        try await waitUntil { backend.counters.withLock { $0.graphInvitationReads == 1 } }
        try #require(backend.counters.withLock { $0.graphInvitationReads == 1 })
        #expect(try await library.revokeCalendarGraphAccess(revision: grant.revision))
        backend.counters.withLock { $0.afterGraphInvitation = nil }
        resume.signal()
        await #expect(throws: CalendarGraphGrantError.notGranted) { try await read.value }
        #expect(backend.counters.withLock { $0.graphInvitationReads == 1 })
        #expect(try await library.calendarGraphGrant() == nil)
    }

    @Test func cancellationStopsGraphReads() async {
        let backend = FakeCalendarBackend()
        backend.database.add(invitation("first"), invitation("second"))
        backend.counters.withLock { $0.afterGraphInvitation = { withUnsafeCurrentTask { $0?.cancel() } } }
        let store = CalendarStore(backend: backend)
        let read = Task { try await store.graphPage(in: interval, scope: scope) {} }
        await #expect(throws: CancellationError.self) { try await read.value }
        #expect(backend.counters.withLock { $0.graphInvitationReads == 1 })
    }
}
