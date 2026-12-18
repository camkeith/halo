import Foundation
import HaloCore
import Synchronization
import Testing

@testable import HaloData

@Suite struct GraphSourcesTests {
    private let work = CalendarGraphScope(sourceID: "A", calendarID: "1")
    private let home = CalendarGraphScope(sourceID: "B", calendarID: "1")

    private func stage(
        _ store: LocalStore, grant: CalendarGraphGrant, refresh: GraphSourcePermit, events: [CalendarGraphOccurrence]
    ) async throws {
        for scope in grant.scopes {
            var start = grant.interval.start
            while start < grant.interval.end {
                let end = min(start.addingTimeInterval(31 * 86_400), grant.interval.end)
                let page = try await store.admitCalendarGraphPage(
                    refresh: refresh, scope: scope, interval: DateInterval(start: start, end: end))
                let matches = events.filter { $0.interval.start >= start && $0.interval.start < end }
                try await store.stageCalendarGraph(matches, page: page, refresh: refresh) { true }
                start = end
            }
        }
    }

    @Test func scopedOriginalIdentityCompleteReplacementAndIndependentForget() async throws {
        let fixture = StoreFixture()
        defer { fixture.remove() }
        let store = fixture.store()
        try await store.open()
        let grant = try await store.grantCalendarGraphAccess(
            scopes: [work, home], endingAt: Date(timeIntervalSinceReferenceDate: 800_000_000), calendar: .current)
        let start = grant.interval.start
        let originals: [Date?] = [nil, start, start.addingTimeInterval(60)]
        let events = originals.map {
            CalendarGraphOccurrence(
                itemID: "item", original: $0, title: "Planning",
                interval: DateInterval(start: start.addingTimeInterval(3600), duration: 60),
                timeZone: nil, inviteeNames: ["Sam", "Sam"])
        }
        let first = try await store.beginCalendarGraphRefresh(grant: grant) { true }
        try await stage(store, grant: grant, refresh: first, events: events)
        #expect(try await store.activeGraphGeneration(.calendar) == nil)
        try await store.publishGraphSource(first) { true }
        let active = try #require(try await store.activeGraphGeneration(.calendar))
        for scope in [work, home] {
            let rows = try await store.calendarGraphOccurrences(generation: active, scope: scope)
            #expect(rows.map { $0.event } == events)
        }
        let second = try await store.beginCalendarGraphRefresh(grant: grant) { true }
        await #expect(throws: StoreError.conflict) {
            try await store.publishGraphSource(second) { true }
        }
        #expect(try await store.activeGraphGeneration(.calendar) == active)
        try await stage(store, grant: grant, refresh: second, events: [])
        try await store.publishGraphSource(second) { true }
        let empty = try #require(try await store.activeGraphGeneration(.calendar))
        #expect(try await store.calendarGraphOccurrences(generation: empty, scope: work).isEmpty)
        await #expect(throws: StoreError.conflict) {
            try await store.calendarGraphOccurrences(generation: active, scope: work)
        }
        let pending = try await store.beginCalendarGraphRefresh(grant: grant) { true }
        let revision = try await store.grantContactsGraphAccess()
        let names = try await store.beginContactsGraphRefresh(revision: revision) { true }
        try await store.revokeCalendarGraphAccess(revision: grant.revision)
        #expect(throws: StoreError.conflict) { try pending.check() }
        try await store.stageContactsGraph(["Sam", "Sam"], startingAt: 0, refresh: names) { true }
        try await store.publishGraphSource(names, completedContactCount: 2) { true }
        await store.close()
        try await store.open()
        #expect(try await store.activeGraphGeneration(.calendar) == nil)
        let contacts = try #require(try await store.activeGraphGeneration(.contacts))
        #expect(try await store.contactsGraphNames(generation: contacts) == ["Sam", "Sam"])
    }

    @Test func calendarAdmissionBindsTheRefreshAndPartialPagesAreRetryable() async throws {
        let fixture = StoreFixture()
        defer { fixture.remove() }
        let store = fixture.store()
        try await store.open()
        let grant = try await store.grantCalendarGraphAccess(scopes: [work], endingAt: Date(), calendar: .current)
        let interval = DateInterval(start: grant.interval.start, duration: 31 * 86_400)
        let old = try await store.beginCalendarGraphRefresh(grant: grant) { true }
        let stale = try await store.admitCalendarGraphPage(refresh: old, scope: work, interval: interval)
        let refresh = try await store.beginCalendarGraphRefresh(grant: grant) { true }
        let unbound = try await store.admitCalendarGraphPage(revision: grant.revision, scope: work, interval: interval)
        for page in [stale, unbound] {
            await #expect(throws: StoreError.conflict) {
                try await store.stageCalendarGraph([], page: page, refresh: refresh) { true }
            }
        }
        let current = try await store.admitCalendarGraphPage(refresh: refresh, scope: work, interval: interval)
        let partial = (0..<9).map { index in
            CalendarGraphOccurrence(
                itemID: String(index), original: nil, title: "Planning", interval: interval,
                timeZone: nil, inviteeNames: [index == 8 ? "bad@example.invalid" : "Sam"])
        }
        await #expect(throws: StoreError.conflict) {
            try await store.stageCalendarGraph(partial, page: current, refresh: refresh) { true }
        }
        #expect(try await store.activeGraphGeneration(.calendar) == nil)
        try await stage(store, grant: grant, refresh: refresh, events: [])
        await #expect(throws: StoreError.conflict) {
            try await store.stageCalendarGraph([], page: current, refresh: refresh) { true }
        }
        try await store.publishGraphSource(refresh) { true }
        let active = try #require(try await store.activeGraphGeneration(.calendar))
        #expect(try await store.calendarGraphOccurrences(generation: active, scope: work).isEmpty)
    }

    @Test func staleOrUnauthorizedEnumerationCannotReplaceNames() async throws {
        let fixture = StoreFixture()
        defer { fixture.remove() }
        let store = fixture.store()
        try await store.open()
        let revision = try await store.grantContactsGraphAccess()
        let initial = try await store.beginContactsGraphRefresh(revision: revision) { true }
        try await store.stageContactsGraph(["Jordan"], startingAt: 0, refresh: initial) { true }
        try await store.publishGraphSource(initial, completedContactCount: 1) { true }
        let stale = try await store.beginContactsGraphRefresh(revision: revision) { true }
        let current = try await store.beginContactsGraphRefresh(revision: revision) { true }
        await #expect(throws: StoreError.conflict) {
            try await store.publishGraphSource(stale, completedContactCount: 0) { true }
        }
        let access = Mutex(2)
        await #expect(throws: CancellationError.self) {
            try await store.publishGraphSource(current, completedContactCount: 0) {
                access.withLock { value in
                    defer { value -= 1 }
                    return value > 0
                }
            }
        }
        await #expect(throws: StoreError.conflict) {
            try await store.stageContactsGraph(["Taylor", "name@example.invalid"], startingAt: 0, refresh: current) {
                true
            }
        }
        await #expect(throws: StoreError.conflict) {
            try await store.publishGraphSource(current, completedContactCount: 1) { true }
        }
        let active = try #require(try await store.activeGraphGeneration(.contacts))
        #expect(try await store.contactsGraphNames(generation: active) == ["Jordan"])
        try await store.publishGraphSource(current, completedContactCount: 0) { true }
        let empty = try #require(try await store.activeGraphGeneration(.contacts))
        #expect(try await store.contactsGraphNames(generation: empty).isEmpty)
    }

    @Test func quarantineHidesBothGenerationsAndCleanupResumesAfterReopen() async throws {
        let fixture = StoreFixture()
        defer { fixture.remove() }
        let store = fixture.store()
        try await store.open()
        let revision = try await store.grantContactsGraphAccess()
        let permit = try await store.beginContactsGraphRefresh(revision: revision) { true }
        let batch = Array(repeating: "Sam", count: 32)
        for offset in [0, 32] {
            try await store.stageContactsGraph(batch, startingAt: offset, refresh: permit) { true }
        }
        try await store.publishGraphSource(permit, completedContactCount: 64) { true }
        let pending = try await store.beginContactsGraphRefresh(revision: revision) { true }
        try await store.quarantineContactsGraph(revision: revision)
        #expect(throws: StoreError.conflict) { try pending.check() }
        #expect(try await store.activeGraphGeneration(.contacts) == nil)
        #expect(try await store.advanceGraphSourceCleanup(mayProceed: { true }))
        await store.close()
        try await store.open()
        #expect(try await store.contactsGraphGrant() == revision)
        #expect(try await store.activeGraphGeneration(.contacts) == nil)
        #expect(try await store.advanceGraphSourceCleanup(mayProceed: { true }))
        while try await store.advanceGraphSourceCleanup(mayProceed: { true }) {}
    }

    @Test func pendingRecoveryBlocksWritesButAllowsForget() async throws {
        let fixture = StoreFixture()
        defer { fixture.remove() }
        let initial = fixture.store()
        try await initial.open()
        let revision = try await initial.grantContactsGraphAccess()
        let permit = try await initial.beginContactsGraphRefresh(revision: revision) { true }
        try await initial.stageContactsGraph(["Jordan"], startingAt: 0, refresh: permit) { true }
        try await initial.publishGraphSource(permit, completedContactCount: 1) { true }
        let pending = try await initial.beginContactsGraphRefresh(revision: revision) { true }
        await initial.close()
        #expect(throws: StoreError.conflict) { try pending.check() }
        let store = LocalStore(root: fixture.root, keys: fixture.keys, requiresNotesRecovery: true)
        try await store.open()
        await #expect(throws: StoreError.recoveryRequired) { try await store.grantContactsGraphAccess() }
        await #expect(throws: StoreError.recoveryRequired) {
            try await store.beginContactsGraphRefresh(revision: revision) { true }
        }
        #expect(try await store.revokeContactsGraphAccess(revision: revision))
        #expect(try await store.contactsGraphGrant() == nil)
        #expect(try await store.activeGraphGeneration(.contacts) == nil)
    }
}
