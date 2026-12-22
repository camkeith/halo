import Foundation
import HaloCore
import Testing

@testable import HaloData

/// Source consent at the store boundary (add-knowledge-graph D3, O1a, O1b). A blocked gate starts no refresh, stages
/// nothing and publishes nothing, while reads already published and Forget stay available. Contacts keeps names only:
/// the schema has no organization or address column, and nothing writes Contacts affiliation evidence.
@Suite struct GraphSourceConsentTests {
    private let work = CalendarGraphScope(sourceID: "A", calendarID: "1")

    private func columns(_ store: LocalStore, of table: String) async throws -> [String] {
        try await store.withDatabase { db in
            try String.fetchAll(db, sql: "SELECT name FROM pragma_table_info(?) ORDER BY cid", arguments: [table])
        }
    }

    private func count(_ store: LocalStore, _ sql: String) async throws -> Int {
        try await store.withDatabase { db in try Int.fetchOne(db, sql: sql) ?? -1 }
    }

    private func stageWholeWindow(
        _ store: LocalStore, grant: CalendarGraphGrant, refresh: GraphSourcePermit,
        events: [CalendarGraphOccurrence]
    ) async throws {
        let window = try #require(refresh.calendarWindow)
        for scope in grant.scopes {
            var lower = window.start
            while lower < window.end {
                let upper = min(lower.addingTimeInterval(31 * 86_400), window.end)
                let page = try await store.admitCalendarGraphPage(
                    refresh: refresh, scope: scope, interval: DateInterval(start: lower, end: upper))
                let matching = events.filter { $0.interval.start >= lower && $0.interval.start < upper }
                try await store.stageCalendarGraph(matching, page: page, refresh: refresh) { true }
                lower = upper
            }
        }
    }

