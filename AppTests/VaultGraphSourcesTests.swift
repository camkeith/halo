import Foundation
import HaloCore
import Synchronization
import Testing

@testable import Halo

@MainActor @Suite
struct VaultGraphSourcesTests {
    private nonisolated final class ContactFixture: Sendable {
        struct State {
            var access = VaultContactsAccess.notDetermined
            var requests = 0
            var reads = 0
        }

        let state = Mutex(State())
        var provider: VaultGraphContacts {
            VaultGraphContacts(
                access: { self.state.withLock { $0.access } },
                request: {
                    self.state.withLock {
                        $0.requests += 1
                        $0.access = .limited
                    }
                },
                enumerate: { visit in
                    self.state.withLock { $0.reads += 1 }
                    for _ in 0..<33 { try visit("Avery") }
                })
        }
    }

    @Test func enumerationWaitsForEachCommitAndStopsOnFailure() async throws {
        let visited = Mutex(0)
        let provider = VaultGraphContacts(
            access: { .full }, request: {},
            enumerate: { visit in
                for index in 0..<100 {
                    visited.withLock { $0 += 1 }
                    try visit("Name \(index)")
                }
            })
        do {
            _ = try await provider.stageNames(
                check: {},
                stage: { batch, offset in
                    #expect(batch == (offset..<(offset + 32)).map { "Name \($0)" })
                    #expect(visited.withLock { $0 } == offset + 32)
                    if offset == 32 { throw CancellationError() }
                })
            Issue.record("Expected the second write to stop enumeration")
        } catch is CancellationError {
            #expect(visited.withLock { $0 } == 64)
        }
    }

    @Test func recoveryPrecedesPromptsAndContactsRefreshIsExplicit() async throws {
        let library = try await LibraryTestStore()
        defer { library.remove() }
        let backend = FakeCalendarBackend(database: FakeCalendarDatabase(authorization: .notDetermined))
        let calendar = CalendarService(store: CalendarStore(backend: backend), center: NotificationCenter())
        let fake = ContactFixture()
        let center = NotificationCenter()
        let verified = Mutex(false)
        let sources = VaultGraphSources(
            store: library.store, calendar: calendar, contacts: fake.provider, gate: NotesWorkGate(),
            verifyRecovery: { verified.withLock { $0 } }, civilCalendar: { .current }, notifications: center)
        await sources.open()
        sources.connect(.contacts)
        sources.connect(.calendar)
        try #require(
            await eventually {
                sources.phases[.contacts] == .recoveryRequired && sources.phases[.calendar] == .recoveryRequired
            })
        #expect(fake.state.withLock { $0.requests == 0 && $0.reads == 0 })
        #expect(backend.counters.withLock { $0.accessRequests == 0 && $0.calendarReads == 0 })
        #expect(try await library.store.contactsGraphGrant() == nil)
        #expect(try await library.store.calendarGraphGrant() == nil)

        verified.withLock { $0 = true }
        sources.connect(.contacts)
        try #require(await eventually { sources.connected(.contacts) && sources.phases[.contacts] == .available })
        #expect(sources.limitedContacts)
        #expect(fake.state.withLock { $0.requests == 1 && $0.reads == 0 })

