import AppKit
import Foundation
import HaloCore
import Testing

@testable import Halo

/// `CalendarStore`'s executor, read cost and resets (add-calendar-views D9, reviews E2, E3, E6).
@Suite struct CalendarStoreExecutorTests {
    private let week = DateInterval(start: FakeCalendar.date(7), end: FakeCalendar.date(14))

    @Test func retainedEventWithMissingCalendarCannotSupplyPrivateFields() async throws {
        let other = FakeCalendar.calendar("private", title: "Private")
        let database = FakeCalendarDatabase(calendars: [FakeCalendar.work, other])
        database.add(
            FakeCalendar.event(
                FakeCalendar.fields(
                    "event", start: FakeCalendar.date(9), hasNotes: true, hasAttendees: true, hasAlarms: true),
                notes: "Original notes"))
        let backend = FakeCalendarBackend(database: database)
        let store = CalendarStore(backend: backend)
        let hidden: Set<HiddenCalendar> = [HiddenCalendar(CalendarEventMapper.calendarInfo(other))]
        let fetch = try await store.fetch(week, hidden: hidden, depth: .full)
        let event = try #require(fetch.occurrences.first)
        let presentation = UUID()
        #expect(
            try await store.detail(for: event, presentation: presentation, hidden: hidden)?.notes == "Original notes")
        func reads() -> [Int] {
            backend.counters.withLock { [$0.participantSummaryReads, $0.attendeeReads, $0.noteReads, $0.alarmReads] }
        }
        let before = reads()
        database.update(itemID: "event") { $0.fields.calendarID = "private" }
        database.state.withLock { $0.calendars.removeAll { $0.id == "private" } }
        #expect(try await store.detail(for: event, presentation: presentation, hidden: hidden) == nil)
        #expect(try await store.resolve(event, presentation: presentation, hidden: hidden) == .hidden)
        #expect(reads() == before)
    }

    @Test func everyBackendReadRunsOnTheCalendarQueue() async throws {
        let database = FakeCalendarDatabase()
        database.add(
            FakeCalendar.event(
                FakeCalendar.fields(
                    "a", start: FakeCalendar.date(8, 9), hasNotes: true, hasAttendees: true, hasAlarms: true),
                participants: EventKitParticipants(
                    organizer: nil, attendees: [FakeCalendar.person("Alex", email: "alex@example.com")]),
                notes: "zoom.us/j/1", alarms: [.relative(-300)]))
        let backend = FakeCalendarBackend(database: database)
        let store = CalendarStore(backend: backend)
        #expect(store.queue.label == "halo.calendar")
        #expect(store.queue.qos == .utility)

        _ = await store.checkAccess()
        let fetch = try await store.fetch(week, hidden: [], depth: .full)
        let event = try #require(fetch.occurrences.first)
        _ = try await store.detail(for: event)
        _ = try await store.resolve(event)
        _ = await store.calendars()
        _ = await store.occurrences(overlapping: week)

        let (queues, mainThread) = backend.counters.withLock { ($0.readQueues, $0.mainThreadReads) }
        #expect(!queues.isEmpty)
        #expect(queues.allSatisfy { $0 == "halo.calendar" })
        #expect(mainThread == 0)
    }

    @Test func aBulkFetchReadsParticipantSummariesAndNotesOnlyWhenPresentAndNeverAlarms() async throws {
        let database = FakeCalendarDatabase()
        for index in 0..<40 {
            database.add(
                FakeCalendar.event(
                    FakeCalendar.fields(
                        "e\(index)", start: FakeCalendar.date(7 + index % 7, 8 + index % 9), hasAttendees: index < 3,
                        hasAlarms: true),
                    participants: EventKitParticipants(
                        organizer: nil, attendees: [FakeCalendar.person("Sam", email: "sam@example.com")]),
                    alarms: [.relative(-600)]))
        }
        let backend = FakeCalendarBackend(database: database)
        let store = CalendarStore(backend: backend)
        let fetch = try await store.fetch(week, hidden: [], depth: .full)
        #expect(fetch.occurrences.count == 40)
        var reads = backend.counters.withLock { [$0.participantSummaryReads, $0.noteReads, $0.alarmReads] }
        #expect(reads == [3, 0, 0])

        database.update(itemID: "e5") { $0.fields.hasNotes = true }
        _ = try await store.fetch(week, hidden: [], depth: .full)
        reads = backend.counters.withLock { [$0.participantSummaryReads, $0.noteReads, $0.alarmReads] }
        #expect(reads == [6, 1, 0])

        _ = try await store.fetch(week, hidden: [], depth: .light)
        reads = backend.counters.withLock { [$0.participantSummaryReads, $0.noteReads, $0.alarmReads] }
        #expect(reads == [6, 1, 0])
    }

    @Test func onlyExplicitDetailsReadParticipantNames() async throws {
        let database = FakeCalendarDatabase()
        let organizer = FakeCalendar.person("Sentinel organizer", email: "organizer@example.com")
        let peer = FakeCalendar.person(nil, email: "sentinel@example.com")
        let me = FakeCalendar.person("Current user", email: "me@example.com", me: true)
        let eventURL = try #require(URL(string: "https://example.com/event"))
        let callURL = try #require(URL(string: "https://zoom.us/j/123"))
        let notes = "Private agenda. Join: \(callURL.absoluteString)"
        database.add(
            FakeCalendar.event(
                FakeCalendar.fields(
                    "sentinel", start: FakeCalendar.date(8, 9), url: eventURL, hasNotes: true, hasAttendees: true),
                participants: .init(organizer: organizer, attendees: [organizer, peer, me]),
                currentUserStatus: .pending, notes: notes),
            FakeCalendar.event(
                FakeCalendar.fields("neighbor", start: FakeCalendar.date(8, 10), hasAttendees: true),
                participants: .init(organizer: nil, attendees: [peer])))
        let backend = FakeCalendarBackend(database: database)
        let store = CalendarStore(backend: backend)

        let full = try await store.fetch(week, hidden: [], depth: .full)
        let event = try #require(full.occurrences.first { $0.key.itemID == "sentinel" })
        #expect(event.isInvitation)
        #expect(event.ownStatus == .needsReply)
        #expect(event.url == eventURL)
        #expect(event.callLinkURL == callURL)
        #expect(backend.counters.withLock { $0.attendeeReads } == 0)
        #expect(backend.counters.withLock { $0.noteReads } == 1)

        let light = try await store.fetch(week, hidden: [], depth: .light)
        let lightEvent = try #require(light.occurrences.first { $0.key == event.key })
        #expect(lightEvent.url == eventURL)
        #expect(lightEvent.callLinkURL == nil)
        #expect(backend.counters.withLock { $0.noteReads } == 1)
        _ = await store.occurrences(overlapping: week)
        _ = try await store.resolve(event)
        #expect(backend.counters.withLock { $0.attendeeReads } == 0)

        let detail = try #require(try await store.detail(for: event))
        #expect(backend.counters.withLock { $0.attendeeReads } == 1)
        #expect(detail.organizerName == "Sentinel organizer")
        #expect(detail.invitees.map(\.displayName) == ["Sentinel organizer", "sentinel@example.com"])
        #expect(detail.notes == notes)
    }

    @Test func fetchesTakeIncreasingGenerationsAndCoverTheirInterval() async throws {
        let store = CalendarStore(backend: FakeCalendarBackend())
        let first = try await store.fetch(week, hidden: [], depth: .full)
        let second = try await store.fetch(week, hidden: [], depth: .full)
        #expect(second.generation == first.generation + 1)
        #expect(first.interval == week)
    }

    @Test func hiddenCalendarsAreExcludedAndAllHiddenMeansNoFetch() async throws {
        let home = FakeCalendar.calendar("home", title: "Home", sourceID: "local")
        let database = FakeCalendarDatabase(calendars: [FakeCalendar.work, home])
        database.add(
            FakeCalendar.event(FakeCalendar.fields("w", start: FakeCalendar.date(8, 9))),
            FakeCalendar.event(FakeCalendar.fields("h", calendar: "home", start: FakeCalendar.date(8, 10))))
        let backend = FakeCalendarBackend(database: database)
        let store = CalendarStore(backend: backend)
        let infos = await store.calendars()
        let work = try #require(infos.first { $0.id == "work" })

        let shown = try await store.fetch(week, hidden: [HiddenCalendar(work)], depth: .full)
        #expect(shown.occurrences.map(\.key.itemID) == ["h"])
        #expect(backend.counters.withLock { $0.fetches.last?.calendarIDs } == ["home"])

        let before = backend.fetchCount
        let none = try await store.fetch(week, hidden: Set(infos.map(HiddenCalendar.init)), depth: .full)
        #expect(none.occurrences.isEmpty)
        #expect(backend.fetchCount == before)

        // A full sync gives Work a new identifier; it stays hidden by its account and title (review E12).
        database.state.withLock { $0.calendars[0].id = "work-2" }
        database.update(itemID: "w") { $0.fields.calendarID = "work-2" }
        await store.storeDidChange()
        let resynced = try await store.fetch(week, hidden: [HiddenCalendar(work)], depth: .full)
        #expect(resynced.occurrences.map(\.key.itemID) == ["h"])
    }

    @Test(arguments: [CalendarAccessState.denied, .writeOnly, .restricted])
    func nonReadAccessDoesNotReachCalendarOrEventGetters(_ access: CalendarAccessState) async throws {
        let database = FakeCalendarDatabase()
        database.add(
            FakeCalendar.event(
                FakeCalendar.fields(
                    "private", start: FakeCalendar.date(8, 9), hasNotes: true, hasAttendees: true),
                notes: "Private agenda"))
        let backend = FakeCalendarBackend(database: database)
        let store = CalendarStore(backend: backend)
        let initial = try await store.fetch(week, hidden: [], depth: .full)
        let event = try #require(initial.occurrences.first)
        #expect(initial.calendars.map(\.id) == ["work"])
        #expect(try await store.detail(for: event)?.notes == "Private agenda")
        let reads = backend.counters.withLock { $0.readQueues.count }

        // The fake intentionally still serves private data. Revoke without first notifying or probing the store.
        database.setAuthorization(access)
        #expect(await store.calendars().isEmpty)
        await #expect(throws: CalendarReadNotAuthorized.self) { try await store.fetch(week, hidden: [], depth: .full) }
        #expect(await store.occurrences(overlapping: week).isEmpty)
        await #expect(throws: CalendarReadNotAuthorized.self) { try await store.detail(for: event) }
        await #expect(throws: CalendarReadNotAuthorized.self) { try await store.resolve(event) }
        #expect(backend.counters.withLock { $0.readQueues.count } == reads)

        database.state.withLock { $0.calendars[0].title = "After regrant" }
        database.setAuthorization(.fullAccess)
        let recovered = try await store.fetch(week, hidden: [], depth: .full)
        #expect(recovered.calendars.map(\.title) == ["After regrant"])
        #expect(recovered.occurrences.map(\.key) == [event.key])
        #expect(try await store.detail(for: event)?.notes == "Private agenda")
    }

    @MainActor @Test func revocationInsideAFetchDropsVisibleRowsWithoutAChangeNotification() async throws {
        let database = FakeCalendarDatabase()
        database.add(
            FakeCalendar.event(
                FakeCalendar.fields("private", start: FakeCalendar.date(8, 9), hasNotes: true),
                notes: "Private agenda"))
        let backend = FakeCalendarBackend(database: database)
        let center = NotificationCenter()
        let service = CalendarService(
            store: CalendarStore(backend: backend), center: center, workspaceCenter: NotificationCenter())
        let model = CalendarModel(service: service, period: CalendarPeriod(view: .week, interval: week))
        service.show(week, scale: .days)
        service.updateVisibility(sectionShown: true, windowVisible: true)
        defer { service.updateVisibility(sectionShown: false, windowVisible: false) }
        let key = OccurrenceKey(itemID: "private", instance: .single)
        try #require(await eventually { model.occurrences[key] != nil })
        model.openPopover = .event(key)
        try #require(await eventually { model.presentedEventDetail?.notes == "Private agenda" })
        let notesRead = backend.counters.withLock { $0.noteReads }

        backend.counters.withLock { $0.afterNextEventSnapshot = { database.setAuthorization(.denied) } }
        service.refreshCommand()
        try #require(await eventually { backend.database.state.withLock { $0.authorization } == .denied })
        #expect(await eventually { service.access == .denied && model.occurrences.isEmpty })
        #expect(service.calendars.isEmpty)
        #expect(service.cache.occurrences.isEmpty)
        #expect(model.presentedEventDetail == nil)
        #expect(backend.observers.count == 0)
        #expect(backend.counters.withLock { $0.noteReads } == notesRead)

        database.update(itemID: "private") { $0.fields.title = "Restored event" }
        database.setAuthorization(.fullAccess)
        // Another store read can already have detected the grant before Calendar's activation handler runs.
        _ = await service.store.occurrences(overlapping: week)
        center.post(name: NSApplication.didBecomeActiveNotification, object: nil)
        #expect(await eventually { model.occurrences[key]?.title == "Restored event" })
        #expect(backend.observers.count == 1)
    }

    @Test func aFailedFetchThrows() async {
        let backend = FakeCalendarBackend()
        backend.counters.withLock { $0.failFetches = true }
        let store = CalendarStore(backend: backend)
        await #expect(throws: CalendarFetchFailed.self) { try await store.fetch(week, hidden: [], depth: .full) }
    }

    @MainActor @Test func aGrantThroughASecondStoreResetsAndRefetches() async throws {
        let database = FakeCalendarDatabase(authorization: .notDetermined)
        database.add(FakeCalendar.event(FakeCalendar.fields("a", start: FakeCalendar.date(8, 9))))
        let backend = FakeCalendarBackend(database: database)
        let center = NotificationCenter()
        let service = CalendarService(
            store: CalendarStore(backend: backend), center: center, workspaceCenter: NotificationCenter())
        await service.checkAccess()
        #expect(service.access == .notDetermined)
        service.updateVisibility(sectionShown: true, windowVisible: true)
        service.show(week, scale: .days)
        #expect(backend.fetchCount == 0)

        // Meeting capture's store (add-meeting-capture) asks and is granted.
        let other = CalendarStore(backend: FakeCalendarBackend(database: database))
        #expect(await other.requestFullAccess().state == .fullAccess)

        center.post(name: NSApplication.didBecomeActiveNotification, object: nil)
        #expect(await eventually { backend.counters.withLock { $0.resets } == 1 })
        #expect(await eventually { backend.fetchCount >= 1 })
        #expect(await eventually { service.cache.occurrences.count == 1 })
        #expect(service.access == .fullAccess)
    }

    @MainActor @Test func showMyCalendarGrantsResetsAndFetches() async {
        let database = FakeCalendarDatabase(authorization: .notDetermined)
        database.add(FakeCalendar.event(FakeCalendar.fields("a", start: FakeCalendar.date(8, 9))))
        let backend = FakeCalendarBackend(database: database)
        let service = CalendarService(
            store: CalendarStore(backend: backend), center: NotificationCenter(), workspaceCenter: NotificationCenter())
        await service.checkAccess()
        service.updateVisibility(sectionShown: true, windowVisible: true)
        service.show(week, scale: .days)
        #expect(await service.requestFullAccess() == .fullAccess)
        #expect(backend.counters.withLock { $0.resets } == 1)
        #expect(await eventually { service.cache.occurrences.count == 1 })
    }
}