    @Test func aBlockedGateStartsNoRefreshForEitherSource() async throws {
        let fixture = StoreFixture()
        defer { fixture.remove() }
        let store = fixture.store()
        try await store.open()
        let grant = try await store.grantCalendarGraphAccess(
            scopes: [work], endingAt: Date(timeIntervalSinceReferenceDate: 800_000_000), calendar: .current)
        let revision = try await store.grantContactsGraphAccess()
        await #expect(throws: CancellationError.self) {
            _ = try await store.beginCalendarGraphRefresh(grant: grant, calendar: .current) { false }
        }
        await #expect(throws: CancellationError.self) {
            _ = try await store.beginContactsGraphRefresh(revision: revision) { false }
        }
        // No generation row means no provider read was ever admitted and no job can resume.
        #expect(try await count(store, "SELECT count(*) FROM graph_source_generation") == 0)
        // The background producer is held by the same gate.
        await #expect(throws: CancellationError.self) {
            _ = try await store.seedGraphNoteWork(mayProceed: { false })
        }
    }

    @Test func aBlockedGateCannotStageOrPublishAnInFlightRefresh() async throws {
        let fixture = StoreFixture()
        defer { fixture.remove() }
        let store = fixture.store()
        try await store.open()
        let cutoff = Date(timeIntervalSinceReferenceDate: 800_000_000)
        let grant = try await store.grantCalendarGraphAccess(scopes: [work], endingAt: cutoff, calendar: .current)
        let refresh = try await store.beginCalendarGraphRefresh(grant: grant, calendar: .current) { true }
        let window = try #require(refresh.calendarWindow)
        let page = try await store.admitCalendarGraphPage(
            refresh: refresh, scope: work,
            interval: DateInterval(start: window.start, end: window.start.addingTimeInterval(31 * 86_400)))
        let event = CalendarGraphOccurrence(
            itemID: "weekly", original: nil, title: "Planning",
            interval: DateInterval(start: window.start.addingTimeInterval(3_600), duration: 1_800),
            timeZone: .current, inviteeNames: ["Jon Reed"])
        await #expect(throws: CancellationError.self) {
            try await store.stageCalendarGraph([event], page: page, refresh: refresh) { false }
        }
        #expect(try await count(store, "SELECT count(*) FROM calendar_graph_occurrence") == 0)
        await #expect(throws: CancellationError.self) {
            try await store.publishGraphSource(refresh) { false }
        }
        // Still staging, so no reader can see it.
        #expect(try await store.graphCalendarGeneration(grant: grant, mayProceed: { true }) == nil)
    }

    @Test func publishedReadsAndForgetSurviveABlockedGate() async throws {
        let fixture = StoreFixture()
        defer { fixture.remove() }
        let store = fixture.store()
        try await store.open()
        let revision = try await store.grantContactsGraphAccess()
        let refresh = try await store.beginContactsGraphRefresh(revision: revision) { true }
        try await store.stageContactsGraph(["Jon Reed", "Cameron Ash"], startingAt: 0, refresh: refresh) { true }
        try await store.publishGraphSource(refresh, completedContactCount: 2) { true }
        let generation = try #require(
            try await store.graphContactsGeneration(revision: revision, mayProceed: { true }))
        #expect(try await store.graphContactsPage(generation: generation, mayProceed: { true }).count == 2)
        // A blocked gate stops a new read, and nothing published is lost.
        await #expect(throws: CancellationError.self) {
            _ = try await store.graphContactsPage(generation: generation, mayProceed: { false })
        }
        #expect(try await store.graphContactsPage(generation: generation, mayProceed: { true }).count == 2)
        // Forget never waits on the gate.
        #expect(try await store.revokeContactsGraphAccess(revision: revision))
        #expect(try await count(store, "SELECT count(*) FROM contacts_graph_name") == 0)
        #expect(try await store.contactsGraphGrant() == nil)
    }

    @Test func contactsKeepsNamesOnlyAndWritesNoAffiliation() async throws {
        let fixture = StoreFixture()
        defer { fixture.remove() }
        let store = fixture.store()
        try await store.open()
        // The approved projection is names: the table has no organization, title or address column.
        #expect(try await columns(store, of: "contacts_graph_name") == ["generation", "position", "name"])
        let revision = try await store.grantContactsGraphAccess()
        let refresh = try await store.beginContactsGraphRefresh(revision: revision) { true }
        // An address is not a name, whoever supplies it.
        await #expect(throws: StoreError.conflict) {
            try await store.stageContactsGraph(["jon.reed@example.com"], startingAt: 0, refresh: refresh) { true }
        }
        try await store.stageContactsGraph(["Jon Reed"], startingAt: 0, refresh: refresh) { true }
        try await store.publishGraphSource(refresh, completedContactCount: 1) { true }
        // Nothing Contacts-derived becomes graph evidence or a membership edge.
        #expect(try await count(store, "SELECT count(*) FROM graph_membership WHERE kind='contacts'") == 0)
        #expect(try await count(store, "SELECT count(*) FROM edge WHERE type='MEMBER_OF'") == 0)
        #expect(try await count(store, "SELECT count(*) FROM entity_email") == 0)
    }

    @Test func calendarKeepsTheApprovedFieldsAndNoAddresses() async throws {
        let fixture = StoreFixture()
        defer { fixture.remove() }
        let store = fixture.store()
        try await store.open()
        #expect(
            try await columns(store, of: "calendar_graph_occurrence") == [
                "id", "generation", "source_id", "calendar_id", "item_id", "original", "title", "start_at", "end_at",
                "time_zone",
            ])
        #expect(try await columns(store, of: "calendar_graph_invitee") == ["occurrence_id", "position", "name"])
        let cutoff = Date(timeIntervalSinceReferenceDate: 800_000_000)
        let grant = try await store.grantCalendarGraphAccess(scopes: [work], endingAt: cutoff, calendar: .current)
        let refresh = try await store.beginCalendarGraphRefresh(grant: grant, calendar: .current) { true }
        let window = try #require(refresh.calendarWindow)
        let page = try await store.admitCalendarGraphPage(
            refresh: refresh, scope: work,
            interval: DateInterval(start: window.start, end: window.start.addingTimeInterval(31 * 86_400)))
        let addressed = CalendarGraphOccurrence(
            itemID: "weekly", original: nil, title: "Planning",
            interval: DateInterval(start: window.start.addingTimeInterval(60), duration: 600),
            timeZone: .current, inviteeNames: ["jon.reed@example.com"])
        await #expect(throws: StoreError.conflict) {
            try await store.stageCalendarGraph([addressed], page: page, refresh: refresh) { true }
        }
        let named = CalendarGraphOccurrence(
            itemID: "weekly", original: nil, title: "Planning", interval: addressed.interval,
            timeZone: .current, inviteeNames: ["Jon Reed"])
        try await stageWholeWindow(store, grant: grant, refresh: refresh, events: [named])
        try await store.publishGraphSource(refresh) { true }
        let generation = try #require(try await store.graphCalendarGeneration(grant: grant, mayProceed: { true }))
        let proofs = try await store.graphCalendarPage(generation: generation, scope: work, mayProceed: { true })
        #expect(proofs.proofs.map(\.event.inviteeNames) == [["Jon Reed"]])
        #expect(try await count(store, "SELECT count(*) FROM calendar_graph_invitee WHERE instr(name,'@')>0") == 0)
    }
}