        let previous = try #require(sources.contactsReadAccess)
        sources.refresh(.contacts)
        try #require(await eventually { sources.phases[.contacts] == .available })
        #expect(fake.state.withLock { $0.requests == 1 && $0.reads == 1 })
        let access = try #require(sources.contactsReadAccess)
        #expect(access.id != previous.id)
        #expect(!previous.mayProceed())
        #expect(!previous.authorized())
        let generation = try #require(
            try await library.store.graphContactsGeneration(revision: access.revision, mayProceed: access.mayProceed))
        let first = try await library.store.graphContactsPage(generation: generation, mayProceed: access.mayProceed)
        let second = try await library.store.graphContactsPage(
            generation: generation, offset: 32, mayProceed: access.mayProceed)
        #expect(first.map(\.position) == Array(0..<32))
        #expect(second.map(\.position) == [32])
        #expect((first + second).allSatisfy { $0.name == "Avery" })
        let presentation = library.store.graphPresentationFence.presentationID
        center.post(name: VaultGraphContacts.changeNotification, object: nil)
        #expect(!access.mayProceed())
        #expect(sources.contactsReadAccess == nil)
        try #require(await eventually { sources.phases[.contacts] == .changed })
        #expect(sources.connected(.contacts))
        #expect(library.store.graphPresentationFence.presentationID != presentation)
        #expect(fake.state.withLock { $0.reads == 1 })

        fake.state.withLock { $0.access = .denied }
        center.post(name: VaultGraphContacts.changeNotification, object: nil)
        try #require(await eventually { sources.phases[.contacts] == .denied })
        #expect(try await library.store.contactsGraphGrant() == nil)
    }

    @Test func aPersistedLimitedContactSnapshotIsHiddenUntilReconciled() async throws {
        let library = try await LibraryTestStore()
        defer { library.remove() }
        let revision = try await library.store.grantContactsGraphAccess()
        let permit = try await library.store.beginContactsGraphRefresh(revision: revision, mayProceed: { true })
        try await library.store.stageContactsGraph(["Avery"], startingAt: 0, refresh: permit, mayProceed: { true })
        try await library.store.publishGraphSource(permit, completedContactCount: 1, mayProceed: { true })
        let fake = ContactFixture()
        fake.state.withLock { $0.access = .limited }
        let calendar = CalendarService(
            store: CalendarStore(backend: FakeCalendarBackend()), center: NotificationCenter())
        let sources = VaultGraphSources(
            store: library.store, calendar: calendar, contacts: fake.provider, gate: NotesWorkGate(),
            verifyRecovery: { false }, civilCalendar: { .current }, notifications: NotificationCenter())
        #expect(sources.contactsReadAccess == nil)
        await sources.open()
        #expect(sources.contactsReadAccess == nil)
        try #require(await eventually { sources.phases[.contacts] == .changed })
        #expect(try await library.store.graphContactsGeneration(revision: revision, mayProceed: { true }) == nil)
        #expect(fake.state.withLock { $0.requests == 0 && $0.reads == 0 })
    }

    @Test func calendarGrantsOnlyTheChosenScopeAndDoesNotReadEventsUntilRefresh() async throws {
        let library = try await LibraryTestStore()
        defer { library.remove() }
        let database = FakeCalendarDatabase(calendars: [
            FakeCalendar.work, FakeCalendar.calendar("home", title: "Home"),
        ])
        let backend = FakeCalendarBackend(database: database)
        let calendar = CalendarService(store: CalendarStore(backend: backend), center: NotificationCenter())
        let center = NotificationCenter()
        let cutoff = Date(timeIntervalSinceReferenceDate: 800_000_000)
        let civil = Calendar(identifier: .gregorian)
        let sources = VaultGraphSources(
            store: library.store, calendar: calendar, contacts: ContactFixture().provider, gate: NotesWorkGate(),
            verifyRecovery: { true }, civilCalendar: { civil }, now: { cutoff }, notifications: center)
        await sources.open()
        sources.connect(.calendar)
        try #require(await eventually { sources.phases[.calendar] == .choosing })
        let scope = CalendarGraphScope(sourceID: FakeCalendar.work.sourceID, calendarID: FakeCalendar.work.id)
        sources.chooseCalendars([scope])
        try #require(await eventually { sources.connected(.calendar) && sources.phases[.calendar] == .available })
        let grant = try #require(try await library.store.calendarGraphGrant())
        #expect(grant.scopes == [scope])
        #expect(grant.interval.end == cutoff)
        #expect(grant.interval.start == civil.date(byAdding: .month, value: -12, to: cutoff))
        #expect(backend.counters.withLock { $0.graphScopes.isEmpty && $0.accessRequests == 0 })

        sources.refresh(.calendar)
        try #require(await eventually { sources.phases[.calendar] == .available })
        #expect(backend.counters.withLock { Set($0.graphScopes) == [scope] })
        try #require(await eventually { sources.calendarReadAccess?.generation != nil })
        let readAccess = try #require(sources.calendarReadAccess)
        #expect(readAccess.grant == grant)
        database.setAuthorization(.denied)
        backend.postChange()
        #expect(!readAccess.mayProceed())
        #expect(sources.calendarReadAccess == nil)
        try #require(await eventually { sources.phases[.calendar] == .denied && !sources.connected(.calendar) })
        #expect(try await library.store.calendarGraphGrant() == nil)
    }
}
